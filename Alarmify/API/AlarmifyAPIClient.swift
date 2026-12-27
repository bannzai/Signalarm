import Foundation

/// `GET /v1/api-tokens/{id}/pending-alarm-count` の応答。トークンで登録して、まだ鳴っていないアラームの数
struct PendingAlarmCount: Decodable {
    /// 取り消し前のものと、取り消したが push を送れる端末のどれかに取り消しが届いていないものの合計
    let pendingAlarmCount: Int
    /// 取り消し前のものだけの数。この件数を返さない前の版のサーバーの応答では nil
    let scheduledAlarmCount: Int?

    /// API の snake_case のキーとの対応
    private enum CodingKeys: String, CodingKey {
        case pendingAlarmCount = "pending_alarm_count"
        case scheduledAlarmCount = "scheduled_alarm_count"
    }
}

/// アプリ向けバックエンド API (`appApi`) の呼び出し口。
/// 実通信 (`URLSessionAlarmifyAPIClient`) と検証用スタブ (`StubAlarmifyAPIClient`) を差し替えられるようにプロトコルで定義する
protocol AlarmifyAPIClient: Sendable {
    /// FCM 登録トークンをこの端末の配送先として登録する
    func registerDevice(fcmRegistrationToken: String) async throws
    /// 発行済み API トークンの一覧を取得する
    func apiTokens() async throws -> [APIToken]
    /// API トークンを新しく発行する。平文が返るのはこの応答だけ。
    /// `name` は一覧で見分けるための名前で、nil ならサーバーの既定値 (`default`) になる
    func issueAPIToken(name: String?) async throws -> IssuedAPIToken
    /// そのトークンで登録して、まだ鳴っていないアラームの数を、取り消しが届いていないものを含む合計と、取り消し前だけの件数で返す。
    /// 合計は失効の確認で示し、2 つの件数は失効の後に取り消しが進んだかの判定に使う
    func pendingAlarmCount(tokenID: String) async throws -> PendingAlarmCount
    /// API トークンを失効させる。`cancelsAlarms` が true なら、そのトークンで登録してまだ鳴っていないアラームも取り消す
    /// (サーバーが登録済みの全端末へ取り消しの push を送る)
    func revokeAPIToken(id: String, cancelsAlarms: Bool) async throws
    /// API トークンの鳴らさない時間帯を設定する。nil で外す (いつでも鳴らす)。更新後のトークンを返す
    func updateQuietHours(tokenID: String, quietHours: QuietHours?) async throws -> APIToken
    /// アラーム履歴を新しい順に 1 ページ取得する。返る件数の上限はサーバーがプランで決める (無料は直近数件で続きは無い、Pro は `limit` まで)。
    /// `cursor` は前のページの `AlarmHistoryPage.nextCursor`。nil なら先頭のページ
    func alarmHistory(limit: Int, cursor: String?) async throws -> AlarmHistoryPage
    /// アプリで取り消したアラームを、サーバーの取り消しとして記録する。サーバーはこの端末以外の登録済みの全端末へ取り消しの push を送る。
    /// サーバーが知らないアラーム (テストアラーム等) は `AlarmifyAPIError.server` の 404 を投げる。
    /// 返すのは取り消しの世代 (`AlarmRequest.updatedAt` と比べる値)。取り消しの直後に同じ id で登録し直されていた時と、世代を返さない前の版のサーバーでは nil
    func cancelAlarm(id: UUID) async throws -> Date?
    /// 今月 (UTC) の登録数と、今のプランの月の上限を返す
    func monthlyUsage() async throws -> MonthlyUsage
    /// この端末が AlarmRequest を AlarmKit へ反映した結果を報告する
    func reportAlarmApply(_ report: AlarmApplyReport) async throws
    /// 呼び出し元自身のアカウントとサーバー上のデータ (API トークン・配送先・アラーム履歴) を削除する
    func deleteAccount() async throws
    /// 匿名アカウントの端末を呼び出し元 (Sign in with Apple のアカウント) へ移し、匿名アカウントを削除する。
    /// `anonymousIDToken` は統合元の匿名アカウントの Firebase ID トークン
    func mergeAnonymousAccount(anonymousIDToken: String) async throws
    /// お問い合わせを送る。サーバーが保存して運営者へ通知する
    func submitContactInquiry(inquiry: ContactInquiry) async throws
}

/// URLSession で Cloud Functions のアプリ向け API (`appApi`) を叩く実装。
/// Firebase Auth の ID トークンを `Authorization: Bearer` に付けて認証する。
/// Firebase への依存は `idToken` クロージャに閉じ込め、テストでは差し替える
struct URLSessionAlarmifyAPIClient: AlarmifyAPIClient {
    let backend: AlarmifyBackend
    let session: URLSession
    /// 端末登録の宛先を識別する値。同じ値での再登録は上書きになる
    let deviceID: String
    /// Firebase Auth の ID トークンを返す。未サインインなら nil
    let idToken: @Sendable () async throws -> String?
    /// App Check のトークンを返す。取得できなければ nil。
    /// 引数の最後に置くのは、既存の呼び出しがトレーリングクロージャで `idToken` を渡しているため
    /// (前に置くとトレーリングクロージャの前方走査がこちらに束縛されてしまう)
    let appCheckToken: @Sendable () async -> String?

    init(
        backend: AlarmifyBackend,
        session: URLSession = .shared,
        deviceID: String = DeviceIdentifier.current,
        idToken: @escaping @Sendable () async throws -> String?,
        appCheckToken: @escaping @Sendable () async -> String? = { nil }
    ) {
        self.backend = backend
        self.session = session
        self.deviceID = deviceID
        self.idToken = idToken
        self.appCheckToken = appCheckToken
    }

    func registerDevice(fcmRegistrationToken: String) async throws {
        _ = try await send(
            method: "POST",
            path: "/v1/devices",
            body: ["device_id": deviceID, "fcm_token": fcmRegistrationToken, "platform": "ios"]
        )
    }

    /// 一覧は 1 ページに収まらないことがある (Pro プランのトークン数に上限が無い)。
    /// 途中で打ち切ると古いトークンが画面から消え、漏洩を疑った時に失効させられなくなるため、cursor を辿って全ページ取得する
    func apiTokens() async throws -> [APIToken] {
        var tokens: [APIToken] = []
        var cursor: String?
        repeat {
            // 1 ページあたりの件数はサーバーが受け付ける最大値 (alarmHistoryLimitSchema の max)。往復を最小にする
            var query = [URLQueryItem(name: "limit", value: "100")]
            if let cursor {
                query.append(URLQueryItem(name: "cursor", value: cursor))
            }
            let data = try await send(method: "GET", path: "/v1/api-tokens", query: query, body: nil)
            let page = try decode(APITokenListResponse.self, from: data)
            tokens += page.apiTokens
            // 同じ cursor が返り続ける応答で無限ループにしない
            guard let nextCursor = page.nextCursor, nextCursor != cursor else { break }
            cursor = nextCursor
        } while true
        return tokens
    }

    /// name を送らない発行はサーバー側の既定値 (`default`) になる
    func issueAPIToken(name: String?) async throws -> IssuedAPIToken {
        try decode(IssuedAPIToken.self, from: try await send(method: "POST", path: "/v1/api-tokens", body: name.map { ["name": $0] } ?? [:]))
    }

    /// 取り消し前だけの件数は、その件数を返さない前の版のサーバーでは nil になる
    func pendingAlarmCount(tokenID: String) async throws -> PendingAlarmCount {
        try decode(
            PendingAlarmCount.self,
            from: try await send(method: "GET", path: "/v1/api-tokens/\(Self.escaped(tokenID))/pending-alarm-count", body: nil)
        )
    }

    /// 取り消すかを `cancel_alarms` のクエリで送る。サーバーは省いた時に取り消さない扱いにするが、選んだ結果を明示するため常に送る
    func revokeAPIToken(id: String, cancelsAlarms: Bool) async throws {
        _ = try await send(
            method: "DELETE",
            path: "/v1/api-tokens/\(Self.escaped(id))",
            query: [URLQueryItem(name: "cancel_alarms", value: cancelsAlarms ? "true" : "false")],
            body: nil
        )
    }

    /// 時間帯を外す時は null を送る (キーを省くとサーバーは 400 を返す)
    func updateQuietHours(tokenID: String, quietHours: QuietHours?) async throws -> APIToken {
        try decode(
            APIToken.self,
            from: try await send(
                method: "PATCH",
                path: "/v1/api-tokens/\(Self.escaped(tokenID))",
                body: [
                    "quiet_hours": quietHours.map {
                        ["start_minute": $0.startMinute, "end_minute": $0.endMinute, "time_zone": $0.timeZoneIdentifier] as [String: Any]
                    } ?? NSNull(),
                ]
            )
        )
    }

    /// 先頭のページでは `cursor` のクエリを省く (サーバーは空の cursor を不正な値として 400 を返す)
    func alarmHistory(limit: Int, cursor: String?) async throws -> AlarmHistoryPage {
        try decode(
            AlarmHistoryPage.self,
            from: try await send(
                method: "GET",
                path: "/v1/alarms",
                query: [URLQueryItem(name: "limit", value: String(limit))] + (cursor.map { [URLQueryItem(name: "cursor", value: $0)] } ?? []),
                body: nil
            )
        )
    }

    /// 取り消した端末 (この端末) を送り、サーバーがこの端末へ取り消しの push を送り返さないようにする
    func cancelAlarm(id: UUID) async throws -> Date? {
        let response = try decode(
            CancelAlarmResponse.self,
            from: try await send(method: "POST", path: "/v1/alarms/\(id.uuidString.lowercased())/cancel", body: ["device_id": deviceID])
        )
        return response.status == .canceled ? response.updatedAt : nil
    }

    /// 今月 (UTC) の登録数とプランの月の上限を返す
    func monthlyUsage() async throws -> MonthlyUsage {
        try decode(MonthlyUsage.self, from: try await send(method: "GET", path: "/v1/usage", body: nil))
    }

    func reportAlarmApply(_ report: AlarmApplyReport) async throws {
        var body: [String: Any] = [
            "device_id": deviceID,
            "action": report.action.rawValue,
            "result": report.result.rawValue,
            // サーバーの isoDateTimeSchema は秒までの ISO 8601 を受け付ける
            "occurred_at": ISO8601DateFormatter().string(from: report.occurredAt),
        ]
        if let error = report.error {
            body["error"] = error
        }
        if let fireAt = report.fireAt {
            body["fire_at"] = ISO8601DateFormatter().string(from: fireAt)
        }
        // アラーム id は小文字の UUID で保存されている。サーバー側でも小文字に寄せるが、パスの見た目を揃えておく
        _ = try await send(method: "POST", path: "/v1/alarms/\(report.alarmID.uuidString.lowercased())/device-reports", body: body)
    }

    /// Callable 関数のプロトコル (`{"data": ...}` を POST し、成功時は `{"result": ...}`、失敗時は `{"error": {"message": ...}}`) で呼ぶ。
    /// 削除対象は ID トークンの uid でサーバーが決めるため、パラメータは送らない。
    /// 成功の判定はステータスコードだけでなく `result` の中身で行う (プロキシ等が 200 を返しても、削除していないのに成功扱いにしない)
    func deleteAccount() async throws {
        let data = try await send(method: "POST", url: backend.deleteAccountURL, body: ["data": [String: String]()])
        _ = try decode(CallableResponse<DeleteAccountResult>.self, from: data).result
    }

    /// 応答の本文 (移した端末の数) は画面に出さないため読まない
    func mergeAnonymousAccount(anonymousIDToken: String) async throws {
        _ = try await send(method: "POST", path: "/v1/account/merge", body: ["anonymous_id_token": anonymousIDToken])
    }

    /// 応答の本文 (保存した問い合わせの id) は画面に出さないため読まない
    func submitContactInquiry(inquiry: ContactInquiry) async throws {
        var body: [String: Any] = [
            "inquiry_type": inquiry.inquiryType.rawValue,
            "content": inquiry.content,
            "email_address": inquiry.emailAddress,
        ]
        if let appVersion = inquiry.appVersion {
            body["app_version"] = appVersion
        }
        #if DEBUG
        // DEBUG ビルドからの送信は、サーバーが共通のテスト用チャンネル #test-notification へ通知する
        // (規約: bannzai/castle の home/.claude/documents/rules/slack-test-notification-channel.md)
        body["test"] = true
        #endif
        _ = try await send(method: "POST", path: "/v1/contact-inquiries", body: body)
    }

    /// Callable 関数の成功応答
    private struct CallableResponse<Result: Decodable>: Decodable {
        let result: Result
    }

    /// `deleteAccount` の応答。削除した uid と、削除前にサーバーにデータが存在したか
    private struct DeleteAccountResult: Decodable {
        let userId: String
        let authUserExisted: Bool
        let userDocumentExisted: Bool
    }

    /// パスの 1 セグメントに埋め込める形へエスケープする。`/` も含めて escape し、URL 組み立て側では再エスケープしない
    /// (サーバーが採番する id に何が入るかはクライアントからは決められないため)
    static func escaped(_ pathComponent: String) -> String {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        return pathComponent.addingPercentEncoding(withAllowedCharacters: allowed) ?? pathComponent
    }

    /// `POST /v1/alarms/{id}/cancel` の応答のうち、取り消しの世代を知るのに使う分
    private struct CancelAlarmResponse: Decodable {
        /// 応答の時点のアラームの状態。取り消しの直後に登録し直されていれば scheduled
        let status: AlarmHistoryEntry.Status
        /// status の状態の世代。世代を返さない前の版のサーバーの応答では nil
        let updatedAt: Date?

        /// API の snake_case のキーとの対応
        private enum CodingKeys: String, CodingKey {
            case status
            case updatedAt = "updated_at"
        }
    }

    /// 一覧の応答。`nextCursor` は続きのページを指し、最後のページでは nil になる
    private struct APITokenListResponse: Decodable {
        let apiTokens: [APIToken]
        let nextCursor: String?

        private enum CodingKeys: String, CodingKey {
            case apiTokens = "api_tokens"
            case nextCursor = "next_cursor"
        }
    }

    /// サーバーのエラー応答。`error.message` をそのまま画面に出し、`error.code` で分岐する
    /// (Callable 関数のエラーは `code` の代わりに `status` を持つため、`code` は無くても受け付ける)
    private struct ErrorResponse: Decodable {
        struct Body: Decodable {
            let code: String?
            let message: String
        }
        let error: Body
    }

    private func send(method: String, path: String, query: [URLQueryItem]? = nil, body: [String: Any]?) async throws -> Data {
        try await send(method: method, url: Self.url(baseURL: backend.appBaseURL, percentEncodedPath: path, query: query), body: body)
    }

    private func send(method: String, url: URL, body: [String: Any]?) async throws -> Data {
        guard let token = try await idToken() else { throw AlarmifyAPIError.notSignedIn }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        // App Check のトークンが取れない時 (App Attest 非対応・一時的な失敗・デバッグトークン未登録) はヘッダー無しで送る。
        // 通すか弾くかはサーバー側の設定 (監視のみ / 強制) で決める。クライアントで止めると、監視のみで運用している間の
        // 正当な利用まで落ちてしまうため
        if let appCheckToken = await appCheckToken() {
            request.setValue(appCheckToken, forHTTPHeaderField: "X-Firebase-AppCheck")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw AlarmifyAPIError.invalidResponse(detail: "Unexpected response: \(response)")
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            let error = Self.errorBody(from: data)
            throw AlarmifyAPIError.server(statusCode: httpResponse.statusCode, code: error.code, message: error.message)
        }
        return data
    }

    /// `path` はエスケープ済みのパスとして扱い、`appending(path:)` による二重エンコードを避ける
    private static func url(baseURL: URL, percentEncodedPath path: String, query: [URLQueryItem]?) -> URL {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return baseURL }
        components.percentEncodedPath += path
        components.queryItems = query
        return components.url ?? baseURL
    }

    /// エラー本文は JSON の `error.code` / `error.message` を優先し、JSON でなければ body をそのままメッセージにする
    static func errorBody(from data: Data) -> (code: String?, message: String) {
        if let decoded = try? JSONDecoder().decode(ErrorResponse.self, from: data) {
            return (decoded.error.code, decoded.error.message)
        }
        return (nil, String(data: data, encoding: .utf8) ?? "")
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try Self.decoder.decode(type, from: data)
        } catch {
            throw AlarmifyAPIError.invalidResponse(detail: error.localizedDescription)
        }
    }

    /// バックエンドの日時は `Date.toISOString()` (小数秒つき) で返るが、Firestore から読み直した値など小数秒が無い形も届く。
    /// `.iso8601` は小数秒を解釈できないため、両方を受け付ける
    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        let withFractionalSeconds = ISO8601DateFormatter()
        withFractionalSeconds.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let withoutFractionalSeconds = ISO8601DateFormatter()
        withoutFractionalSeconds.formatOptions = [.withInternetDateTime]
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            guard let date = withFractionalSeconds.date(from: text) ?? withoutFractionalSeconds.date(from: text) else {
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Not an ISO 8601 date: \(text)")
                )
            }
            return date
        }
        return decoder
    }()
}
