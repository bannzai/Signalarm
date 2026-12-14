import Foundation

/// バックエンドが発行した API トークン 1 件のメタデータ。
/// 平文の値はサーバーに保存されない (SHA-256 ハッシュと表示用プレフィックスだけを持つ) ため、
/// この型からは平文を復元できない。平文は発行直後の `IssuedAPIToken` にしか存在しない
struct APIToken: Identifiable, Equatable, Sendable, Decodable {
    let id: String
    /// 発行時に付ける、サービス名などの表示用の名前 (省略時はサーバー側の既定値 `default`)
    let name: String
    /// 一覧でトークンを見分けるための先頭部分 (例: `alm_9f2c`)
    let prefix: String
    let createdAt: Date
    /// 外部サービスから最後に使われた日時。一度も使われていなければ nil
    let lastUsedAt: Date?
    /// このトークンからのアラームを鳴らさない時間帯。設定していなければ nil (いつでも鳴らす)
    let quietHours: QuietHours?

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case prefix
        case createdAt = "created_at"
        case lastUsedAt = "last_used_at"
        case quietHours = "quiet_hours"
    }
}

/// API トークンごとの「アラームを鳴らさない時間帯」(サーバーの `apiTokens` の `quietHours`)。
/// 発火時刻を `timeZoneIdentifier` の壁時計で見て [`startMinute`, `endMinute`) に入るアラームは、
/// サーバーが受け付けても端末へ届けない (Issue #224)
struct QuietHours: Equatable, Sendable, Decodable {
    /// 時間帯の始まり (0 時からの経過分。この分を含む)
    let startMinute: Int
    /// 時間帯の終わり (0 時からの経過分。この分を含まない)。`startMinute` より小さい時は日付をまたぐ
    let endMinute: Int
    /// 時間帯を判定するタイムゾーンの IANA 名 (例: `Asia/Tokyo`)
    let timeZoneIdentifier: String

    /// `quiet_hours` の JSON のキー
    private enum CodingKeys: String, CodingKey {
        case startMinute = "start_minute"
        case endMinute = "end_minute"
        case timeZoneIdentifier = "time_zone"
    }

    /// 発火日時 `date` がこの時間帯に入るか (サーバーが受け付けても端末で鳴らさないか)。
    /// サーバーの判定 (`firebase/functions/src/lib/quietHours.ts` の `isInQuietHours`) と同じく、`date` を `timeZoneIdentifier` の壁時計で見た分で比べる。
    /// この端末が `timeZoneIdentifier` を知らず判定できない時は nil
    func contains(date: Date) -> Bool? {
        guard let timeZone = TimeZone(identifier: timeZoneIdentifier) else {
            return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = calendar.dateComponents([.hour, .minute], from: date)
        guard let hour = components.hour, let minute = components.minute else {
            return nil
        }
        let minuteOfDay = hour * 60 + minute
        return startMinute < endMinute
            ? minuteOfDay >= startMinute && minuteOfDay < endMinute
            : minuteOfDay >= startMinute || minuteOfDay < endMinute
    }
}

/// 発行直後にだけ手に入る、平文の値つきの API トークン。
/// `secret` は再取得できないため、この画面表示の 1 回でコピーしてもらう。
/// `POST /v1/api-tokens` の応答は入れ子のないオブジェクトのため、メタデータと平文へ分けて受け取る
struct IssuedAPIToken: Equatable, Sendable, Decodable {
    let token: APIToken
    /// 外部サービスの `Authorization: Bearer` に設定する平文の値
    let secret: String

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case prefix
        case createdAt = "created_at"
        /// 応答の `token` は平文の値。トークンのメタデータではない
        case secret = "token"
    }

    init(token: APIToken, secret: String) {
        self.token = token
        self.secret = secret
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // 発行直後は一度も使われておらず時間帯も未設定のため、lastUsedAt と quietHours は nil (応答にも含まれない)
        token = APIToken(
            id: try container.decode(String.self, forKey: .id),
            name: try container.decode(String.self, forKey: .name),
            prefix: try container.decode(String.self, forKey: .prefix),
            createdAt: try container.decode(Date.self, forKey: .createdAt),
            lastUsedAt: nil,
            quietHours: nil
        )
        secret = try container.decode(String.self, forKey: .secret)
    }
}

/// 発行したトークンをそのまま貼って使える `POST /v1/alarms` の curl の例。
/// 宛先は外部サービス向け API (`alarmsApi`)。表示は 1 行に収める (ユーザーがコピーしてそのまま実行できるようにするため)
enum APITokenUsageExample {
    /// 例の fire_at を「今」からどれだけ後にするか。コピーして外部サービスやターミナルに貼り、実行するまでに過去日時にならない長さで、
    /// かつ鳴るのを待ちきれる短さにするため 5 分にする
    static let fireDelay: TimeInterval = 300

    /// - Parameters:
    ///   - secret: 発行直後の平文トークン
    ///   - fireDate: 例に埋め込むアラームの発火日時
    ///   - title: 例に埋め込むアラームのタイトル。外部サービスから送る値のため翻訳対象にしない
    static func curl(secret: String, backend: AlarmifyBackend, fireDate: Date, title: String = "Deploy finished") -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        let fireAt = formatter.string(from: fireDate)
        let body = "{\"fire_at\":\"\(fireAt)\",\"title\":\"\(title)\"}"
        return "curl -X POST \(backend.alarmsAPIBaseURL.absoluteString)/v1/alarms -H 'Authorization: Bearer \(secret)' -H 'Content-Type: application/json' -d '\(body)'"
    }
}
