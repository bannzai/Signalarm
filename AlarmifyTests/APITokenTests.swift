import XCTest
@testable import Alarmify

/// API トークン画面の表示ロジック (curl の例・スタブ経由の一覧と失効) のテスト
final class APITokenTests: XCTestCase {
    func testCurlExampleIsASingleLineWithTheSecretAndFireAt() {
        let example = APITokenUsageExample.curl(
            secret: "alm_1a2b_secret",
            backend: .production,
            fireDate: Date(timeIntervalSince1970: 1_788_343_200),
            title: "Deploy finished"
        )

        XCTAssertEqual(
            example,
            "curl -X POST https://api.signalarm.app/v1/alarms -H 'Authorization: Bearer alm_1a2b_secret' -H 'Content-Type: application/json' -d '{\"fire_at\":\"2026-09-02T10:00:00Z\",\"title\":\"Deploy finished\"}'"
        )
        XCTAssertFalse(example.contains("\n"))
    }

    /// アプリ向け (appApi) ではなく外部サービス向け (alarmsApi) の URL を出す
    func testCurlExamplePointsAtTheSelectedBackend() {
        let example = APITokenUsageExample.curl(
            secret: "secret",
            backend: .emulator,
            fireDate: Date(timeIntervalSince1970: 0)
        )

        XCTAssertTrue(example.contains("http://127.0.0.1:5410/demo-alarmify/asia-northeast1/alarmsApi/v1/alarms"), example)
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
        XCTAssertEqual(issued.map { model.curlExample(issued: $0, fireDate: .now).contains($0.secret) }, true)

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
}
