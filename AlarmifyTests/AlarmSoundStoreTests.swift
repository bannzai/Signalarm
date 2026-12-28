import AVFoundation
import XCTest
@testable import Alarmify

/// アラーム音の登録・選び方と、音声ファイルの変換のテスト。保存先と置き場はテストごとに空のものを使う
final class AlarmSoundStoreTests: XCTestCase {
    /// テストが作るファイルの置き場。`tearDown` で消す
    private var directory: URL!
    /// 名前と割り当ての保存先
    private var userDefaults: UserDefaults!
    /// テスト対象の保存先
    private var store: AlarmSoundStore!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "AlarmSoundStoreTests.\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        userDefaults = UserDefaults(suiteName: "AlarmSoundStoreTests.\(UUID().uuidString)")
        // テストは 1 プロセスで順に動き、競合する書き手がいないためロックしない
        store = AlarmSoundStore(userDefaults: userDefaults, lock: SharedStoreLock(fileURL: nil), directory: directory.appending(path: "Sounds"))
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    /// 指定した長さの正弦波の WAV を書き出し、その場所を返す
    private func makeAudioFile(seconds: Double) throws -> URL {
        let url = directory.appending(path: "\(UUID().uuidString).wav")
        // 8 kHz モノラル。変換を確かめられれば足りるため、ファイルを小さくする
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 8000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16])
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(8000 * seconds)))
        buffer.frameLength = buffer.frameCapacity
        for index in 0..<Int(buffer.frameLength) {
            buffer.floatChannelData![0][index] = Float(0.5 * sin(2 * .pi * 440 * Double(index) / 8000))
        }
        try file.write(from: buffer)
        return url
    }

    /// 短い音を指定した名前で登録する
    private func register(name: String) throws {
        try store.register(name: name, fileURL: makeAudioFile(seconds: 0.1))
    }

    /// 名前で登録した音のファイル名
    private func fileName(name: String) -> String? {
        AlarmSoundStore(userDefaults: userDefaults, lock: SharedStoreLock(fileURL: nil), directory: directory).fileName(requestedName: name, tokenID: nil)
    }

    func testSoundIsChosenInTheOrderOfRequestTokenAndDefault() throws {
        for name in ["requested", "token", "default"] { try register(name: name) }
        let files = try ["requested", "token", "default"].map { try XCTUnwrap(fileName(name: $0)) }
        XCTAssertEqual(Set(files).count, 3)
        XCTAssertNil(store.fileName(requestedName: nil, tokenID: "t1"), "何も選んでいなければ標準の音")

        store.setDefaultName(name: "default")
        store.setName(name: "token", tokenID: "t1")

        XCTAssertEqual(store.fileName(requestedName: "requested", tokenID: "t1"), files[0])
        XCTAssertEqual(store.fileName(requestedName: nil, tokenID: "t1"), files[1])
        XCTAssertEqual(store.fileName(requestedName: nil, tokenID: "t2"), files[2], "ほかのトークンの割り当ては使わない")
        XCTAssertEqual(store.fileName(requestedName: nil, tokenID: nil), files[2])
    }

    func testMissingSoundFallsBackToTheNextOne() throws {
        for name in ["token", "default"] { try register(name: name) }
        let tokenFile = try XCTUnwrap(fileName(name: "token"))
        let defaultFile = try XCTUnwrap(fileName(name: "default"))
        store.setDefaultName(name: "default")
        store.setName(name: "token", tokenID: "t1")

        XCTAssertEqual(store.fileName(requestedName: "missing", tokenID: "t1"), tokenFile)
        store.remove(name: "token")
        XCTAssertEqual(store.fileName(requestedName: "missing", tokenID: "t1"), defaultFile)
        store.remove(name: "default")
        XCTAssertNil(store.fileName(requestedName: "missing", tokenID: "t1"))
    }

    func testRemoveDeletesTheFileAndItsAssignmentsAndIsIdempotent() throws {
        try register(name: "voice")
        try register(name: "other")
        let file = directory.appending(path: "Sounds").appending(path: try XCTUnwrap(fileName(name: "voice")))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        store.setDefaultName(name: "voice")
        store.setName(name: "voice", tokenID: "t1")
        store.setName(name: "other", tokenID: "t2")

        store.remove(name: "voice")
        store.remove(name: "voice")

        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(store.names, ["other"])
        XCTAssertNil(store.defaultName)
        XCTAssertNil(store.name(tokenID: "t1"))
        XCTAssertEqual(store.name(tokenID: "t2"), "other")
    }

    func testRegisterRejectsInvalidAndDuplicateNames() throws {
        let file = try makeAudioFile(seconds: 0.1)
        for name in ["", String(repeating: "a", count: 65), "../secret", "a/b", "my voice", "voice.caf", "声", "voice\n"] {
            XCTAssertThrowsError(try store.register(name: name, fileURL: file), name) { XCTAssertEqual($0 as? AlarmSoundError, .invalidName) }
        }
        XCTAssertTrue(store.names.isEmpty)
        try store.register(name: String(repeating: "a", count: 64), fileURL: file)

        try register(name: "voice")
        let registeredFile = fileName(name: "voice")
        XCTAssertThrowsError(try register(name: "voice")) { XCTAssertEqual($0 as? AlarmSoundError, .duplicateName) }
        XCTAssertEqual(fileName(name: "voice"), registeredFile, "登録済みの音は変えない")
    }

    func testConvertWritesPlayablePCMWithTheSameLengthAndSound() throws {
        let converted = try AVAudioFile(forReading: AlarmSoundFile.convert(sourceURL: makeAudioFile(seconds: 20)))
        defer { try? FileManager.default.removeItem(at: converted.url) }

        XCTAssertEqual(converted.url.pathExtension, "caf")
        XCTAssertEqual(converted.fileFormat.settings[AVFormatIDKey] as? UInt32, kAudioFormatLinearPCM)
        XCTAssertEqual(converted.length, 160_000)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: converted.processingFormat, frameCapacity: 8000))
        converted.framePosition = 152_000
        try converted.read(into: buffer)
        XCTAssertEqual(UnsafeBufferPointer(start: try XCTUnwrap(buffer.floatChannelData)[0], count: Int(buffer.frameLength)).max() ?? 0, 0.5, accuracy: 0.01)
    }

    func testConvertRejectsLongAndUnreadableFiles() throws {
        try FileManager.default.removeItem(at: AlarmSoundFile.convert(sourceURL: makeAudioFile(seconds: 30)))
        XCTAssertThrowsError(try AlarmSoundFile.convert(sourceURL: makeAudioFile(seconds: 30.1))) { XCTAssertEqual($0 as? AlarmSoundError, .tooLong) }
        let text = directory.appending(path: "text.mp3")
        try Data("not audio".utf8).write(to: text)
        XCTAssertThrowsError(try AlarmSoundFile.convert(sourceURL: text)) { XCTAssertEqual($0 as? AlarmSoundError, .unreadableFile) }
    }

    func testSuggestedNameUsesOnlyAllowedCharacters() {
        for (fileName, expected) in [
            "my voice.m4a": "my_voice",
            "Bell-2.wav": "Bell-2",
            "声.mp3": "",
            "\(String(repeating: "a", count: 80)).caf": String(repeating: "a", count: 64),
        ] {
            XCTAssertEqual(AlarmSoundFile.suggestedName(sourceURL: URL(filePath: "/tmp").appending(path: fileName)), expected)
        }
    }
}
