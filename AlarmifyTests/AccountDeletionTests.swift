import XCTest
@testable import Alarmify

/// アカウント削除の Callable 呼び出し (リクエストの組み立てとエラーの扱い) と、スタブでの削除のテスト
final class AccountDeletionTests: XCTestCase {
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

    private func makeClient(idToken: String? = "id-token") -> URLSessionAlarmifyAPIClient {
        URLSessionAlarmifyAPIClient(backend: .emulator, session: session) { idToken }
    }

    func testDeleteAccountCallsTheCallableWithTheIDToken() async throws {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            // `api` ではなく Callable 関数 `deleteAccount` を直接呼ぶ
            XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:5410/demo-alarmify/asia-northeast1/deleteAccount")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer id-token")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            // 削除対象は ID トークンの uid でサーバーが決めるため、パラメータを送らない
            let body = (try? JSONSerialization.jsonObject(with: StubURLProtocol.body(of: request))) as? [String: Any]
            XCTAssertEqual(body?.count, 1)
            XCTAssertEqual((body?["data"] as? [String: Any])?.isEmpty, true)
            return (200, Data(#"{"result":{"userId":"uid-1234","authUserExisted":true,"userDocumentExisted":true}}"#.utf8))
        }

        try await makeClient().deleteAccount()
    }

    func testDeleteAccountSurfacesTheCallableErrorMessage() async {
        StubURLProtocol.handler = { _ in
            (401, Data(#"{"error":{"message":"Authentication is required to delete the account.","status":"UNAUTHENTICATED"}}"#.utf8))
        }

        do {
            try await makeClient().deleteAccount()
            XCTFail("Expected an error")
        } catch {
            // Callable のエラーは `code` ではなく `status` を持つため code は nil
            XCTAssertEqual(
                error as? AlarmifyAPIError,
                .server(statusCode: 401, code: nil, message: "Authentication is required to delete the account.")
            )
        }
    }

    /// 200 でも Callable の `result` が無い応答は成功扱いにしない (削除していないのにアカウントを画面から消さない)
    func testDeleteAccountRejectsAResponseWithoutResult() async {
        StubURLProtocol.handler = { _ in (200, Data("<html>proxy</html>".utf8)) }

        do {
            try await makeClient().deleteAccount()
            XCTFail("Expected an error")
        } catch {
            guard case .invalidResponse? = error as? AlarmifyAPIError else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testDeleteAccountRequiresSignIn() async {
        StubURLProtocol.handler = { _ in
            XCTFail("The request must not be sent without an ID token")
            return (200, Data())
        }

        do {
            try await makeClient(idToken: nil).deleteAccount()
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? AlarmifyAPIError, .notSignedIn)
        }
    }

    func testStubDeleteAccountRemovesIssuedTokens() async throws {
        let client = StubAlarmifyAPIClient()
        _ = try await client.issueAPIToken(name: nil)

        try await client.deleteAccount()

        let tokens = try await client.apiTokens()
        XCTAssertTrue(tokens.isEmpty)
    }

    /// 未完了の匿名アカウントの統合は、アプリが終了しても次の起動で送り直せるよう keychain に残り、nil で消える
    func testPendingAnonymousMergeIDTokenSurvivesUntilCleared() {
        PendingAnonymousMergeIDTokenStore.save(nil)
        XCTAssertNil(PendingAnonymousMergeIDTokenStore.load())

        PendingAnonymousMergeIDTokenStore.save("anonymous-id-token-1")
        PendingAnonymousMergeIDTokenStore.save("anonymous-id-token-2")
        XCTAssertEqual(PendingAnonymousMergeIDTokenStore.load(), "anonymous-id-token-2")

        PendingAnonymousMergeIDTokenStore.save(nil)
        XCTAssertNil(PendingAnonymousMergeIDTokenStore.load())
    }

    /// 法務文書は ja 版と en 版しか公開していないため、日本語以外の表示言語では英語版へ寄せる
    /// (Localizable.xcstrings で言語別に URL を持つと、翻訳した言語ぶんの存在しないページへのリンクになる。PR #43 の Codex 指摘)
    func testLegalDocumentsFallBackToEnglishForUnsupportedLanguages() {
        XCTAssertEqual(LegalLinks.terms(displayLanguageCode: "ja").absoluteString, "https://signalarm.app/Terms-ja")
        XCTAssertEqual(LegalLinks.terms(displayLanguageCode: "en").absoluteString, "https://signalarm.app/Terms-en")
        XCTAssertEqual(LegalLinks.privacyPolicy(displayLanguageCode: "ar").absoluteString, "https://signalarm.app/PrivacyPolicy-en")
        XCTAssertEqual(LegalLinks.privacyPolicy(displayLanguageCode: "zh-Hans").absoluteString, "https://signalarm.app/PrivacyPolicy-en")
    }

    /// サポート宛のメールは、問い合わせの特定に使うアカウント ID を本文に載せる (未サインインなら ID の部分が空のまま)。
    /// 本文のラベルはテストホストの表示言語で変わるため、ID の有無だけを見る
    func testSupportMailCarriesTheAccountID() throws {
        let url = LegalLinks.supportMail(accountID: "uid-123")
        XCTAssertEqual(url.scheme, "mailto")
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.path, LegalLinks.supportEmail)
        let body = try XCTUnwrap(components.queryItems?.first { $0.name == "body" }?.value)
        XCTAssertTrue(body.hasSuffix("uid-123"), body)
        XCTAssertNotNil(components.queryItems?.first { $0.name == "subject" }?.value)
        let bodyWithoutAccount = try XCTUnwrap(URLComponents(url: LegalLinks.supportMail(accountID: nil), resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "body" }?.value)
        XCTAssertFalse(bodyWithoutAccount.contains("uid-123"))
        XCTAssertTrue(bodyWithoutAccount.hasSuffix(": "), bodyWithoutAccount)
    }
}
