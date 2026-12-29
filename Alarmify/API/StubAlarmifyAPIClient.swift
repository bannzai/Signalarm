import Foundation

/// バックエンドを起動せずに画面を動作確認・撮影するための、メモリ上のスタブ。
/// アプリの操作では開発者メニューからのみ有効化し (`.claude/rules/debug-menu-for-verification.md`)、画面の snapshot テストは `AccountSession.showSampleAccount(fixedNow:)` で有効化する
actor StubAlarmifyAPIClient: AlarmifyAPIClient {
    /// 無料プランで同時に持てる API トークンの数 (functions/src/lib/plan.ts の planLimits.free.apiTokens と同じ)。
    /// 上限に達した時のペイウォール表示をバックエンド無しで確認できるよう、スタブも同じ上限で 403 を返す
    static let freePlanAPITokenLimit = 1

    /// 履歴の見本の日時の基準。nil なら呼ばれた時の時刻
    private let fixedNow: Date?
    private var tokens: [APIToken] = []
    private var registeredFCMRegistrationToken: String?
    /// 発行済みトークンの連番。プレフィックスを毎回変えて一覧で見分けられるようにする
    private var issuedCount = 0
    /// 受け取った適用結果の報告 (アラーム id と操作ごとに最新の 1 件)。本物のサーバーと同じく上書きで持つ
    private(set) var reports: [AlarmApplyReport] = []
    /// 失効でアラームを取り消したトークンの id
    private var alarmsCanceledTokenIDs: Set<String> = []
    /// 受け取ったお問い合わせ (送信順)
    private(set) var contactInquiries: [ContactInquiry] = []

    /// fixedNow は履歴の見本の日時の基準で、撮る時刻で表示を変えたくない画面の snapshot テストが渡す
    init(fixedNow: Date? = nil) {
        self.fixedNow = fixedNow
    }

    func registerDevice(fcmRegistrationToken: String) async throws {
        registeredFCMRegistrationToken = fcmRegistrationToken
    }

    func apiTokens() async throws -> [APIToken] {
        tokens
    }

    func issueAPIToken(name: String?) async throws -> IssuedAPIToken {
        guard tokens.count < Self.freePlanAPITokenLimit else {
            // 本物のバックエンド (appApi の POST /v1/api-tokens) と同じ応答
            throw AlarmifyAPIError.server(
                statusCode: 403,
                code: AlarmifyAPIError.planLimitExceededCode,
                message: "The free plan allows up to \(Self.freePlanAPITokenLimit) API tokens"
            )
        }
        issuedCount += 1
        let suffix = String(format: "%04x", issuedCount)
        // 名前を省いた発行にサーバーが付ける名前 (firebase/functions/src/schema/request.ts の createApiTokenRequestSchema) に揃える
        let token = APIToken(id: "stub-\(suffix)", name: name ?? "default", prefix: "alm_\(suffix)", createdAt: .now, lastUsedAt: nil, quietHours: nil)
        tokens.append(token)
        return IssuedAPIToken(token: token, secret: "alm_\(suffix)_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))")
    }

    /// 失効の確認の 3 択 (削除・残す・キャンセル) を確かめられるよう、アラームを取り消していないトークンには鳴る前のアラームが 2 件あることにする
    /// (バックエンドが正を持つ値の代わりではなく、スタブを選んだ時だけ使う fixture)。取り消したトークンは本物と同じく 0 件にする
    func pendingAlarmCount(tokenID: String) async throws -> PendingAlarmCount {
        alarmsCanceledTokenIDs.contains(tokenID)
            ? PendingAlarmCount(pendingAlarmCount: 0, scheduledAlarmCount: 0)
            : PendingAlarmCount(pendingAlarmCount: 2, scheduledAlarmCount: 2)
    }

    /// トークンを消す。`cancelsAlarms` が true なら、そのトークンの鳴る前のアラーム (`pendingAlarmCount`) を取り消したことにする
    func revokeAPIToken(id: String, cancelsAlarms: Bool) async throws {
        tokens.removeAll { $0.id == id }
        if cancelsAlarms {
            alarmsCanceledTokenIDs.insert(id)
        }
    }

    /// メモリ上のトークンの時間帯を差し替え、更新後のトークンを返す。無いトークンは本物と同じ 404 を投げる
    func updateQuietHours(tokenID: String, quietHours: QuietHours?) async throws -> APIToken {
        // 応答を待つ間の画面 (入力と戻るボタンを止める) を目で確かめられるよう、すぐには返さない。
        // 3 秒は、画面の操作ツールで保存を押してから撮影・操作を差し込むのに足りる長さとして選んだ
        try await Task.sleep(for: .seconds(3))
        guard let index = tokens.firstIndex(where: { $0.id == tokenID }) else {
            // 本物のバックエンド (appApi の PATCH /v1/api-tokens/{tokenId}) と同じ応答
            throw AlarmifyAPIError.server(statusCode: 404, code: "not_found", message: "API token not found")
        }
        let currentToken = tokens[index]
        tokens[index] = APIToken(
            id: currentToken.id,
            name: currentToken.name,
            prefix: currentToken.prefix,
            createdAt: currentToken.createdAt,
            lastUsedAt: currentToken.lastUsedAt,
            quietHours: quietHours
        )
        return tokens[index]
    }

    /// ホームの履歴の表示を確認するための見本。外部サービスからの登録 1 件・鳴らさない時間帯で抑止した登録 1 件・取り消し 1 件を返す
    /// (バックエンドが正を持つ値の代わりではなく、スタブを選んだ時だけ使う fixture)
    func alarmHistory(limit: Int, cursor: String?) async throws -> AlarmHistoryPage {
        let now = fixedNow ?? .now
        let entries = [
            AlarmHistoryEntry(
                id: "3b0e0c6e-9f1b-4c0a-9e7d-1f2a3b4c5d6e",
                status: .scheduled,
                title: "Deploy finished",
                fireAt: now.addingTimeInterval(30 * 60),
                createdAt: now.addingTimeInterval(-60),
                tokenID: "stub-0001",
                delivery: AlarmHistoryEntry.Delivery(successCount: 1, failureCount: 0),
                deviceReports: [
                    AlarmHistoryEntry.DeviceReport(deviceID: DeviceIdentifier.current, action: .schedule, result: .applied, error: nil, occurredAt: now.addingTimeInterval(-55)),
                ],
                suppressedByQuietHours: false,
                deliveredToDevices: true
            ),
            AlarmHistoryEntry(
                id: "c4d5e6f7-0a1b-4c2d-8e3f-405162738495",
                status: .scheduled,
                title: "Claude rate limit reset",
                fireAt: now.addingTimeInterval(5 * 60 * 60),
                createdAt: now.addingTimeInterval(-10 * 60),
                tokenID: "stub-0001",
                delivery: AlarmHistoryEntry.Delivery(successCount: 0, failureCount: 0),
                deviceReports: [],
                suppressedByQuietHours: true,
                deliveredToDevices: false
            ),
            AlarmHistoryEntry(
                id: "7f6d8c1a-2b3e-4f50-9a61-0b1c2d3e4f5a",
                status: .canceled,
                title: "Nightly backup",
                fireAt: now.addingTimeInterval(-2 * 60 * 60),
                createdAt: now.addingTimeInterval(-3 * 60 * 60),
                tokenID: "stub-0001",
                delivery: AlarmHistoryEntry.Delivery(successCount: 1, failureCount: 0),
                // 報告が無いと「反映待ち」になるため、この端末が取り消しを反映した見本にする
                deviceReports: [
                    AlarmHistoryEntry.DeviceReport(deviceID: DeviceIdentifier.current, action: .cancel, result: .applied, error: nil, occurredAt: now.addingTimeInterval(-150 * 60)),
                ],
                suppressedByQuietHours: false,
                deliveredToDevices: true
            ),
        ]
        // 続きのページは無い (見本は 3 件だけ)
        return AlarmHistoryPage(alarms: cursor == nil ? Array(entries.prefix(limit)) : [], nextCursor: nil)
    }

    /// スタブはサーバーのアラームを持たないため、本物のサーバーがテストアラームに返すのと同じ 404 を投げる
    func cancelAlarm(id: UUID) async throws -> Date? {
        throw AlarmifyAPIError.server(statusCode: 404, code: AlarmifyAPIError.alarmNotFoundCode, message: "Alarm not found")
    }

    /// 設定の「今月の登録数」を確かめるための見本 (無料プランの 50 件中 12 件)。スタブを選んだ時だけ使う fixture
    func monthlyUsage() async throws -> MonthlyUsage {
        MonthlyUsage(plan: "free", month: "2026-12", scheduledAlarmCount: 12, alarmsPerMonth: 50)
    }

    func reportAlarmApply(_ report: AlarmApplyReport) async throws {
        reports.removeAll { $0.alarmID == report.alarmID && $0.action == report.action }
        reports.append(report)
    }

    /// メモリ上のデータを消すだけで、Firebase Auth の実アカウントには触れない (AccountSession 側でスタブ時のサインアウトを省く)
    func deleteAccount() async throws {
        tokens.removeAll()
        registeredFCMRegistrationToken = nil
        reports.removeAll()
    }

    /// スタブは Firebase Auth の実アカウントを切り替えないため、統合するデータも無い
    func mergeAnonymousAccount(anonymousIDToken: String) async throws {}

    /// メモリに残すだけで、Slack への通知は行わない
    func submitContactInquiry(inquiry: ContactInquiry) async throws {
        contactInquiries.append(inquiry)
    }
}
