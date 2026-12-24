import AVFoundation
import XCTest
@testable import Alarmify

/// 開発者メニューの音の確認 (`DebugAlarmSound`) が使う音源のテスト。
/// ファイルが欠けている・中身が入れ替わっていると、実機で聞いた結果を AlarmKit の挙動と取り違えるため、バンドルの実物を確かめる
final class DebugAlarmSoundTests: XCTestCase {
    /// 音源の長さ (秒) と、標本値の絶対値の最大を返す
    private func measure(sound: DebugAlarmSound) throws -> (duration: Double, peak: Float) {
        let file = try AVAudioFile(forReading: try XCTUnwrap(Bundle.main.url(forResource: sound.rawValue, withExtension: nil)))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        return (
            Double(file.length) / file.processingFormat.sampleRate,
            try (0..<Int(buffer.frameLength)).map { abs(try XCTUnwrap(buffer.floatChannelData)[0][$0]) }.max() ?? 0
        )
    }

    func testSilentSoundIsFiveSecondsOfSilence() throws {
        let measured = try measure(sound: .silent)
        XCTAssertEqual(measured.duration, 5, accuracy: 0.01)
        XCTAssertEqual(measured.peak, 0)
    }

    func testFiveSecondsSoundIsAudibleForFiveSeconds() throws {
        let measured = try measure(sound: .fiveSeconds)
        XCTAssertEqual(measured.duration, 5, accuracy: 0.01)
        XCTAssertGreaterThan(measured.peak, 0.5)
    }

    func testAlarmIDsAreDistinct() {
        XCTAssertEqual(Set(DebugAlarmSound.allCases.map(\.alarmID)).count, DebugAlarmSound.allCases.count)
    }
}
