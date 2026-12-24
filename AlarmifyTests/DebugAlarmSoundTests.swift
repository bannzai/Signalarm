import ActivityKit
import AVFoundation
import XCTest
@testable import Alarmify

/// 開発者メニューの音の確認 (`DebugAlarmSound`) が使う音源と、アラームの登録のテスト。
/// ファイルが欠けている・中身が入れ替わっていると、実機で聞いた結果を AlarmKit の挙動と取り違えるため、バンドルの実物を確かめる
final class DebugAlarmSoundTests: XCTestCase {
    /// テスト対象が読む現在時刻。発火時刻の期待値を実行時刻に左右されず書けるよう固定する。値は他のテスト (`AlarmKitSchedulerTests` 等) と揃えただけで意味は無い
    private let now = Date(timeIntervalSince1970: 1_788_418_800)

    /// 音源の標本値を 1 秒ごとの区間に分けて返す。最後の区間は 1 秒に満たないことがある
    private func samplesPerSecond(sound: DebugAlarmSound) throws -> [[Float]] {
        let file = try AVAudioFile(forReading: try XCTUnwrap(Bundle.main.url(forResource: sound.rawValue, withExtension: nil)))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let channel = try XCTUnwrap(buffer.floatChannelData)[0]
        let sampleRate = Int(file.processingFormat.sampleRate)
        return stride(from: 0, to: Int(buffer.frameLength), by: sampleRate).map { start in
            (start..<min(start + sampleRate, Int(buffer.frameLength))).map { channel[$0] }
        }
    }

    /// メモリ上の `store` に登録する依存を返す
    private func dependencies(store: FakeAlarmStore) throws -> AlarmSchedulerDependencies {
        let now = now
        return AlarmSchedulerDependencies(
            registeredAlarms: { try store.registeredAlarms() },
            schedule: { id, fireDate, title in try await store.schedule(id: id, fireDate: fireDate, title: title) },
            cancel: { id in store.cancel(id: id) },
            userDefaults: try XCTUnwrap(UserDefaults(suiteName: "DebugAlarmSoundTests.\(UUID().uuidString)")),
            storeLock: SharedStoreLock(fileURL: nil),
            now: { now }
        )
    }

    /// 無音の音源は、ちょうど 5 秒で、音を 1 つも含まない
    func testSilentSoundIsFiveSecondsOfSilence() throws {
        let seconds = try samplesPerSecond(sound: .silent)
        XCTAssertEqual(seconds.count, 5)
        XCTAssertEqual(seconds.last?.count, seconds.first?.count)
        XCTAssertTrue(seconds.joined().allSatisfy { $0 == 0 })
    }

    /// 5 秒の音源は、ちょうど 5 秒で、どの 1 秒にも聞こえる大きさの音があり、1 秒ごとに高くなる。
    /// 高さが変わらないと、鳴り終わったのか先頭から繰り返したのかを耳で区別できない
    func testFiveSecondsSoundRisesEverySecond() throws {
        let seconds = try samplesPerSecond(sound: .fiveSeconds)
        XCTAssertEqual(seconds.count, 5)
        XCTAssertEqual(seconds.last?.count, seconds.first?.count)
        XCTAssertTrue(seconds.allSatisfy { ($0.map(abs).max() ?? 0) > 0.5 })
        // 波形が負から正へ変わる回数は、1 秒あたりの振動数 (音の高さ) に当たる
        let pitches = seconds.map { samples in zip(samples, samples.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count }
        XCTAssertTrue(zip(pitches, pitches.dropFirst()).allSatisfy { $0 < $1 }, "\(pitches)")
    }

    /// 登録は、選んだ音源のファイルを音に使い、テストアラームと同じ秒数の後に、ファイル名を題にして行う。
    /// 同じ音を 2 回登録しても 1 件のままで、別の音の登録は消えない
    func testScheduleUsesTheSoundFileAndKeepsOneAlarmPerSound() async throws {
        let store = FakeAlarmStore()
        let dependencies = try dependencies(store: store)
        var sounds: [AlertConfiguration.AlertSound] = []

        for sound in DebugAlarmSound.allCases + DebugAlarmSound.allCases {
            try await sound.schedule { sounds.append($0); return dependencies }
        }

        XCTAssertEqual(sounds, (DebugAlarmSound.allCases + DebugAlarmSound.allCases).map { .named($0.rawValue) })
        XCTAssertEqual(store.alarms.count, DebugAlarmSound.allCases.count)
        for sound in DebugAlarmSound.allCases {
            XCTAssertEqual(
                store.alarms[sound.alarmID],
                FakeAlarmStore.Entry(fireDate: now.addingTimeInterval(TestAlarm.fireInterval), title: sound.rawValue, isAlerting: false)
            )
        }
    }

    /// 登録に失敗したら、開発者メニューがエラーの文を出せるよう、そのエラーを投げる
    func testScheduleThrowsWhenRegistrationFails() async throws {
        let store = FakeAlarmStore()
        store.scheduleError = .unavailable
        let dependencies = try dependencies(store: store)
        do {
            try await DebugAlarmSound.silent.schedule { _ in dependencies }
            XCTFail("登録の失敗が伝わらない")
        } catch {
            XCTAssertEqual(error as? FakeAlarmStore.Failure, .unavailable)
        }
    }
}
