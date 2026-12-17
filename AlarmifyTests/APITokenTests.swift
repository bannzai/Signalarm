import Security
import XCTest
@testable import Alarmify

/// API トークン画面の表示ロジック (curl の例・スタブ経由の一覧と失効) のテスト
final class APITokenTests: XCTestCase {
    /// curl の例は 1 行で、発行したトークンの平文と「送ってから 60 秒後」(fire_in) を含む
    func testCurlExampleIsASingleLineWithTheSecretAndFireIn() {
        XCTAssertEqual(
            APITokenUsageExample.curl(secret: "alm_1a2b_secret", backend: .production),
            "curl -X POST https://api.signalarm.app/v1/alarms -H 'Authorization: Bearer alm_1a2b_secret' -H 'Content-Type: application/json' -d '{\"fire_in\":60,\"title\":\"Signalarm test\"}'"
        )
    }

    /// アプリ向け (appApi) ではなく外部サービス向け (alarmsApi) の URL を出す
    func testCurlExamplePointsAtTheSelectedBackend() {
        let example = APITokenUsageExample.curl(secret: "secret", backend: .emulator)

        XCTAssertTrue(example.contains("http://127.0.0.1:5410/demo-alarmify/asia-northeast1/alarmsApi/v1/alarms"), example)
    }

    /// keychain に触れずに平文の保存を確かめるための、メモリ上の置き場
    @MainActor
    private func inMemorySecretStore() -> APITokenSecretStore {
        /// 置き場のクロージャが共有する保存先。テストは main actor の上だけで読み書きする
        final class Box: @unchecked Sendable {
            /// トークンの id から平文への対応
            var secrets: [String: String] = [:]
        }
        let box = Box()
        return APITokenSecretStore(
            save: { secret, tokenID in box.secrets[tokenID] = secret },
            read: { tokenID in box.secrets[tokenID] },
            delete: { tokenID in box.secrets[tokenID] = nil },
            deleteAll: { box.secrets = [:] }
        )
    }

    /// 発行の画面を閉じた後も、この端末で発行したトークンの平文を取り出せる。失効すると取り出せなくなる
    @MainActor
    func testIssuedSecretStaysAvailableAfterDismissUntilRevoked() async throws {
        let session = AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true))
        let store = inMemorySecretStore()
        let model = APITokenModel(session: session, secretStoreOverride: store)

        await model.issue()
        let issued = try XCTUnwrap(model.issued)
        model.dismissIssued()

        let token = try XCTUnwrap(model.tokens.first)
        XCTAssertEqual(model.secret(token: token), issued.secret)
        // 別の画面のモデル (オンボーディングで発行して API トークンの画面で見る時) からも同じ置き場で取り出せる
        XCTAssertEqual(APITokenModel(session: session, secretStoreOverride: store).secret(token: token), issued.secret)

        await model.revoke(id: token.id)

        XCTAssertNil(store.read(token.id))
    }

    /// 発行直後の平文は、そのトークンにだけ返す (別のトークンのカードに出さない)
    @MainActor
    func testIssuedSecretIsNotReturnedForAnotherToken() async throws {
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), secretStoreOverride: inMemorySecretStore())

        await model.issue()
        let issuedToken = try XCTUnwrap(model.issued).token

        XCTAssertNil(model.secret(token: APIToken(id: "another", name: issuedToken.name, prefix: issuedToken.prefix, createdAt: issuedToken.createdAt, lastUsedAt: nil, quietHours: nil)))
    }

    /// 保存できた時だけ「保存済み」と案内する。保存しない置き場 (スタブ) では案内しない
    @MainActor
    func testIssuedSecretSavedReflectsTheStore() async {
        let session = AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true))
        let saving = APITokenModel(session: session, secretStoreOverride: inMemorySecretStore())
        let notSaving = APITokenModel(session: session)

        await saving.issue()
        await notSaving.issue()

        XCTAssertTrue(saving.issuedSecretSaved)
        XCTAssertFalse(notSaving.issuedSecretSaved)
    }

    /// この構成で keychain を扱えるか。検証対象の置き場とは別の service の項目を足して消し、足した結果のステータスだけを見る
    private func keychainIsAvailable() -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.bannzai.Alarmify.tests.keychainProbe",
            kSecAttrAccount as String: UUID().uuidString,
        ]
        var attributes = query
        attributes[kSecValueData as String] = Data("probe".utf8)
        let status = SecItemAdd(attributes as CFDictionary, nil)
        SecItemDelete(query as CFDictionary)
        return status == errSecSuccess
    }

    /// keychain の置き場は、id ごとに保存・上書き・削除でき、全件の削除でほかの id も消える
    func testKeychainSecretStoreSavesOverwritesAndDeletesPerToken() throws {
        // アプリが保存した平文を全件の削除で消さないよう、アプリと別の service 名の置き場で確かめる
        let store = APITokenSecretStore.keychainStore(service: "com.bannzai.Alarmify.tests.apiTokenSecret")
        let firstTokenID = "test-\(UUID().uuidString)"
        let secondTokenID = "test-\(UUID().uuidString)"
        defer {
            store.delete(firstTokenID)
            store.delete(secondTokenID)
        }
        // 署名なしのテストのビルドは keychain を扱えず、保存が何もしない (DeviceIdentifier の退避と同じ事情)。
        // 扱えるかは検証対象の置き場ではなく、別の項目を足した結果で決め、置き場の保存・読み出しの失敗はスキップにせず落とす
        try XCTSkipUnless(keychainIsAvailable(), "この構成では keychain を扱えない")

        store.save("secret-1", firstTokenID)
        XCTAssertEqual(store.read(firstTokenID), "secret-1")
        store.save("secret-2", secondTokenID)
        store.save("secret-1b", firstTokenID)
        XCTAssertEqual(store.read(firstTokenID), "secret-1b")
        XCTAssertEqual(store.read(secondTokenID), "secret-2")

        store.delete(firstTokenID)
        XCTAssertNil(store.read(firstTokenID))
        XCTAssertEqual(store.read(secondTokenID), "secret-2")

        store.deleteAll()
        XCTAssertNil(store.read(secondTokenID))
    }

    /// アプリから送るリクエストは、curl の例と同じ宛先・ヘッダー・本文になる
    func testUsageExampleRequestMatchesTheCurlExample() throws {
        let request = APITokenUsageExample.request(secret: "alm_1a2b_secret", backend: .production)

        XCTAssertEqual(request.url?.absoluteString, "https://api.signalarm.app/v1/alarms")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer alm_1a2b_secret")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self), "{\"fire_in\":60,\"title\":\"Signalarm test\"}")
    }

    /// 登録の応答の fire_at (小数秒つきの UTC) を発火日時として読む
    func testUsageExampleFireDateReadsFireAtFromASuccessfulResponse() throws {
        let data = Data("{\"id\":\"a\",\"status\":\"scheduled\",\"fire_at\":\"2026-09-03T07:00:00.000Z\"}".utf8)

        XCTAssertEqual(try APITokenUsageExample.fireDate(responseData: data, statusCode: 201), Date(timeIntervalSince1970: 1_788_418_800))
        XCTAssertEqual(try APITokenUsageExample.fireDate(responseData: data, statusCode: 200), Date(timeIntervalSince1970: 1_788_418_800))
        XCTAssertEqual(try APITokenUsageExample.fireDate(responseData: data, statusCode: 299), Date(timeIntervalSince1970: 1_788_418_800))
    }

    /// 成功でも delivery.success_count が 0 の応答 (どの端末にも届けられなかった) は、鳴らないので notDelivered にする。
    /// 1 台以上に届いた応答は発火日時を返す
    func testUsageExampleFireDateThrowsNotDeliveredWhenNoDeviceReceivedIt() throws {
        XCTAssertThrowsError(try APITokenUsageExample.fireDate(responseData: Data("{\"fire_at\":\"2026-09-03T07:00:00.000Z\",\"delivery\":{\"success_count\":0,\"failure_count\":1}}".utf8), statusCode: 201)) { error in
            XCTAssertEqual(error as? AlarmifyAPIError, .notDelivered)
        }
        XCTAssertEqual(try APITokenUsageExample.fireDate(responseData: Data("{\"fire_at\":\"2026-09-03T07:00:00.000Z\",\"delivery\":{\"success_count\":1,\"failure_count\":0}}".utf8), statusCode: 201), Date(timeIntervalSince1970: 1_788_418_800))
    }

    /// 成功でない応答は、サーバーの error.code と message を持つエラーにする (画面に JSON をそのまま出さない)
    func testUsageExampleFireDateThrowsServerErrorForFailedResponses() {
        let body = Data("{\"error\":{\"code\":\"no_device_registered\",\"message\":\"No device is registered to receive alarms\"}}".utf8)

        for statusCode in [199, 300, 409, 0] {
            XCTAssertThrowsError(try APITokenUsageExample.fireDate(responseData: body, statusCode: statusCode), "status \(statusCode)") { error in
                XCTAssertEqual(error as? AlarmifyAPIError, .server(statusCode: statusCode, code: "no_device_registered", message: "No device is registered to receive alarms"))
            }
        }
    }

    /// 成功なのに fire_at を読めない応答 (欠落・形式違い・JSON でない) は、本文を添えたエラーにする
    func testUsageExampleFireDateThrowsForUnreadableSuccessfulResponses() {
        XCTAssertThrowsError(try APITokenUsageExample.fireDate(responseData: Data("{\"id\":\"a\"}".utf8), statusCode: 201))
        XCTAssertThrowsError(try APITokenUsageExample.fireDate(responseData: Data("{\"fire_at\":\"tomorrow\"}".utf8), statusCode: 201))
        XCTAssertThrowsError(try APITokenUsageExample.fireDate(responseData: Data("not json".utf8), statusCode: 201)) { error in
            XCTAssertEqual(error as? AlarmifyAPIError, .invalidResponse(detail: "not json"))
        }
    }

    /// 通信をスタブに差し替えている間は保存しない置き場、それ以外は端末に残す置き場 (アプリでは keychain) を選ぶ
    @MainActor
    func testSelectedSecretStoreIsDisabledOnlyWhileStubbing() {
        let persistent = inMemorySecretStore()

        APITokenSecretStore.selected(stubAPIClient: true, persistent: persistent).save("stubbed", "a")
        XCTAssertNil(persistent.read("a"))

        APITokenSecretStore.selected(stubAPIClient: false, persistent: persistent).save("kept", "b")
        XCTAssertEqual(persistent.read("b"), "kept")
    }

    /// 連携レシピに埋める平文は、一覧の順で最初に平文が保存されているトークンのもの。1 件も無ければ nil
    @MainActor
    func testFirstSecretPicksTheFirstTokenWithAStoredSecret() {
        let store = inMemorySecretStore()
        let tokens = ["a", "b", "c"].map { APIToken(id: $0, name: "Signalarm", prefix: "alm_\($0)", createdAt: Date(timeIntervalSince1970: 0), lastUsedAt: nil, quietHours: nil) }

        XCTAssertNil(store.firstSecret(tokens: []))
        XCTAssertNil(store.firstSecret(tokens: tokens))

        store.save("secret-c", "c")
        store.save("secret-b", "b")
        XCTAssertEqual(store.firstSecret(tokens: tokens), "secret-b")
        XCTAssertNil(APITokenSecretStore.disabled.firstSecret(tokens: tokens))
    }

    /// 通信をスタブに差し替えている間は、偽のトークンを端末に保存しない
    @MainActor
    func testStubSessionDoesNotKeepSecretAfterDismiss() async throws {
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)))

        await model.issue()
        model.dismissIssued()

        XCTAssertNil(model.secret(token: try XCTUnwrap(model.tokens.first)))
    }

    @MainActor
    func testIssueThenRevokeUpdatesTheList() async {
        // 保存済みの開発者設定を書き換えないよう、shared ではなくテスト専用のインスタンスを組み立てる
        let session = AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true))
        let model = APITokenModel(session: session)

        await model.issue()

        XCTAssertEqual(model.tokens.count, 1)
        XCTAssertNil(model.errorMessage)
        let issued = try? XCTUnwrap(model.issued)
        XCTAssertEqual(issued.map { model.curlExample(issued: $0).contains($0.secret) }, true)

        await model.revoke(id: issued?.token.id ?? "")

        XCTAssertTrue(model.tokens.isEmpty)
        // 失効させたトークンの平文は表示に残さない
        XCTAssertNil(model.issued)
    }

    /// 時間帯の保存は一覧の該当トークンだけを置き換え、nil で外せる。
    /// 存在しないトークンはエラーを投げ、一覧の画面のエラー (`errorMessage`) には残さない
    @MainActor
    func testUpdateQuietHoursReplacesTheTokenInTheList() async throws {
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)))
        await model.issue()
        let tokenID = try XCTUnwrap(model.tokens.first?.id)
        let quietHours = QuietHours(startMinute: 23 * 60, endMinute: 7 * 60, timeZoneIdentifier: "Asia/Tokyo")

        try await model.updateQuietHours(tokenID: tokenID, quietHours: quietHours)
        XCTAssertEqual(model.tokens.first?.quietHours, quietHours)

        try await model.updateQuietHours(tokenID: tokenID, quietHours: nil)
        XCTAssertNil(model.tokens.first?.quietHours)

        do {
            try await model.updateQuietHours(tokenID: "missing", quietHours: quietHours)
            XCTFail("存在しないトークンの保存は失敗するはず")
        } catch AlarmifyAPIError.server(let statusCode, _, _) {
            XCTAssertEqual(statusCode, 404)
        }
        XCTAssertNil(model.errorMessage)
        XCTAssertNil(model.tokens.first?.quietHours)
    }

    /// 時間帯の端 (0 時からの経過分) は DatePicker の時刻と往復しても変わらない。
    /// 端末のタイムゾーンに夏時間があっても、その日に存在しない時刻 (2:30 等) がずれない
    func testQuietHoursClockRoundTripsMinutes() {
        for minute in [0, 2 * 60 + 30, 7 * 60, 12 * 60 + 30, 23 * 60 + 59] {
            XCTAssertEqual(QuietHoursClock.minute(date: QuietHoursClock.date(minute: minute)), minute)
        }
        var newYork = Calendar(identifier: .gregorian)
        newYork.timeZone = TimeZone(identifier: "America/New_York")!
        // 2027-03-14 は America/New_York で 2:00〜2:59 が存在しない日。端末のカレンダーでその日に 2:30 を置くと 3:30 にずれる
        let shifted = newYork.date(bySettingHour: 2, minute: 30, second: 0, of: newYork.date(from: DateComponents(year: 2027, month: 3, day: 14, hour: 12))!)!
        XCTAssertNotEqual(newYork.component(.hour, from: shifted) * 60 + newYork.component(.minute, from: shifted), 2 * 60 + 30)
        // GMT の固定日の上で変換するため、ずれない
        XCTAssertEqual(QuietHoursClock.minute(date: QuietHoursClock.date(minute: 2 * 60 + 30)), 2 * 60 + 30)
    }

    /// 発行直後の平文は、読み直した一覧に無くなった時 (アカウントの切り替えで削除された等) に表示から消える
    @MainActor
    func testLoadDropsIssuedTokenMissingFromTheAccount() async throws {
        let session = AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true))
        let model = APITokenModel(session: session)

        await model.issue()
        XCTAssertNotNil(model.issued)
        await model.load()
        XCTAssertNotNil(model.issued)

        // スタブの削除は発行済みのトークンを消す。統合で切り替え前のアカウントのトークンが消えた状態の代わりに使う
        try await session.client.deleteAccount()
        await model.load()

        XCTAssertTrue(model.tokens.isEmpty)
        XCTAssertNil(model.issued)
    }

    /// 無料プランの上限 (トークン 1 つ) を超える発行は拒否され、ペイウォールが開く。上限の判定はサーバー (スタブ) が正
    @MainActor
    func testIssuingBeyondTheFreeLimitOpensThePaywall() async {
        let session = AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true))
        let model = APITokenModel(session: session)

        await model.issue()
        XCTAssertNil(model.paywallTrigger)

        await model.issue()

        XCTAssertEqual(model.paywallTrigger, .freeQuotaExceeded)
        XCTAssertEqual(model.tokens.count, StubAlarmifyAPIClient.freePlanAPITokenLimit)
        XCTAssertNotNil(model.errorMessage)

        // 失効させて空きができれば、また発行できる
        model.paywallTrigger = nil
        await model.revoke(id: model.tokens.first?.id ?? "")
        await model.issue()

        XCTAssertNil(model.paywallTrigger)
        XCTAssertEqual(model.tokens.count, 1)
        XCTAssertNil(model.errorMessage)
    }


    /// 時間帯に入るかの判定 (`QuietHours.contains(date:)`) は、サーバーの `isInQuietHours` のテスト (firebase/functions/test/unit.test.ts「鳴らさない時間帯」) と同じ入力で同じ結果になる
    func testQuietHoursContainsMatchesTheServerJudgement() throws {
        let formatter = ISO8601DateFormatter()
        // 23:00〜07:00 (日本時間)。日付をまたぐ時間帯
        let overnight = QuietHours(startMinute: 23 * 60, endMinute: 7 * 60, timeZoneIdentifier: "Asia/Tokyo")
        // 09:00〜18:00 (日本時間)。日付をまたがない時間帯
        let daytime = QuietHours(startMinute: 9 * 60, endMinute: 18 * 60, timeZoneIdentifier: "Asia/Tokyo")
        for testCase: (quietHours: QuietHours, fireAt: String, expected: Bool, label: String) in [
            (overnight, "2026-09-02T14:00:00Z", true, "始まりの分は含む (23:00 JST)"),
            (overnight, "2026-09-02T18:00:00Z", true, "日付をまたいだ後 (03:00 JST)"),
            (overnight, "2026-09-02T21:59:00Z", true, "終わりの直前 (06:59 JST)"),
            (overnight, "2026-09-02T22:00:00Z", false, "終わりの分は含まない (07:00 JST)"),
            (overnight, "2026-09-02T13:59:00Z", false, "始まりの直前 (22:59 JST)"),
            (overnight, "2026-09-02T03:00:00Z", false, "昼 (12:00 JST)"),
            (daytime, "2026-09-02T00:00:00Z", true, "始まりの分は含む (09:00 JST)"),
            (daytime, "2026-09-02T08:59:00Z", true, "終わりの直前 (17:59 JST)"),
            (daytime, "2026-09-02T09:00:00Z", false, "終わりの分は含まない (18:00 JST)"),
            (daytime, "2026-09-01T23:59:00Z", false, "始まりの直前 (08:59 JST)"),
            (daytime, "2026-09-02T18:00:00Z", false, "夜中 (03:00 JST)"),
            // 03:00 JST = 18:00 UTC。同じ時刻でもタイムゾーンで判定が変わる
            (QuietHours(startMinute: 23 * 60, endMinute: 7 * 60, timeZoneIdentifier: "UTC"), "2026-09-02T18:00:00Z", false, "UTC の 18:00"),
            // 7 月は EDT (UTC-4)、1 月は EST (UTC-5)。どちらも現地 23:30
            (QuietHours(startMinute: 23 * 60, endMinute: 7 * 60, timeZoneIdentifier: "America/New_York"), "2026-07-02T03:30:00Z", true, "EDT の 23:30"),
            (QuietHours(startMinute: 23 * 60, endMinute: 7 * 60, timeZoneIdentifier: "America/New_York"), "2027-01-02T04:30:00Z", true, "EST の 23:30"),
        ] {
            XCTAssertEqual(testCase.quietHours.contains(date: try XCTUnwrap(formatter.date(from: testCase.fireAt))), testCase.expected, testCase.label)
        }
    }

    /// この端末が知らないタイムゾーンの時間帯は、入るとも入らないとも決めない (nil)
    func testQuietHoursContainsIsUnknownForAnUnknownTimeZone() {
        XCTAssertNil(QuietHours(startMinute: 0, endMinute: 23 * 60 + 59, timeZoneIdentifier: "Mars/Olympus_Mons").contains(date: Date(timeIntervalSince1970: 0)))
    }

    /// 保存の応答を待つ間に始まった一覧の取得は、保存より前の一覧を返し得るため、保存の後に届いても保存した時間帯を上書きしない (Issue #240)
    @MainActor
    func testLoadStartedDuringSaveDoesNotOverwriteTheSavedQuietHours() async throws {
        let client = OrderedResponseAPIClient()
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client)
        let quietHours = QuietHours(startMinute: 23 * 60, endMinute: 7 * 60, timeZoneIdentifier: "Asia/Tokyo")

        let initialLoad = Task { await model.load() }
        try await client.waitForPendingAPITokens(count: 1)
        client.respondAPITokens([Self.token(quietHours: nil)])
        await initialLoad.value
        XCTAssertNil(model.tokens.first?.quietHours)

        let save = Task { try await model.updateQuietHours(tokenID: "tok_1", quietHours: quietHours) }
        try await client.waitForPendingUpdates(count: 1)
        let reload = Task { await model.load() }
        try await client.waitForPendingAPITokens(count: 1)
        client.respondUpdate(Self.token(quietHours: quietHours))
        try await save.value
        // 保存より前に読んだ一覧 (時間帯なし) が遅れて届く。使わずに取得し直す
        client.respondAPITokens([Self.token(quietHours: nil)])
        try await client.waitForPendingAPITokens(count: 1)
        XCTAssertEqual(model.tokens.first?.quietHours, quietHours)
        client.respondAPITokens([Self.token(quietHours: quietHours)])
        await reload.value

        XCTAssertEqual(model.tokens.first?.quietHours, quietHours)

        // 保存が終わった後に始めた取得は、その応答をそのまま使う
        let laterLoad = Task { await model.load() }
        try await client.waitForPendingAPITokens(count: 1)
        client.respondAPITokens([Self.token(quietHours: nil)])
        await laterLoad.value
        XCTAssertNil(model.tokens.first?.quietHours)
    }

    /// 保存の応答を待つ間にアカウントが切り替わって始めた一覧の取得は、保存が先に終わっても、
    /// 切り替え後のアカウントの一覧で終わる (古いアカウントの一覧を残さない)
    @MainActor
    func testLoadOfSwitchedAccountDuringSaveEndsWithTheNewAccountTokens() async throws {
        let client = OrderedResponseAPIClient()
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client)
        let initialLoad = Task { await model.load() }
        try await client.waitForPendingAPITokens(count: 1)
        client.respondAPITokens([Self.token(quietHours: nil)])
        await initialLoad.value

        let save = Task { try await model.updateQuietHours(tokenID: "tok_1", quietHours: nil) }
        try await client.waitForPendingUpdates(count: 1)
        let reload = Task { await model.load() }
        try await client.waitForPendingAPITokens(count: 1)
        client.respondUpdate(Self.token(quietHours: nil))
        try await save.value
        client.respondAPITokens([Self.otherAccountToken])
        try await client.waitForPendingAPITokens(count: 1)
        client.respondAPITokens([Self.otherAccountToken])
        await reload.value

        XCTAssertEqual(model.tokens.map(\.id), ["tok_2"])
    }

    /// 発行の応答を待つ間に始めた一覧の取得は、発行より前の一覧を受け取っても、発行直後の平文を消さない
    @MainActor
    func testLoadStartedDuringIssueKeepsTheIssuedSecret() async throws {
        let client = OrderedResponseAPIClient()
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client)
        let issuedToken = APIToken(id: "tok_2", name: "default", prefix: "alm_2b3c", createdAt: Date(timeIntervalSince1970: 0), lastUsedAt: nil, quietHours: nil)

        let issue = Task { await model.issue() }
        try await client.waitForPendingIssues(count: 1)
        let reload = Task { await model.load() }
        try await client.waitForPendingAPITokens(count: 1)
        client.respondIssue(IssuedAPIToken(token: issuedToken, secret: "alm_2b3c_secret"))
        // 発行の後の取得 (issue の中) と、発行より前に始めた取得 (load) の 2 件が待つ
        try await client.waitForPendingAPITokens(count: 2)
        // 発行より前の一覧 (発行したトークンが無い) が load に届く
        client.respondAPITokens([Self.token(quietHours: nil)])
        client.respondAPITokens([Self.token(quietHours: nil), issuedToken])
        await issue.value
        try await client.waitForPendingAPITokens(count: 1)
        client.respondAPITokens([Self.token(quietHours: nil), issuedToken])
        await reload.value

        XCTAssertEqual(model.issued?.token.id, "tok_2")
        XCTAssertEqual(model.tokens.map(\.id), ["tok_1", "tok_2"])
    }

    /// 一覧の取得が先に終わっても、保存の応答を待つ間は `loading` が true のまま (二重送信の防止が外れない。Issue #240)
    @MainActor
    func testLoadingStaysTrueWhileSaveIsRunningAfterLoadFinishes() async throws {
        let client = OrderedResponseAPIClient()
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client)
        XCTAssertFalse(model.loading)

        let save = Task { try await model.updateQuietHours(tokenID: "tok_1", quietHours: nil) }
        try await client.waitForPendingUpdates(count: 1)
        let load = Task { await model.load() }
        try await client.waitForPendingAPITokens(count: 1)
        XCTAssertTrue(model.loading)

        client.respondAPITokens([Self.token(quietHours: nil)])
        await load.value
        XCTAssertTrue(model.loading)

        client.respondUpdate(Self.token(quietHours: nil))
        try await save.value
        XCTAssertFalse(model.loading)
    }

    /// 失効の応答を待つ間に始めた一覧の取得は、失効より前の一覧を受け取っても、失効したトークンを一覧に戻さない
    @MainActor
    func testLoadStartedDuringRevokeDoesNotBringBackTheRevokedToken() async throws {
        let client = OrderedResponseAPIClient()
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client)

        let revoke = Task { await model.revoke(id: "tok_1") }
        try await client.waitForPendingRevokes(count: 1)
        let reload = Task { await model.load() }
        try await client.waitForPendingAPITokens(count: 1)
        client.respondRevoke()
        // 失効の後の取得 (revoke の中) と、失効より前に始めた取得 (load) の 2 件が待つ
        try await client.waitForPendingAPITokens(count: 2)
        // 失効より前の一覧 (失効したトークンがある) が load に届く
        client.respondAPITokens([Self.token(quietHours: nil)])
        client.respondAPITokens([])
        await revoke.value
        try await client.waitForPendingAPITokens(count: 1)
        client.respondAPITokens([])
        await reload.value

        XCTAssertEqual(model.tokens.map(\.id), [])
        XCTAssertNil(model.errorMessage)
    }

    /// 一覧の取得に失敗した時は、エラーを出し、表示中の一覧をそのまま残す
    @MainActor
    func testLoadFailureShowsTheErrorAndKeepsTheList() async throws {
        let client = OrderedResponseAPIClient()
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client)
        let initialLoad = Task { await model.load() }
        try await client.waitForPendingAPITokens(count: 1)
        client.respondAPITokens([Self.token(quietHours: nil)])
        await initialLoad.value

        let reload = Task { await model.load() }
        try await client.waitForPendingAPITokens(count: 1)
        client.failAPITokens()
        await reload.value

        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(model.tokens.map(\.id), ["tok_1"])
        XCTAssertFalse(model.loading)
    }

    /// 切り替え後のアカウントのトークン (id が `tok_2`)
    private static let otherAccountToken = APIToken(id: "tok_2", name: "default", prefix: "alm_2b3c", createdAt: Date(timeIntervalSince1970: 0), lastUsedAt: nil, quietHours: nil)

    /// id が `tok_1` のトークンを、時間帯だけを変えて作る
    private static func token(quietHours: QuietHours?) -> APIToken {
        APIToken(id: "tok_1", name: "default", prefix: "alm_1a2b", createdAt: Date(timeIntervalSince1970: 0), lastUsedAt: nil, quietHours: quietHours)
    }
}

/// 一覧の取得・時間帯の保存・発行・失効・履歴の取得の応答を、テストが決めた順で返す呼び出し口。
/// 呼ばれた要求は応答を返すまで待たせ、`respond...` で古い要求から順に返す。ほかの API は使わないため呼ばれたら失敗させる
final class OrderedResponseAPIClient: AlarmifyAPIClient, @unchecked Sendable {
    /// 返していない要求の待ち合わせ。`lock` の中でだけ触る
    private var pendingAPITokens: [CheckedContinuation<[APIToken], Error>] = []
    /// 返していない時間帯の保存の待ち合わせ。`lock` の中でだけ触る
    private var pendingUpdates: [CheckedContinuation<APIToken, Error>] = []
    /// 返していない発行の待ち合わせ。`lock` の中でだけ触る
    private var pendingIssues: [CheckedContinuation<IssuedAPIToken, Error>] = []
    /// 返していない失効の待ち合わせ。`lock` の中でだけ触る
    private var pendingRevokes: [CheckedContinuation<Void, Error>] = []
    /// 返していない履歴の取得の待ち合わせ。`lock` の中でだけ触る
    private var pendingAlarmHistories: [CheckedContinuation<[AlarmHistoryEntry], Error>] = []
    /// 待ち合わせの配列を、テストと呼び出し側のスレッドから守る
    private let lock = NSLock()

    /// 呼ばれていない API を使った時の失敗
    private struct UnexpectedCall: Error {}
    /// `failAPITokens` が一覧の取得に返す失敗
    private struct APITokensFailure: Error {}

    /// 待ち合わせの数が `count` になるまで待つ。来なければ (呼び出し側が要求を送らなければ) 失敗する
    /// (上限の 100,000 回は、要求が届くまでに必要な Task の切り替えに十分な回数として選んだ)
    private func waitUntil(count: Int, pending: () -> Int) async throws {
        for _ in 0..<100_000 {
            if lock.withLock(pending) >= count {
                return
            }
            await Task.yield()
        }
        throw UnexpectedCall()
    }

    /// 一覧の取得の要求が `count` 件届くまで待つ
    func waitForPendingAPITokens(count: Int) async throws {
        try await waitUntil(count: count) { pendingAPITokens.count }
    }

    /// 時間帯の保存の要求が `count` 件届くまで待つ
    func waitForPendingUpdates(count: Int) async throws {
        try await waitUntil(count: count) { pendingUpdates.count }
    }

    /// 発行の要求が `count` 件届くまで待つ
    func waitForPendingIssues(count: Int) async throws {
        try await waitUntil(count: count) { pendingIssues.count }
    }

    /// 失効の要求が `count` 件届くまで待つ
    func waitForPendingRevokes(count: Int) async throws {
        try await waitUntil(count: count) { pendingRevokes.count }
    }

    /// 履歴の取得の要求が `count` 件届くまで待つ
    func waitForPendingAlarmHistories(count: Int) async throws {
        try await waitUntil(count: count) { pendingAlarmHistories.count }
    }

    /// いちばん古い履歴の取得に `entries` を返す
    func respondAlarmHistory(_ entries: [AlarmHistoryEntry]) {
        lock.withLock { pendingAlarmHistories.removeFirst() }.resume(returning: entries)
    }

    /// いちばん古い失効を成功させる
    func respondRevoke() {
        lock.withLock { pendingRevokes.removeFirst() }.resume()
    }

    /// いちばん古い一覧の取得を失敗させる
    func failAPITokens() {
        lock.withLock { pendingAPITokens.removeFirst() }.resume(throwing: APITokensFailure())
    }

    /// いちばん古い発行に `issued` を返す
    func respondIssue(_ issued: IssuedAPIToken) {
        lock.withLock { pendingIssues.removeFirst() }.resume(returning: issued)
    }

    /// いちばん古い一覧の取得に `tokens` を返す
    func respondAPITokens(_ tokens: [APIToken]) {
        lock.withLock { pendingAPITokens.removeFirst() }.resume(returning: tokens)
    }

    /// いちばん古い時間帯の保存に `token` を返す
    func respondUpdate(_ token: APIToken) {
        lock.withLock { pendingUpdates.removeFirst() }.resume(returning: token)
    }

    /// 一覧の取得。`respondAPITokens` が返すまで待たせる
    func apiTokens() async throws -> [APIToken] {
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock { pendingAPITokens.append(continuation) }
        }
    }

    /// 時間帯の保存。`respondUpdate` が返すまで待たせる
    func updateQuietHours(tokenID: String, quietHours: QuietHours?) async throws -> APIToken {
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock { pendingUpdates.append(continuation) }
        }
    }

    /// このテストでは使わないため、呼ばれたら失敗させる
    func registerDevice(fcmRegistrationToken: String) async throws { throw UnexpectedCall() }
    /// 発行。`respondIssue` が返すまで待たせる
    func issueAPIToken() async throws -> IssuedAPIToken {
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock { pendingIssues.append(continuation) }
        }
    }
    /// 失効。`respondRevoke` が返すまで待たせる
    func revokeAPIToken(id: String) async throws {
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock { pendingRevokes.append(continuation) }
        }
    }
    /// 履歴の取得。`respondAlarmHistory` が返すまで待たせる
    func alarmHistory(limit: Int) async throws -> [AlarmHistoryEntry] {
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock { pendingAlarmHistories.append(continuation) }
        }
    }
    /// このテストでは使わないため、呼ばれたら失敗させる
    func reportAlarmApply(_ report: AlarmApplyReport) async throws { throw UnexpectedCall() }
    /// このテストでは使わないため、呼ばれたら失敗させる
    func deleteAccount() async throws { throw UnexpectedCall() }
    /// このテストでは使わないため、呼ばれたら失敗させる
    func mergeAnonymousAccount(anonymousIDToken: String) async throws { throw UnexpectedCall() }
    /// このテストでは使わないため、呼ばれたら失敗させる
    func submitContactInquiry(inquiry: ContactInquiry) async throws { throw UnexpectedCall() }
}

/// 試しの送信 (`APITokenModel.sendUsageExample`) が、通信をスタブにしていない時に外部サービス向け API へ送り、応答を読むことを検証する
final class APITokenUsageExampleSendingTests: XCTestCase {
    /// 応答を `StubURLProtocol` で差し替える URLSession。setUp で作り、tearDown で捨てる
    private var urlSession: URLSession!

    override func setUp() {
        super.setUp()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        urlSession = URLSession(configuration: configuration)
    }

    override func tearDown() {
        StubURLProtocol.handler = nil
        urlSession = nil
        super.tearDown()
    }

    /// 発行直後のトークン。平文がリクエストの Authorization に入ることを確かめるため、ほかと区別できる値にする
    private let issued = IssuedAPIToken(
        token: APIToken(id: "tok_send", name: "default", prefix: "alm_send", createdAt: Date(timeIntervalSince1970: 0), lastUsedAt: nil, quietHours: nil),
        secret: "alm_send_secret"
    )

    /// 通信をスタブにしていない設定で、応答を差し替えた URLSession を使うモデル
    @MainActor
    private func makeModel() -> APITokenModel {
        APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: false)), secretStoreOverride: .disabled, urlSession: urlSession)
    }

    /// 発行直後の平文を Bearer にして POST /v1/alarms へ送り、成功の応答の fire_at を発火日時として返す
    @MainActor
    func testSendUsageExamplePostsWithTheIssuedSecretAndReturnsFireAt() async throws {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path.hasSuffix("/v1/alarms"), true, request.url?.absoluteString ?? "")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer alm_send_secret")
            XCTAssertEqual(String(decoding: StubURLProtocol.body(of: request), as: UTF8.self), APITokenUsageExample.body)
            return (201, Data("{\"id\":\"a\",\"status\":\"scheduled\",\"fire_at\":\"2026-09-03T07:00:00.000Z\",\"delivery\":{\"success_count\":1,\"failure_count\":0}}".utf8))
        }

        let fireDate = try await makeModel().sendUsageExample(issued: issued)

        XCTAssertEqual(fireDate, Date(timeIntervalSince1970: 1_788_418_800))
    }

    /// 2xx でない応答は、サーバーの error.code と message を持つエラーにする
    @MainActor
    func testSendUsageExampleThrowsServerErrorForAFailedResponse() async {
        StubURLProtocol.handler = { _ in
            (409, Data("{\"error\":{\"code\":\"no_device_registered\",\"message\":\"No device is registered to receive alarms\"}}".utf8))
        }

        do {
            _ = try await makeModel().sendUsageExample(issued: issued)
            XCTFail("2xx でない応答で発火日時を返した")
        } catch {
            XCTAssertEqual(error as? AlarmifyAPIError, .server(statusCode: 409, code: "no_device_registered", message: "No device is registered to receive alarms"))
        }
    }
}
