import AlarmKit
import AVFoundation
import XCTest
@testable import Alarmify

/// `AlarmRequest` → `AlarmKitScheduler.apply` の冪等性と、件数上限対策の整理ロジックのテスト。
/// AlarmKit 本体には触れず、メモリ上の偽の登録先 (`FakeAlarmStore`) に差し替えて検証する
final class AlarmKitSchedulerTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_788_418_800)
    private let id = UUID(uuidString: "3B0E0C6E-9F1B-4C0A-9E7D-1F2A3B4C5D6E")!
    private var store: FakeAlarmStore!
    private var userDefaults: UserDefaults!
    /// テストは 1 プロセスで順に動き、競合する書き手がいないためロックしない
    private let noLock = SharedStoreLock(fileURL: nil)

    override func setUp() {
        super.setUp()
        store = FakeAlarmStore()
        // App Group の実体に書かず、テストごとに空の suite を使う
        let suiteName = "AlarmKitSchedulerTests.\(UUID().uuidString)"
        userDefaults = UserDefaults(suiteName: suiteName)
        userDefaults.removePersistentDomain(forName: suiteName)
    }

    /// 登録した音の保存先。ファイルの置き場はテストごとに空の一時ディレクトリ
    private lazy var sounds = AlarmSoundStore(
        userDefaults: userDefaults,
        lock: noLock,
        directory: FileManager.default.temporaryDirectory.appending(path: "AlarmKitSchedulerTests.\(UUID().uuidString)", directoryHint: .isDirectory)
    )

    private var dependencies: AlarmSchedulerDependencies {
        let store = store!
        let now = now
        return AlarmSchedulerDependencies(
            registeredAlarms: { try store.registeredAlarms() },
            schedule: { id, fireDate, title, soundFileName in try await store.schedule(id: id, fireDate: fireDate, title: title, soundFileName: soundFileName) },
            cancel: { id in store.cancel(id: id) },
            sounds: sounds,
            userDefaults: userDefaults,
            storeLock: noLock,
            now: { now }
        )
    }

    /// 同じ `id` の登録の指示。`silent` の既定は、API で省略した時と同じ音を鳴らす登録
    private func scheduleRequest(fireDate: Date, title: String = "Deploy finished", silent: Bool = false) -> AlarmRequest {
        AlarmRequest(payload: [
            "id": id.uuidString,
            "action": "schedule",
            "fire_at": ISO8601DateFormatter().string(from: fireDate),
            "title": title,
            "silent": silent,
        ])!
    }

    func testApplyingTheSameScheduleTwiceKeepsOneAlarm() async throws {
        let request = scheduleRequest(fireDate: now.addingTimeInterval(600))

        try await AlarmKitScheduler.apply(request, dependencies: dependencies)
        try await AlarmKitScheduler.apply(request, dependencies: dependencies)

        XCTAssertEqual(store.alarms.count, 1)
        XCTAssertEqual(store.alarms[id]?.fireDate, request.fireDate)
        XCTAssertEqual(store.scheduleCount, 2, "再送でも登録し直す (取消 → 登録) が、結果は 1 件のまま")
    }

    func testReschedulingTheSameIDReplacesTheFireDateAndTitle() async throws {
        try await AlarmKitScheduler.apply(scheduleRequest(fireDate: now.addingTimeInterval(600), title: "first"), dependencies: dependencies)
        try await AlarmKitScheduler.apply(scheduleRequest(fireDate: now.addingTimeInterval(1200), title: "second"), dependencies: dependencies)

        XCTAssertEqual(store.alarms.count, 1)
        XCTAssertEqual(store.alarms[id]?.fireDate, now.addingTimeInterval(1200))
        XCTAssertEqual(store.alarms[id]?.title, "second")
        XCTAssertEqual(AlarmTitleStore(userDefaults: userDefaults, lock: noLock).title(id: id), "second")
    }

    /// タイトルの無い登録は、アラーム画面には製品名を出しつつ、アプリの画面用のタイトルを記録しない。
    /// 次に鳴るアラーム・登録済みの一覧は記録が無いと、履歴 (サーバーの title が null) と同じ「タイトルなし」を出す
    func testSchedulingWithoutTitleRecordsNoTitleAndClearsThePreviousOne() async throws {
        try await AlarmKitScheduler.apply(scheduleRequest(fireDate: now.addingTimeInterval(600), title: "first"), dependencies: dependencies)

        try await AlarmKitScheduler.apply(
            AlarmRequest(payload: ["id": id.uuidString, "action": "schedule", "fire_at": ISO8601DateFormatter().string(from: now.addingTimeInterval(1200))])!,
            dependencies: dependencies
        )

        XCTAssertEqual(store.alarms[id]?.title, AlarmKitScheduler.untitledAlertTitle)
        XCTAssertNil(AlarmTitleStore(userDefaults: userDefaults, lock: noLock).title(id: id))
    }

    /// 音の有無は指示のとおりに渡し、同じ id の登録し直しで切り替わる
    func testSilentIsPassedToTheRegistrationAndReplacedByReschedule() async throws {
        try await AlarmKitScheduler.apply(scheduleRequest(fireDate: now.addingTimeInterval(600), silent: true), dependencies: dependencies)
        XCTAssertEqual(store.alarms[id]?.soundFileName, AlarmKitScheduler.silentSoundFileName)

        try await AlarmKitScheduler.apply(scheduleRequest(fireDate: now.addingTimeInterval(600)), dependencies: dependencies)
        XCTAssertEqual(store.alarms[id]?.soundFileName, .some(nil))
    }

    /// ファイル名があればその音、無ければ AlarmKit の標準のアラーム音を渡す
    func testSoundIsTheNamedFileOrTheDefault() {
        XCTAssertEqual(AlarmKitScheduler.sound(fileName: AlarmKitScheduler.silentSoundFileName), .named(AlarmKitScheduler.silentSoundFileName))
        XCTAssertEqual(AlarmKitScheduler.sound(fileName: nil), .default)
    }

    /// push の指示から登録までを通して、無音 → 要求の指定 → トークンの割り当て → アプリの既定 → 標準の順で音を選ぶ
    func testSoundPriorityFromThePayloadToTheRegistration() async throws {
        addTeardownBlock { [directory = sounds.directory] in try? FileManager.default.removeItem(at: directory) }
        for name in ["requested", "token", "default"] {
            // 音の選び方だけを見るため、中身は音声でなくてよい
            let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).caf")
            try Data(name.utf8).write(to: file)
            try sounds.register(name: name, fileURL: file)
        }
        // 既定を選ぶ前に控える。選んだ後は、名前の解決が壊れていても既定の音のファイル名が返り、違いに気づけない
        let files = try ["requested", "token", "default"].reduce(into: [String: String]()) { $0[$1] = try XCTUnwrap(sounds.fileName(requestedName: $1, tokenID: nil)) }
        sounds.setDefaultAlarmSoundName(name: "default")
        sounds.setName(name: "token", tokenID: "t1")
        let payload: [String: Any] = ["id": id.uuidString, "action": "schedule", "fire_at": ISO8601DateFormatter().string(from: now.addingTimeInterval(600))]

        for (extra, expected) in [
            (["silent": true, "sound": "requested", "token_id": "t1"], nil),
            (["sound": "requested", "token_id": "t1"], "requested"),
            (["sound": "missing", "token_id": "t1"], "token"),
            (["token_id": "t1"], "token"),
            (["sound": "missing", "token_id": "t2"], "default"),
            // token_id と sound を送らない版のサーバーからの指示
            ([:], "default"),
        ] as [([String: Any], String?)] {
            try await AlarmKitScheduler.apply(AlarmRequest(payload: payload.merging(extra) { $1 })!, dependencies: dependencies)
            XCTAssertEqual(
                store.alarms[id]?.soundFileName,
                expected.map { files[$0] } ?? AlarmKitScheduler.silentSoundFileName,
                "\(extra)"
            )
        }

        sounds.remove(name: "default")
        try await AlarmKitScheduler.apply(AlarmRequest(payload: payload)!, dependencies: dependencies)
        XCTAssertEqual(store.alarms[id]?.soundFileName, .some(nil))
    }

    /// 無音の音源は、アプリと、push を受けて登録する Notification Service Extension の両方のバンドルにあり、音を 1 つも含まない。
    /// 欠けていると、無音の指定で標準のアラーム音が鳴り得る
    func testSilentSoundFileIsBundledInAppAndExtensionAndHasNoSound() throws {
        for bundle in [
            Bundle.main,
            try XCTUnwrap(Bundle(url: XCTUnwrap(Bundle.main.builtInPlugInsURL).appendingPathComponent("AlarmifyNotificationService.appex"))),
        ] {
            let file = try AVAudioFile(forReading: try XCTUnwrap(bundle.url(forResource: AlarmKitScheduler.silentSoundFileName, withExtension: nil)))
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
            try file.read(into: buffer)
            let samples = UnsafeBufferPointer(start: try XCTUnwrap(buffer.floatChannelData)[0], count: Int(buffer.frameLength))
            XCTAssertFalse(samples.isEmpty)
            XCTAssertTrue(samples.allSatisfy { $0 == 0 })
        }
    }

    func testCancelRemovesTheAlarmAndItsTitle() async throws {
        try await AlarmKitScheduler.apply(scheduleRequest(fireDate: now.addingTimeInterval(600)), dependencies: dependencies)

        try await AlarmKitScheduler.apply(AlarmRequest(payload: ["id": id.uuidString, "action": "cancel"])!, dependencies: dependencies)

        XCTAssertTrue(store.alarms.isEmpty)
        XCTAssertNil(AlarmTitleStore(userDefaults: userDefaults, lock: noLock).title(id: id))
    }

    func testSchedulingCancelsPastAlarmsButKeepsFutureAndAlertingOnes() async throws {
        let past = UUID()
        let alerting = UUID()
        let future = UUID()
        let titles = AlarmTitleStore(userDefaults: userDefaults, lock: noLock)
        store.alarms[past] = FakeAlarmStore.Entry(fireDate: now.addingTimeInterval(-60), title: "past", isAlerting: false)
        store.alarms[alerting] = FakeAlarmStore.Entry(fireDate: now.addingTimeInterval(-60), title: "alerting", isAlerting: true)
        store.alarms[future] = FakeAlarmStore.Entry(fireDate: now.addingTimeInterval(60), title: "future", isAlerting: false)
        titles.save(title: "past", id: past)

        try await AlarmKitScheduler.apply(scheduleRequest(fireDate: now.addingTimeInterval(600)), dependencies: dependencies)

        XCTAssertEqual(Set(store.alarms.keys), [alerting, future, id])
        XCTAssertNil(titles.title(id: past), "整理したアラームのタイトルも消す")
    }

    func testExpiredAlarmIDsIgnoresRelativeAlarms() {
        let relative = UUID()
        store.alarms[relative] = FakeAlarmStore.Entry(fireDate: nil, title: "relative", isAlerting: false)
        store.alarms[id] = FakeAlarmStore.Entry(fireDate: now.addingTimeInterval(-1), title: "past", isAlerting: false)

        let expired = AlarmKitScheduler.expiredAlarmIDs(alarms: Array(store.alarms.map { FakeAlarmStore.Registered(id: $0.key, entry: $0.value) }), now: now)

        XCTAssertEqual(expired, [id])
    }

    func testSchedulingStillWorksWhenTheAlarmListCannotBeRead() async throws {
        store.alarmsError = FakeAlarmStore.Failure.unavailable

        try await AlarmKitScheduler.apply(scheduleRequest(fireDate: now.addingTimeInterval(600)), dependencies: dependencies)

        XCTAssertEqual(store.alarms.count, 1)
    }

    func testApplyEnqueuesAnAppliedReport() async throws {
        try await AlarmKitScheduler.apply(scheduleRequest(fireDate: now.addingTimeInterval(600)), dependencies: dependencies)

        let pending = AlarmApplyReportQueue(userDefaults: userDefaults, lock: noLock).pending
        XCTAssertEqual(pending, [AlarmApplyReport(alarmID: id, action: .schedule, result: .applied, error: nil, occurredAt: now, fireAt: now.addingTimeInterval(600))])
    }

    func testFailedReportTruncatesTheErrorToTheServerLimit() async {
        store.scheduleError = FakeAlarmStore.Failure.tooLongDescription

        try? await AlarmKitScheduler.apply(scheduleRequest(fireDate: now.addingTimeInterval(600)), dependencies: dependencies)

        let pending = AlarmApplyReportQueue(userDefaults: userDefaults, lock: noLock).pending
        XCTAssertEqual(pending.first?.error?.count, AlarmApplyReport.maxErrorLength)
        XCTAssertEqual(pending.first?.error, String(FakeAlarmStore.Failure.tooLongDescription.localizedDescription.prefix(AlarmApplyReport.maxErrorLength)))
    }

    func testApplyEnqueuesAFailedReportAndRethrows() async {
        store.scheduleError = FakeAlarmStore.Failure.limitReached

        do {
            try await AlarmKitScheduler.apply(scheduleRequest(fireDate: now.addingTimeInterval(600)), dependencies: dependencies)
            XCTFail("Expected the scheduling error to be rethrown")
        } catch {
            XCTAssertEqual(error as? FakeAlarmStore.Failure, .limitReached)
        }

        let pending = AlarmApplyReportQueue(userDefaults: userDefaults, lock: noLock).pending
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending.first?.result, .failed)
        XCTAssertEqual(pending.first?.error, FakeAlarmStore.Failure.limitReached.localizedDescription)
        XCTAssertTrue(store.alarms.isEmpty)
    }
}

/// メモリ上の AlarmKit の代わり。登録・取消の呼び出しを記録する
final class FakeAlarmStore: @unchecked Sendable {
    struct Entry: Equatable {
        var fireDate: Date?
        var title: String
        var isAlerting: Bool
        /// 鳴らす音のファイル名。標準の音なら nil
        var soundFileName: String?
    }

    /// `RegisteredAlarm` として整理ロジックへ渡す形
    struct Registered: RegisteredAlarm {
        let id: UUID
        let entry: Entry

        var fixedFireDate: Date? { entry.fireDate }
        var isAlerting: Bool { entry.isAlerting }
    }

    enum Failure: Error, Equatable, LocalizedError {
        case unavailable
        case limitReached
        /// サーバーが受け付ける長さ (500 文字) を超える説明を持つエラー
        case tooLongDescription

        var errorDescription: String? {
            switch self {
            case .unavailable, .limitReached:
                return nil
            case .tooLongDescription:
                return String(repeating: "x", count: AlarmApplyReport.maxErrorLength + 100)
            }
        }
    }

    var alarms: [UUID: Entry] = [:]
    var alarmsError: Failure?
    var scheduleError: Failure?
    /// AlarmKit の件数上限の代わり。登録済みがこの件数に達していると `AlarmManager.AlarmError.maximumLimitReached` を投げる
    var maximumCount: Int?
    private(set) var scheduleCount = 0

    func registeredAlarms() throws -> [any RegisteredAlarm] {
        if let alarmsError { throw alarmsError }
        return alarms.map { Registered(id: $0.key, entry: $0.value) }
    }

    func schedule(id: UUID, fireDate: Date, title: String, soundFileName: String?) async throws {
        scheduleCount += 1
        if let scheduleError { throw scheduleError }
        if let maximumCount, alarms.count >= maximumCount { throw AlarmManager.AlarmError.maximumLimitReached }
        alarms[id] = Entry(fireDate: fireDate, title: title, isAlerting: false, soundFileName: soundFileName)
    }

    func cancel(id: UUID) {
        alarms.removeValue(forKey: id)
    }
}
