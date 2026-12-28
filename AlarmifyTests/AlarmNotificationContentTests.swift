import UserNotifications
import XCTest
@testable import Alarmify

/// Notification Service Extension が alarm 指示を反映した後に、通知の副題へ何を書くか (`applyAlarmRequest`) のテスト。
/// AlarmKit 本体には触れず、登録・取消をメモリ上の closure に差し替えて検証する
final class AlarmNotificationContentTests: XCTestCase {
    /// 指示の対象のアラーム。値は任意の固定の UUID
    private let alarmID = UUID(uuidString: "3B0E0C6E-9F1B-4C0A-9E7D-1F2A3B4C5D6E")!
    /// 登録・取消が投げるエラー。副題にエラーの説明 (`boom`) がそのまま入るかを見るための値
    private let applyFailure = NSError(domain: "AlarmNotificationContentTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "boom"])
    /// 報告キューとタイトルの保存先。テストごとに空の suite
    private var userDefaults: UserDefaults!
    /// 反映した指示の世代の記録。テストごとに空のファイル
    private var generations: AlarmGenerationStore!

    override func setUp() {
        super.setUp()
        // App Group の実体に書かず、テストごとに空の suite を使う
        let suiteName = "AlarmNotificationContentTests.\(UUID().uuidString)"
        userDefaults = UserDefaults(suiteName: suiteName)
        userDefaults.removePersistentDomain(forName: suiteName)
        generations = AlarmGenerationStore(
            fileURL: FileManager.default.temporaryDirectory.appending(path: "\(suiteName).json"),
            lock: SharedStoreLock(fileURL: nil)
        )
    }

    /// 登録・取消・登録済みの一覧の取得が failure を投げる (nil なら成功する) 外部リソース。
    /// 一覧に無いと確かめられた取り消しは成功として扱われるため、取り消しの失敗を作るには一覧の取得も失敗させる
    private func dependencies(failure: Error?) -> AlarmSchedulerDependencies {
        AlarmSchedulerDependencies(
            registeredAlarms: { if let failure { throw failure } else { return [] } },
            schedule: { _, _, _, _ in if let failure { throw failure } },
            cancel: { _ in if let failure { throw failure } },
            sounds: .shared,
            userDefaults: userDefaults,
            storeLock: SharedStoreLock(fileURL: nil),
            applyLock: SharedStoreLock(fileURL: nil),
            generations: generations,
            now: { Date(timeIntervalSince1970: 1_788_418_800) }
        )
    }

    /// 取り消しの指示 (鳴らさない時間帯で抑止した登録も、サーバーはこの形で送る)
    private var cancelRequest: AlarmRequest {
        AlarmRequest(payload: ["id": alarmID.uuidString, "action": "cancel"])!
    }

    /// 登録の指示
    private var scheduleRequest: AlarmRequest {
        AlarmRequest(payload: ["id": alarmID.uuidString, "action": "schedule", "fire_at": "2026-09-03T07:00:00Z"])!
    }

    /// Notification Service Extension のバンドル (アプリの PlugIns に埋め込まれた appex) のうち、language の lproj だけを読むバンドル
    private func extensionLocalizationBundle(language: String) throws -> Bundle {
        let lprojURL = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
            .appendingPathComponent("AlarmifyNotificationService.appex")
            .appendingPathComponent("\(language).lproj")
        return try XCTUnwrap(Bundle(url: lprojURL), "\(lprojURL.path) が無い")
    }

    /// 取り消しを反映できた通知には副題を足さない (取り消したことは本文の「Alarm canceled」が伝える)
    func testCancelAppliedLeavesSubtitleEmpty() async {
        let content = UNMutableNotificationContent()

        await applyAlarmRequest(request: cancelRequest, notificationContent: content, dependencies: dependencies(failure: nil))

        XCTAssertEqual(content.subtitle, "")
    }

    /// 鳴る日時の書式を、端末の設定に依らない値 (ロケール language、タイムゾーン GMT) に固定したもの
    private func fireDateFormat(language: String) -> Date.FormatStyle {
        var format = Date.FormatStyle.dateTime.month(.abbreviated).day().hour().minute()
        format.locale = Locale(identifier: language)
        format.timeZone = TimeZone(secondsFromGMT: 0)!
        return format
    }

    /// 表示言語が English の端末では、登録を反映できた通知の副題が鳴る日時になる
    func testScheduleAppliedSubtitleShowsFireDateInEnglish() async throws {
        let content = UNMutableNotificationContent()

        await applyAlarmRequest(
            request: scheduleRequest,
            notificationContent: content,
            dependencies: dependencies(failure: nil),
            localizationBundle: try extensionLocalizationBundle(language: "en"),
            fireDateFormat: fireDateFormat(language: "en_US")
        )

        XCTAssertEqual(content.subtitle, "Rings \(scheduleRequest.fireDate!.formatted(fireDateFormat(language: "en_US")))")
        XCTAssertTrue(content.subtitle.contains("Sep 3"), content.subtitle)
        XCTAssertTrue(content.subtitle.contains("7:00"), content.subtitle)
    }

    /// 表示言語が日本語の端末では、登録を反映できた通知の副題が Extension のバンドルから日本語で引かれる
    func testScheduleAppliedSubtitleShowsFireDateInJapanese() async throws {
        let content = UNMutableNotificationContent()

        await applyAlarmRequest(
            request: scheduleRequest,
            notificationContent: content,
            dependencies: dependencies(failure: nil),
            localizationBundle: try extensionLocalizationBundle(language: "ja"),
            fireDateFormat: fireDateFormat(language: "ja_JP")
        )

        XCTAssertEqual(content.subtitle, "\(scheduleRequest.fireDate!.formatted(fireDateFormat(language: "ja_JP"))) に鳴ります")
        XCTAssertTrue(content.subtitle.contains("9月3日"), content.subtitle)
    }

    /// 取り消しより古い登録が後から届いて捨てた通知には、鳴らない日時を書かない
    func testStaleScheduleLeavesSubtitleEmpty() async {
        let content = UNMutableNotificationContent()
        var cancel = cancelRequest
        cancel.generation = Date(timeIntervalSince1970: 1_788_418_801)
        var staleSchedule = scheduleRequest
        staleSchedule.generation = Date(timeIntervalSince1970: 1_788_418_800)

        await applyAlarmRequest(request: cancel, notificationContent: UNMutableNotificationContent(), dependencies: dependencies(failure: nil))
        await applyAlarmRequest(request: staleSchedule, notificationContent: content, dependencies: dependencies(failure: nil))

        XCTAssertEqual(content.subtitle, "")
    }

    /// 表示言語が English の端末では、反映できなかった通知の副題が英語の文とエラーの説明になる
    func testFailureSubtitleInEnglish() async throws {
        let content = UNMutableNotificationContent()

        await applyAlarmRequest(
            request: cancelRequest,
            notificationContent: content,
            dependencies: dependencies(failure: applyFailure),
            localizationBundle: try extensionLocalizationBundle(language: "en")
        )

        XCTAssertEqual(content.subtitle, "Alarm failed: boom")
    }

    /// 表示言語が日本語の端末では、反映できなかった通知の副題が Extension のバンドルから日本語で引かれる
    func testFailureSubtitleInJapanese() async throws {
        let content = UNMutableNotificationContent()

        await applyAlarmRequest(
            request: scheduleRequest,
            notificationContent: content,
            dependencies: dependencies(failure: applyFailure),
            localizationBundle: try extensionLocalizationBundle(language: "ja")
        )

        XCTAssertEqual(content.subtitle, "アラームを反映できませんでした: boom")
    }
}
