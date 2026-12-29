import AlarmKit
import SwiftUI
import UserNotifications
import XCTest

@testable import Alarmify

/// ホームの「次に鳴るアラーム」の日付の表記 (nextAlarmDay) と、履歴の送信元の prefix の引き当て (prefix(tokenID:)) のテスト。
/// 日付は暦日で判定するため、時刻の差ではなく日付の境界 (深夜の跨ぎ) で今日 / 明日が変わる
final class HomeNextAlarmTests: XCTestCase {
    /// 判定に使う暦。端末のタイムゾーン設定に依存しないよう UTC に固定する
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    /// 2026-09-10 23:50 UTC (日付の境界の 10 分前)
    private let now = Date(timeIntervalSince1970: 1_789_084_200)

    /// 同じ暦日なら今日
    func testSameDayIsToday() {
        XCTAssertEqual(nextAlarmDay(fireDate: now.addingTimeInterval(5 * 60), now: now, calendar: calendar), .today)
    }

    /// 時刻の差が短くても日付を跨げば明日
    func testAfterMidnightIsTomorrow() {
        XCTAssertEqual(nextAlarmDay(fireDate: now.addingTimeInterval(20 * 60), now: now, calendar: calendar), .tomorrow)
    }

    /// 明日の終わりまでは明日
    func testEndOfTomorrowIsTomorrow() {
        XCTAssertEqual(nextAlarmDay(fireDate: now.addingTimeInterval(24 * 60 * 60 + 9 * 60), now: now, calendar: calendar), .tomorrow)
    }

    /// 明後日以降は月日で出す
    func testDayAfterTomorrowIsLater() {
        XCTAssertEqual(nextAlarmDay(fireDate: now.addingTimeInterval(2 * 24 * 60 * 60), now: now, calendar: calendar), .later)
    }

    /// 履歴の tokenID に対応する prefix を返し、一覧に無い (失効済み) id は nil
    func testTokenPrefixLookup() {
        let tokens = [
            APIToken(id: "tok-1", name: "default", prefix: "alm_9f2c", createdAt: now, lastUsedAt: nil, quietHours: nil),
            APIToken(id: "tok-2", name: "default", prefix: "alm_c31a", createdAt: now, lastUsedAt: nil, quietHours: nil),
        ]
        XCTAssertEqual(tokens.prefix(tokenID: "tok-2"), "alm_c31a")
        XCTAssertNil(tokens.prefix(tokenID: "tok-revoked"))
    }
}

/// ホームの先頭に出す、鳴らない理由 (homeAttentions) のテスト。権限ごとに「出る状態」と「似ているが出ない状態」の両側を置く
final class HomeAttentionTests: XCTestCase {
    /// 権限がそろい登録も済んでいれば何も出さない
    func testNothingWhenEverythingIsReady() {
        XCTAssertEqual(homeAttentions(alarmAuthorization: .authorized, notificationAuthorization: .authorized, deviceRegistration: .registered), [])
    }

    /// アラームの権限は、拒否と未確認のどちらでも出す
    func testAlarmPermissionMissing() {
        for state in [AlarmManager.AuthorizationState.denied, .notDetermined] {
            XCTAssertEqual(
                homeAttentions(alarmAuthorization: state, notificationAuthorization: .authorized, deviceRegistration: .registered),
                [.alarmPermissionMissing]
            )
        }
    }

    /// 通知の権限は、拒否と未確認で出し、許可・仮の許可 (provisional)・取得前 (nil) では出さない
    func testNotificationPermissionMissing() {
        for status in [UNAuthorizationStatus.denied, .notDetermined] {
            XCTAssertEqual(
                homeAttentions(alarmAuthorization: .authorized, notificationAuthorization: status, deviceRegistration: .registered),
                [.notificationPermissionMissing]
            )
        }
        for status in [UNAuthorizationStatus.provisional, .ephemeral, nil] {
            XCTAssertEqual(homeAttentions(alarmAuthorization: .authorized, notificationAuthorization: status, deviceRegistration: .registered), [])
        }
    }

    /// 端末の登録は、失敗した時だけ出し、登録中・未登録 (サインイン待ち) では出さない
    func testDeviceRegistrationFailed() {
        XCTAssertEqual(
            homeAttentions(alarmAuthorization: .authorized, notificationAuthorization: .authorized, deviceRegistration: .failed("offline")),
            [.deviceRegistrationFailed("offline")]
        )
        for state in [DeviceRegistrationState.registering, .notRegistered] {
            XCTAssertEqual(homeAttentions(alarmAuthorization: .authorized, notificationAuthorization: .authorized, deviceRegistration: state), [])
        }
    }

    /// 複数当たる時は、アラーム・通知・端末の登録の順に並べる
    func testAllAttentionsInOrder() {
        XCTAssertEqual(
            homeAttentions(alarmAuthorization: .denied, notificationAuthorization: .denied, deviceRegistration: .failed("offline")),
            [.alarmPermissionMissing, .notificationPermissionMissing, .deviceRegistrationFailed("offline")]
        )
    }
}


/// ホームの注意の直す操作 (`homeAttentionAction`) の分岐を確かめる
final class HomeAttentionActionTests: XCTestCase {
    /// アラームの権限は、未確認ならその場で求め、拒否済みなら設定を開く
    func testAlarmPermissionAsksWhenNotDeterminedAndOpensSettingsWhenDenied() {
        XCTAssertEqual(
            homeAttentionAction(attention: .alarmPermissionMissing, alarmAuthorization: .notDetermined, notificationAuthorization: .authorized),
            .requestAlarmPermission
        )
        XCTAssertEqual(
            homeAttentionAction(attention: .alarmPermissionMissing, alarmAuthorization: .denied, notificationAuthorization: .authorized),
            .openSettings
        )
    }

    /// 通知の権限は、未確認ならその場で求め、拒否済みなら設定を開く。アラームの権限の状態には左右されない
    func testNotificationPermissionAsksWhenNotDeterminedAndOpensSettingsWhenDenied() {
        XCTAssertEqual(
            homeAttentionAction(attention: .notificationPermissionMissing, alarmAuthorization: .denied, notificationAuthorization: .notDetermined),
            .requestNotificationPermission
        )
        XCTAssertEqual(
            homeAttentionAction(attention: .notificationPermissionMissing, alarmAuthorization: .notDetermined, notificationAuthorization: .denied),
            .openSettings
        )
    }

    /// 端末の登録の失敗は、権限の状態によらず登録をやり直す
    func testDeviceRegistrationFailureRetries() {
        XCTAssertEqual(
            homeAttentionAction(attention: .deviceRegistrationFailed("offline"), alarmAuthorization: .notDetermined, notificationAuthorization: .notDetermined),
            .retryDeviceRegistration
        )
    }

    /// 権限をその場で求める操作は、アラームと通知の許可の 2 つだけ
    func testRequestsPermissionOnlyForPermissionRequests() {
        XCTAssertTrue(HomeAttentionAction.requestAlarmPermission.requestsPermission)
        XCTAssertTrue(HomeAttentionAction.requestNotificationPermission.requestsPermission)
        XCTAssertFalse(HomeAttentionAction.openSettings.requestsPermission)
        XCTAssertFalse(HomeAttentionAction.retryDeviceRegistration.requestsPermission)
    }

    /// ボタンの文言は、権限を求める時は権限ごとに違い、設定を開く時と登録をやり直す時は理由によらず同じ
    func testActionTitlesInJapaneseAndEnglish() throws {
        for (action, japanese, english) in [
            (HomeAttentionAction.requestAlarmPermission, "アラームを許可する", "Allow alarms"),
            (.requestNotificationPermission, "通知を許可する", "Allow notifications"),
            (.openSettings, "設定を開く", "Open Settings"),
            (.retryDeviceRegistration, "もう一度試す", "Try again"),
        ] {
            XCTAssertEqual(try localizedText(resource: action.title, language: "ja"), japanese)
            XCTAssertEqual(try localizedText(resource: action.title, language: "en"), english)
        }
    }

    /// 設定を開く操作は、このアプリの設定の URL だけを開く
    @MainActor
    func testOpenSettingsOpensOnlySettingsURL() async {
        await assertCalls(expected: ["openURL app-settings:"], action: .openSettings, authorizationError: nil)
    }

    /// アラームの権限は、求めるのに成功すれば前のエラーを消し、失敗すれば理由を出す
    @MainActor
    func testRequestAlarmPermissionAsksOnlyForAlarms() async {
        await assertCalls(expected: ["requestAlarm", "error nil"], action: .requestAlarmPermission, authorizationError: nil)
        await assertCalls(expected: ["requestAlarm", "error denied by test"], action: .requestAlarmPermission, authorizationError: AuthorizationFailure())
    }

    /// 通知の権限は、求めるのに成功しても失敗しても APNs へ登録する
    @MainActor
    func testRequestNotificationPermissionAsksOnlyForNotificationsAndAlwaysRegisters() async {
        await assertCalls(expected: ["requestNotification", "error nil", "register"], action: .requestNotificationPermission, authorizationError: nil)
        await assertCalls(expected: ["requestNotification", "error denied by test", "register"], action: .requestNotificationPermission, authorizationError: AuthorizationFailure())
    }

    /// 端末の登録のやり直しは、権限を求めず、登録だけをやり直す
    @MainActor
    func testRetryDeviceRegistrationOnlyRetries() async {
        await assertCalls(expected: ["retry"], action: .retryDeviceRegistration, authorizationError: nil)
    }

    /// 権限の要求の失敗
    private struct AuthorizationFailure: LocalizedError {
        /// 画面に出す理由
        var errorDescription: String? { "denied by test" }
    }

    /// `action` を実行した時に、`expected` の処理だけがその順に呼ばれることを確かめる。`authorizationError` があれば権限の要求を失敗させる
    @MainActor
    private func assertCalls(expected: [String], action: HomeAttentionAction, authorizationError: AuthorizationFailure?, line: UInt = #line) async {
        var calls: [String] = []
        await performHomeAttentionAction(
            action: action,
            openURL: { calls.append("openURL \($0.absoluteString)") },
            requestAlarmAuthorization: {
                calls.append("requestAlarm")
                if let authorizationError { throw authorizationError }
                return .authorized
            },
            requestNotificationAuthorization: {
                calls.append("requestNotification")
                if let authorizationError { throw authorizationError }
                return true
            },
            registerForRemoteNotifications: { calls.append("register") },
            retryDeviceRegistration: { calls.append("retry") },
            setPermissionError: { calls.append("error \($0 ?? "nil")") }
        )
        XCTAssertEqual(calls, expected, line: line)
    }

    /// テストを動かす端末の言語によらず、アプリの language の訳を引く
    private func localizedText(resource: LocalizedStringResource, language: String) throws -> String {
        try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:)))
            .localizedString(forKey: resource.key, value: nil, table: nil)
    }
}

/// 「すべての履歴を見る」の導線 (`showsAllHistoryLink`) の 2 条件を確かめる
final class AllHistoryLinkTests: XCTestCase {
    /// Pro で続きがある時だけ出す
    func testShownOnlyForProWithNextCursor() {
        XCTAssertTrue(showsAllHistoryLink(isPro: true, nextCursor: "cursor"))
    }

    /// Pro でも続きが無ければ出さない
    func testHiddenForProWithoutNextCursor() {
        XCTAssertFalse(showsAllHistoryLink(isPro: true, nextCursor: nil))
    }

    /// 続きの cursor が残っていても、Pro でなければ出さない (失効の直後など)
    func testHiddenForFreeEvenWithNextCursor() {
        XCTAssertFalse(showsAllHistoryLink(isPro: false, nextCursor: "cursor"))
    }
}

/// Pro の案内の行 (`showsHistoryUpgradeLink`) の 2 条件を確かめる
final class HistoryUpgradeLinkTests: XCTestCase {
    /// Pro でなくても、履歴が 0 件なら出さない
    func testHiddenForFreeWithoutHistory() {
        XCTAssertFalse(showsHistoryUpgradeLink(isPro: false, historyCount: 0))
    }

    /// Pro でなく、履歴が 1 件以上あれば出す
    func testShownForFreeWithHistory() {
        XCTAssertTrue(showsHistoryUpgradeLink(isPro: false, historyCount: 1))
        XCTAssertTrue(showsHistoryUpgradeLink(isPro: false, historyCount: 3))
    }

    /// Pro なら、履歴の件数によらず出さない
    func testHiddenForPro() {
        XCTAssertFalse(showsHistoryUpgradeLink(isPro: true, historyCount: 0))
        XCTAssertFalse(showsHistoryUpgradeLink(isPro: true, historyCount: 1))
    }
}

/// ホームの直近の履歴 (HomeHistoryModel) の読み込み中の表示と、続きのページの cursor のテスト。
/// 引き下げ更新・アラームの変化・報告の送信後の取得は重なり得るため、先に終わった取得が、まだ実行中の取得の読み込み中を消さないことを確かめる
final class HomeHistoryModelTests: XCTestCase {
    /// 2 件の取得が重なった時、先の取得が空の履歴で終わっても、後の取得が終わるまで読み込み中のまま
    @MainActor
    func testLoadingStaysTrueUntilTheLastOverlappingLoadFinishes() async throws {
        let client = OrderedResponseAPIClient()
        let model = HomeHistoryModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client)
        XCTAssertFalse(model.loading)

        let first = Task { await model.load() }
        try await client.waitForPendingHistories(count: 1)
        let second = Task { await model.load() }
        try await client.waitForPendingHistories(count: 2)
        XCTAssertTrue(model.loading)

        client.respondHistory(page: AlarmHistoryPage(alarms: [], nextCursor: nil))
        await first.value
        // 履歴が空のまま読み込み中を消すと、ホームは後の取得を待つ間に「履歴はまだありません」を出す
        XCTAssertTrue(model.history.isEmpty)
        XCTAssertTrue(model.loading)

        client.respondHistory(page: AlarmHistoryPage(alarms: [], nextCursor: nil))
        await second.value
        XCTAssertFalse(model.loading)
    }

    /// 取り消された取得が終わっても、後から始めた取得が終わるまで読み込み中のまま
    /// (サインインの完了で `.task(id:)` が読み直す時、進行中の取得は取り消される)
    @MainActor
    func testCancelledLoadDoesNotEndLoadingOfTheNextLoad() async throws {
        let client = OrderedResponseAPIClient()
        let model = HomeHistoryModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client)

        let cancelled = Task { await model.load() }
        try await client.waitForPendingHistories(count: 1)
        cancelled.cancel()
        let next = Task { await model.load() }
        try await client.waitForPendingHistories(count: 2)

        client.respondHistory(page: AlarmHistoryPage(alarms: [], nextCursor: nil))
        await cancelled.value
        XCTAssertTrue(model.loading)

        client.respondHistory(page: AlarmHistoryPage(alarms: [], nextCursor: nil))
        await next.value
        XCTAssertFalse(model.loading)
    }

    /// 最初のページを cursor なしで取り、続きの cursor を持つ。失敗した取得は続きの cursor を消す
    /// (古い cursor が残ると、すべての履歴の画面への導線が、取得できていない履歴を指したまま出る)
    @MainActor
    func testKeepsTheNextCursorOfTheFirstPageAndClearsItOnFailure() async throws {
        let client = OrderedResponseAPIClient()
        let model = HomeHistoryModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client)

        let loaded = Task { await model.load() }
        try await client.waitForPendingHistories(count: 1)
        client.respondHistory(page: AlarmHistoryPage(alarms: [], nextCursor: "cursor-1"))
        await loaded.value
        XCTAssertEqual(model.nextCursor, "cursor-1")
        XCTAssertEqual(client.historyCursors, [nil])

        let failed = Task { await model.load() }
        try await client.waitForPendingHistories(count: 1)
        client.failHistory(error: AlarmifyAPIError.server(statusCode: 500, code: "internal", message: "boom"))
        await failed.value
        XCTAssertNil(model.nextCursor)
        XCTAssertNotNil(model.errorMessage)
    }

    /// 未サインインで終わった取得も続きの cursor を消し、エラーは出さない (サインアウトの後に前のアカウントの続きへの導線を残さない)
    @MainActor
    func testClearsTheNextCursorWhenNotSignedIn() async throws {
        let client = OrderedResponseAPIClient()
        let model = HomeHistoryModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client)

        let loaded = Task { await model.load() }
        try await client.waitForPendingHistories(count: 1)
        client.respondHistory(page: AlarmHistoryPage(alarms: [], nextCursor: "cursor-1"))
        await loaded.value
        XCTAssertEqual(model.nextCursor, "cursor-1")

        let signedOut = Task { await model.load() }
        try await client.waitForPendingHistories(count: 1)
        client.failHistory(error: AlarmifyAPIError.notSignedIn)
        await signedOut.value
        XCTAssertNil(model.nextCursor)
        XCTAssertNil(model.errorMessage)
    }
    /// 後から始めた取得の応答が先に届いたら、先に始めた取得の古い応答 (成功・失敗とも) は反映しない
    /// (取り消しの前に読んだ古い履歴が、取り消しの後に読み直した履歴を上書きしないため)
    @MainActor
    func testIgnoresTheResponseOfAnOlderLoadThatArrivesAfterANewerOne() async throws {
        let client = OrderedResponseAPIClient()
        let model = HomeHistoryModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client)

        let older = Task { await model.load() }
        try await client.waitForPendingHistories(count: 1)
        let newer = Task { await model.load() }
        try await client.waitForPendingHistories(count: 2)
        client.respondLatestHistory(page: AlarmHistoryPage(alarms: [], nextCursor: "newer-cursor"))
        await newer.value
        client.respondHistory(page: AlarmHistoryPage(alarms: [], nextCursor: "older-cursor"))
        await older.value
        XCTAssertEqual(model.nextCursor, "newer-cursor")

        let olderFailing = Task { await model.load() }
        try await client.waitForPendingHistories(count: 1)
        let newerSucceeding = Task { await model.load() }
        try await client.waitForPendingHistories(count: 2)
        client.respondLatestHistory(page: AlarmHistoryPage(alarms: [], nextCursor: "latest-cursor"))
        await newerSucceeding.value
        client.failHistory(error: AlarmifyAPIError.server(statusCode: 500, code: "internal", message: "boom"))
        await olderFailing.value
        XCTAssertEqual(model.nextCursor, "latest-cursor")
        XCTAssertNil(model.errorMessage)
    }

    /// 後から始めた取得が取り消されて反映されなかった時は、先に始めた取得の応答を反映する (古い履歴のまま残さない)
    @MainActor
    func testAppliesTheOlderLoadWhenTheNewerLoadIsCancelled() async throws {
        let client = OrderedResponseAPIClient()
        let model = HomeHistoryModel(session: AccountSession(settings: DeveloperSettings(backend: .emulator, stubAPIClient: true)), clientOverride: client)

        let older = Task { await model.load() }
        try await client.waitForPendingHistories(count: 1)
        let newer = Task { await model.load() }
        try await client.waitForPendingHistories(count: 2)
        newer.cancel()
        client.respondLatestHistory(page: AlarmHistoryPage(alarms: [], nextCursor: "newer-cursor"))
        await newer.value
        XCTAssertNil(model.nextCursor)
        client.respondHistory(page: AlarmHistoryPage(alarms: [], nextCursor: "older-cursor"))
        await older.value
        XCTAssertEqual(model.nextCursor, "older-cursor")
    }
}

/// 登録済みのアラームの行で、取り消しのボタンを日時とタイトルの右に置くか、下の段に置くか
final class RowButtonPlacementTests: XCTestCase {
    /// 標準の文字サイズまでは右に置き、1 段でも大きいと下の段に置く
    func testButtonMovesBelowWhenTheTextIsLargerThanTheDefault() {
        XCTAssertFalse(DynamicTypeSize.xSmall.movesRowButtonBelow)
        XCTAssertFalse(DynamicTypeSize.large.movesRowButtonBelow)
        XCTAssertTrue(DynamicTypeSize.xLarge.movesRowButtonBelow)
        XCTAssertTrue(DynamicTypeSize.accessibility5.movesRowButtonBelow)
    }
}
