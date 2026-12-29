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

    /// `token` と id だけが違うトークン (id は "another")。別のトークンとして扱われることを確かめるテストで使う
    private func anotherToken(like token: APIToken) -> APIToken {
        APIToken(id: "another", name: token.name, prefix: token.prefix, createdAt: token.createdAt, lastUsedAt: nil, quietHours: nil)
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

        await model.issue(name: "")
        let issued = try XCTUnwrap(model.issued)
        model.dismissIssued()

        let token = try XCTUnwrap(model.tokens.first)
        XCTAssertEqual(model.secret(token: token), issued.secret)
        // 別の画面のモデル (オンボーディングで発行して API トークンの画面で見る時) からも同じ置き場で取り出せる
        XCTAssertEqual(APITokenModel(session: session, secretStoreOverride: store).secret(token: token), issued.secret)

        await model.revoke(id: token.id, cancelsAlarms: false)

        XCTAssertNil(store.read(token.id))
    }

    /// 最初のトークンを作るよう促す表示は、一覧が空だと取得できた時だけ出す。取得が済む前と、取得に失敗した時は、トークンが無いとは限らないため出さない
    @MainActor
    func testFirstTokenPromptAppearsOnlyAfterAnEmptyListIsFetched() async throws {
        let client = OrderedResponseAPIClient()
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client, secretStoreOverride: inMemorySecretStore())
        XCTAssertFalse(model.showsFirstTokenPrompt)
        XCTAssertFalse(model.showsListProgress)

        let failedLoad = Task { await model.load() }
        try await client.waitForPendingAPITokens(count: 1)
        XCTAssertFalse(model.showsFirstTokenPrompt)
        XCTAssertTrue(model.showsListProgress)
        client.failAPITokens()
        await failedLoad.value
        XCTAssertFalse(model.showsFirstTokenPrompt)
        XCTAssertFalse(model.showsListProgress)

        let emptyLoad = Task { await model.load() }
        try await client.waitForPendingAPITokens(count: 1)
        client.respondAPITokens([])
        await emptyLoad.value
        XCTAssertTrue(model.showsFirstTokenPrompt)

        let failedReload = Task { await model.load() }
        try await client.waitForPendingAPITokens(count: 1)
        // 読み直しの間は、前に取得できた結果の表示を保つ
        XCTAssertTrue(model.showsFirstTokenPrompt)
        XCTAssertFalse(model.showsListProgress)
        client.failAPITokens()
        await failedReload.value
        XCTAssertFalse(model.showsFirstTokenPrompt)
    }

    /// 最初のトークンを発行したら、発行直後のカードが出ている間も、閉じて一覧にトークンがある間も促さず、失効して 0 件に戻ったらまた促す
    @MainActor
    func testFirstTokenPromptIsHiddenFromIssueUntilTheLastTokenIsRevoked() async throws {
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), secretStoreOverride: inMemorySecretStore())
        await model.load()
        XCTAssertTrue(model.showsFirstTokenPrompt)

        await model.issue(name: "")
        XCTAssertNotNil(model.issued)
        XCTAssertFalse(model.showsFirstTokenPrompt)

        model.dismissIssued()
        XCTAssertFalse(model.showsFirstTokenPrompt)

        await model.revoke(id: try XCTUnwrap(model.tokens.first).id, cancelsAlarms: false)
        XCTAssertTrue(model.showsFirstTokenPrompt)
    }

    /// 失効の後の一覧の取得に失敗したら、前に空だと取得できていても、今も空とは限らないため促さない
    @MainActor
    func testFirstTokenPromptIsHiddenWhenTheListFailsAfterRevoking() async throws {
        let client = OrderedResponseAPIClient()
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client, secretStoreOverride: inMemorySecretStore())
        let load = Task { await model.load() }
        try await client.waitForPendingAPITokens(count: 1)
        client.respondAPITokens([])
        await load.value
        XCTAssertTrue(model.showsFirstTokenPrompt)

        let revoke = Task { await model.revoke(id: "tok_1", cancelsAlarms: false) }
        try await client.waitForPendingRevokes(count: 1)
        client.respondRevoke()
        try await client.waitForPendingAPITokens(count: 1)
        client.failAPITokens()
        await revoke.value

        XCTAssertFalse(model.showsFirstTokenPrompt)
    }

    /// アカウントが変わったら、前のアカウントで空だと取得できていても、今のアカウントの一覧が届くまで促さない
    @MainActor
    func testFirstTokenPromptIsHiddenUntilTheNewAccountsListIsFetched() async throws {
        let client = OrderedResponseAPIClient()
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client, secretStoreOverride: inMemorySecretStore())
        model.forgetPreviousAccountState(accountUID: "uid_a")
        let load = Task { await model.load() }
        try await client.waitForPendingAPITokens(count: 1)
        client.respondAPITokens([])
        await load.value
        model.forgetPreviousAccountState(accountUID: "uid_a")
        XCTAssertTrue(model.showsFirstTokenPrompt)

        model.forgetPreviousAccountState(accountUID: "uid_b")
        let reload = Task { await model.load() }
        try await client.waitForPendingAPITokens(count: 1)
        XCTAssertFalse(model.showsFirstTokenPrompt)
        XCTAssertTrue(model.showsListProgress)
        client.respondAPITokens([])
        await reload.value
        XCTAssertTrue(model.showsFirstTokenPrompt)
    }

    /// 取得が重なった時は、最後に始めた取得の結果だけで、促すかを決める
    @MainActor
    func testFirstTokenPromptFollowsTheLatestFetch() async throws {
        let client = OrderedResponseAPIClient()
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client, secretStoreOverride: inMemorySecretStore())
        let first = Task { await model.load() }
        try await client.waitForPendingAPITokens(count: 1)
        let second = Task { await model.load() }
        try await client.waitForPendingAPITokens(count: 2)
        client.respondAPITokens([])
        await first.value
        XCTAssertFalse(model.showsFirstTokenPrompt)
        client.respondAPITokens([])
        await second.value
        XCTAssertTrue(model.showsFirstTokenPrompt)

        let staleReload = Task { await model.load() }
        try await client.waitForPendingAPITokens(count: 1)
        let latestReload = Task { await model.load() }
        try await client.waitForPendingAPITokens(count: 2)
        client.failAPITokens()
        await staleReload.value
        XCTAssertTrue(model.showsFirstTokenPrompt)
        client.respondAPITokens([])
        await latestReload.value
        XCTAssertTrue(model.showsFirstTokenPrompt)
    }

    /// 先に送った取得の空の一覧が後から届いても、後から送った取得で届いたトークンを隠して促さない
    @MainActor
    func testLateResponseOfAnEarlierFetchKeepsTheNewerList() async throws {
        let client = OrderedResponseAPIClient()
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client, secretStoreOverride: inMemorySecretStore())
        let earlier = Task { await model.load() }
        try await client.waitForPendingAPITokens(count: 1)
        let later = Task { await model.load() }
        try await client.waitForPendingAPITokens(count: 2)
        client.respondLatestAPITokens([Self.token(quietHours: nil)])
        await later.value
        XCTAssertEqual(model.tokens.map(\.id), ["tok_1"])

        client.respondAPITokens([])
        await earlier.value
        XCTAssertEqual(model.tokens.map(\.id), ["tok_1"])
        XCTAssertFalse(model.showsFirstTokenPrompt)
    }

    /// 発行の後に取得した一覧に、発行したトークンがまだ含まれていなくても、発行直後のカードが出ている間は促さない
    @MainActor
    func testFirstTokenPromptStaysHiddenWhileTheIssuedCardIsShown() async throws {
        let client = OrderedResponseAPIClient()
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client, secretStoreOverride: inMemorySecretStore())
        let issue = Task { await model.issue(name: "") }
        try await client.waitForPendingIssues(count: 1)
        client.respondIssue(IssuedAPIToken(token: Self.token(quietHours: nil), secret: "alm_secret"))
        try await client.waitForPendingAPITokens(count: 1)
        XCTAssertTrue(model.loading)
        XCTAssertFalse(model.showsListProgress)
        client.respondAPITokens([])
        await issue.value

        XCTAssertNotNil(model.issued)
        XCTAssertTrue(model.tokens.isEmpty)
        XCTAssertFalse(model.showsFirstTokenPrompt)
    }

    /// 発行の後の一覧の取得を待つ間も、取得に失敗した後も、発行直後のカードを閉じた時に、発行済みのトークンが無いかのように促さない
    @MainActor
    func testFirstTokenPromptStaysHiddenWhenTheListFailsAfterIssuing() async throws {
        let client = OrderedResponseAPIClient()
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client, secretStoreOverride: inMemorySecretStore())
        let load = Task { await model.load() }
        try await client.waitForPendingAPITokens(count: 1)
        client.respondAPITokens([])
        await load.value

        let issue = Task { await model.issue(name: "") }
        try await client.waitForPendingIssues(count: 1)
        client.respondIssue(IssuedAPIToken(token: Self.token(quietHours: nil), secret: "alm_secret"))
        try await client.waitForPendingAPITokens(count: 1)
        model.dismissIssued()
        XCTAssertFalse(model.showsFirstTokenPrompt)
        XCTAssertTrue(model.showsListProgress)
        client.failAPITokens()
        await issue.value

        XCTAssertTrue(model.tokens.isEmpty)
        XCTAssertFalse(model.showsFirstTokenPrompt)
    }

    /// 登録した音 "my_voice" を既定にし、トークン "t1" にも割り当てた、テスト専用の保存先を作る
    private func makeAssignedSoundStore() throws -> AlarmSoundStore {
        let directory = FileManager.default.temporaryDirectory.appending(path: "APITokenTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let soundStore = AlarmSoundStore(
            userDefaults: try XCTUnwrap(UserDefaults(suiteName: "APITokenTests.\(UUID().uuidString)")),
            lock: SharedStoreLock(fileURL: nil),
            directory: directory
        )
        let fileURL = directory.appending(path: "converted.caf")
        try Data("audio".utf8).write(to: fileURL)
        try soundStore.register(name: "my_voice", fileURL: fileURL)
        soundStore.setDefaultAlarmSoundName(name: "my_voice")
        soundStore.setName(name: "my_voice", tokenID: "t1")
        return soundStore
    }

    /// 既存の Apple アカウントへ切り替えると、トークンの平文と音の割り当てを端末から消し、登録した音と既定の音は残す
    @MainActor
    func testAccountSwitchRemovesTokenSecretsAndSoundAssignments() async throws {
        let soundStore = try makeAssignedSoundStore()
        let secretStore = inMemorySecretStore()
        secretStore.save("alm_secret", "t1")

        await AccountSession(
            settings: DeveloperSettings(backend: .emulator, stubAPIClient: true),
            secretStore: secretStore,
            soundStore: soundStore
        ).switchAccount(uid: "apple-account")

        XCTAssertNil(secretStore.read("t1"))
        XCTAssertNil(soundStore.name(tokenID: "t1"))
        XCTAssertEqual(soundStore.names, ["my_voice"])
        XCTAssertEqual(soundStore.defaultAlarmSoundName, "my_voice")
    }

    /// アカウントの削除に成功すると、トークンの平文と音の割り当てを端末から消し、登録した音と既定の音は残す。
    /// サインアウトを失敗させて、実際の Firebase でサインインし直す処理へ進む前に止める
    @MainActor
    func testAccountDeletionRemovesTokenSecretsAndSoundAssignments() async throws {
        let soundStore = try makeAssignedSoundStore()
        let secretStore = inMemorySecretStore()
        secretStore.save("alm_secret", "t1")

        do {
            try await AccountSession(
                settings: DeveloperSettings(backend: .emulator, stubAPIClient: false),
                apiClient: StubAlarmifyAPIClient(),
                secretStore: secretStore,
                soundStore: soundStore,
                signOut: { throw CocoaError(.userCancelled) }
            ).deleteAccount()
            XCTFail("サインアウトに失敗したら投げるはず")
        } catch {
            XCTAssertEqual((error as? CocoaError)?.code, .userCancelled, "\(error)")
        }

        XCTAssertNil(secretStore.read("t1"))
        XCTAssertNil(soundStore.name(tokenID: "t1"))
        XCTAssertEqual(soundStore.names, ["my_voice"])
        XCTAssertEqual(soundStore.defaultAlarmSoundName, "my_voice")
    }

    /// サーバーの削除に失敗した時と、何も削除しないスタブの削除では、トークンの平文と音の割り当てを消さない
    @MainActor
    func testTokenSecretsAndSoundAssignmentsStayWhenTheAccountIsNotDeleted() async throws {
        let soundStore = try makeAssignedSoundStore()
        let secretStore = inMemorySecretStore()
        secretStore.save("alm_secret", "t1")

        do {
            try await AccountSession(
                settings: DeveloperSettings(backend: .emulator, stubAPIClient: false),
                apiClient: OrderedResponseAPIClient(),
                secretStore: secretStore,
                soundStore: soundStore,
                signOut: { XCTFail("削除に失敗したらサインアウトしない") }
            ).deleteAccount()
            XCTFail("サーバーの削除の失敗を投げるはず")
        } catch {
            XCTAssertTrue(error is OrderedResponseAPIClient.UnexpectedCall, "\(error)")
        }
        try await AccountSession(
            settings: DeveloperSettings(backend: .emulator, stubAPIClient: true),
            secretStore: secretStore,
            soundStore: soundStore,
            signOut: { XCTFail("スタブの削除ではサインアウトしない") }
        ).deleteAccount()

        XCTAssertEqual(secretStore.read("t1"), "alm_secret")
        XCTAssertEqual(soundStore.name(tokenID: "t1"), "my_voice")
    }

    /// トークンに音を割り当て・解除でき、失効すると、そのトークンの割り当てだけを端末から消す
    @MainActor
    func testSoundAssignmentIsSetClearedAndRemovedOnRevoke() async throws {
        let soundStore = AlarmSoundStore(
            userDefaults: try XCTUnwrap(UserDefaults(suiteName: "APITokenTests.\(UUID().uuidString)")),
            lock: SharedStoreLock(fileURL: nil),
            directory: FileManager.default.temporaryDirectory
        )
        let model = APITokenModel(
            session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)),
            secretStoreOverride: inMemorySecretStore(),
            soundStore: soundStore
        )
        await model.issue(name: "")
        let tokenID = try XCTUnwrap(model.issued).token.id
        model.setSoundName(name: "my_voice", tokenID: tokenID)
        soundStore.setName(name: "my_voice", tokenID: "another")
        XCTAssertEqual(soundStore.name(tokenID: tokenID), "my_voice")
        XCTAssertEqual(model.tokenSoundNames, [tokenID: "my_voice"], "一覧にあるトークンの分だけを出す")
        model.setSoundName(name: nil, tokenID: tokenID)
        XCTAssertNil(soundStore.name(tokenID: tokenID))
        XCTAssertEqual(model.tokenSoundNames, [:])
        model.setSoundName(name: "my_voice", tokenID: tokenID)

        await model.revoke(id: tokenID, cancelsAlarms: false)
        model.reloadSounds()

        XCTAssertEqual(model.tokenSoundNames, [:])
        XCTAssertNil(soundStore.name(tokenID: tokenID))
        XCTAssertEqual(soundStore.name(tokenID: "another"), "my_voice")
    }

    /// 発行直後の平文は、そのトークンにだけ返す (別のトークンのカードに出さない)
    @MainActor
    func testIssuedSecretIsNotReturnedForAnotherToken() async throws {
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), secretStoreOverride: inMemorySecretStore())

        await model.issue(name: "")
        let issuedToken = try XCTUnwrap(model.issued).token

        XCTAssertNil(model.secret(token: anotherToken(like: issuedToken)))
    }

    /// 保存できた時だけ「保存済み」と案内する。保存しない置き場 (スタブ) では案内しない
    @MainActor
    func testIssuedSecretSavedReflectsTheStore() async {
        let session = AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true))
        let saving = APITokenModel(session: session, secretStoreOverride: inMemorySecretStore())
        let notSaving = APITokenModel(session: session)

        await saving.issue(name: "")
        await notSaving.issue(name: "")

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

    /// 発行直後はトークンのカードにコピーのボタンを出さず (上の「新しいトークン」のカードにある)、そのカードを閉じた後は出す
    @MainActor
    func testTokenCardCopySecretIsHiddenWhileTheIssuedCardIsShown() async throws {
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), secretStoreOverride: inMemorySecretStore())

        await model.issue(name: "")
        let issued = try XCTUnwrap(model.issued)
        XCTAssertNil(model.tokenCardCopySecret(token: issued.token))

        model.dismissIssued()
        XCTAssertEqual(model.tokenCardCopySecret(token: issued.token), issued.secret)
    }

    /// 発行直後のカードが出ている間も、ほかのトークン (平文がこの端末にある) のカードにはコピーのボタンを出す
    @MainActor
    func testTokenCardCopySecretStaysForOtherTokensWhileTheIssuedCardIsShown() async throws {
        let store = inMemorySecretStore()
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), secretStoreOverride: store)
        store.save("alm_other_secret", "another")

        await model.issue(name: "")
        let issuedToken = try XCTUnwrap(model.issued).token

        XCTAssertEqual(
            model.tokenCardCopySecret(token: anotherToken(like: issuedToken)),
            "alm_other_secret"
        )
    }

    /// 平文がこの端末に無いトークン (別の端末で発行した等) のカードには、発行直後でなくてもコピーのボタンを出さない
    @MainActor
    func testTokenCardCopySecretIsNilWithoutASavedSecret() async throws {
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), secretStoreOverride: inMemorySecretStore())

        await model.issue(name: "")
        let issuedToken = try XCTUnwrap(model.issued).token
        model.dismissIssued()

        XCTAssertNil(model.tokenCardCopySecret(token: anotherToken(like: issuedToken)))
    }

    /// 通信をスタブに差し替えている間は、偽のトークンを端末に保存しない
    @MainActor
    func testStubSessionDoesNotKeepSecretAfterDismiss() async throws {
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)))

        await model.issue(name: "")
        model.dismissIssued()

        XCTAssertNil(model.secret(token: try XCTUnwrap(model.tokens.first)))
    }

    @MainActor
    func testIssueThenRevokeUpdatesTheList() async {
        // 保存済みの開発者設定を書き換えないよう、shared ではなくテスト専用のインスタンスを組み立てる
        let session = AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true))
        let model = APITokenModel(session: session)

        await model.issue(name: "")

        XCTAssertEqual(model.tokens.count, 1)
        XCTAssertNil(model.errorMessage)
        let issued = try? XCTUnwrap(model.issued)
        XCTAssertEqual(issued.map { model.curlExample(issued: $0).contains($0.secret) }, true)

        await model.revoke(id: issued?.token.id ?? "", cancelsAlarms: false)

        XCTAssertTrue(model.tokens.isEmpty)
        // 失効させたトークンの平文は表示に残さない
        XCTAssertNil(model.issued)
    }

    /// 時間帯の保存は一覧の該当トークンだけを置き換え、nil で外せる。
    /// 存在しないトークンはエラーを投げ、一覧の画面のエラー (`errorMessage`) には残さない
    @MainActor
    func testUpdateQuietHoursReplacesTheTokenInTheList() async throws {
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)))
        await model.issue(name: "")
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

    /// 表示に使う時刻の文字列は、端末のタイムゾーンに左右されず、保存した壁時計の時刻のままになること。
    /// 文字列を作る関数だけを確かめる。`Text` が画面に描く所はユニットテストから読めないため、このテストでは守れない
    func testQuietHoursClockTextIsTheSavedWallClockTimeInAnyDeviceTimeZone() throws {
        let deviceTimeZone = NSTimeZone.default
        defer { NSTimeZone.default = deviceTimeZone }
        for identifier in ["Asia/Tokyo", "America/Los_Angeles", "UTC"] {
            NSTimeZone.default = try XCTUnwrap(TimeZone(identifier: identifier))
            XCTAssertEqual(QuietHoursClock.text(minute: 23 * 60, locale: Locale(identifier: "en_GB")), "23:00", identifier)
            XCTAssertEqual(QuietHoursClock.text(minute: 7 * 60, locale: Locale(identifier: "en_GB")), "7:00", identifier)
            XCTAssertEqual(QuietHoursClock.text(minute: 23 * 60, locale: Locale(identifier: "ja_JP")), "23:00", identifier)
            // 時間帯の端の値 (1 日の最初の分と最後の分)
            XCTAssertEqual(QuietHoursClock.text(minute: 0, locale: Locale(identifier: "en_GB")), "0:00", identifier)
            XCTAssertEqual(QuietHoursClock.text(minute: 23 * 60 + 59, locale: Locale(identifier: "en_GB")), "23:59", identifier)
        }
    }

    /// トークンのカードに出す説明の文は、端末のタイムゾーンが日本時間でも、保存した時間帯 (23:00〜7:00) の時刻のままになること
    /// (端末の時差の分だけずれた 8:00 と 16:00 にならない)。文を作る関数だけを確かめる。
    /// `QuietHoursSummary` がこの関数の文を `Text` に渡して描く所は、ユニットテストから読めないため、このテストでは守れない
    func testQuietHoursSummaryTextShowsTheSavedTimesOnAJapanTimeDevice() throws {
        let deviceTimeZone = NSTimeZone.default
        defer { NSTimeZone.default = deviceTimeZone }
        NSTimeZone.default = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let text = QuietHoursSummary.text(
            quietHours: QuietHours(startMinute: 23 * 60, endMinute: 7 * 60, timeZoneIdentifier: "Asia/Tokyo"),
            locale: Locale(identifier: "en_GB")
        )
        // 始まり・終わり・タイムゾーンの順に並ぶ (並びの間の言葉は表示言語で変わるため、順番で確かめる)
        XCTAssertNotNil(
            text.range(of: "23:00")
                .flatMap { text.range(of: "7:00", range: $0.upperBound..<text.endIndex) }
                .flatMap { text.range(of: "Asia/Tokyo", range: $0.upperBound..<text.endIndex) },
            text
        )
        XCTAssertFalse(text.contains("8:00"), text)
        XCTAssertFalse(text.contains("16:00"), text)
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

        await model.issue(name: "")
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

        await model.issue(name: "")
        XCTAssertNil(model.paywallTrigger)

        await model.issue(name: "")

        XCTAssertEqual(model.paywallTrigger, .freeQuotaExceeded)
        XCTAssertEqual(model.tokens.count, StubAlarmifyAPIClient.freePlanAPITokenLimit)
        XCTAssertNotNil(model.errorMessage)

        // 失効させて空きができれば、また発行できる
        model.paywallTrigger = nil
        await model.revoke(id: model.tokens.first?.id ?? "", cancelsAlarms: false)
        await model.issue(name: "")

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

        let issue = Task { await model.issue(name: "") }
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

        let revoke = Task { await model.revoke(id: "tok_1", cancelsAlarms: false) }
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

        // 残っている一覧を読み直す間は、一覧を進行中の表示に置き換えない
        let retry = Task { await model.load() }
        try await client.waitForPendingAPITokens(count: 1)
        XCTAssertTrue(model.loading)
        XCTAssertFalse(model.showsListProgress)
        client.respondAPITokens([Self.token(quietHours: nil)])
        await retry.value
    }

    /// 切り替え後のアカウントのトークン (id が `tok_2`)
    private static let otherAccountToken = APIToken(id: "tok_2", name: "default", prefix: "alm_2b3c", createdAt: Date(timeIntervalSince1970: 0), lastUsedAt: nil, quietHours: nil)

    /// 名前の前後の空白は送らず、空白だけの名前は送らずにサーバーの既定値に任せる
    @MainActor
    func testIssueTrimsTheNameAndSendsNilForABlankName() async throws {
        let client = OrderedResponseAPIClient()
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client, secretStoreOverride: inMemorySecretStore())
        for name in ["  github-actions \n", "   "] {
            let issue = Task { await model.issue(name: name) }
            try await client.waitForPendingIssues(count: 1)
            client.respondIssue(IssuedAPIToken(token: Self.token(quietHours: nil), secret: "alm_secret"))
            try await client.waitForPendingAPITokens(count: 1)
            client.respondAPITokens([Self.token(quietHours: nil)])
            await issue.value
        }

        XCTAssertEqual(client.issuedNames, ["github-actions", nil])
    }

    /// 鳴る前のアラームの数を取れなかった時は nil を返してエラーを出し、その後に取れた時は数を返してエラーを消す
    /// (数が分からないまま「アラームはありません」の確認を出さないため)
    @MainActor
    func testPendingAlarmCountReturnsNilAndShowsTheErrorOnFailure() async {
        let client = OrderedResponseAPIClient()
        client.scriptPendingAlarmCounts(results: [.failure(AlarmifyAPIError.server(statusCode: 500, code: "internal", message: "boom")), .success(PendingAlarmCount(pendingAlarmCount: 3, scheduledAlarmCount: 1))])
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client)

        let failedCount = await model.pendingAlarmCount(tokenID: "tok_1")
        XCTAssertNil(failedCount)
        XCTAssertNotNil(model.errorMessage)

        let succeededCount = await model.pendingAlarmCount(tokenID: "tok_1")
        XCTAssertEqual(succeededCount, 3)
        XCTAssertNil(model.errorMessage)
    }

    /// 失効が済んだ後に残りの数の取得に失敗しても、一覧は読み直して失効したトークンを有効と見せず、取り消せなかったことを出す
    @MainActor
    func testRevokeReloadsTheTokensWhenCancellingTheAlarmsFails() async throws {
        let client = OrderedResponseAPIClient()
        client.scriptPendingAlarmCounts(results: [.failure(AlarmifyAPIError.server(statusCode: 500, code: "internal", message: "boom"))])
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client, secretStoreOverride: inMemorySecretStore())

        let revoke = Task { await model.revoke(id: "tok_1", cancelsAlarms: true) }
        try await client.waitForPendingRevokes(count: 1)
        client.respondRevoke()
        try await client.waitForPendingAPITokens(count: 1)
        client.respondAPITokens([])
        // 一覧の読み直しが届いたこと (waitForPendingAPITokens) が、失効の後に一覧を読み直した証拠
        await revoke.value

        XCTAssertNotNil(model.errorMessage)
    }

    /// 失効の後に取り消しきれなかったトークンを残し、やり直しで取り消しきれたら残したトークンとエラーを消す
    /// (失効したトークンは一覧から消えるため、やり直しの対象を一覧から選べない)
    @MainActor
    func testRetryCancellingAlarmsAfterTheCancelFailed() async throws {
        let client = OrderedResponseAPIClient()
        client.scriptPendingAlarmCounts(results: [
            .failure(AlarmifyAPIError.server(statusCode: 500, code: "internal", message: "boom")),
            .success(PendingAlarmCount(pendingAlarmCount: 1, scheduledAlarmCount: 1)),
            .success(PendingAlarmCount(pendingAlarmCount: 0, scheduledAlarmCount: 0)),
        ])
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client, secretStoreOverride: inMemorySecretStore())

        let revoke = Task { await model.revoke(id: "tok_1", cancelsAlarms: true) }
        try await client.waitForPendingRevokes(count: 1)
        client.respondRevoke()
        try await client.waitForPendingAPITokens(count: 1)
        client.respondAPITokens([])
        await revoke.value
        XCTAssertEqual(model.unfinishedAlarmCancelTokenIDs, ["tok_1"])
        XCTAssertNotNil(model.errorMessage)

        let retry = Task { await model.retryCancellingAlarms() }
        try await client.waitForPendingRevokes(count: 1)
        client.respondRevoke()
        await retry.value

        XCTAssertTrue(model.unfinishedAlarmCancelTokenIDs.isEmpty)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(client.revokeRequestCount, 2)
    }

    /// サインイン中のアカウントが変わったら、取り消しきれなかったトークンを忘れ、同じアカウントのままなら残す
    /// (切り替え前のアカウントのトークンは統合で消え、やり直しても見つからないため)
    @MainActor
    func testForgetUnfinishedAlarmCancelsOnlyWhenTheAccountChanges() async throws {
        let client = OrderedResponseAPIClient()
        client.scriptPendingAlarmCounts(results: [
            .failure(AlarmifyAPIError.server(statusCode: 500, code: "internal", message: "boom")),
        ])
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client, secretStoreOverride: inMemorySecretStore())
        model.forgetPreviousAccountState(accountUID: "uid_a")

        let revoke = Task { await model.revoke(id: "tok_1", cancelsAlarms: true) }
        try await client.waitForPendingRevokes(count: 1)
        client.respondRevoke()
        try await client.waitForPendingAPITokens(count: 1)
        client.respondAPITokens([])
        await revoke.value
        XCTAssertEqual(model.unfinishedAlarmCancelTokenIDs, ["tok_1"])

        model.forgetPreviousAccountState(accountUID: "uid_a")
        XCTAssertEqual(model.unfinishedAlarmCancelTokenIDs, ["tok_1"])

        model.forgetPreviousAccountState(accountUID: "uid_b")
        XCTAssertTrue(model.unfinishedAlarmCancelTokenIDs.isEmpty)
    }

    /// 開発者メニューの通信のスタブでも、失効でアラームを取り消せば残りが 0 件になり、取り消せなかったエラーを出さない
    @MainActor
    func testRevokeWithTheStubClientCancelsItsAlarms() async throws {
        let client = StubAlarmifyAPIClient()
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client, secretStoreOverride: inMemorySecretStore())
        await model.issue(name: "")
        let tokenID = try XCTUnwrap(model.tokens.first?.id)
        let pendingAlarmCountBeforeRevoke = await model.pendingAlarmCount(tokenID: tokenID)
        XCTAssertEqual(pendingAlarmCountBeforeRevoke, 2)

        await model.revoke(id: tokenID, cancelsAlarms: true)

        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.unfinishedAlarmCancelTokenIDs.isEmpty)
        let pendingAlarmCountAfterRevoke = try await client.pendingAlarmCount(tokenID: tokenID)
        XCTAssertEqual(pendingAlarmCountAfterRevoke.pendingAlarmCount, 0)
    }

    /// 別のトークンの失効で取り消しきれても、先に取り消しきれなかったトークンはやり直しの対象に残す
    @MainActor
    func testUnfinishedTokenSurvivesAnotherTokensCompletedRevoke() async throws {
        let client = OrderedResponseAPIClient()
        client.scriptPendingAlarmCounts(results: [
            .failure(AlarmifyAPIError.server(statusCode: 500, code: "internal", message: "boom")),
            .success(PendingAlarmCount(pendingAlarmCount: 0, scheduledAlarmCount: 0)),
        ])
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client, secretStoreOverride: inMemorySecretStore())

        let first = Task { await model.revoke(id: "tok_1", cancelsAlarms: true) }
        try await client.waitForPendingRevokes(count: 1)
        client.respondRevoke()
        try await client.waitForPendingAPITokens(count: 1)
        client.respondAPITokens([])
        await first.value

        let second = Task { await model.revoke(id: "tok_2", cancelsAlarms: true) }
        try await client.waitForPendingRevokes(count: 1)
        client.respondRevoke()
        try await client.waitForPendingAPITokens(count: 1)
        client.respondAPITokens([])
        await second.value

        XCTAssertEqual(model.unfinishedAlarmCancelTokenIDs, ["tok_1"])
    }

    /// アラームを取り消さない失効では、やり直しの対象を残さない
    @MainActor
    func testRevokeWithoutCancellingAlarmsLeavesNothingToRetry() async throws {
        let client = OrderedResponseAPIClient()
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client, secretStoreOverride: inMemorySecretStore())

        let revoke = Task { await model.revoke(id: "tok_1", cancelsAlarms: false) }
        try await client.waitForPendingRevokes(count: 1)
        client.respondRevoke()
        try await client.waitForPendingAPITokens(count: 1)
        client.respondAPITokens([])
        await revoke.value

        XCTAssertTrue(model.unfinishedAlarmCancelTokenIDs.isEmpty)
    }

    /// 最初の失効の要求が失敗した時は、エラーを出し、一覧を読み直さずに終える (失効していないため、送り直しもしない)。
    /// 失効していないトークンの発行直後の表示と、端末に保存した平文を消さない
    @MainActor
    func testRevokeKeepsTheIssuedTokenWhenTheRevokeRequestFails() async throws {
        let client = OrderedResponseAPIClient()
        let store = inMemorySecretStore()
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client, secretStoreOverride: store)
        let issuedToken = APIToken(id: "tok_2", name: "default", prefix: "alm_2b3c", createdAt: Date(timeIntervalSince1970: 0), lastUsedAt: nil, quietHours: nil)
        let issue = Task { await model.issue(name: "") }
        try await client.waitForPendingIssues(count: 1)
        client.respondIssue(IssuedAPIToken(token: issuedToken, secret: "alm_2b3c_secret"))
        try await client.waitForPendingAPITokens(count: 1)
        client.respondAPITokens([issuedToken])
        await issue.value
        XCTAssertEqual(store.read("tok_2"), "alm_2b3c_secret")

        let revoke = Task { await model.revoke(id: "tok_2", cancelsAlarms: true) }
        try await client.waitForPendingRevokes(count: 1)
        client.failRevoke()
        await revoke.value

        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(client.revokeRequestCount, 1)
        XCTAssertEqual(client.pendingAPITokenCount, 0)
        XCTAssertEqual(model.issued?.token.id, "tok_2")
        XCTAssertEqual(store.read("tok_2"), "alm_2b3c_secret")
        XCTAssertEqual(model.tokens.map(\.id), ["tok_2"])
        // アラームも取り消す失効の要求は、サーバーで失効だけが済んでいる場合があるため、取り消しのやり直しの対象に残す
        XCTAssertEqual(model.unfinishedAlarmCancelTokenIDs, ["tok_2"])
    }

    /// アラームも取り消す失効の要求が失敗した時のやり直しは、残りのアラームが 0 でも失効の要求から送り直し、
    /// 失効できたら端末に保存した平文を消して一覧を読み直す (失効が済んでいないまま、やり直しの対象から外さないため)
    @MainActor
    func testRetryAfterTheFailedRevokeSendsTheRevokeAgain() async throws {
        let client = OrderedResponseAPIClient()
        client.scriptPendingAlarmCounts(results: [.success(PendingAlarmCount(pendingAlarmCount: 0, scheduledAlarmCount: 0))])
        let store = inMemorySecretStore()
        store.save("alm_1a2b_secret", "tok_1")
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client, secretStoreOverride: store)

        let revoke = Task { await model.revoke(id: "tok_1", cancelsAlarms: true) }
        try await client.waitForPendingRevokes(count: 1)
        client.failRevoke()
        await revoke.value
        XCTAssertEqual(model.unfinishedAlarmCancelTokenIDs, ["tok_1"])
        XCTAssertEqual(store.read("tok_1"), "alm_1a2b_secret")

        let retry = Task { await model.retryCancellingAlarms() }
        try await client.waitForPendingRevokes(count: 1)
        client.respondRevoke()
        try await client.waitForPendingAPITokens(count: 1)
        client.respondAPITokens([])
        await retry.value

        XCTAssertEqual(client.revokeRequestCount, 2)
        XCTAssertTrue(model.unfinishedAlarmCancelTokenIDs.isEmpty)
        XCTAssertNil(model.errorMessage)
        XCTAssertNil(store.read("tok_1"))
    }

    /// 失効が済んだか分からないトークンのやり直しで、失効の要求がまた通信で失敗した時は、失効させたとは出さずにエラーを出し、
    /// やり直しの対象に残す。やり直しの要求をサーバーが断った時は、対象から外す
    @MainActor
    func testRetryOfAnUnconfirmedRevokeKeepsTheTokenWhenTheRevokeFailsAgain() async throws {
        let client = OrderedResponseAPIClient()
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client, secretStoreOverride: inMemorySecretStore())
        let failure = AlarmifyAPIError.server(statusCode: 500, code: "internal", message: "boom")

        let revoke = Task { await model.revoke(id: "tok_1", cancelsAlarms: true) }
        try await client.waitForPendingRevokes(count: 1)
        client.failRevoke(error: failure)
        await revoke.value

        let failedRetry = Task { await model.retryCancellingAlarms() }
        try await client.waitForPendingRevokes(count: 1)
        client.failRevoke(error: failure)
        await failedRetry.value
        XCTAssertEqual(model.errorMessage, failure.localizedDescription)
        XCTAssertEqual(model.unfinishedAlarmCancelTokenIDs, ["tok_1"])
        XCTAssertEqual(client.pendingAPITokenCount, 0)

        let rejectedRetry = Task { await model.retryCancellingAlarms() }
        try await client.waitForPendingRevokes(count: 1)
        client.failRevoke(error: .server(statusCode: 404, code: "not_found", message: "API token not found"))
        await rejectedRetry.value
        XCTAssertTrue(model.unfinishedAlarmCancelTokenIDs.isEmpty)
        XCTAssertNotNil(model.errorMessage)
    }

    /// サーバーが失効させずに断った時 (トークンが無い) は、アラームも取り消す失効でもやり直しの対象に残さない。
    /// 通信の失敗のように失効が済んだか分からない時は残す (送り直すと同じ応答になる断りと分ける)
    @MainActor
    func testRevokeRejectedByTheServerLeavesNothingToRetry() async throws {
        let client = OrderedResponseAPIClient()
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client, secretStoreOverride: inMemorySecretStore())

        let rejected = Task { await model.revoke(id: "tok_1", cancelsAlarms: true) }
        try await client.waitForPendingRevokes(count: 1)
        client.failRevoke(error: .server(statusCode: 404, code: "not_found", message: "API token not found"))
        await rejected.value
        XCTAssertNotNil(model.errorMessage)
        XCTAssertTrue(model.unfinishedAlarmCancelTokenIDs.isEmpty)

        let failed = Task { await model.revoke(id: "tok_2", cancelsAlarms: true) }
        try await client.waitForPendingRevokes(count: 1)
        client.failRevoke(error: .server(statusCode: 500, code: "internal", message: "boom"))
        await failed.value
        XCTAssertEqual(model.unfinishedAlarmCancelTokenIDs, ["tok_2"])
    }

    /// アラームも取り消す失効が失敗した後に、アラームを残すと選び直して失効できた時は、やり直しの対象から外す
    /// (やり直しで、残すと選んだアラームを取り消さないため)
    @MainActor
    func testRevokeKeepingAlarmsAfterAFailedRevokeLeavesNothingToRetry() async throws {
        let client = OrderedResponseAPIClient()
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client, secretStoreOverride: inMemorySecretStore())

        let failed = Task { await model.revoke(id: "tok_1", cancelsAlarms: true) }
        try await client.waitForPendingRevokes(count: 1)
        client.failRevoke()
        await failed.value
        XCTAssertEqual(model.unfinishedAlarmCancelTokenIDs, ["tok_1"])

        let keeping = Task { await model.revoke(id: "tok_1", cancelsAlarms: false) }
        try await client.waitForPendingRevokes(count: 1)
        client.respondRevoke()
        try await client.waitForPendingAPITokens(count: 1)
        client.respondAPITokens([])
        await keeping.value

        XCTAssertTrue(model.unfinishedAlarmCancelTokenIDs.isEmpty)
        XCTAssertNil(model.errorMessage)
    }

    /// アラームを残すと選び直した失効の応答を待つ間に取り消しをやり直しても、残すと選んだトークンのアラームを取り消す要求を送らない
    @MainActor
    func testRetryWhileRevokeKeepingAlarmsIsPendingDoesNotCancelTheKeptAlarms() async throws {
        let client = OrderedResponseAPIClient()
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client, secretStoreOverride: inMemorySecretStore())

        let failed = Task { await model.revoke(id: "tok_1", cancelsAlarms: true) }
        try await client.waitForPendingRevokes(count: 1)
        client.failRevoke()
        await failed.value
        XCTAssertEqual(model.unfinishedAlarmCancelTokenIDs, ["tok_1"])

        let keeping = Task { await model.revoke(id: "tok_1", cancelsAlarms: false) }
        try await client.waitForPendingRevokes(count: 1)
        let revokeRequestCountWhileKeeping = client.revokeRequestCount
        // 取り消しの要求を送るとその応答を待って戻らないため、戻ることを上限つきで待ち、戻らなければ落とす
        let retried = expectation(description: "retry returned without sending a request")
        Task {
            await model.retryCancellingAlarms()
            retried.fulfill()
        }
        await fulfillment(of: [retried], timeout: 5)

        XCTAssertEqual(client.revokeRequestCount, revokeRequestCountWhileKeeping)
        XCTAssertTrue(model.unfinishedAlarmCancelTokenIDs.isEmpty)
        client.respondRevoke()
        try await client.waitForPendingAPITokens(count: 1)
        client.respondAPITokens([])
        await keeping.value
        XCTAssertEqual(client.revokeRequestCount, revokeRequestCountWhileKeeping)
    }

    /// やり直しで前のトークンの応答を待つ間に、次のトークンがアラームを残すと選び直されて対象から外れたら、そのトークンの取り消しを送らない
    @MainActor
    func testRetrySkipsATokenRemovedByKeepingAlarmsWhileWaitingForThePreviousToken() async throws {
        let client = OrderedResponseAPIClient()
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client, secretStoreOverride: inMemorySecretStore())
        for tokenID in ["tok_1", "tok_2"] {
            let failed = Task { await model.revoke(id: tokenID, cancelsAlarms: true) }
            try await client.waitForPendingRevokes(count: 1)
            client.failRevoke()
            await failed.value
        }
        XCTAssertEqual(model.unfinishedAlarmCancelTokenIDs, ["tok_1", "tok_2"])

        // 外れたトークンの取り消しの要求を送るとその応答を待って戻らないため、戻ることを上限つきで待ち、戻らなければ落とす
        let retried = expectation(description: "retry returned without sending a request for tok_2")
        Task {
            await model.retryCancellingAlarms()
            retried.fulfill()
        }
        try await client.waitForPendingRevokes(count: 1)
        let keeping = Task { await model.revoke(id: "tok_2", cancelsAlarms: false) }
        try await client.waitForPendingRevokes(count: 2)
        let revokeRequestCountWithKeeping = client.revokeRequestCount
        client.failRevoke()
        await fulfillment(of: [retried], timeout: 5)

        XCTAssertEqual(client.revokeRequestCount, revokeRequestCountWithKeeping)
        XCTAssertEqual(model.unfinishedAlarmCancelTokenIDs, ["tok_1"])
        client.respondRevoke()
        try await client.waitForPendingAPITokens(count: 1)
        client.respondAPITokens([])
        await keeping.value
        XCTAssertEqual(client.revokeRequestCount, revokeRequestCountWithKeeping)
    }

    /// アラームも取り消す失効が失敗した後に、アラームを残すと選び直した要求も失敗した時は、やり直しの対象から外す
    /// (残す要求がサーバーで済んでいて応答だけが失われた場合に、やり直しで残すと選んだアラームを取り消さないため)
    @MainActor
    func testFailedRevokeKeepingAlarmsAfterAFailedRevokeLeavesNothingToRetry() async throws {
        let client = OrderedResponseAPIClient()
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client, secretStoreOverride: inMemorySecretStore())

        let failed = Task { await model.revoke(id: "tok_1", cancelsAlarms: true) }
        try await client.waitForPendingRevokes(count: 1)
        client.failRevoke()
        await failed.value
        XCTAssertEqual(model.unfinishedAlarmCancelTokenIDs, ["tok_1"])

        let keeping = Task { await model.revoke(id: "tok_1", cancelsAlarms: false) }
        try await client.waitForPendingRevokes(count: 1)
        client.failRevoke()
        await keeping.value

        XCTAssertTrue(model.unfinishedAlarmCancelTokenIDs.isEmpty)
        XCTAssertNotNil(model.errorMessage)
    }

    /// アラームを残す失効の要求が失敗した時は、取り消しのやり直しの対象に残さない (取り消すアラームが無いため)
    @MainActor
    func testFailedRevokeKeepingAlarmsLeavesNothingToRetry() async throws {
        let client = OrderedResponseAPIClient()
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client, secretStoreOverride: inMemorySecretStore())

        let revoke = Task { await model.revoke(id: "tok_1", cancelsAlarms: false) }
        try await client.waitForPendingRevokes(count: 1)
        client.failRevoke()
        await revoke.value

        XCTAssertNotNil(model.errorMessage)
        XCTAssertTrue(model.unfinishedAlarmCancelTokenIDs.isEmpty)
    }

    /// 失効の後の一覧の読み直しに失敗した時も、エラーを出して終える (取り消しに失敗していなければ読み直しのエラーを出す)
    @MainActor
    func testRevokeShowsTheErrorWhenReloadingTheTokensFails() async throws {
        let client = OrderedResponseAPIClient()
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client, secretStoreOverride: inMemorySecretStore())

        let revoke = Task { await model.revoke(id: "tok_1", cancelsAlarms: false) }
        try await client.waitForPendingRevokes(count: 1)
        client.respondRevoke()
        try await client.waitForPendingAPITokens(count: 1)
        client.failAPITokens()
        await revoke.value

        XCTAssertNotNil(model.errorMessage)
    }

    /// アラームも取り消す失効は、サーバーの 1 回の取り消しで残ったアラームが無くなるまで失効の要求を送り直す
    @MainActor
    func testRevokeCancellingAlarmsResendsUntilNoAlarmIsLeft() async throws {
        let client = OrderedResponseAPIClient()
        client.scriptPendingAlarmCounts(results: [.success(PendingAlarmCount(pendingAlarmCount: 1, scheduledAlarmCount: 1)), .success(PendingAlarmCount(pendingAlarmCount: 0, scheduledAlarmCount: 0))])
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client, secretStoreOverride: inMemorySecretStore())

        let revoke = Task { await model.revoke(id: "tok_1", cancelsAlarms: true) }
        try await client.waitForPendingRevokes(count: 1)
        client.respondRevoke()
        try await client.waitForPendingRevokes(count: 1)
        client.respondRevoke()
        try await client.waitForPendingAPITokens(count: 1)
        client.respondAPITokens([])
        await revoke.value

        XCTAssertEqual(client.revokeRequestCount, 2)
        XCTAssertNil(model.errorMessage)
        // 残りが 0 になったトークンは、やり直しのボタンの対象に残さない
        // (取り消しの通知が届かない iPhone しか無い時も、サーバーが残りを 0 にすれば終わる。https://github.com/bannzai/Signalarm/issues/265 )
        XCTAssertTrue(model.unfinishedAlarmCancelTokenIDs.isEmpty)
    }

    /// 送り直しても残りが減らなくなったら送り直しをやめ、取り消せなかったことを出す (同じ要求を送り続けない)
    @MainActor
    func testRevokeCancellingAlarmsStopsAndShowsTheErrorWhenTheRestDoesNotDecrease() async throws {
        let client = OrderedResponseAPIClient()
        client.scriptPendingAlarmCounts(results: [.success(PendingAlarmCount(pendingAlarmCount: 5, scheduledAlarmCount: 5)), .success(PendingAlarmCount(pendingAlarmCount: 5, scheduledAlarmCount: 5))])
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client, secretStoreOverride: inMemorySecretStore())

        let revoke = Task { await model.revoke(id: "tok_1", cancelsAlarms: true) }
        try await client.waitForPendingRevokes(count: 1)
        client.respondRevoke()
        try await client.waitForPendingRevokes(count: 1)
        client.respondRevoke()
        try await client.waitForPendingAPITokens(count: 1)
        client.respondAPITokens([])
        await revoke.value

        XCTAssertEqual(client.revokeRequestCount, 2)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(model.unfinishedAlarmCancelTokenIDs, ["tok_1"])
    }

    /// 取り消しの通知が端末へ届かず合計が変わらなくても、取り消し前のアラームが 0 件になるまで失効の要求を送り直し、
    /// 通知が届いていない分だけが残ったら止めてエラーを出す
    @MainActor
    func testRevokeCancellingAlarmsResendsWhileOnlyTheScheduledCountDecreases() async throws {
        let client = OrderedResponseAPIClient()
        client.scriptPendingAlarmCounts(results: [
            .success(PendingAlarmCount(pendingAlarmCount: 250, scheduledAlarmCount: 150)),
            .success(PendingAlarmCount(pendingAlarmCount: 250, scheduledAlarmCount: 50)),
            .success(PendingAlarmCount(pendingAlarmCount: 250, scheduledAlarmCount: 0)),
            .success(PendingAlarmCount(pendingAlarmCount: 250, scheduledAlarmCount: 0)),
        ])

        // 最初の失効と、取り消し前が 150・50 件の時の送り直しと、0 件になった後に通知だけを送り直す 1 回
        let model = try await revokeCancellingAlarms(client: client, revokeRequestCount: 4)

        XCTAssertTrue(try XCTUnwrap(model.errorMessage).contains("250"))
        XCTAssertEqual(model.unfinishedAlarmCancelTokenIDs, ["tok_1"])
    }

    /// 送り直しの後に合計が増えて止めた時は、最後に受け取った合計をエラーに出す
    @MainActor
    func testRevokeCancellingAlarmsShowsTheLatestTotalWhenItIncreases() async throws {
        let client = OrderedResponseAPIClient()
        client.scriptPendingAlarmCounts(results: [
            .success(PendingAlarmCount(pendingAlarmCount: 150, scheduledAlarmCount: 0)),
            .success(PendingAlarmCount(pendingAlarmCount: 170, scheduledAlarmCount: 0)),
        ])

        let model = try await revokeCancellingAlarms(client: client, revokeRequestCount: 2)

        XCTAssertTrue(try XCTUnwrap(model.errorMessage).contains("170"))
        XCTAssertEqual(model.unfinishedAlarmCancelTokenIDs, ["tok_1"])
    }

    /// 取り消し前のアラームが 0 件のまま変わらなくても、通知が届いて合計が減っている間は失効の要求を送り直す
    @MainActor
    func testRevokeCancellingAlarmsResendsWhileOnlyTheTotalDecreases() async throws {
        let client = OrderedResponseAPIClient()
        client.scriptPendingAlarmCounts(results: [
            .success(PendingAlarmCount(pendingAlarmCount: 150, scheduledAlarmCount: 0)),
            .success(PendingAlarmCount(pendingAlarmCount: 50, scheduledAlarmCount: 0)),
            .success(PendingAlarmCount(pendingAlarmCount: 0, scheduledAlarmCount: 0)),
        ])

        let model = try await revokeCancellingAlarms(client: client, revokeRequestCount: 3)

        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.unfinishedAlarmCancelTokenIDs.isEmpty)
    }

    /// 応答に取り消し前の件数が無い時 (サーバーが前の版の時) は、合計が減っている間だけ送り直し、減らなくなったら止める
    @MainActor
    func testRevokeCancellingAlarmsUsesOnlyTheTotalWithoutTheScheduledCount() async throws {
        let client = OrderedResponseAPIClient()
        client.scriptPendingAlarmCounts(results: [
            .success(PendingAlarmCount(pendingAlarmCount: 250, scheduledAlarmCount: nil)),
            .success(PendingAlarmCount(pendingAlarmCount: 150, scheduledAlarmCount: nil)),
            .success(PendingAlarmCount(pendingAlarmCount: 150, scheduledAlarmCount: nil)),
        ])

        let model = try await revokeCancellingAlarms(client: client, revokeRequestCount: 3)

        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(model.unfinishedAlarmCancelTokenIDs, ["tok_1"])
    }

    /// 送り直しの途中でサーバーの版が切り替わり、取り消し前の件数が前後どちらかの応答にだけある時も、合計が減らなければ止める
    @MainActor
    func testRevokeCancellingAlarmsStopsWhenOnlyOneResponseHasTheScheduledCount() async throws {
        for (previousScheduledAlarmCount, currentScheduledAlarmCount) in [(nil, 50), (150, nil)] as [(Int?, Int?)] {
            let client = OrderedResponseAPIClient()
            client.scriptPendingAlarmCounts(results: [
                .success(PendingAlarmCount(pendingAlarmCount: 250, scheduledAlarmCount: previousScheduledAlarmCount)),
                .success(PendingAlarmCount(pendingAlarmCount: 250, scheduledAlarmCount: currentScheduledAlarmCount)),
            ])

            let model = try await revokeCancellingAlarms(client: client, revokeRequestCount: 2)

            XCTAssertNotNil(model.errorMessage)
            XCTAssertEqual(model.unfinishedAlarmCancelTokenIDs, ["tok_1"])
        }
    }

    /// tok_1 をアラームごと失効させ、失効の要求がちょうど revokeRequestCount 回届いて終わることを確かめて、終わった後の画面の状態を返す。
    /// 要求が足りなければ待ち合わせの失敗を投げる
    @MainActor
    private func revokeCancellingAlarms(client: OrderedResponseAPIClient, revokeRequestCount: Int) async throws -> APITokenModel {
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client, secretStoreOverride: inMemorySecretStore())
        let revoke = Task { await model.revoke(id: "tok_1", cancelsAlarms: true) }
        for _ in 0..<revokeRequestCount {
            try await client.waitForPendingRevokes(count: 1)
            client.respondRevoke()
        }
        try await client.waitForPendingAPITokens(count: 1)
        client.respondAPITokens([])
        await revoke.value
        XCTAssertEqual(client.revokeRequestCount, revokeRequestCount)
        return model
    }

    /// やり直しで先のトークンが取り消しきれず後のトークンが取り消しきれた時は、エラーを残し、取り消しきれなかった方だけを対象に残す
    @MainActor
    func testRetryKeepsTheErrorWhenAnEarlierTokenFailsAndALaterOneSucceeds() async throws {
        let client = OrderedResponseAPIClient()
        let failure = AlarmifyAPIError.server(statusCode: 500, code: "internal", message: "boom")
        client.scriptPendingAlarmCounts(results: [.failure(failure), .failure(failure), .failure(failure), .success(PendingAlarmCount(pendingAlarmCount: 0, scheduledAlarmCount: 0))])
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client, secretStoreOverride: inMemorySecretStore())
        for tokenID in ["tok_1", "tok_2"] {
            let revoke = Task { await model.revoke(id: tokenID, cancelsAlarms: true) }
            try await client.waitForPendingRevokes(count: 1)
            client.respondRevoke()
            try await client.waitForPendingAPITokens(count: 1)
            client.respondAPITokens([])
            await revoke.value
        }
        XCTAssertEqual(model.unfinishedAlarmCancelTokenIDs, ["tok_1", "tok_2"])

        await model.retryCancellingAlarms()

        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(model.unfinishedAlarmCancelTokenIDs, ["tok_1"])
    }

    /// アラームを残す失効は、残りを数えず 1 回だけ要求する
    @MainActor
    func testRevokeKeepingAlarmsSendsASingleRequest() async throws {
        let client = OrderedResponseAPIClient()
        let model = APITokenModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client, secretStoreOverride: inMemorySecretStore())

        let revoke = Task { await model.revoke(id: "tok_1", cancelsAlarms: false) }
        try await client.waitForPendingRevokes(count: 1)
        client.respondRevoke()
        try await client.waitForPendingAPITokens(count: 1)
        client.respondAPITokens([])
        await revoke.value

        XCTAssertEqual(client.revokeRequestCount, 1)
        XCTAssertNil(model.errorMessage)
    }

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
    private var pendingHistories: [CheckedContinuation<AlarmHistoryPage, Error>] = []
    /// 鳴る前のアラームの数の取得に、古い要求から順に返す結果。`lock` の中でだけ触る
    private var pendingAlarmCountResults: [Result<PendingAlarmCount, Error>] = []
    /// 返していない今月の利用数の取得の待ち合わせ。`lock` の中でだけ触る
    private var pendingMonthlyUsages: [CheckedContinuation<MonthlyUsage, Error>] = []
    /// 今月の利用数の取得の要求が届いた回数。`lock` の中でだけ触る
    private var monthlyUsageRequestCountStorage = 0
    /// 発行の要求で送られた名前 (送った順)。`lock` の中でだけ触る
    private var issuedNamesStorage: [String?] = []
    /// 失効の要求が届いた回数。`lock` の中でだけ触る
    private var revokeRequestCountStorage = 0
    /// 履歴の取得で送られた cursor (送った順)。`lock` の中でだけ触る
    private var historyCursorsStorage: [String?] = []
    /// 待ち合わせの配列を、テストと呼び出し側のスレッドから守る
    private let lock = NSLock()

    /// 呼ばれていない API を使った時の失敗
    struct UnexpectedCall: Error {}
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
    func waitForPendingHistories(count: Int) async throws {
        try await waitUntil(count: count) { pendingHistories.count }
    }

    /// いちばん新しい一覧の取得に `tokens` を返す (応答が要求と逆の順に届く場合を作る)
    func respondLatestAPITokens(_ tokens: [APIToken]) {
        lock.withLock { pendingAPITokens.removeLast() }.resume(returning: tokens)
    }

    /// いちばん古い履歴の取得を `error` で失敗させる
    func failHistory(error: Error) {
        lock.withLock { pendingHistories.removeFirst() }.resume(throwing: error)
    }

    /// いちばん古い履歴の取得に `page` を返す
    func respondHistory(page: AlarmHistoryPage) {
        lock.withLock { pendingHistories.removeFirst() }.resume(returning: page)
    }

    /// いちばん新しい履歴の取得に `page` を返す (後から始めた取得の応答が先に届く順を作る)
    func respondLatestHistory(page: AlarmHistoryPage) {
        lock.withLock { pendingHistories.removeLast() }.resume(returning: page)
    }

    /// いちばん新しい履歴の取得を `error` で失敗させる
    func failLatestHistory(error: Error) {
        lock.withLock { pendingHistories.removeLast() }.resume(throwing: error)
    }

    /// 今月の利用数の取得の要求が `count` 件届くまで待つ
    func waitForPendingMonthlyUsages(count: Int) async throws {
        try await waitUntil(count: count) { pendingMonthlyUsages.count }
    }

    /// いちばん古い今月の利用数の取得に `usage` を返す
    func respondMonthlyUsage(usage: MonthlyUsage) {
        lock.withLock { pendingMonthlyUsages.removeFirst() }.resume(returning: usage)
    }

    /// いちばん古い今月の利用数の取得を `error` で失敗させる
    func failMonthlyUsage(error: Error) {
        lock.withLock { pendingMonthlyUsages.removeFirst() }.resume(throwing: error)
    }

    /// 今月の利用数の取得の要求が届いた回数
    var monthlyUsageRequestCount: Int {
        lock.withLock { monthlyUsageRequestCountStorage }
    }

    /// 鳴る前のアラームの数の取得に、古い要求から順に返す結果を決める
    func scriptPendingAlarmCounts(results: [Result<PendingAlarmCount, Error>]) {
        lock.withLock { pendingAlarmCountResults = results }
    }

    /// 発行の要求で送られた名前 (送った順)
    var issuedNames: [String?] {
        lock.withLock { issuedNamesStorage }
    }

    /// 失効の要求が届いた回数
    var revokeRequestCount: Int {
        lock.withLock { revokeRequestCountStorage }
    }

    /// 履歴の取得で送られた cursor (送った順)
    var historyCursors: [String?] {
        lock.withLock { historyCursorsStorage }
    }

    /// いちばん古い失効を成功させる
    func respondRevoke() {
        lock.withLock { pendingRevokes.removeFirst() }.resume()
    }

    /// いちばん古い失効を error で失敗させる。既定の 500 は、サーバーが失効させたか分からない失敗 (やり直しの対象に残る側) を表すため
    func failRevoke(error: AlarmifyAPIError = .server(statusCode: 500, code: "internal", message: "boom")) {
        lock.withLock { pendingRevokes.removeFirst() }.resume(throwing: error)
    }

    /// 応答を待っている一覧の取得の数
    var pendingAPITokenCount: Int {
        lock.withLock { pendingAPITokens.count }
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
    func issueAPIToken(name: String?) async throws -> IssuedAPIToken {
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock {
                issuedNamesStorage.append(name)
                pendingIssues.append(continuation)
            }
        }
    }
    /// 失効。`respondRevoke` が返すまで待たせる
    func revokeAPIToken(id: String, cancelsAlarms: Bool) async throws {
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock {
                revokeRequestCountStorage += 1
                pendingRevokes.append(continuation)
            }
        }
    }
    /// 履歴の取得。`respondHistory` が返すまで待たせる
    func alarmHistory(limit: Int, cursor: String?) async throws -> AlarmHistoryPage {
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock {
                historyCursorsStorage.append(cursor)
                pendingHistories.append(continuation)
            }
        }
    }
    /// 鳴る前のアラームの数。`scriptPendingAlarmCounts` で決めた結果を古い要求から順に返し、尽きたら失敗させる
    func pendingAlarmCount(tokenID: String) async throws -> PendingAlarmCount {
        guard let result = lock.withLock({ pendingAlarmCountResults.isEmpty ? nil : pendingAlarmCountResults.removeFirst() }) else {
            throw UnexpectedCall()
        }
        return try result.get()
    }
    /// アプリからの取り消しの記録。`cancelAlarmError` があればそれを投げる
    func cancelAlarm(id: UUID) async throws -> Date? {
        if let cancelAlarmError {
            throw cancelAlarmError
        }
        return cancelAlarmGeneration
    }
    /// `cancelAlarm` が返す取り消しの世代。nil は世代を返さない前の版のサーバー
    var cancelAlarmGeneration: Date?
    /// `cancelAlarm` が投げるエラー。nil なら記録に成功する。テストの始めに設定し、呼び出しの途中では変えない
    var cancelAlarmError: Error?
    /// 今月の利用数。`respondMonthlyUsage` が返すまで待たせる
    func monthlyUsage() async throws -> MonthlyUsage {
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock {
                monthlyUsageRequestCountStorage += 1
                pendingMonthlyUsages.append(continuation)
            }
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

/// 設定の画面の今月の利用数 (`MonthlyUsageModel`) のテスト
@MainActor
final class MonthlyUsageModelTests: XCTestCase {
    /// 登録数だけを変えた今月の利用数
    private func usage(count: Int) -> MonthlyUsage {
        MonthlyUsage(plan: "free", month: "2026-12", scheduledAlarmCount: count, alarmsPerMonth: 50)
    }

    /// 取得した利用数を出し、エラーを出さない
    func testShowsTheLoadedUsage() async throws {
        let client = OrderedResponseAPIClient()
        let model = MonthlyUsageModel()

        let load = Task { await model.load(client: client, signedIn: true) }
        try await client.waitForPendingMonthlyUsages(count: 1)
        client.respondMonthlyUsage(usage: usage(count: 12))
        await load.value

        XCTAssertEqual(model.usage, usage(count: 12))
        XCTAssertNil(model.errorMessage)
    }

    /// 取得に失敗した時は利用数を出さずにエラーを出す。前に取得した値を今の値として残さない
    func testFailedLoadShowsTheErrorAndClearsThePreviousUsage() async throws {
        let client = OrderedResponseAPIClient()
        let model = MonthlyUsageModel()
        let first = Task { await model.load(client: client, signedIn: true) }
        try await client.waitForPendingMonthlyUsages(count: 1)
        client.respondMonthlyUsage(usage: usage(count: 12))
        await first.value

        let failing = Task { await model.load(client: client, signedIn: true) }
        try await client.waitForPendingMonthlyUsages(count: 1)
        XCTAssertNil(model.usage)
        client.failMonthlyUsage(error: AlarmifyAPIError.server(statusCode: 500, code: "internal", message: "boom"))
        await failing.value

        XCTAssertNil(model.usage)
        XCTAssertNotNil(model.errorMessage)
    }

    /// サインイン前は取得を送らず、前のアカウントの値とエラーを消す (取得できない状態をエラーと見せない)
    func testSignedOutSendsNoRequestAndClearsTheValues() async throws {
        let client = OrderedResponseAPIClient()
        let model = MonthlyUsageModel()
        let first = Task { await model.load(client: client, signedIn: true) }
        try await client.waitForPendingMonthlyUsages(count: 1)
        client.respondMonthlyUsage(usage: usage(count: 12))
        await first.value

        await model.load(client: client, signedIn: false)

        XCTAssertNil(model.usage)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(client.monthlyUsageRequestCount, 1)
    }

    /// 後から送った取得の応答だけを出し、先に送った取得の応答は後から届いても捨てる
    func testDiscardsTheResponseOfTheEarlierRequest() async throws {
        let client = OrderedResponseAPIClient()
        let model = MonthlyUsageModel()

        let stale = Task { await model.load(client: client, signedIn: true) }
        try await client.waitForPendingMonthlyUsages(count: 1)
        let fresh = Task { await model.load(client: client, signedIn: true) }
        try await client.waitForPendingMonthlyUsages(count: 2)
        client.respondMonthlyUsage(usage: usage(count: 1))
        await stale.value
        XCTAssertNil(model.usage)
        client.respondMonthlyUsage(usage: usage(count: 2))
        await fresh.value

        XCTAssertEqual(model.usage, usage(count: 2))
    }
}

/// すべての履歴の画面のページ送り (`AlarmHistoryPagesModel`) のテスト
@MainActor
final class AlarmHistoryPagesModelTests: XCTestCase {
    /// id だけを変えた履歴 1 件
    private func entry(id: String) -> AlarmHistoryEntry {
        AlarmHistoryEntry(id: id, status: .scheduled, title: nil, fireAt: .now, createdAt: .now, tokenID: "tok_1", delivery: nil, deviceReports: [], suppressedByQuietHours: false, deliveredToDevices: true)
    }

    /// 続きのページは前のページの cursor で取得し、読んだ順に後ろへ足す。最後のページの後は取得しない
    func testLoadsPagesInOrderWithTheCursorAndStopsAtTheLastPage() async throws {
        let client = OrderedResponseAPIClient()
        let pages = AlarmHistoryPagesModel()

        let first = Task { await pages.loadNextPage(client: client) }
        try await client.waitForPendingHistories(count: 1)
        client.respondHistory(page: AlarmHistoryPage(alarms: [entry(id: "a")], nextCursor: "cursor-1"))
        await first.value
        let second = Task { await pages.loadNextPage(client: client) }
        try await client.waitForPendingHistories(count: 1)
        client.respondHistory(page: AlarmHistoryPage(alarms: [entry(id: "b")], nextCursor: nil))
        await second.value
        await pages.loadNextPage(client: client)

        XCTAssertEqual(pages.entries.map(\.id), ["a", "b"])
        XCTAssertEqual(client.historyCursors, [nil, "cursor-1"])
        XCTAssertFalse(pages.hasMore)
        XCTAssertFalse(pages.loading)
    }

    /// 読み込み中にもう一度読もうとしても要求を送らず、同じページを二重に足さない
    func testLoadWhileLoadingSendsNoSecondRequest() async throws {
        let client = OrderedResponseAPIClient()
        let pages = AlarmHistoryPagesModel()

        let first = Task { await pages.loadNextPage(client: client) }
        try await client.waitForPendingHistories(count: 1)
        await pages.loadNextPage(client: client)
        client.respondHistory(page: AlarmHistoryPage(alarms: [entry(id: "a")], nextCursor: "cursor-1"))
        await first.value

        XCTAssertEqual(client.historyCursors, [nil])
        XCTAssertEqual(pages.entries.map(\.id), ["a"])
    }

    /// 取得に失敗した時はエラーを出して読み込み中を終え、もう一度読むと同じ位置から読める
    func testFailedLoadShowsTheErrorAndCanBeRetried() async throws {
        let client = OrderedResponseAPIClient()
        let pages = AlarmHistoryPagesModel()

        let failing = Task { await pages.loadNextPage(client: client) }
        try await client.waitForPendingHistories(count: 1)
        client.failHistory(error: AlarmifyAPIError.server(statusCode: 500, code: "internal", message: "boom"))
        await failing.value
        XCTAssertNotNil(pages.errorMessage)
        XCTAssertFalse(pages.loading)
        XCTAssertTrue(pages.hasMore)

        let retry = Task { await pages.loadNextPage(client: client) }
        try await client.waitForPendingHistories(count: 1)
        client.respondHistory(page: AlarmHistoryPage(alarms: [entry(id: "a")], nextCursor: nil))
        await retry.value

        XCTAssertEqual(pages.entries.map(\.id), ["a"])
        XCTAssertNil(pages.errorMessage)
        XCTAssertEqual(client.historyCursors, [nil, nil])
    }

    /// 読み直しの前に送った取得の応答は、読み直した後の一覧に足さない。読み直しは読み込み中でも 1 ページ目を取得する
    func testReloadDiscardsTheResponseOfTheRequestSentBeforeIt() async throws {
        let client = OrderedResponseAPIClient()
        let pages = AlarmHistoryPagesModel()

        let staleLoad = Task { await pages.loadNextPage(client: client) }
        try await client.waitForPendingHistories(count: 1)
        let reload = Task { await pages.reload(client: client) }
        try await client.waitForPendingHistories(count: 2)
        client.respondHistory(page: AlarmHistoryPage(alarms: [entry(id: "stale")], nextCursor: "stale-cursor"))
        await staleLoad.value
        client.respondHistory(page: AlarmHistoryPage(alarms: [entry(id: "fresh")], nextCursor: nil))
        await reload.value

        XCTAssertEqual(pages.entries.map(\.id), ["fresh"])
        XCTAssertNil(pages.nextCursor)
        XCTAssertFalse(pages.loading)
    }
}

/// アプリでの取り消しのサーバーへの記録 (`recordAppCancel`) と、サーバーに無いアラームの判定のテスト
final class AppCancelRecordTests: XCTestCase {
    /// サーバーが知らないアラーム (code が alarm_not_found の 404) は記録する取り消しが無いだけなので、エラーを出さない
    func testAlarmNotFoundIsNotShownAsAnError() async {
        let client = OrderedResponseAPIClient()
        client.cancelAlarmError = AlarmifyAPIError.server(statusCode: 404, code: AlarmifyAPIError.alarmNotFoundCode, message: "Alarm not found")

        let message = await recordAppCancel(alarmID: UUID(), client: client)
        XCTAssertNil(message)
    }

    /// 記録できなかった時 (サーバーの失敗) は、この iPhone では取り消したことと合わせてエラーを出す
    func testServerFailureIsShownAsAnError() async {
        let client = OrderedResponseAPIClient()
        client.cancelAlarmError = AlarmifyAPIError.server(statusCode: 500, code: "internal", message: "boom")

        let message = await recordAppCancel(alarmID: UUID(), client: client)
        XCTAssertNotNil(message)
    }

    /// 記録できた時はエラーを出さない
    func testRecordedCancelShowsNoError() async {
        let message = await recordAppCancel(alarmID: UUID(), client: OrderedResponseAPIClient())
        XCTAssertNil(message)
    }

    /// サーバーが返した取り消しの世代をこの端末に記録し、それより古い指示を見分けられるようにする
    func testRecordedCancelRemembersTheGeneration() async {
        let client = OrderedResponseAPIClient()
        let alarmID = UUID()
        let generation = Date(timeIntervalSince1970: 1_788_418_800)
        client.cancelAlarmGeneration = generation
        let noLock = SharedStoreLock(fileURL: nil)
        let generations = AlarmGenerationStore(
            fileURL: FileManager.default.temporaryDirectory.appending(path: "AppCancelRecordTests.\(UUID().uuidString).json"),
            lock: noLock
        )

        let message = await recordAppCancel(alarmID: alarmID, client: client, dependencies: AlarmSchedulerDependencies(
            registeredAlarms: { [] },
            schedule: { _, _, _, _ in },
            cancel: { _ in },
            sounds: .shared,
            userDefaults: UserDefaults(suiteName: "AppCancelRecordTests.\(UUID().uuidString)")!,
            storeLock: noLock,
            applyLock: noLock,
            generations: generations,
            now: { generation }
        ))

        XCTAssertNil(message)
        XCTAssertTrue(generations.isStale(generation: generation.addingTimeInterval(-1), id: alarmID))
    }

    /// サーバーに無いアラームと見なすのは、404 で code が alarm_not_found の応答だけ。
    /// 404 でも code が not_found (エンドポイントの無い古いデプロイ) の応答と、alarm_not_found でも 404 以外の応答は当たらない
    func testIsAlarmNotFoundRequiresBoth404AndTheCode() {
        XCTAssertTrue(AlarmifyAPIError.server(statusCode: 404, code: AlarmifyAPIError.alarmNotFoundCode, message: "").isAlarmNotFound)
        XCTAssertFalse(AlarmifyAPIError.server(statusCode: 404, code: "not_found", message: "").isAlarmNotFound)
        XCTAssertFalse(AlarmifyAPIError.server(statusCode: 500, code: AlarmifyAPIError.alarmNotFoundCode, message: "").isAlarmNotFound)
    }
}

/// 設定の画面の今月の利用数の表示のテスト
final class MonthlyUsageDisplayTests: XCTestCase {
    /// 登録数と上限の 2 つの数を出す
    func testTextShowsTheCountAndTheLimit() throws {
        let text = monthlyUsageText(usage: MonthlyUsage(plan: "free", month: "2026-12", scheduledAlarmCount: 12, alarmsPerMonth: 50))
        // 登録数を先、上限を後に出す (引数を入れ替えた「50 / 12」を落とす)
        XCTAssertLessThan(try XCTUnwrap(text.range(of: "12")).lowerBound, try XCTUnwrap(text.range(of: "50")).lowerBound)
    }

    /// 上限に達したと出すのは、登録数が上限と同じになった時から
    func testLimitReachedStartsAtTheLimit() {
        XCTAssertFalse(MonthlyUsage(plan: "free", month: "2026-12", scheduledAlarmCount: 49, alarmsPerMonth: 50).limitReached)
        XCTAssertTrue(MonthlyUsage(plan: "free", month: "2026-12", scheduledAlarmCount: 50, alarmsPerMonth: 50).limitReached)
    }
}

/// 既存の Apple アカウントへの切り替えの確認 (`AccountSession.confirmAccountSwitch`) のテスト
@MainActor
final class AccountSwitchConfirmationTests: XCTestCase {
    /// 確認が出るまで待つ。来なければ失敗する
    /// (上限の 100,000 回は、確認が出るまでに必要な Task の切り替えに十分な回数として選んだ)
    private func waitForConfirmation(session: AccountSession) async throws {
        for _ in 0..<100_000 {
            if session.accountSwitchConfirmation != nil {
                return
            }
            await Task.yield()
        }
        XCTFail("確認が出なかった")
    }

    /// 切り替えないと答えると false で終わり、確認を閉じる。切り替えると答えると true で終わる。
    /// 確認には、渡した消えるトークンをそのまま持たせる (取得できなかった nil を 0 件にしない)
    func testAnswerResumesWithTheChoiceAndClosesTheConfirmation() async throws {
        let session = AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true))

        let declined = Task {
            await session.confirmAccountSwitch(tokens: [APIToken(id: "tok_1", name: "Home", prefix: "alm_1a2b", createdAt: Date(timeIntervalSince1970: 0), lastUsedAt: nil, quietHours: nil)])
        }
        try await waitForConfirmation(session: session)
        XCTAssertEqual(session.accountSwitchConfirmation?.tokensToBeDeleted?.map(\.id), ["tok_1"])
        session.answerAccountSwitchConfirmation(proceeds: false)
        let declinedResult = await declined.value
        XCTAssertFalse(declinedResult)
        XCTAssertNil(session.accountSwitchConfirmation)

        let accepted = Task { await session.confirmAccountSwitch(tokens: nil) }
        try await waitForConfirmation(session: session)
        XCTAssertNotNil(session.accountSwitchConfirmation)
        XCTAssertNil(session.accountSwitchConfirmation?.tokensToBeDeleted)
        session.answerAccountSwitchConfirmation(proceeds: true)
        let acceptedResult = await accepted.value
        XCTAssertTrue(acceptedResult)
    }

    /// 答えの前に次の確認を出すと、前の確認は切り替えないものとして終わる (答えを待つ処理を残さない)
    func testNewConfirmationEndsThePreviousOneAsDeclined() async throws {
        let session = AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true))

        let previous = Task { await session.confirmAccountSwitch(tokens: []) }
        try await waitForConfirmation(session: session)
        let next = Task { await session.confirmAccountSwitch(tokens: []) }
        let previousResult = await previous.value
        XCTAssertFalse(previousResult)
        try await waitForConfirmation(session: session)
        session.answerAccountSwitchConfirmation(proceeds: true)
        let nextResult = await next.value
        XCTAssertTrue(nextResult)
    }
}

/// トークンの名前の入力の上限 (`limitedAPITokenName`) を確かめる
final class APITokenNameLimitTests: XCTestCase {
    /// サーバーの上限の 64 文字ちょうどはそのまま残す
    func testKeepsANameOf64Characters() {
        let name = String(repeating: "a", count: 64)
        XCTAssertEqual(limitedAPITokenName(name: name), name)
    }

    /// 65 文字は 64 文字に切り詰める
    func testTruncatesANameOf65CharactersTo64() {
        XCTAssertEqual(limitedAPITokenName(name: String(repeating: "a", count: 65)), String(repeating: "a", count: 64))
    }

    /// サーバーは UTF-16 の長さで数えるため、UTF-16 で 2 単位の絵文字は 32 個までにし、絵文字を途中で割らない
    func testCountsEmojiByUTF16LengthWithoutSplittingIt() {
        XCTAssertEqual(limitedAPITokenName(name: String(repeating: "👍", count: 33)), String(repeating: "👍", count: 32))
        XCTAssertEqual(limitedAPITokenName(name: "a" + String(repeating: "👍", count: 32)), "a" + String(repeating: "👍", count: 31))
    }
}

/// Apple アカウントの切り替えの確認の文 (`accountSwitchConfirmationMessage`) の 3 分岐を確かめる
final class AccountSwitchConfirmationMessageTests: XCTestCase {
    /// 消えるトークンがある時は、名前と先頭部分を並べて示す
    func testListsTheTokensToBeDeleted() {
        XCTAssertTrue(accountSwitchConfirmationMessage(tokensToBeDeleted: [
            APIToken(id: "tok_1", name: "GitHub Actions", prefix: "alm_1a2b", createdAt: Date(timeIntervalSince1970: 0), lastUsedAt: nil, quietHours: nil),
        ]).contains("GitHub Actions (alm_1a2b)"))
    }

    /// 0 件の時と取得できなかった (nil) 時は別の文にする。取得できなかった時に「トークンはありません」と示さない
    func testDistinguishesNoTokensFromUnknownTokens() {
        XCTAssertNotEqual(
            accountSwitchConfirmationMessage(tokensToBeDeleted: []),
            accountSwitchConfirmationMessage(tokensToBeDeleted: nil)
        )
        XCTAssertNotEqual(
            accountSwitchConfirmationMessage(tokensToBeDeleted: nil),
            accountSwitchConfirmationMessage(tokensToBeDeleted: [
                APIToken(id: "tok_1", name: "GitHub Actions", prefix: "alm_1a2b", createdAt: Date(timeIntervalSince1970: 0), lastUsedAt: nil, quietHours: nil),
            ])
        )
    }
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
