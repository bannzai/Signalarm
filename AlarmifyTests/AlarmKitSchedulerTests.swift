import AlarmKit
import AVFoundation
import XCTest
import os
@testable import Alarmify

extension AlarmGenerationStore {
    /// 世代 generation の指示が、アラーム id で最後に反映した指示より古いか
    func isStale(generation: Date, id: UUID) -> Bool {
        latest(id: id.uuidString).map { generation < $0.date } ?? false
    }

    /// 世代だけを見るテストのために、取り消しの指示として記録する
    func record(generation: Date, id: UUID, now: Date) {
        _ = save(record: .cancel(generation: generation, id: id), now: now)
    }
}

extension AlarmGenerationStore.Record {
    /// 世代 generation の取り消しの記録
    static func cancel(generation: Date, id: UUID) -> Self {
        Self(id: id.uuidString, date: generation, action: .cancel, fireDate: nil, title: nil, silent: false, soundName: nil, tokenID: nil)
    }
}

/// `AlarmRequest` → `AlarmKitScheduler.apply` の冪等性と、件数上限対策の整理ロジックのテスト。
/// AlarmKit 本体には触れず、メモリ上の偽の登録先 (`FakeAlarmStore`) に差し替えて検証する
final class AlarmKitSchedulerTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_788_418_800)
    private let id = UUID(uuidString: "3B0E0C6E-9F1B-4C0A-9E7D-1F2A3B4C5D6E")!
    private var store: FakeAlarmStore!
    private var userDefaults: UserDefaults!
    /// 反映した指示の世代の記録。テストごとに空のファイル
    private var generations: AlarmGenerationStore!
    /// テストは 1 プロセスで順に動き、競合する書き手がいないためロックしない
    private let noLock = SharedStoreLock(fileURL: nil)

    override func setUp() {
        super.setUp()
        store = FakeAlarmStore()
        // App Group の実体に書かず、テストごとに空の suite を使う
        let suiteName = "AlarmKitSchedulerTests.\(UUID().uuidString)"
        userDefaults = UserDefaults(suiteName: suiteName)
        userDefaults.removePersistentDomain(forName: suiteName)
        generations = AlarmGenerationStore(
            fileURL: FileManager.default.temporaryDirectory.appending(path: "\(suiteName).json"),
            lock: SharedStoreLock(fileURL: nil)
        )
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
            applyLock: noLock,
            generations: generations,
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

    /// 同じ `id` の、世代つきの登録の指示。世代はサーバーと同じ、ミリ秒までの ISO 8601 で渡す
    private func scheduleRequest(fireDate: Date, generation: String) -> AlarmRequest {
        AlarmRequest(payload: [
            "id": id.uuidString,
            "action": "schedule",
            "fire_at": ISO8601DateFormatter().string(from: fireDate),
            "title": "Deploy finished",
            "generation": generation,
        ])!
    }

    /// 同じ `id` の、世代つきの取り消しの指示
    private func cancelRequest(generation: String) -> AlarmRequest {
        AlarmRequest(payload: ["id": id.uuidString, "action": "cancel", "generation": generation])!
    }

    /// 登録し直しの前の登録が後から届いても、新しい時刻のアラームが残る。1 秒以内 (1 ミリ秒差) に続いた指示でも取り違えず、捨てた指示は報告しない
    func testStaleScheduleDoesNotReplaceTheNewerSchedule() async throws {
        let newer = now.addingTimeInterval(1200)
        try await AlarmKitScheduler.apply(scheduleRequest(fireDate: newer, generation: "2026-09-03T06:00:00.124Z"), dependencies: dependencies)
        try await AlarmKitScheduler.apply(scheduleRequest(fireDate: now.addingTimeInterval(600), generation: "2026-09-03T06:00:00.123Z"), dependencies: dependencies)

        XCTAssertEqual(store.alarms[id]?.fireDate, newer)
        XCTAssertEqual(store.scheduleCount, 1, "古い指示は、登録してから戻すのではなく、一度も登録しない")
        XCTAssertEqual(AlarmApplyReportQueue(userDefaults: userDefaults, lock: noLock).pending.map(\.fireAt), [newer])
    }

    /// 送った順に届いた指示は、1 ミリ秒差でも後の指示を反映する
    func testNewerScheduleReplacesTheOlderSchedule() async throws {
        try await AlarmKitScheduler.apply(scheduleRequest(fireDate: now.addingTimeInterval(600), generation: "2026-09-03T06:00:00.123Z"), dependencies: dependencies)
        try await AlarmKitScheduler.apply(scheduleRequest(fireDate: now.addingTimeInterval(1200), generation: "2026-09-03T06:00:00.124Z"), dependencies: dependencies)

        XCTAssertEqual(store.alarms[id]?.fireDate, now.addingTimeInterval(1200))
    }

    /// 取り消しより古い登録が後から届いても、アラームを登録しない
    func testStaleScheduleAfterCancelIsNotRegistered() async throws {
        try await AlarmKitScheduler.apply(cancelRequest(generation: "2026-09-03T06:00:01.000Z"), dependencies: dependencies)
        try await AlarmKitScheduler.apply(scheduleRequest(fireDate: now.addingTimeInterval(600), generation: "2026-09-03T06:00:00.000Z"), dependencies: dependencies)

        XCTAssertTrue(store.alarms.isEmpty)
        XCTAssertEqual(store.scheduleCount, 0)
    }

    /// 登録より先に届いた取り消しは、未登録の id の取り消しとして失敗し得る。登録済みの一覧も取得できず失敗として扱っても、後から届く古い登録は捨てる
    func testStaleScheduleAfterFailedCancelIsNotRegistered() async throws {
        var failingCancel = dependencies
        failingCancel.cancel = { _ in throw FakeAlarmStore.Failure.unavailable }
        failingCancel.registeredAlarms = { throw FakeAlarmStore.Failure.unavailable }
        do {
            try await AlarmKitScheduler.apply(cancelRequest(generation: "2026-09-03T06:00:01.000Z"), dependencies: failingCancel)
            XCTFail("Expected the cancel error to be rethrown")
        } catch {}

        try await AlarmKitScheduler.apply(scheduleRequest(fireDate: now.addingTimeInterval(600), generation: "2026-09-03T06:00:00.000Z"), dependencies: dependencies)

        XCTAssertTrue(store.alarms.isEmpty)
        XCTAssertEqual(store.scheduleCount, 0)
    }

    /// 同じ世代の指示は送り直しなので反映する (前の反映が失敗していても、送り直しで登録できる)
    func testSameGenerationIsAppliedAgain() async throws {
        let request = scheduleRequest(fireDate: now.addingTimeInterval(600), generation: "2026-09-03T06:00:00.123Z")
        store.scheduleError = .limitReached
        do {
            try await AlarmKitScheduler.apply(request, dependencies: dependencies)
            XCTFail("Expected the scheduling error to be rethrown")
        } catch {}
        store.scheduleError = nil

        try await AlarmKitScheduler.apply(request, dependencies: dependencies)

        XCTAssertEqual(store.alarms[id]?.fireDate, request.fireDate)
    }

    /// 反映できて記録が残った後の、同じ世代の送り直しも、古い指示として捨てずに反映する
    func testSameGenerationIsAppliedAgainAfterItSucceeded() async throws {
        let request = scheduleRequest(fireDate: now.addingTimeInterval(600), generation: "2026-09-03T06:00:00.123Z")
        try await AlarmKitScheduler.apply(request, dependencies: dependencies)
        XCTAssertEqual(generations.latest(id: id.uuidString)?.date, request.generation)

        guard try await AlarmKitScheduler.apply(request, dependencies: dependencies) else {
            return XCTFail("Expected the resent request to be applied")
        }

        XCTAssertEqual(store.scheduleCount, 2)
        XCTAssertEqual(store.alarms[id]?.fireDate, request.fireDate)
    }

    /// 世代の無い指示 (世代を送らないサーバーからの push) は、世代を記録した後でも反映する
    func testRequestWithoutGenerationIsAlwaysApplied() async throws {
        try await AlarmKitScheduler.apply(scheduleRequest(fireDate: now.addingTimeInterval(1200), generation: "2026-09-03T06:00:00.123Z"), dependencies: dependencies)
        try await AlarmKitScheduler.apply(scheduleRequest(fireDate: now.addingTimeInterval(600)), dependencies: dependencies)

        XCTAssertEqual(store.alarms[id]?.fireDate, now.addingTimeInterval(600))
    }

    /// 古い登録が AlarmKit への登録の途中で中断している間に新しい登録が届いても、新しい時刻が残る
    func testNewerScheduleArrivingDuringAnOlderScheduleWins() async throws {
        let store = store!
        let olderEntered = expectation(description: "older schedule entered")
        let olderFireDate = now.addingTimeInterval(600)
        var dependencies = dependencies
        dependencies.applyLock = SharedStoreLock(
            fileURL: FileManager.default.temporaryDirectory.appending(path: "AlarmKitSchedulerTests.\(UUID().uuidString).lock")
        )
        dependencies.schedule = { id, fireDate, title, soundFileName in
            if fireDate == olderFireDate {
                olderEntered.fulfill()
                // 新しい登録が、この登録の途中に届いてロックを待ち始めるまでの、テストの待ち時間
                try await Task.sleep(for: .milliseconds(300))
            }
            try await store.schedule(id: id, fireDate: fireDate, title: title, soundFileName: soundFileName)
        }

        let olderTask = Task { [dependencies, older = scheduleRequest(fireDate: olderFireDate, generation: "2026-09-03T06:00:00.123Z")] in
            try await AlarmKitScheduler.apply(older, dependencies: dependencies)
        }
        await fulfillment(of: [olderEntered], timeout: 2)
        try await AlarmKitScheduler.apply(scheduleRequest(fireDate: now.addingTimeInterval(1200), generation: "2026-09-03T06:00:00.124Z"), dependencies: dependencies)
        _ = try await olderTask.value

        XCTAssertEqual(store.alarms[id]?.fireDate, now.addingTimeInterval(1200))
    }

    /// 前の登録がロックを持ったまま待つ上限を超え、新しい登録がロックなしで反映を終えた後に登録されても、新しい時刻に戻る
    func testNewerScheduleWinsEvenIfTheOlderScheduleOutlastsTheLockTimeout() async throws {
        let store = store!
        let olderEntered = expectation(description: "older schedule entered")
        let isNewerScheduled = OSAllocatedUnfairLock(initialState: false)
        let olderFireDate = now.addingTimeInterval(600)
        let newerFireDate = now.addingTimeInterval(1200)
        var dependencies = dependencies
        dependencies.applyLock = SharedStoreLock(
            fileURL: FileManager.default.temporaryDirectory.appending(path: "AlarmKitSchedulerTests.\(UUID().uuidString).lock"),
            // 新しい登録がロックを待ちきれなくなるまでの、テストの待ち時間
            suspensionTimeout: .milliseconds(500)
        )
        dependencies.schedule = { id, fireDate, title, soundFileName in
            if fireDate == olderFireDate {
                olderEntered.fulfill()
                while !isNewerScheduled.withLock({ $0 }) {
                    try await Task.sleep(for: .milliseconds(10))
                }
            }
            try await store.schedule(id: id, fireDate: fireDate, title: title, soundFileName: soundFileName)
            if fireDate == newerFireDate {
                isNewerScheduled.withLock { $0 = true }
            }
        }

        let olderTask = Task { [dependencies, older = scheduleRequest(fireDate: olderFireDate, generation: "2026-09-03T06:00:00.123Z")] in
            try await AlarmKitScheduler.apply(older, dependencies: dependencies)
        }
        await fulfillment(of: [olderEntered], timeout: 2)
        try await AlarmKitScheduler.apply(scheduleRequest(fireDate: newerFireDate, generation: "2026-09-03T06:00:00.124Z"), dependencies: dependencies)
        let isOlderApplied = try await olderTask.value

        XCTAssertFalse(isOlderApplied)
        XCTAssertEqual(store.alarms[id]?.fireDate, newerFireDate)
        XCTAssertEqual(store.scheduleCount, 3, "新しい登録 (ロックなし) → 前の登録 → 新しい登録へ戻す")
    }

    /// 新しい登録がロックを持ったまま待つ上限を超えても、待ちきれなくなった古い登録は反映されない
    func testOlderScheduleIsDiscardedEvenIfTheNewerScheduleOutlastsTheLockTimeout() async throws {
        let store = store!
        let newerEntered = expectation(description: "newer schedule entered")
        let isOlderFinished = OSAllocatedUnfairLock(initialState: false)
        let newerFireDate = now.addingTimeInterval(1200)
        var dependencies = dependencies
        dependencies.applyLock = SharedStoreLock(
            fileURL: FileManager.default.temporaryDirectory.appending(path: "AlarmKitSchedulerTests.\(UUID().uuidString).lock"),
            // 古い登録がロックを待ちきれなくなるまでの、テストの待ち時間
            suspensionTimeout: .milliseconds(200)
        )
        dependencies.schedule = { id, fireDate, title, soundFileName in
            if fireDate == newerFireDate {
                newerEntered.fulfill()
                while !isOlderFinished.withLock({ $0 }) {
                    try await Task.sleep(for: .milliseconds(10))
                }
            }
            try await store.schedule(id: id, fireDate: fireDate, title: title, soundFileName: soundFileName)
        }

        let newerTask = Task { [dependencies, newer = scheduleRequest(fireDate: newerFireDate, generation: "2026-09-03T06:00:00.124Z")] in
            try await AlarmKitScheduler.apply(newer, dependencies: dependencies)
        }
        await fulfillment(of: [newerEntered], timeout: 2)
        let isOlderApplied = try await AlarmKitScheduler.apply(
            scheduleRequest(fireDate: now.addingTimeInterval(600), generation: "2026-09-03T06:00:00.123Z"),
            dependencies: dependencies
        )
        isOlderFinished.withLock { $0 = true }
        _ = try await newerTask.value

        XCTAssertFalse(isOlderApplied)
        XCTAssertEqual(store.alarms[id]?.fireDate, newerFireDate)
        XCTAssertEqual(store.scheduleCount, 1)
    }

    /// 同じ `id` の、古い登録 (10 分後) を反映している間に operation を割り込ませる依存。
    /// 割り込みは古い登録が AlarmKit に届く直前に 1 回だけ起き、その後に古い登録が終わる
    private func dependenciesInterruptingOlderSchedule(operation: @escaping @Sendable (AlarmSchedulerDependencies) async throws -> Void) -> AlarmSchedulerDependencies {
        let base = dependencies
        let olderFireDate = now.addingTimeInterval(600)
        var dependencies = base
        dependencies.schedule = { id, fireDate, title, soundFileName in
            if fireDate == olderFireDate {
                try await operation(base)
            }
            try await base.schedule(id, fireDate, title, soundFileName)
        }
        return dependencies
    }

    /// 古い登録の途中で新しい登録が終わっていたら、日時・タイトル・音の有無を新しい登録へ戻し、古い登録は報告しない
    func testOlderScheduleFinishingLastIsReplacedWithTheNewerSchedule() async throws {
        let newer = AlarmRequest(payload: [
            "id": id.uuidString,
            "action": "schedule",
            "fire_at": ISO8601DateFormatter().string(from: now.addingTimeInterval(1200)),
            "title": "Newer",
            "silent": true,
            "generation": "2026-09-03T06:00:00.124Z",
        ])!
        let isApplied = try await AlarmKitScheduler.apply(
            scheduleRequest(fireDate: now.addingTimeInterval(600), generation: "2026-09-03T06:00:00.123Z"),
            dependencies: dependenciesInterruptingOlderSchedule { try await AlarmKitScheduler.apply(newer, dependencies: $0) }
        )

        XCTAssertFalse(isApplied)
        XCTAssertEqual(store.alarms, [id: .init(fireDate: now.addingTimeInterval(1200), title: "Newer", isAlerting: false, soundFileName: AlarmKitScheduler.silentSoundFileName)])
        XCTAssertEqual(AlarmApplyReportQueue(userDefaults: userDefaults, lock: noLock).pending.map(\.fireAt), [now.addingTimeInterval(1200)])
    }

    /// 古い登録の途中で新しい登録が終わっていたら、要求が指定した音と、トークンに割り当てた音も新しい登録のものへ戻す
    func testOlderScheduleFinishingLastIsReplacedWithTheNewerSound() async throws {
        addTeardownBlock { [directory = sounds.directory] in try? FileManager.default.removeItem(at: directory) }
        for name in ["requested", "token"] {
            // 音の選び方だけを見るため、中身は音声でなくてよい
            let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).caf")
            try Data(name.utf8).write(to: file)
            try sounds.register(name: name, fileURL: file)
        }
        sounds.setName(name: "token", tokenID: "t1")

        for (second, sound, expected) in [(0, "requested", "requested"), (1, "missing", "token")] {
            let newer = AlarmRequest(payload: [
                "id": id.uuidString,
                "action": "schedule",
                "fire_at": ISO8601DateFormatter().string(from: now.addingTimeInterval(1200)),
                "sound": sound,
                "token_id": "t1",
                "generation": "2026-09-03T06:00:0\(second).124Z",
            ])!
            let isApplied = try await AlarmKitScheduler.apply(
                scheduleRequest(fireDate: now.addingTimeInterval(600), generation: "2026-09-03T06:00:0\(second).123Z"),
                dependencies: dependenciesInterruptingOlderSchedule { try await AlarmKitScheduler.apply(newer, dependencies: $0) }
            )

            XCTAssertFalse(isApplied)
            XCTAssertEqual(store.alarms[id]?.fireDate, now.addingTimeInterval(1200))
            XCTAssertEqual(store.alarms[id]?.soundFileName, try XCTUnwrap(sounds.fileName(requestedName: expected, tokenID: nil)))
        }
    }

    /// 古い登録の途中で取り消しが終わっていたら、登録したアラームを消す
    func testOlderScheduleFinishingAfterACancelIsRemoved() async throws {
        let cancel = cancelRequest(generation: "2026-09-03T06:00:00.124Z")
        let isApplied = try await AlarmKitScheduler.apply(
            scheduleRequest(fireDate: now.addingTimeInterval(600), generation: "2026-09-03T06:00:00.123Z"),
            dependencies: dependenciesInterruptingOlderSchedule { try await AlarmKitScheduler.apply(cancel, dependencies: $0) }
        )

        XCTAssertFalse(isApplied)
        XCTAssertTrue(store.alarms.isEmpty)
        XCTAssertEqual(AlarmApplyReportQueue(userDefaults: userDefaults, lock: noLock).pending.map(\.action), [.cancel])
    }

    /// 後から終わった古い登録を、先に適用できた取り消しへ戻せずにアラームが残ったら、取り消しの報告を失敗に置き換える
    func testCancelFailureIsReportedWhenTheOlderScheduleCannotBeRemoved() async throws {
        let cancel = cancelRequest(generation: "2026-09-03T06:00:00.124Z")
        var dependencies = dependenciesInterruptingOlderSchedule { try await AlarmKitScheduler.apply(cancel, dependencies: $0) }
        dependencies.cancel = { _ in throw FakeAlarmStore.Failure.unavailable }
        try await AlarmKitScheduler.apply(scheduleRequest(fireDate: now.addingTimeInterval(600), generation: "2026-09-03T06:00:00.123Z"), dependencies: dependencies)

        XCTAssertEqual(store.alarms[id]?.fireDate, now.addingTimeInterval(600))
        let pending = AlarmApplyReportQueue(userDefaults: userDefaults, lock: noLock).pending
        XCTAssertEqual(pending.map(\.action), [.cancel])
        XCTAssertEqual(pending.map(\.result), [.failed])
    }

    /// 古い登録が、途中で終わった新しい登録のアラームを消してから失敗しても、新しい登録へ戻し、古い登録の失敗は報告しない
    func testNewerScheduleIsRestoredAfterTheOlderScheduleFails() async throws {
        let store = store!
        let newer = scheduleRequest(fireDate: now.addingTimeInterval(1200), generation: "2026-09-03T06:00:00.124Z")
        let isApplied = try await AlarmKitScheduler.apply(
            scheduleRequest(fireDate: now.addingTimeInterval(600), generation: "2026-09-03T06:00:00.123Z"),
            dependencies: dependenciesInterruptingOlderSchedule {
                try await AlarmKitScheduler.apply(newer, dependencies: $0)
                store.cancel(id: newer.id)
                throw FakeAlarmStore.Failure.unavailable
            }
        )

        XCTAssertFalse(isApplied)
        XCTAssertEqual(store.alarms[id]?.fireDate, now.addingTimeInterval(1200))
        XCTAssertEqual(AlarmApplyReportQueue(userDefaults: userDefaults, lock: noLock).pending.map(\.result), [.applied])
    }

    /// 新しい登録へ戻せなかったら、新しい登録の失敗として報告する
    func testFailureToRestoreTheNewerScheduleIsReported() async throws {
        let store = store!
        let newer = scheduleRequest(fireDate: now.addingTimeInterval(1200), generation: "2026-09-03T06:00:00.124Z")
        let isApplied = try await AlarmKitScheduler.apply(
            scheduleRequest(fireDate: now.addingTimeInterval(600), generation: "2026-09-03T06:00:00.123Z"),
            dependencies: dependenciesInterruptingOlderSchedule {
                try await AlarmKitScheduler.apply(newer, dependencies: $0)
                store.scheduleError = .limitReached
            }
        )

        XCTAssertFalse(isApplied)
        let pending = AlarmApplyReportQueue(userDefaults: userDefaults, lock: noLock).pending
        XCTAssertEqual(pending.map(\.result), [.failed])
        XCTAssertEqual(pending.map(\.fireAt), [now.addingTimeInterval(1200)])
    }

    /// 取り消しの途中で新しい登録が終わっていたら、消した後に新しい登録へ戻す。push の取り消しとアプリでの取り消しの確定のどちらでも同じ
    func testNewerScheduleIsRestoredAfterAnOlderCancel() async throws {
        let generation = try XCTUnwrap(cancelRequest(generation: "2026-09-03T06:00:00.123Z").generation)
        let newer = AlarmGenerationStore.Record(
            id: id.uuidString,
            date: generation.addingTimeInterval(1),
            action: .schedule,
            fireDate: now.addingTimeInterval(1200),
            title: "Newer",
            silent: false,
            soundName: nil,
            tokenID: nil
        )
        let generations = generations!
        let store = store!
        let now = now
        var dependencies = dependencies
        dependencies.cancel = { id in
            _ = generations.save(record: newer, now: now)
            store.cancel(id: id)
        }

        let isApplied = try await AlarmKitScheduler.apply(cancelRequest(generation: "2026-09-03T06:00:00.123Z"), dependencies: dependencies)
        XCTAssertFalse(isApplied)
        XCTAssertEqual(store.alarms[id]?.fireDate, now.addingTimeInterval(1200))

        generations.revert(record: newer, previous: nil, isRegistered: { false })
        store.alarms = [:]
        await AlarmKitScheduler.confirmAppCancel(id: id, generation: generation, dependencies: dependencies)
        XCTAssertEqual(store.alarms[id]?.fireDate, now.addingTimeInterval(1200))
    }

    /// 取り消しのエラーは、消すアラームが登録済みの一覧に無ければ適用できたと報告し、残っていれば失敗として投げて報告する
    func testCancelFailureIsReportedOnlyWhenTheAlarmRemains() async throws {
        var failingCancel = dependencies
        failingCancel.cancel = { _ in throw FakeAlarmStore.Failure.unavailable }
        try await AlarmKitScheduler.apply(cancelRequest(generation: "2026-09-03T06:00:00.123Z"), dependencies: failingCancel)
        XCTAssertEqual(AlarmApplyReportQueue(userDefaults: userDefaults, lock: noLock).pending.map(\.result), [.applied])

        store.alarms[id] = .init(fireDate: now.addingTimeInterval(600), title: "Deploy finished", isAlerting: false)
        do {
            try await AlarmKitScheduler.apply(cancelRequest(generation: "2026-09-03T06:00:00.124Z"), dependencies: failingCancel)
            XCTFail("Expected the cancel error to be rethrown")
        } catch {}
        XCTAssertEqual(AlarmApplyReportQueue(userDefaults: userDefaults, lock: noLock).pending.map(\.result), [.failed])
    }

    /// 重なった別の反映が同じ日時で登録し終えていれば、登録のエラーを失敗として扱わない
    func testScheduleFailureIsIgnoredWhenTheSameAlarmIsAlreadyRegistered() async throws {
        let base = dependencies
        var dependencies = base
        dependencies.schedule = { id, fireDate, title, soundFileName in
            try await base.schedule(id, fireDate, title, soundFileName)
            throw FakeAlarmStore.Failure.unavailable
        }

        let isApplied = try await AlarmKitScheduler.apply(scheduleRequest(fireDate: now.addingTimeInterval(600), generation: "2026-09-03T06:00:00.123Z"), dependencies: dependencies)

        XCTAssertTrue(isApplied)
        XCTAssertEqual(AlarmApplyReportQueue(userDefaults: userDefaults, lock: noLock).pending.map(\.result), [.applied])
    }

    /// 世代の無い登録は、重なった別の登録の内容から戻せないため、同じ日時で登録済みでも、登録のエラーを失敗として投げて報告する
    func testScheduleFailureWithoutGenerationIsReportedWhenAnotherAlarmIsRegistered() async throws {
        let base = dependencies
        var dependencies = base
        dependencies.schedule = { id, fireDate, title, _ in
            // 重なった、音を鳴らす別の登録が先に終わった形
            try await base.schedule(id, fireDate, title, nil)
            throw FakeAlarmStore.Failure.unavailable
        }

        do {
            try await AlarmKitScheduler.apply(scheduleRequest(fireDate: now.addingTimeInterval(600), silent: true), dependencies: dependencies)
            XCTFail("Expected the schedule error to be rethrown")
        } catch {}

        XCTAssertEqual(AlarmApplyReportQueue(userDefaults: userDefaults, lock: noLock).pending.map(\.result), [.failed])
    }

    /// 登録に失敗した後、記録を戻す前に、重なった同じ指示の送り直しが登録を終えたら、記録を戻さず、遅れて届いた古い取り消しを捨てる
    func testFailedScheduleDoesNotRevertTheRecordOfAnOverlappingResendThatSucceeded() async throws {
        let store = store!
        let id = id
        let fireDate = now.addingTimeInterval(600)
        let isResendPending = OSAllocatedUnfairLock(initialState: false)
        var overlapped = dependencies
        overlapped.schedule = { _, _, _, _ in
            isResendPending.withLock { $0 = true }
            throw FakeAlarmStore.Failure.unavailable
        }
        overlapped.registeredAlarms = {
            let alarms = try store.registeredAlarms()
            // 登録のエラーの後に一覧を読んだ直後に、送り直しの登録が終わった形
            if isResendPending.withLock({ isPending in defer { isPending = false }; return isPending }) {
                store.alarms[id] = .init(fireDate: fireDate, title: "Deploy finished", isAlerting: false)
            }
            return alarms
        }
        do {
            try await AlarmKitScheduler.apply(scheduleRequest(fireDate: fireDate, generation: "2026-09-03T06:00:00.124Z"), dependencies: overlapped)
            XCTFail("Expected the schedule error to be rethrown")
        } catch {}

        try await AlarmKitScheduler.apply(cancelRequest(generation: "2026-09-03T06:00:00.123Z"), dependencies: dependencies)

        XCTAssertEqual(store.alarms[id]?.fireDate, fireDate)
    }

    /// 前の登録を取り消せずに残っている時は、同じ日時でも、登録のエラーを失敗として投げる (音の有無などの変更は反映されていないため)
    func testScheduleFailureIsReportedWhenThePreviousAlarmRemains() async throws {
        try await AlarmKitScheduler.apply(scheduleRequest(fireDate: now.addingTimeInterval(600), generation: "2026-09-03T06:00:00.123Z"), dependencies: dependencies)
        store.scheduleError = .unavailable
        var dependencies = dependencies
        dependencies.cancel = { _ in throw FakeAlarmStore.Failure.unavailable }

        do {
            try await AlarmKitScheduler.apply(scheduleRequest(fireDate: now.addingTimeInterval(600), generation: "2026-09-03T06:00:00.124Z"), dependencies: dependencies)
            XCTFail("Expected the schedule error to be rethrown")
        } catch {}

        XCTAssertEqual(AlarmApplyReportQueue(userDefaults: userDefaults, lock: noLock).pending.map(\.result), [.failed])
    }

    /// 登録に失敗した時に残っているのが、同じ id の違う日時のアラームと、同じ日時の別の id のアラームだけなら、失敗した指示は登録されていないため、記録を前の指示へ戻す
    func testFailedScheduleRevertsTheRecordWhenOnlyDifferentAlarmsAreRegistered() async throws {
        let previous = scheduleRequest(fireDate: now.addingTimeInterval(600), generation: "2026-09-03T06:00:00.123Z")
        let failed = scheduleRequest(fireDate: now.addingTimeInterval(1200), generation: "2026-09-03T06:00:00.125Z")
        try await AlarmKitScheduler.apply(previous, dependencies: dependencies)
        store.alarms[UUID()] = .init(fireDate: failed.fireDate, title: "Another alarm", isAlerting: false)
        store.scheduleError = .unavailable
        var failingCancel = dependencies
        failingCancel.cancel = { _ in throw FakeAlarmStore.Failure.unavailable }

        do {
            try await AlarmKitScheduler.apply(failed, dependencies: failingCancel)
            XCTFail("Expected the schedule error to be rethrown")
        } catch {}

        XCTAssertEqual(store.alarms[id]?.fireDate, previous.fireDate)
        XCTAssertEqual(generations.latest(id: id.uuidString)?.date, previous.generation)
    }

    /// 新しい登録が、重なった古い登録の途中で失敗しても、古い登録の側が新しい登録を反映できたら、その指示を記録し、適用できたと報告する
    func testNewerScheduleThatFailedIsRecordedWhenTheOlderScheduleRestoresIt() async throws {
        let store = store!
        let generations = generations!
        let newer = scheduleRequest(fireDate: now.addingTimeInterval(1200), generation: "2026-09-03T06:00:00.124Z")
        let previous = AlarmGenerationStore.Record.cancel(generation: Date(timeIntervalSince1970: 0), id: id)
        let isRestoring = OSAllocatedUnfairLock(initialState: false)
        var dependencies = dependenciesInterruptingOlderSchedule {
            _ = generations.save(record: .init(id: newer.id.uuidString, date: newer.generation!, action: .schedule, fireDate: newer.fireDate, title: newer.title, silent: newer.silent, soundName: newer.soundName, tokenID: newer.tokenID), now: $0.now())
            isRestoring.withLock { $0 = true }
        }
        let schedule = dependencies.schedule
        dependencies.schedule = { id, fireDate, title, soundFileName in
            try await schedule(id, fireDate, title, soundFileName)
            if isRestoring.withLock({ $0 }), fireDate == newer.fireDate {
                // 新しい登録を受けた側の失敗の処理が、ここで記録を戻す
                generations.revert(record: generations.latest(id: id.uuidString)!, previous: previous, isRegistered: { false })
            }
        }

        try await AlarmKitScheduler.apply(scheduleRequest(fireDate: now.addingTimeInterval(600), generation: "2026-09-03T06:00:00.123Z"), dependencies: dependencies)

        XCTAssertEqual(store.alarms[id]?.fireDate, newer.fireDate)
        XCTAssertEqual(generations.latest(id: id.uuidString)?.date, newer.generation)
        let pending = AlarmApplyReportQueue(userDefaults: userDefaults, lock: noLock).pending
        XCTAssertEqual(pending.map(\.result), [.applied])
        XCTAssertEqual(pending.map(\.fireAt), [newer.fireDate])
    }

    /// 古い登録を新しい登録へ戻している間に、さらに新しい登録が終わっても、最後の登録の状態になる
    func testNewestScheduleWinsWhenItArrivesWhileRestoring() async throws {
        let newer = scheduleRequest(fireDate: now.addingTimeInterval(1200), generation: "2026-09-03T06:00:00.124Z")
        let newest = scheduleRequest(fireDate: now.addingTimeInterval(1800), generation: "2026-09-03T06:00:00.125Z")
        let base = dependencies
        let isRestoring = OSAllocatedUnfairLock(initialState: false)
        var dependencies = dependenciesInterruptingOlderSchedule {
            try await AlarmKitScheduler.apply(newer, dependencies: $0)
            isRestoring.withLock { $0 = true }
        }
        let schedule = dependencies.schedule
        dependencies.schedule = { id, fireDate, title, soundFileName in
            if fireDate == newer.fireDate, isRestoring.withLock({ $0 }) {
                try await AlarmKitScheduler.apply(newest, dependencies: base)
            }
            try await schedule(id, fireDate, title, soundFileName)
        }

        try await AlarmKitScheduler.apply(scheduleRequest(fireDate: now.addingTimeInterval(600), generation: "2026-09-03T06:00:00.123Z"), dependencies: dependencies)

        XCTAssertEqual(store.alarms[id]?.fireDate, newest.fireDate)
    }

    /// 同じ指示の送り直しが重なって失敗し、記録を戻していても、反映できた側が記録し直す
    func testAppliedScheduleIsRecordedEvenIfAnOverlappingResendRevertedIt() async throws {
        let generations = generations!
        let request = scheduleRequest(fireDate: now.addingTimeInterval(600), generation: "2026-09-03T06:00:00.123Z")
        try await AlarmKitScheduler.apply(request, dependencies: dependenciesInterruptingOlderSchedule { _ in
            generations.revert(record: generations.latest(id: request.id.uuidString)!, previous: nil, isRegistered: { false })
        })

        XCTAssertEqual(generations.latest(id: id.uuidString)?.date, request.generation)
    }

    /// 反映できなかった指示は前の記録へ戻し、別の指示が書き換えた後の記録と、同じ世代の別の id の記録は変えない
    func testRevertRestoresThePreviousRecordUnlessItWasReplaced() {
        let generations = generations!
        let previous = AlarmGenerationStore.Record.cancel(generation: now, id: id)
        let failed = AlarmGenerationStore.Record.cancel(generation: now.addingTimeInterval(2), id: id)
        let other = AlarmGenerationStore.Record.cancel(generation: failed.date, id: UUID())
        XCTAssertNil(generations.save(record: previous, now: now))
        XCTAssertNil(generations.save(record: other, now: now))
        XCTAssertEqual(generations.save(record: failed, now: now), previous)

        generations.revert(record: failed, previous: previous, isRegistered: { false })
        XCTAssertEqual(generations.latest(id: previous.id), previous)
        XCTAssertEqual(generations.latest(id: other.id), other)

        let replaced = AlarmGenerationStore.Record.cancel(generation: now.addingTimeInterval(3), id: id)
        _ = generations.save(record: replaced, now: now)
        generations.revert(record: failed, previous: previous, isRegistered: { false })
        XCTAssertEqual(generations.latest(id: previous.id), replaced)
    }

    /// 登録に失敗した指示は反映していないため、それより古い登録が後から届いたら反映する
    func testScheduleOlderThanAFailedScheduleIsApplied() async throws {
        store.scheduleError = .limitReached
        do {
            try await AlarmKitScheduler.apply(scheduleRequest(fireDate: now.addingTimeInterval(1200), generation: "2026-09-03T06:00:00.124Z"), dependencies: dependencies)
            XCTFail("Expected the schedule error to be rethrown")
        } catch {}
        store.scheduleError = nil

        try await AlarmKitScheduler.apply(scheduleRequest(fireDate: now.addingTimeInterval(600), generation: "2026-09-03T06:00:00.123Z"), dependencies: dependencies)

        XCTAssertEqual(store.alarms[id]?.fireDate, now.addingTimeInterval(600))
    }

    /// 世代は id ごとに比べ、ほかの id を記録しても残る
    func testGenerationsAreComparedPerID() {
        let generations = generations!
        let other = UUID()
        generations.record(generation: now, id: id, now: now)
        XCTAssertTrue(generations.isStale(generation: now.addingTimeInterval(-1), id: id))
        XCTAssertFalse(generations.isStale(generation: now, id: id))
        XCTAssertFalse(generations.isStale(generation: now.addingTimeInterval(-1), id: other))

        generations.record(generation: now, id: other, now: now)
        XCTAssertTrue(generations.isStale(generation: now.addingTimeInterval(-1), id: id))
    }

    /// 古い世代を後から記録しても、新しい世代の記録を戻さない
    func testRecordingAnOlderGenerationKeepsTheNewerOne() {
        let generations = generations!
        generations.record(generation: now, id: id, now: now)
        generations.record(generation: now.addingTimeInterval(-2), id: id, now: now)

        XCTAssertTrue(generations.isStale(generation: now.addingTimeInterval(-1), id: id))
    }

    /// 記録は保持期間の直前まで残り、保持期間ちょうどになると次の記録の時に消える
    func testGenerationsAreForgottenAtTheRetention() {
        let generations = generations!
        generations.record(generation: now, id: id, now: now)

        let beforeRetention = now.addingTimeInterval(AlarmGenerationStore.retention - 1)
        generations.record(generation: beforeRetention, id: UUID(), now: beforeRetention)
        XCTAssertTrue(generations.isStale(generation: now.addingTimeInterval(-1), id: id))

        let atRetention = now.addingTimeInterval(AlarmGenerationStore.retention)
        generations.record(generation: atRetention, id: UUID(), now: atRetention)
        XCTAssertFalse(generations.isStale(generation: now.addingTimeInterval(-1), id: id))
    }

    /// アプリで取り消した端末には取り消しの push が届かない。サーバーの応答を待つ間に届いた古い登録は消し、その後に届いた古い登録は捨てる。
    /// 消したことは、古い登録の報告より後に報告する
    func testStaleScheduleAroundAppCancelIsNotRegistered() async throws {
        let stale = scheduleRequest(fireDate: now.addingTimeInterval(600), generation: "2026-09-03T06:00:00.123Z")
        try await AlarmKitScheduler.apply(stale, dependencies: dependencies)
        await AlarmKitScheduler.confirmAppCancel(id: id, generation: try XCTUnwrap(cancelRequest(generation: "2026-09-03T06:00:00.124Z").generation), dependencies: dependencies)
        XCTAssertTrue(store.alarms.isEmpty)
        let pending = AlarmApplyReportQueue(userDefaults: userDefaults, lock: noLock).pending
        XCTAssertEqual(pending.map(\.action), [.schedule, .cancel])
        XCTAssertEqual(pending.map(\.result), [.applied, .applied])

        try await AlarmKitScheduler.apply(stale, dependencies: dependencies)
        XCTAssertTrue(store.alarms.isEmpty)
        XCTAssertEqual(store.scheduleCount, 1, "取り消しの後に届いた古い登録は、一度も登録しない")
    }

    /// アプリでの取り消しを確定した時に、割り込んだ登録のアラームを消せずに残っていれば、取り消しの失敗を報告する
    func testAppCancelReportsFailureWhenTheAlarmRemains() async throws {
        store.alarms[id] = .init(fireDate: now.addingTimeInterval(600), title: "Deploy finished", isAlerting: false)
        var failingCancel = dependencies
        failingCancel.cancel = { _ in throw FakeAlarmStore.Failure.unavailable }
        await AlarmKitScheduler.confirmAppCancel(id: id, generation: now, dependencies: failingCancel)

        let pending = AlarmApplyReportQueue(userDefaults: userDefaults, lock: noLock).pending
        XCTAssertEqual(pending.map(\.action), [.cancel])
        XCTAssertEqual(pending.map(\.result), [.failed])
    }

    /// 取り消しの失敗でアラームが残った後に、同じ世代の取り消しの確定をもう一度受けたら、古い指示として捨てずに消す
    func testAppCancelWithTheSameGenerationIsAppliedAgain() async throws {
        store.alarms[id] = .init(fireDate: now.addingTimeInterval(600), title: "Deploy finished", isAlerting: false)
        var failingCancel = dependencies
        failingCancel.cancel = { _ in throw FakeAlarmStore.Failure.unavailable }
        await AlarmKitScheduler.confirmAppCancel(id: id, generation: now, dependencies: failingCancel)
        XCTAssertEqual(store.alarms[id]?.fireDate, now.addingTimeInterval(600))
        XCTAssertEqual(generations.latest(id: id.uuidString)?.date, now)

        await AlarmKitScheduler.confirmAppCancel(id: id, generation: now, dependencies: dependencies)

        XCTAssertTrue(store.alarms.isEmpty)
    }

    /// アプリでの取り消しの後に登録し直した指示が先に届いていれば、遅れた取り消しの応答で消さない
    func testAppCancelDoesNotRemoveTheNewerSchedule() async throws {
        try await AlarmKitScheduler.apply(scheduleRequest(fireDate: now.addingTimeInterval(600), generation: "2026-09-03T06:00:00.125Z"), dependencies: dependencies)
        await AlarmKitScheduler.confirmAppCancel(id: id, generation: try XCTUnwrap(cancelRequest(generation: "2026-09-03T06:00:00.124Z").generation), dependencies: dependencies)

        XCTAssertEqual(store.alarms[id]?.fireDate, now.addingTimeInterval(600))
    }

    /// 記録のファイルの中身が壊れていれば作り直し、その後は新旧を比べられる
    func testCorruptedGenerationsAreRebuilt() throws {
        let generations = generations!
        try Data("broken".utf8).write(to: XCTUnwrap(generations.fileURL))

        XCTAssertFalse(generations.isStale(generation: now, id: id))
        generations.record(generation: now, id: id, now: now)
        XCTAssertTrue(generations.isStale(generation: now.addingTimeInterval(-1), id: id))
    }

    /// 記録の置き場が無い構成では、どの指示も古いと見なさない
    func testGenerationsWithoutAFileAcceptEverything() {
        let generations = AlarmGenerationStore(fileURL: nil, lock: noLock)
        generations.record(generation: now, id: id, now: now)
        XCTAssertFalse(generations.isStale(generation: now.addingTimeInterval(-1), id: id))
    }

    /// 記録のファイルが一時的に読めない間は指示を古いと見なさず、読めるようになった後は、読めなくなる前の記録と比べる
    func testUnreadableGenerationsAreAcceptedWithoutLosingTheRecord() throws {
        let generations = generations!
        let path = try XCTUnwrap(generations.fileURL).path(percentEncoded: false)
        generations.record(generation: now, id: id, now: now)

        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
        XCTAssertFalse(generations.isStale(generation: now.addingTimeInterval(-1), id: id))
        generations.record(generation: now, id: UUID(), now: now)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)

        XCTAssertTrue(generations.isStale(generation: now.addingTimeInterval(-1), id: id))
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
