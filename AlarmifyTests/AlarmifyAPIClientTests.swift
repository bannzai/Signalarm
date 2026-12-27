import XCTest
@testable import Alarmify

/// URLProtocol で応答を差し替え、通信層がリクエストを組み立て・応答を型付き struct に変換できることを検証する
final class AlarmifyAPIClientTests: XCTestCase {
    private var session: URLSession!

    override func setUp() {
        super.setUp()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        session = URLSession(configuration: configuration)
    }

    override func tearDown() {
        StubURLProtocol.handler = nil
        session = nil
        super.tearDown()
    }

    private func makeClient(idToken: String? = "id-token", appCheckToken: String? = nil) -> URLSessionAlarmifyAPIClient {
        URLSessionAlarmifyAPIClient(
            backend: .emulator,
            session: session,
            deviceID: "device-1",
            idToken: { idToken },
            appCheckToken: { appCheckToken }
        )
    }

    func testAPITokensAreDecodedIntoTypedStructs() async throws {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path(), "/demo-alarmify/asia-northeast1/appApi/v1/api-tokens")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer id-token")
            // 日時はバックエンドの Date.toISOString() と同じ小数秒つきの形で返る
            let body = """
            {"api_tokens":[{"id":"tok_1","name":"ci","prefix":"alm_9f2c","created_at":"2026-09-02T10:00:00.000Z","last_used_at":null}],"next_cursor":null}
            """
            return (200, Data(body.utf8))
        }

        let tokens = try await makeClient().apiTokens()

        XCTAssertEqual(tokens.count, 1)
        XCTAssertEqual(tokens.first?.id, "tok_1")
        XCTAssertEqual(tokens.first?.name, "ci")
        XCTAssertEqual(tokens.first?.prefix, "alm_9f2c")
        XCTAssertEqual(tokens.first?.createdAt, Date(timeIntervalSince1970: 1_788_343_200))
        XCTAssertNil(tokens.first?.lastUsedAt)
    }

    func testIssuedTokenCarriesTheSecretOnlyReturnedOnce() async throws {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path(), "/demo-alarmify/asia-northeast1/appApi/v1/api-tokens")
            // 発行の応答は入れ子が無く、`token` が平文の値。小数秒の無い日時も受け付ける
            let body = """
            {"id":"tok_2","name":"default","prefix":"alm_1a2b","token":"alm_1a2b_secret","created_at":"2026-09-02T10:00:00Z"}
            """
            return (201, Data(body.utf8))
        }

        let issued = try await makeClient().issueAPIToken(name: nil)

        XCTAssertEqual(issued.token.id, "tok_2")
        XCTAssertEqual(issued.token.name, "default")
        XCTAssertEqual(issued.token.prefix, "alm_1a2b")
        XCTAssertEqual(issued.token.createdAt, Date(timeIntervalSince1970: 1_788_343_200))
        XCTAssertNil(issued.token.lastUsedAt)
        XCTAssertEqual(issued.secret, "alm_1a2b_secret")
    }

    /// 1 ページに収まらない一覧でも、失効させたいトークンが隠れないよう最後まで辿る
    func testAPITokensFollowsThePaginationCursor() async throws {
        nonisolated(unsafe) var requestedCursors: [String?] = []
        StubURLProtocol.handler = { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
            let cursor = components?.queryItems?.first { $0.name == "cursor" }?.value
            requestedCursors.append(cursor)
            XCTAssertEqual(components?.queryItems?.first { $0.name == "limit" }?.value, "100")
            if cursor == nil {
                let body = """
                {"api_tokens":[{"id":"tok_1","name":"ci","prefix":"alm_1","created_at":"2026-09-02T10:00:00.000Z","last_used_at":null}],"next_cursor":"cursor_1"}
                """
                return (200, Data(body.utf8))
            }
            let body = """
            {"api_tokens":[{"id":"tok_2","name":"cron","prefix":"alm_2","created_at":"2026-09-02T10:00:00.000Z","last_used_at":null}],"next_cursor":null}
            """
            return (200, Data(body.utf8))
        }

        let tokens = try await makeClient().apiTokens()

        XCTAssertEqual(tokens.map(\.id), ["tok_1", "tok_2"])
        XCTAssertEqual(requestedCursors, [nil, "cursor_1"])
    }

    /// 再インストールを跨いでも同じ端末として登録し直せるよう、同じ値を返し続ける
    func testDeviceIdentifierIsStableAcrossReads() {
        let first = DeviceIdentifier.current

        XCTAssertFalse(first.isEmpty)
        XCTAssertFalse(first.contains("/"), "device_id は Firestore のドキュメント id に使うため / を含められない")
        XCTAssertEqual(DeviceIdentifier.current, first)
    }

    func testRegisterDeviceSendsTheDeviceIdAndFCMToken() async throws {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path(), "/demo-alarmify/asia-northeast1/appApi/v1/devices")
            let body = (try? JSONSerialization.jsonObject(with: StubURLProtocol.body(of: request))) as? [String: String]
            XCTAssertEqual(body?["device_id"], "device-1")
            XCTAssertEqual(body?["fcm_token"], "fcm-token")
            XCTAssertEqual(body?["platform"], "ios")
            return (200, Data(#"{"device_id":"device-1","platform":"ios"}"#.utf8))
        }

        try await makeClient().registerDevice(fcmRegistrationToken: "fcm-token")
    }

    /// 統合先は Authorization の ID トークン (Apple 側)、統合元は本文の匿名アカウントの ID トークンで伝える
    func testMergeAnonymousAccountSendsTheAnonymousIDTokenInTheBody() async throws {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path(), "/demo-alarmify/asia-northeast1/appApi/v1/account/merge")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer id-token")
            let body = (try? JSONSerialization.jsonObject(with: StubURLProtocol.body(of: request))) as? [String: String]
            XCTAssertEqual(body, ["anonymous_id_token": "anonymous-id-token"])
            return (200, Data(#"{"moved_devices":1}"#.utf8))
        }

        try await makeClient().mergeAnonymousAccount(anonymousIDToken: "anonymous-id-token")
    }

    /// 送り直しても通らない統合の拒否だけを止め、通信エラー等は次の起動で送り直せるよう区別する
    func testRejectedAnonymousAccountMergeIsRecognizedFromTheErrorCode() {
        for code in ["invalid_anonymous_id_token", "merge_target_anonymous", "account_deleted", "invalid_argument"] {
            XCTAssertTrue(AlarmifyAPIError.server(statusCode: 400, code: code, message: "").rejectsAnonymousAccountMerge, code)
        }
        XCTAssertFalse(AlarmifyAPIError.server(statusCode: 404, code: "not_found", message: "").rejectsAnonymousAccountMerge)
        XCTAssertFalse(AlarmifyAPIError.server(statusCode: 503, code: nil, message: "").rejectsAnonymousAccountMerge)
        XCTAssertFalse(AlarmifyAPIError.notSignedIn.rejectsAnonymousAccountMerge)
    }

    /// 一覧のトークンは鳴らさない時間帯つきで届く。null と省略はどちらも未設定
    func testAPITokensDecodeQuietHours() async throws {
        StubURLProtocol.handler = { _ in
            (200, Data("""
            {"api_tokens":[
              {"id":"tok_1","name":"ci","prefix":"alm_1","created_at":"2026-09-02T10:00:00.000Z","last_used_at":null,"quiet_hours":{"start_minute":1380,"end_minute":420,"time_zone":"Asia/Tokyo"}},
              {"id":"tok_2","name":"cron","prefix":"alm_2","created_at":"2026-09-02T10:00:00.000Z","last_used_at":null,"quiet_hours":null},
              {"id":"tok_3","name":"old","prefix":"alm_3","created_at":"2026-09-02T10:00:00.000Z","last_used_at":null}
            ],"next_cursor":null}
            """.utf8))
        }

        let tokens = try await makeClient().apiTokens()

        XCTAssertEqual(tokens[0].quietHours, QuietHours(startMinute: 1380, endMinute: 420, timeZoneIdentifier: "Asia/Tokyo"))
        XCTAssertNil(tokens[1].quietHours)
        XCTAssertNil(tokens[2].quietHours)
    }

    /// 時間帯の保存は PATCH でトークン id のパスへ送り、応答の更新後のトークンを返す
    func testUpdateQuietHoursSendsThePatchBody() async throws {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "PATCH")
            XCTAssertEqual(request.url?.path(), "/demo-alarmify/asia-northeast1/appApi/v1/api-tokens/tok_1")
            let body = (try? JSONSerialization.jsonObject(with: StubURLProtocol.body(of: request))) as? [String: [String: Any]]
            XCTAssertEqual(body?["quiet_hours"]?["start_minute"] as? Int, 1380)
            XCTAssertEqual(body?["quiet_hours"]?["end_minute"] as? Int, 420)
            XCTAssertEqual(body?["quiet_hours"]?["time_zone"] as? String, "Asia/Tokyo")
            return (200, Data(#"{"id":"tok_1","name":"ci","prefix":"alm_1","created_at":"2026-09-02T10:00:00.000Z","last_used_at":null,"quiet_hours":{"start_minute":1380,"end_minute":420,"time_zone":"Asia/Tokyo"}}"#.utf8))
        }

        let quietHours = QuietHours(startMinute: 1380, endMinute: 420, timeZoneIdentifier: "Asia/Tokyo")
        let updated = try await makeClient().updateQuietHours(tokenID: "tok_1", quietHours: quietHours)

        XCTAssertEqual(updated.id, "tok_1")
        XCTAssertEqual(updated.quietHours, quietHours)
    }

    /// 時間帯を外す時は quiet_hours に null を送る (キーを省くとサーバーが 400 を返す)
    func testClearingQuietHoursSendsNull() async throws {
        StubURLProtocol.handler = { request in
            let body = try? JSONSerialization.jsonObject(with: StubURLProtocol.body(of: request)) as? [String: Any]
            XCTAssertNotNil(body?["quiet_hours"])
            XCTAssertTrue(body?["quiet_hours"] is NSNull)
            return (200, Data(#"{"id":"tok_1","name":"ci","prefix":"alm_1","created_at":"2026-09-02T10:00:00.000Z","last_used_at":null,"quiet_hours":null}"#.utf8))
        }

        let updated = try await makeClient().updateQuietHours(tokenID: "tok_1", quietHours: nil)
        XCTAssertNil(updated.quietHours)
    }

    func testRevokeUsesTheTokenIdInThePath() async throws {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertEqual(request.url?.path(), "/demo-alarmify/asia-northeast1/appApi/v1/api-tokens/tok_3")
            return (204, Data())
        }

        try await makeClient().revokeAPIToken(id: "tok_3", cancelsAlarms: false)
    }

    /// 「削除」を選んだ失効は cancel_alarms=true を付けて、そのトークンの鳴る前のアラームも取り消させる
    func testRevokeWithAlarmsSendsCancelAlarmsTrue() async throws {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "DELETE")
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
            XCTAssertEqual(components?.path, "/demo-alarmify/asia-northeast1/appApi/v1/api-tokens/tok_3")
            XCTAssertEqual(components?.queryItems, [URLQueryItem(name: "cancel_alarms", value: "true")])
            return (204, Data())
        }

        try await makeClient().revokeAPIToken(id: "tok_3", cancelsAlarms: true)
    }

    /// 失効の確認に出す件数は、トークンごとのパスから pending_alarm_count (合計) と scheduled_alarm_count (取り消し前だけ) を読む
    func testPendingAlarmCountReadsTheCount() async throws {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path(), "/demo-alarmify/asia-northeast1/appApi/v1/api-tokens/tok_3/pending-alarm-count")
            return (200, Data(#"{"pending_alarm_count":4,"scheduled_alarm_count":3}"#.utf8))
        }

        let pendingAlarmCount = try await makeClient().pendingAlarmCount(tokenID: "tok_3")
        XCTAssertEqual(pendingAlarmCount.pendingAlarmCount, 4)
        XCTAssertEqual(pendingAlarmCount.scheduledAlarmCount, 3)
    }

    /// 前の版のサーバーの応答には scheduled_alarm_count が無く、取り消し前だけの件数は nil になる
    func testPendingAlarmCountWithoutTheScheduledCount() async throws {
        StubURLProtocol.handler = { _ in (200, Data(#"{"pending_alarm_count":4}"#.utf8)) }

        let pendingAlarmCount = try await makeClient().pendingAlarmCount(tokenID: "tok_3")
        XCTAssertEqual(pendingAlarmCount.pendingAlarmCount, 4)
        XCTAssertNil(pendingAlarmCount.scheduledAlarmCount)
    }

    /// 名前を付けた発行は name を送る
    func testIssueWithNameSendsTheName() async throws {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(try? JSONSerialization.jsonObject(with: StubURLProtocol.body(of: request)) as? [String: String], ["name": "GitHub Actions"])
            return (201, Data(#"{"id":"tok_2","name":"GitHub Actions","prefix":"alm_1a2b","token":"alm_1a2b_secret","created_at":"2026-09-02T10:00:00Z"}"#.utf8))
        }

        let issuedName = try await makeClient().issueAPIToken(name: "GitHub Actions").token.name
        XCTAssertEqual(issuedName, "GitHub Actions")
    }

    /// アプリからの取り消しは、小文字の id のパスへこの端末の device_id を送る
    func testCancelAlarmSendsTheDeviceID() async throws {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path(), "/demo-alarmify/asia-northeast1/appApi/v1/alarms/3b0e0c6e-9f1b-4c0a-9e7d-1f2a3b4c5d6e/cancel")
            XCTAssertEqual(try? JSONSerialization.jsonObject(with: StubURLProtocol.body(of: request)) as? [String: String], ["device_id": "device-1"])
            return (200, Data(#"{"id":"3b0e0c6e-9f1b-4c0a-9e7d-1f2a3b4c5d6e","status":"canceled","generation":"2026-09-03T07:00:00.123Z"}"#.utf8))
        }

        let generation = try await makeClient().cancelAlarm(id: UUID(uuidString: "3B0E0C6E-9F1B-4C0A-9E7D-1F2A3B4C5D6E")!)
        XCTAssertEqual(try XCTUnwrap(generation).timeIntervalSince1970, 1_788_418_800.123, accuracy: 0.0001)
    }

    /// 取り消しの直後に登録し直された応答と、世代の無い応答 (前の版のサーバー) では、取り消しの世代を返さない
    func testCancelAlarmWithoutTheCancelGeneration() async throws {
        for body in [#"{"status":"scheduled","generation":"2026-09-03T07:00:00.123Z"}"#, #"{"status":"canceled"}"#] {
            StubURLProtocol.handler = { _ in (200, Data(body.utf8)) }
            let generation = try await makeClient().cancelAlarm(id: UUID())
            XCTAssertNil(generation)
        }
    }

    /// サーバーが知らないアラームの取り消しは、alarm_not_found として見分けられる
    func testCancelAlarmNotFoundIsDistinguishable() async {
        StubURLProtocol.handler = { _ in
            (404, Data(#"{"error":{"code":"alarm_not_found","message":"Alarm not found"}}"#.utf8))
        }

        do {
            _ = try await makeClient().cancelAlarm(id: UUID())
            XCTFail("Expected an error")
        } catch {
            XCTAssertTrue((error as? AlarmifyAPIError)?.isAlarmNotFound == true)
        }
    }

    /// 今月の利用数を読み、上限に達したかを判定できる
    func testMonthlyUsageDecodesTheCounts() async throws {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path(), "/demo-alarmify/asia-northeast1/appApi/v1/usage")
            return (200, Data(#"{"plan":"free","month":"2026-09","scheduled_alarm_count":50,"alarms_per_month":50}"#.utf8))
        }

        let usage = try await makeClient().monthlyUsage()
        XCTAssertEqual(usage, MonthlyUsage(plan: "free", month: "2026-09", scheduledAlarmCount: 50, alarmsPerMonth: 50))
        XCTAssertTrue(usage.limitReached)
        XCTAssertFalse(MonthlyUsage(plan: "free", month: "2026-09", scheduledAlarmCount: 49, alarmsPerMonth: 50).limitReached)
    }

    /// 続きのページは前のページの next_cursor を cursor に付けて取得する
    func testAlarmHistorySendsTheCursor() async throws {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "cursor" }?.value, "cursor-1")
            return (200, Data(#"{"alarms":[],"next_cursor":"cursor-2"}"#.utf8))
        }

        let nextCursor = try await makeClient().alarmHistory(limit: 50, cursor: "cursor-1").nextCursor
        XCTAssertEqual(nextCursor, "cursor-2")
    }

    func testRevokeEscapesTheTokenIdExactlyOnce() async throws {
        StubURLProtocol.handler = { request in
            // 空白と `/` を含む id でも、1 度だけエスケープされた 1 セグメントとして届く
            XCTAssertEqual(
                request.url?.absoluteString,
                "http://127.0.0.1:5410/demo-alarmify/asia-northeast1/appApi/v1/api-tokens/tok%20a%2Fb?cancel_alarms=false"
            )
            return (204, Data())
        }

        try await makeClient().revokeAPIToken(id: "tok a/b", cancelsAlarms: false)
    }

    func testServerErrorMessageIsSurfacedAsIs() async {
        StubURLProtocol.handler = { _ in
            (429, Data(#"{"error":{"code":"rate_limited","message":"Free plan allows 20 alarms per month"}}"#.utf8))
        }

        do {
            _ = try await makeClient().apiTokens()
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(
                error as? AlarmifyAPIError,
                .server(statusCode: 429, code: "rate_limited", message: "Free plan allows 20 alarms per month")
            )
            XCTAssertEqual((error as? AlarmifyAPIError)?.isPlanLimitExceeded, false)
        }
    }

    /// 無料プランの上限で発行を拒否された応答は、ペイウォールへ誘導する判定 (`plan_limit_exceeded`) として受け取る
    func testPlanLimitExceededIsRecognizedFromTheErrorCode() async {
        StubURLProtocol.handler = { _ in
            (403, Data(#"{"error":{"code":"plan_limit_exceeded","message":"free プランで発行できる API トークンは 1 個までです"}}"#.utf8))
        }

        do {
            _ = try await makeClient().issueAPIToken(name: nil)
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(
                error as? AlarmifyAPIError,
                .server(statusCode: 403, code: "plan_limit_exceeded", message: "free プランで発行できる API トークンは 1 個までです")
            )
            XCTAssertEqual((error as? AlarmifyAPIError)?.isPlanLimitExceeded, true)
        }
    }

    func testNonJSONErrorBodyIsSurfacedAsIs() async {
        StubURLProtocol.handler = { _ in (500, Data("Internal Server Error".utf8)) }

        do {
            _ = try await makeClient().apiTokens()
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? AlarmifyAPIError, .server(statusCode: 500, code: nil, message: "Internal Server Error"))
        }
    }

    func testRequestIsNotSentWhileSignedOut() async {
        StubURLProtocol.handler = { _ in
            XCTFail("The request must not be sent while signed out")
            return (200, Data())
        }

        do {
            _ = try await makeClient(idToken: nil).apiTokens()
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? AlarmifyAPIError, .notSignedIn)
        }
    }

    /// App Check のトークンが取れたら、サーバーが検証できるようヘッダーに載せる
    func testAppCheckTokenIsSentInTheHeader() async throws {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Firebase-AppCheck"), "app-check-token")
            return (200, Data(#"{"api_tokens":[],"next_cursor":null}"#.utf8))
        }

        _ = try await makeClient(appCheckToken: "app-check-token").apiTokens()
    }

    /// App Attest 非対応の端末やトークン取得の失敗でも、リクエスト自体は送る
    /// (サーバーが監視のみのモードで運用している間に、正当な利用まで落とさないため)
    func testRequestIsStillSentWithoutTheAppCheckHeader() async throws {
        nonisolated(unsafe) var requestCount = 0
        StubURLProtocol.handler = { request in
            requestCount += 1
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Firebase-AppCheck"))
            return (200, Data(#"{"api_tokens":[],"next_cursor":null}"#.utf8))
        }

        _ = try await makeClient(appCheckToken: nil).apiTokens()

        XCTAssertEqual(requestCount, 1)
    }

    /// Callable の `deleteAccount` も同じ送信経路を通るため、ヘッダーが付く
    func testDeleteAccountCarriesTheAppCheckHeader() async throws {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:5410/demo-alarmify/asia-northeast1/deleteAccount")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Firebase-AppCheck"), "app-check-token")
            return (200, Data(#"{"result":{"userId":"uid-1234","authUserExisted":true,"userDocumentExisted":true}}"#.utf8))
        }

        try await makeClient(appCheckToken: "app-check-token").deleteAccount()
    }

    /// 履歴は配送結果と端末側の反映結果つきで届く。古いバックエンドの応答 (`delivery` / `device_reports` 無し) も受け付ける
    func testAlarmHistoryIsDecodedWithDeliveryAndDeviceReports() async throws {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
            XCTAssertEqual(components?.path, "/demo-alarmify/asia-northeast1/appApi/v1/alarms")
            XCTAssertEqual(components?.queryItems?.first { $0.name == "limit" }?.value, "20")
            let body = """
            {"alarms":[
              {"id":"3b0e0c6e-9f1b-4c0a-9e7d-1f2a3b4c5d6e","status":"scheduled","title":"Deploy finished","fire_at":"2026-09-03T07:00:00.000Z","created_at":"2026-09-02T10:00:00.000Z","updated_at":"2026-09-02T10:00:00.000Z","token_id":"tok_1","delivery":{"success_count":1,"failure_count":0},"device_reports":[{"device_id":"device-1","action":"schedule","result":"failed","error":"maximumLimitReached","occurred_at":"2026-09-02T10:00:05Z"}]},
              {"id":"7f6d8c1a-2b3e-4f50-9a61-0b1c2d3e4f5a","status":"canceled","title":null,"fire_at":"2026-09-03T08:00:00.000Z","created_at":"2026-09-02T11:00:00.000Z","token_id":"tok_1"},
              {"id":"c4d5e6f7-0a1b-4c2d-8e3f-405162738495","status":"scheduled","title":null,"fire_at":"2026-09-03T18:00:00.000Z","created_at":"2026-09-02T12:00:00.000Z","token_id":"tok_1","suppressed_by_quiet_hours":true,"delivered_to_devices":true,"delivery":{"success_count":0,"failure_count":0},"device_reports":[]}
            ],"next_cursor":null}
            """
            return (200, Data(body.utf8))
        }

        let page = try await makeClient().alarmHistory(limit: 20, cursor: nil)
        XCTAssertNil(page.nextCursor)
        let history = page.alarms

        XCTAssertEqual(history.map(\.id), ["3b0e0c6e-9f1b-4c0a-9e7d-1f2a3b4c5d6e", "7f6d8c1a-2b3e-4f50-9a61-0b1c2d3e4f5a", "c4d5e6f7-0a1b-4c2d-8e3f-405162738495"])
        XCTAssertEqual(history[0].status, .scheduled)
        XCTAssertEqual(history[0].title, "Deploy finished")
        XCTAssertEqual(history[0].fireAt, Date(timeIntervalSince1970: 1_788_418_800))
        XCTAssertEqual(history[0].delivery, AlarmHistoryEntry.Delivery(successCount: 1, failureCount: 0))
        XCTAssertEqual(
            history[0].deviceReport(deviceID: "device-1"),
            AlarmHistoryEntry.DeviceReport(deviceID: "device-1", action: .schedule, result: .failed, error: "maximumLimitReached", occurredAt: Date(timeIntervalSince1970: 1_788_343_205))
        )
        XCTAssertNil(history[0].deviceReport(deviceID: "device-2"))
        XCTAssertEqual(history[1].status, .canceled)
        XCTAssertNil(history[1].title)
        XCTAssertNil(history[1].delivery)
        XCTAssertEqual(history[1].deviceReports, [])
        // suppressed_by_quiet_hours を返さない応答は、届けた登録と同じ扱い
        XCTAssertFalse(history[0].suppressedByQuietHours)
        XCTAssertFalse(history[1].suppressedByQuietHours)
        XCTAssertTrue(history[2].suppressedByQuietHours)
        XCTAssertTrue(history[2].deliveredToDevices)
        XCTAssertFalse(history[0].deliveredToDevices)
        XCTAssertEqual(history[2].status, .scheduled)
    }

    /// 端末側の反映結果は、この端末の device_id・秒精度の occurred_at・登録した発火時刻 (fire_at) を付けてアラーム id のパスへ送る
    func testReportAlarmApplySendsTheDeviceIdAndResult() async throws {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path(), "/demo-alarmify/asia-northeast1/appApi/v1/alarms/3b0e0c6e-9f1b-4c0a-9e7d-1f2a3b4c5d6e/device-reports")
            let body = (try? JSONSerialization.jsonObject(with: StubURLProtocol.body(of: request))) as? [String: String]
            XCTAssertEqual(body, [
                "device_id": "device-1",
                "action": "schedule",
                "result": "failed",
                "error": "maximumLimitReached",
                "occurred_at": "2026-09-03T07:00:00Z",
                "fire_at": "2026-09-03T08:00:00Z",
            ])
            return (200, Data(#"{"alarm_id":"3b0e0c6e-9f1b-4c0a-9e7d-1f2a3b4c5d6e","device_id":"device-1"}"#.utf8))
        }

        try await makeClient().reportAlarmApply(AlarmApplyReport(
            alarmID: UUID(uuidString: "3B0E0C6E-9F1B-4C0A-9E7D-1F2A3B4C5D6E")!,
            action: .schedule,
            result: .failed,
            error: "maximumLimitReached",
            occurredAt: Date(timeIntervalSince1970: 1_788_418_800),
            fireAt: Date(timeIntervalSince1970: 1_788_422_400)
        ))
    }

    /// 成功した取り消しの報告は error も fire_at も送らない (サーバー側で error は null になる)
    func testReportAlarmApplyOmitsTheErrorWhenApplied() async throws {
        StubURLProtocol.handler = { request in
            let body = (try? JSONSerialization.jsonObject(with: StubURLProtocol.body(of: request))) as? [String: String]
            XCTAssertEqual(Set(body?.keys.map { $0 } ?? []), ["device_id", "action", "result", "occurred_at"])
            XCTAssertEqual(body?["result"], "applied")
            return (200, Data(#"{"alarm_id":"3b0e0c6e-9f1b-4c0a-9e7d-1f2a3b4c5d6e","device_id":"device-1"}"#.utf8))
        }

        try await makeClient().reportAlarmApply(AlarmApplyReport(
            alarmID: UUID(uuidString: "3B0E0C6E-9F1B-4C0A-9E7D-1F2A3B4C5D6E")!,
            action: .cancel,
            result: .applied,
            error: nil,
            occurredAt: Date(timeIntervalSince1970: 1_788_418_800)
        ))
    }

    /// 送り直しても受け付けられない応答 (アラームが無い・端末が未登録・再スケジュール前の登録への報告・スキーマ違反) は、報告を捨てる側の分岐 (`rejectsAlarmApplyReport`) になる
    func testRejectedReportIsRecognizedFromTheErrorCode() async {
        for (status, code) in [(404, "alarm_not_found"), (404, "device_not_found"), (409, "alarm_revision_mismatch"), (400, "invalid_argument")] {
            StubURLProtocol.handler = { _ in
                (status, Data(#"{"error":{"code":"\#(code)","message":"受け付けられません"}}"#.utf8))
            }

            do {
                try await makeClient().reportAlarmApply(AlarmApplyReport(alarmID: UUID(), action: .schedule, result: .applied, error: nil, occurredAt: .now))
                XCTFail("Expected an error for \(code)")
            } catch {
                XCTAssertEqual((error as? AlarmifyAPIError)?.rejectsAlarmApplyReport, true, code)
            }
        }
    }

    /// エンドポイント自体が無い古いデプロイの 404 (`not_found`) と一時的な失敗 (5xx) は、報告を捨てる側の分岐にならない (残して後で送り直す)
    func testRetryableFailuresDoNotDiscardTheReport() async {
        for (status, body) in [(404, #"{"error":{"code":"not_found","message":"エンドポイントが見つかりません"}}"#), (503, "unavailable")] {
            StubURLProtocol.handler = { _ in (status, Data(body.utf8)) }

            do {
                try await makeClient().reportAlarmApply(AlarmApplyReport(alarmID: UUID(), action: .schedule, result: .applied, error: nil, occurredAt: .now))
                XCTFail("Expected an error for \(status)")
            } catch {
                XCTAssertEqual((error as? AlarmifyAPIError)?.rejectsAlarmApplyReport, false, String(status))
            }
        }
    }

    func testMalformedSuccessBodyIsRejectedInsteadOfDefaulted() async {
        StubURLProtocol.handler = { _ in (200, Data(#"{"api_tokens":[{"id":"tok_4"}]}"#.utf8)) }

        do {
            _ = try await makeClient().apiTokens()
            XCTFail("Expected an error")
        } catch {
            guard case .invalidResponse = error as? AlarmifyAPIError else {
                return XCTFail("Expected invalidResponse but got \(error)")
            }
        }
    }

    /// 本文のキーはサーバーの createContactInquiryRequestSchema (snake_case) に合わせる
    func testSubmitContactInquirySendsTheFormFields() async throws {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path(), "/demo-alarmify/asia-northeast1/appApi/v1/contact-inquiries")
            let body = (try? JSONSerialization.jsonObject(with: StubURLProtocol.body(of: request))) as? [String: Any]
            XCTAssertEqual(body?["inquiry_type"] as? String, "feedback")
            XCTAssertEqual(body?["content"] as? String, "Please add a snooze option")
            XCTAssertEqual(body?["email_address"] as? String, "user@example.com")
            XCTAssertEqual(body?["app_version"] as? String, "1.2.0")
            // DEBUG ビルドの送信はテスト用の引数を付け、通知を共通のテスト用チャンネルへ送らせる
            #if DEBUG
            XCTAssertEqual(body?["test"] as? Bool, true)
            #else
            XCTAssertNil(body?["test"])
            #endif
            return (201, Data(#"{"id":"inquiry-1"}"#.utf8))
        }

        try await makeClient().submitContactInquiry(
            inquiry: ContactInquiry(inquiryType: .feedback, content: "Please add a snooze option", emailAddress: "user@example.com", appVersion: "1.2.0")
        )
    }

    /// バージョンを取得できない時はキーごと省き、サーバーが「不明」として扱う
    func testSubmitContactInquiryOmitsTheMissingAppVersion() async throws {
        StubURLProtocol.handler = { request in
            let body = (try? JSONSerialization.jsonObject(with: StubURLProtocol.body(of: request))) as? [String: Any]
            XCTAssertNotNil(body)
            XCTAssertNil(body?["app_version"])
            return (201, Data(#"{"id":"inquiry-1"}"#.utf8))
        }

        try await makeClient().submitContactInquiry(
            inquiry: ContactInquiry(inquiryType: .bug, content: "It does not ring", emailAddress: "user@example.com", appVersion: nil)
        )
    }

    /// 送信前の入力チェックは明らかな入力ミスだけを弾く
    func testContactEmailAddressValidation() {
        XCTAssertTrue(ContactUsView.isValidEmailAddress(emailAddress: "user@example.com"))
        XCTAssertTrue(ContactUsView.isValidEmailAddress(emailAddress: "first.last+tag@mail.example.co.jp"))
        XCTAssertFalse(ContactUsView.isValidEmailAddress(emailAddress: "user"))
        XCTAssertFalse(ContactUsView.isValidEmailAddress(emailAddress: "user@example"))
        XCTAssertFalse(ContactUsView.isValidEmailAddress(emailAddress: "user @example.com"))
        XCTAssertFalse(ContactUsView.isValidEmailAddress(emailAddress: "user@@example.com"))
    }
}

/// 抑止した履歴と取り消し済みの履歴の、端末ごとの取り消しの反映の状態
/// (`AlarmHistoryEntry.quietHoursSuppression`・`AlarmHistoryEntry.cancellation`) の判定
final class DeviceCancelStateTests: XCTestCase {
    /// 判定する端末 (この iPhone の役) の device_id
    private let deviceID = "device-a"

    /// 状態・抑止の有無・送ったことがあるか・配送結果・端末の報告だけを変えた履歴 1 件を作る
    /// (`status` の既定の `scheduled` は、抑止した登録がサーバーで取る状態)
    private func entry(status: AlarmHistoryEntry.Status = .scheduled, suppressed: Bool, delivered: Bool, delivery: AlarmHistoryEntry.Delivery?, reports: [AlarmHistoryEntry.DeviceReport]) -> AlarmHistoryEntry {
        AlarmHistoryEntry(
            id: "3b0e0c6e-9f1b-4c0a-9e7d-1f2a3b4c5d6e",
            status: status,
            title: nil,
            fireAt: .now.addingTimeInterval(60 * 60),
            createdAt: .now,
            tokenID: "tok_1",
            delivery: delivery,
            deviceReports: reports,
            suppressedByQuietHours: suppressed,
            deliveredToDevices: delivered
        )
    }

    /// 端末 `deviceID` の反映結果を 1 件作る
    private func report(deviceID: String, action: AlarmRequest.Action, result: AlarmApplyReport.Result, error: String? = nil) -> AlarmHistoryEntry.DeviceReport {
        AlarmHistoryEntry.DeviceReport(deviceID: deviceID, action: action, result: result, error: error, occurredAt: .now)
    }

    /// 抑止していない登録は、抑止の状態を持たない (nil)
    func testNotSuppressedIsNil() {
        XCTAssertNil(entry(suppressed: false, delivered: true, delivery: nil, reports: []).quietHoursSuppression(deviceID: deviceID))
    }

    /// 端末へ送ったことの無い抑止と、この端末で取り消しが反映された抑止はスキップ
    func testSkippedWhenNeverDeliveredOrCancelApplied() {
        XCTAssertEqual(
            entry(suppressed: true, delivered: false, delivery: .init(successCount: 0, failureCount: 0), reports: []).quietHoursSuppression(deviceID: deviceID),
            .notOnDevice
        )
        XCTAssertEqual(
            entry(suppressed: true, delivered: true, delivery: .init(successCount: 1, failureCount: 0), reports: [report(deviceID: deviceID, action: .cancel, result: .applied)])
                .quietHoursSuppression(deviceID: deviceID),
            .notOnDevice
        )
    }

    /// この端末で取り消しに失敗した時は、配送の失敗より先にその説明を出す
    func testCancelFailedOnThisDevice() {
        XCTAssertEqual(
            entry(suppressed: true, delivered: true, delivery: .init(successCount: 0, failureCount: 1), reports: [report(deviceID: deviceID, action: .cancel, result: .failed, error: "not found")])
                .quietHoursSuppression(deviceID: deviceID),
            .cancelFailed(error: "not found")
        )
    }

    /// 取り消しの push の配送に失敗した端末がある時は、スキップと言い切らない。
    /// ただしこの端末が取り消しを反映済みなら、別の端末の配送の失敗に関わらずスキップ
    func testCancelPushMayNotHaveReached() {
        XCTAssertEqual(
            entry(suppressed: true, delivered: true, delivery: .init(successCount: 1, failureCount: 1), reports: []).quietHoursSuppression(deviceID: deviceID),
            .cancelPushMayNotHaveReached
        )
        XCTAssertEqual(
            entry(suppressed: true, delivered: true, delivery: .init(successCount: 1, failureCount: 1), reports: [report(deviceID: deviceID, action: .cancel, result: .applied)])
                .quietHoursSuppression(deviceID: deviceID),
            .notOnDevice
        )
    }

    /// 端末へ送ったことのある抑止は、この端末の取り消しの反映の報告が来るまで反映待ち。
    /// 取り消しを送る前に止まって配送の記録が 0/0 の時も同じ。別の端末の報告では決めない
    func testWaitingForCancelUntilThisDeviceReports() {
        XCTAssertEqual(
            entry(suppressed: true, delivered: true, delivery: .init(successCount: 1, failureCount: 0), reports: []).quietHoursSuppression(deviceID: deviceID),
            .waitingForCancel
        )
        XCTAssertEqual(
            entry(suppressed: true, delivered: true, delivery: .init(successCount: 0, failureCount: 0), reports: []).quietHoursSuppression(deviceID: deviceID),
            .waitingForCancel
        )
        XCTAssertEqual(
            entry(suppressed: true, delivered: true, delivery: .init(successCount: 2, failureCount: 0), reports: [report(deviceID: "device-b", action: .cancel, result: .applied)])
                .quietHoursSuppression(deviceID: deviceID),
            .waitingForCancel
        )
    }

    /// 取り消していない登録は、取り消しの状態を持たない (nil)
    func testNotCanceledHasNoCancellation() {
        XCTAssertNil(entry(status: .scheduled, suppressed: false, delivered: true, delivery: nil, reports: []).cancellation(deviceID: deviceID))
    }

    /// 端末へ送ったことのある取り消し済みの登録は、この端末の報告が無い間は反映待ち (Issue #241)。
    /// 別の端末の取り消しの報告では決めない
    func testCanceledWaitsForThisDeviceWhenDeliveredWithoutReport() {
        XCTAssertEqual(
            entry(status: .canceled, suppressed: false, delivered: true, delivery: .init(successCount: 1, failureCount: 0), reports: []).cancellation(deviceID: deviceID),
            .waitingForCancel
        )
        XCTAssertEqual(
            entry(status: .canceled, suppressed: false, delivered: true, delivery: .init(successCount: 2, failureCount: 0), reports: [report(deviceID: "device-b", action: .cancel, result: .applied)])
                .cancellation(deviceID: deviceID),
            .waitingForCancel
        )
    }

    /// 端末へ送ったことの無い取り消し済みの登録 (送る前の抑止・この値を返す前のバックエンド) は、報告が無くても取り消し済み
    func testCanceledIsNotOnDeviceWhenNeverDelivered() {
        XCTAssertEqual(
            entry(status: .canceled, suppressed: true, delivered: false, delivery: .init(successCount: 1, failureCount: 0), reports: []).cancellation(deviceID: deviceID),
            .notOnDevice
        )
    }

    /// この端末の報告で決まる取り消し済みの状態: 取り消しの反映は取り消し済み、取り消しの失敗はその説明、
    /// 登録を反映したまま取り消しの報告が無ければ反映待ち、登録に失敗していれば取り消すアラームが無いため取り消し済み
    func testCanceledFollowsThisDeviceReport() {
        XCTAssertEqual(
            entry(status: .canceled, suppressed: false, delivered: true, delivery: .init(successCount: 1, failureCount: 1), reports: [report(deviceID: deviceID, action: .cancel, result: .applied)])
                .cancellation(deviceID: deviceID),
            .notOnDevice
        )
        XCTAssertEqual(
            entry(status: .canceled, suppressed: false, delivered: true, delivery: .init(successCount: 1, failureCount: 0), reports: [report(deviceID: deviceID, action: .cancel, result: .failed, error: "not found")])
                .cancellation(deviceID: deviceID),
            .cancelFailed(error: "not found")
        )
        XCTAssertEqual(
            entry(status: .canceled, suppressed: false, delivered: false, delivery: .init(successCount: 1, failureCount: 0), reports: [report(deviceID: deviceID, action: .schedule, result: .applied)])
                .cancellation(deviceID: deviceID),
            .waitingForCancel
        )
        XCTAssertEqual(
            entry(status: .canceled, suppressed: false, delivered: true, delivery: .init(successCount: 1, failureCount: 0), reports: [report(deviceID: deviceID, action: .schedule, result: .failed, error: "limit")])
                .cancellation(deviceID: deviceID),
            .notOnDevice
        )
    }

    /// 取り消しの push の配送に失敗した端末があり、この端末の取り消しの報告が無い時は、取り消し済みと言い切らない
    func testCanceledPushMayNotHaveReached() {
        XCTAssertEqual(
            entry(status: .canceled, suppressed: false, delivered: true, delivery: .init(successCount: 1, failureCount: 1), reports: []).cancellation(deviceID: deviceID),
            .cancelPushMayNotHaveReached
        )
    }
}

/// テスト中の HTTP 応答を差し替える URLProtocol
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, Data))?

    /// URLProtocol に渡る URLRequest は httpBody が剥がされて httpBodyStream になるため、ストリームから読み直す
    static func body(of request: URLRequest) -> Data {
        if let httpBody = request.httpBody { return httpBody }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 1024
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: bufferSize)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let (statusCode, data) = handler(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// サーバーのエラー応答を、画面に出す文 (表示言語の文) に変えることを検証する
final class AlarmifyAPIErrorDescriptionTests: XCTestCase {
    /// アプリが表示言語の文に置き換える code (issue #242 の完了条件の 4 つと、アプリ向け API・App Check が返す 5 つ) と、日本語の表示言語で出る文
    private let japaneseMessages: [String: String] = [
        "unauthenticated": "サインインを確認できませんでした。時間をおいてもう一度お試しください。",
        "plan_limit_exceeded": "現在のプランの上限に達しました。",
        "invalid_argument": "リクエストに正しくない値が含まれています。",
        "internal": "サーバーでエラーが発生しました。時間をおいてもう一度お試しください。",
        "app_check_required": "アプリを検証できませんでした。最新版に更新してからもう一度お試しください。",
        "app_check_invalid": "アプリを検証できませんでした。最新版に更新してからもう一度お試しください。",
        "device_limit_exceeded": "登録できる端末数の上限に達しました。",
        "rate_limited": "リクエストが多すぎます。しばらく待ってからもう一度お試しください。",
        "account_deleted": "このアカウントは削除されています。",
        "no_device_registered": "この iPhone がまだ登録されていないため、アラームを届けられません。少し待ってからもう一度お試しください。",
    ]

    /// アプリに同梱した表示言語 (`en` / `ja`) の .lproj から、code に対応する文を引く
    private func serverErrorMessage(code: String, language: String) throws -> String {
        try XCTUnwrap(Bundle(url: XCTUnwrap(Bundle.main.url(forResource: language, withExtension: "lproj"), language))).localizedString(
            forKey: XCTUnwrap(AlarmifyAPIError.serverErrorMessageResource(code: code), code).key,
            value: nil,
            table: nil
        )
    }

    /// ひらがな・カタカナ・漢字・全角の記号を含むかどうか
    private func containsJapanese(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            ([0x3000...0x303F, 0x3040...0x30FF, 0x4E00...0x9FFF, 0xFF00...0xFFEF] as [ClosedRange<UInt32>]).contains { $0.contains(scalar.value) }
        }
    }

    func testContainsJapaneseDetectsJapaneseAndPassesEnglish() {
        XCTAssertTrue(containsJapanese("サーバー"))
        XCTAssertTrue(containsJapanese("内部"))
        XCTAssertTrue(containsJapanese("あ"))
        XCTAssertTrue(containsJapanese("（"))
        XCTAssertFalse(containsJapanese("Couldn't verify your sign-in. Please try again later."))
        XCTAssertFalse(containsJapanese("Café"))
    }

    func testEnglishMessagesHaveNoJapanese() throws {
        for code in japaneseMessages.keys {
            let message = try serverErrorMessage(code: code, language: "en")
            XCTAssertFalse(message.isEmpty, code)
            XCTAssertFalse(containsJapanese(message), "\(code): \(message)")
        }
    }

    func testJapaneseMessagesAreTranslated() throws {
        for (code, expected) in japaneseMessages {
            XCTAssertEqual(try serverErrorMessage(code: code, language: "ja"), expected, code)
        }
    }

    /// 知っている code は、サーバーのメッセージではなく、テストを動かしている表示言語の文を出す
    func testKnownCodeShowsLocalizedMessageInsteadOfServerMessage() throws {
        let language = try XCTUnwrap(Bundle.main.preferredLocalizations.first)
        for code in japaneseMessages.keys {
            XCTAssertEqual(
                AlarmifyAPIError.server(statusCode: 400, code: code, message: "サーバーの文").errorDescription,
                try serverErrorMessage(code: code, language: language),
                code
            )
        }
    }

    /// 知らない code と code の無い応答は、今までどおりステータスとサーバーのメッセージを出す
    func testUnknownOrMissingCodeShowsServerMessage() {
        XCTAssertNil(AlarmifyAPIError.serverErrorMessageResource(code: "not_found"))
        XCTAssertNil(AlarmifyAPIError.serverErrorMessageResource(code: nil))
        XCTAssertEqual(
            AlarmifyAPIError.server(statusCode: 404, code: "not_found", message: "API token not found").errorDescription,
            "HTTP 404: API token not found"
        )
        XCTAssertEqual(
            AlarmifyAPIError.server(statusCode: 500, code: nil, message: "Internal Server Error").errorDescription,
            "HTTP 500: Internal Server Error"
        )
    }
}
