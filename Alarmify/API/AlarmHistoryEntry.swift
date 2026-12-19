import Foundation

/// アプリ向け API `GET /v1/alarms` が返すアラーム履歴の 1 件 (`users/{uid}/alarms/{alarmId}` の内容)。
/// 外部サービスからの登録・取り消しと、その配送結果、端末側の反映結果をまとめて持つ
struct AlarmHistoryEntry: Identifiable, Equatable, Sendable, Decodable {
    /// サーバー上のアラームの状態。発火したかどうかはサーバーでは分からないため、発火時刻の経過は使用側 (View) が判定する
    enum Status: String, Decodable, Sendable {
        case scheduled
        case canceled
    }

    /// 登録済みの端末への push の配送結果
    struct Delivery: Equatable, Sendable, Decodable {
        let successCount: Int
        let failureCount: Int

        private enum CodingKeys: String, CodingKey {
            case successCount = "success_count"
            case failureCount = "failure_count"
        }
    }

    /// 端末が AlarmKit へ反映した結果 (端末ごとに最新の 1 件)
    struct DeviceReport: Equatable, Sendable, Decodable {
        let deviceID: String
        let action: AlarmRequest.Action
        let result: AlarmApplyReport.Result
        let error: String?
        let occurredAt: Date

        private enum CodingKeys: String, CodingKey {
            case deviceID = "device_id"
            case action
            case result
            case error
            case occurredAt = "occurred_at"
        }
    }

    /// アラームの id (小文字の UUID)。AlarmKit 側の UUID と比べる時は `UUID(uuidString:)` で揃える
    let id: String
    let status: Status
    /// 外部サービスが送ったタイトル。送られていなければ nil
    let title: String?
    let fireAt: Date
    let createdAt: Date
    /// 登録を行った API トークンの id
    let tokenID: String
    /// 配送結果。`delivery` を返さない古いバックエンド (このフィールドを追加する前のデプロイ) からの応答では nil
    let delivery: Delivery?
    /// 端末側の反映結果。返さない古いバックエンドからの応答では空
    let deviceReports: [DeviceReport]
    /// 発火時刻が登録したトークンの鳴らさない時間帯に入るため、サーバーが受け付けたが端末では鳴らさない登録か。
    /// 届けていた登録を時間帯の中へ移した時は、サーバーが取り消しを送る (その結果は `delivery` と `deviceReports` に出る)。
    /// `status` は `scheduled` のまま返る。返さない古いバックエンドからの応答では false
    let suppressedByQuietHours: Bool
    /// この id の登録をサーバーが端末へ送ったことがあり、取り消しが届くまで端末に残り得るか。
    /// 抑止した登録で true なら、サーバーは取り消しを送る (送る前に止まった時も、送り直すまで残り得る)。
    /// 抑止した登録と取り消し済みの登録で、この端末の報告が無い間に反映待ちとするかの判定に使う。返さない古いバックエンドからの応答では false
    let deliveredToDevices: Bool

    /// この端末 (`deviceID`) からの反映結果
    func deviceReport(deviceID: String) -> DeviceReport? {
        deviceReports.first { $0.deviceID == deviceID }
    }

    /// 鳴らさない時間帯で抑止した登録の、端末 `deviceID` での状態。抑止していない登録では nil。
    /// 届けていた登録を時間帯の中へ移した時はサーバーが取り消しを送るため、取り消しが反映されたと言えない間は `notOnDevice` にしない
    func quietHoursSuppression(deviceID: String) -> DeviceCancelState? {
        guard suppressedByQuietHours else {
            return nil
        }
        let report = deviceReport(deviceID: deviceID)
        if let report, report.action == .cancel, report.result == .failed {
            return .cancelFailed(error: report.error)
        }
        // この端末の取り消しの反映は、配送結果 (全端末の合計) より確かなので先に見る
        if let report, report.action == .cancel, report.result == .applied {
            return .notOnDevice
        }
        if let delivery, delivery.failureCount > 0 {
            return .cancelPushMayNotHaveReached
        }
        // 端末へ送ったことのある抑止は、配送の記録が消えていても (取り消しを送る前に止まった等)、
        // この端末の取り消しの反映の報告が来るまで残っている可能性がある。送ったことの無い抑止は鳴らない
        return deliveredToDevices ? .waitingForCancel : .notOnDevice
    }

    /// 取り消し済み (`status` が `canceled`) の登録の、端末 `deviceID` での状態。取り消していない登録では nil。
    /// 端末へ送ったことのある登録は、この端末の取り消しの反映の報告が来るまで残り得るため、報告が無い間は `notOnDevice` にしない
    func cancellation(deviceID: String) -> DeviceCancelState? {
        guard status == .canceled else {
            return nil
        }
        let report = deviceReport(deviceID: deviceID)
        if let report, report.action == .cancel, report.result == .failed {
            return .cancelFailed(error: report.error)
        }
        if let report, report.action == .cancel {
            return .notOnDevice
        }
        if let delivery, delivery.failureCount > 0 {
            // 配送結果は端末ごとではなく全端末の合計のため、他の端末には届いていても、報告の無いこの端末に届いていない可能性がある
            return .cancelPushMayNotHaveReached
        }
        guard let report else {
            // 端末へ送ったことのある登録は、この端末の報告が来るまで残っている可能性がある (抑止の `quietHoursSuppression` と同じ扱い)
            return deliveredToDevices ? .waitingForCancel : .notOnDevice
        }
        // 登録を反映した端末は取り消しの指示をまだ反映していない。登録に失敗した端末には取り消すアラームが無い
        return report.result == .applied ? .waitingForCancel : .notOnDevice
    }
}

/// 端末に残り得る登録 (鳴らさない時間帯で抑止した登録・取り消し済みの登録) の、ある端末での取り消しの反映の状態。ホームの履歴の文言を選ぶのに使う
enum DeviceCancelState: Equatable {
    /// 端末へ届けていないか、取り消しが反映された。鳴らない
    case notOnDevice
    /// その端末で取り消しに失敗した。前の登録が残っていて鳴り得る。`error` は端末が報告した失敗の説明
    case cancelFailed(error: String?)
    /// 取り消しの push の配送に失敗した端末がある (配送結果は全端末の合計のため、その端末に届いたとは言えない)
    case cancelPushMayNotHaveReached
    /// その端末は前の登録を反映したままで、取り消しの反映を待っている
    case waitingForCancel
}

extension AlarmHistoryEntry {
    private enum CodingKeys: String, CodingKey {
        case id
        case status
        case title
        case fireAt = "fire_at"
        case createdAt = "created_at"
        case tokenID = "token_id"
        case delivery
        case deviceReports = "device_reports"
        case suppressedByQuietHours = "suppressed_by_quiet_hours"
        case deliveredToDevices = "delivered_to_devices"
    }

    /// `delivery`・`device_reports`・`suppressed_by_quiet_hours`・`delivered_to_devices` はアプリ側で先に必須にするとバックエンドのデプロイ順に縛られるため、無い応答も受け付ける。
    /// 無い時は、`delivery` は nil (不明)、`device_reports` は空、2 つの真偽値は false にする (false を選ぶ理由は各行のコメント)。
    /// extension に置くのは memberwise init を残すため
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        status = try container.decode(Status.self, forKey: .status)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        fireAt = try container.decode(Date.self, forKey: .fireAt)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        tokenID = try container.decode(String.self, forKey: .tokenID)
        delivery = try container.decodeIfPresent(Delivery.self, forKey: .delivery)
        deviceReports = try container.decodeIfPresent([DeviceReport].self, forKey: .deviceReports) ?? []
        // 時間帯の機能より前のバックエンドは抑止をしないため、無い時は false (届けた登録) と同じ
        suppressedByQuietHours = try container.decodeIfPresent(Bool.self, forKey: .suppressedByQuietHours) ?? false
        // 時間帯の機能より前のバックエンドは記録しないため、端末に残り得ると言えない false にする。
        // 抑止はされておらず、取り消し済みの履歴はこの端末の報告が無い時に「取り消し済み」と出る (このキーを足す前の表示と同じ)
        deliveredToDevices = try container.decodeIfPresent(Bool.self, forKey: .deliveredToDevices) ?? false
    }
}

/// アプリ向け API `GET /v1/alarms` の応答 1 ページ。
/// `nextCursor` は続きのページを指し、最後のページと無料プラン (直近数件だけを返す) では nil になる
struct AlarmHistoryPage: Equatable, Sendable, Decodable {
    /// このページの履歴 (新しい順)
    let alarms: [AlarmHistoryEntry]
    /// 続きのページを取得する時に `cursor` へ渡す値
    let nextCursor: String?

    /// API の snake_case のキーとの対応
    private enum CodingKeys: String, CodingKey {
        case alarms
        case nextCursor = "next_cursor"
    }
}

/// アプリ向け API `GET /v1/usage` の応答。今月 (UTC) の登録数と、今のプランの月の上限
struct MonthlyUsage: Equatable, Sendable, Decodable {
    /// 今のプラン (`free` / `pro`)。表示には使わず、上限の値の出どころを示す
    let plan: String
    /// 数えている月 (UTC の `YYYY-MM`)
    let month: String
    /// 今月登録した (登録・変更した) アラームの数
    let scheduledAlarmCount: Int
    /// 今のプランの月の上限
    let alarmsPerMonth: Int

    /// API の snake_case のキーとの対応
    private enum CodingKeys: String, CodingKey {
        case plan
        case month
        case scheduledAlarmCount = "scheduled_alarm_count"
        case alarmsPerMonth = "alarms_per_month"
    }

    /// 上限に達していて、外部サービスからの登録が断られる状態か
    var limitReached: Bool {
        scheduledAlarmCount >= alarmsPerMonth
    }
}
