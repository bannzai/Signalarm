import AVFoundation
import XCTest
@testable import Alarmify

/// アラーム音の登録・選び方と、音声ファイルの変換のテスト。保存先と置き場はテストごとに空のものを使う
final class AlarmSoundStoreTests: XCTestCase {
    /// テストが作る WAV の形式。変換を確かめられれば足りるため、8 kHz モノラルでファイルを小さくする
    private static let audioFileSettings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 8000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16]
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
        let file = try AVAudioFile(forWriting: url, settings: Self.audioFileSettings)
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

    /// 要求の指定 → トークンの割り当て → アプリの既定 → 標準の順で音を選ぶ
    func testSoundIsChosenInTheOrderOfRequestTokenAndDefault() throws {
        for name in ["requested", "token", "default"] { try register(name: name) }
        let files = try ["requested", "token", "default"].map { try XCTUnwrap(fileName(name: $0)) }
        XCTAssertEqual(Set(files).count, 3)
        XCTAssertNil(store.fileName(requestedName: nil, tokenID: "t1"), "何も選んでいなければ標準の音")

        store.setDefaultAlarmSoundName(name: "default")
        store.setName(name: "token", tokenID: "t1")

        XCTAssertEqual(store.fileName(requestedName: "requested", tokenID: "t1"), files[0])
        XCTAssertEqual(store.fileName(requestedName: nil, tokenID: "t1"), files[1])
        XCTAssertEqual(store.fileName(requestedName: nil, tokenID: "t2"), files[2], "ほかのトークンの割り当ては使わない")
        XCTAssertEqual(store.fileName(requestedName: nil, tokenID: nil), files[2])
    }

    /// 端末に無い名前と削除した音は飛ばし、次の優先の音を選ぶ
    func testMissingSoundFallsBackToTheNextOne() throws {
        for name in ["token", "default"] { try register(name: name) }
        let tokenFile = try XCTUnwrap(fileName(name: "token"))
        let defaultFile = try XCTUnwrap(fileName(name: "default"))
        store.setDefaultAlarmSoundName(name: "default")
        store.setName(name: "token", tokenID: "t1")

        XCTAssertEqual(store.fileName(requestedName: "missing", tokenID: "t1"), tokenFile)
        store.remove(name: "token")
        XCTAssertEqual(store.fileName(requestedName: "missing", tokenID: "t1"), defaultFile)
        store.remove(name: "default")
        XCTAssertNil(store.fileName(requestedName: "missing", tokenID: "t1"))
    }

    /// 既定とトークンの割り当ては nil で外せて、外した後は次の優先の音に戻る
    func testAssignmentsAreClearedWithNil() throws {
        for name in ["token", "default"] { try register(name: name) }
        let defaultFile = try XCTUnwrap(fileName(name: "default"))
        store.setDefaultAlarmSoundName(name: "default")
        store.setName(name: "token", tokenID: "t1")

        store.setName(name: nil, tokenID: "t1")
        XCTAssertNil(store.name(tokenID: "t1"))
        XCTAssertEqual(store.fileName(requestedName: nil, tokenID: "t1"), defaultFile)

        store.setDefaultAlarmSoundName(name: nil)
        XCTAssertNil(store.defaultAlarmSoundName)
        XCTAssertNil(store.fileName(requestedName: nil, tokenID: "t1"))
        XCTAssertEqual(store.names, ["default", "token"], "音そのものは消さない")
    }

    /// 削除はファイルと、その音を指す既定・割り当てだけを消し、2 回呼んでも結果が変わらない
    func testRemoveDeletesTheFileAndItsAssignmentsAndIsIdempotent() throws {
        try register(name: "voice")
        try register(name: "other")
        let file = directory.appending(path: "Sounds").appending(path: try XCTUnwrap(fileName(name: "voice")))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        store.setDefaultAlarmSoundName(name: "voice")
        store.setName(name: "voice", tokenID: "t1")
        store.setName(name: "other", tokenID: "t2")

        store.remove(name: "voice")
        store.remove(name: "voice")

        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(store.names, ["other"])
        XCTAssertNil(store.defaultAlarmSoundName)
        XCTAssertNil(store.name(tokenID: "t1"))
        XCTAssertEqual(store.name(tokenID: "t2"), "other")
    }

    /// 使えない名前と登録済みの名前は断り、登録済みの音を変えない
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

    /// 変換したファイルは PCM の CAF で、長さと音の大きさが元と同じ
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

    /// 30 秒ちょうどは受け付け、30 秒を超えるファイル・音声でないファイル・長さ 0 のファイルは断る
    func testConvertRejectsLongAndUnreadableFiles() throws {
        try FileManager.default.removeItem(at: AlarmSoundFile.convert(sourceURL: makeAudioFile(seconds: 30)))
        XCTAssertThrowsError(try AlarmSoundFile.convert(sourceURL: makeAudioFile(seconds: 30.1))) { XCTAssertEqual($0 as? AlarmSoundError, .tooLong) }
        let text = directory.appending(path: "text.mp3")
        try Data("not audio".utf8).write(to: text)
        XCTAssertThrowsError(try AlarmSoundFile.convert(sourceURL: text)) { XCTAssertEqual($0 as? AlarmSoundError, .unreadableFile) }
        let empty = directory.appending(path: "empty.wav")
        _ = try AVAudioFile(forWriting: empty, settings: Self.audioFileSettings)
        XCTAssertThrowsError(try AlarmSoundFile.convert(sourceURL: empty)) { XCTAssertEqual($0 as? AlarmSoundError, .unreadableFile) }
    }

    /// 選んだファイルを変換すると、読める音声と名前の案が返る。読めないファイルは理由を投げる
    func testConvertedPendingFileHasTheAudioAndSuggestedName() async throws {
        let source = try makeAudioFile(seconds: 1)
        let converted = try await PendingAlarmSoundFile.converted(sourceURL: source)
        let pendingFile = try XCTUnwrap(converted)
        defer { try? FileManager.default.removeItem(at: pendingFile.url) }
        XCTAssertGreaterThan(try AVAudioFile(forReading: pendingFile.url).length, 0)
        XCTAssertEqual(pendingFile.suggestedName, AlarmSoundFile.suggestedName(sourceURL: source))

        let text = directory.appending(path: "text.wav")
        try Data("not audio".utf8).write(to: text)
        do {
            _ = try await PendingAlarmSoundFile.converted(sourceURL: text)
            XCTFail("音声でないファイルを受け付けた")
        } catch {
            XCTAssertEqual(error as? AlarmSoundError, .unreadableFile)
        }
    }

    /// 変換の間に画面を離れた (タスクが取り消された) 時は nil を返し、変換したファイルを一時ディレクトリに残さない
    func testConvertedFileIsRemovedWhenCancelled() async throws {
        let source = try makeAudioFile(seconds: 1)
        /// 一時ディレクトリにある、変換したファイルの名前
        func convertedFileNames() throws -> Set<String> {
            Set(try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path(percentEncoded: false)).filter { $0.hasSuffix(".caf") })
        }
        let fileNamesBefore = try convertedFileNames()
        let pendingFile = try await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await PendingAlarmSoundFile.converted(sourceURL: source)
        }.value
        XCTAssertNil(pendingFile)
        XCTAssertEqual(try convertedFileNames(), fileNamesBefore)
    }

    /// アカウントの削除・切り替えでは、すべてのトークンの割り当てだけを外し、音と既定は残す
    func testRemoveAllTokenAssignmentsKeepsSoundsAndDefault() throws {
        try register(name: "voice")
        store.setDefaultAlarmSoundName(name: "voice")
        for tokenID in ["t1", "t2"] { store.setName(name: "voice", tokenID: tokenID) }

        store.removeAllTokenAssignments()
        store.removeAllTokenAssignments()

        XCTAssertNil(store.name(tokenID: "t1"))
        XCTAssertNil(store.name(tokenID: "t2"))
        XCTAssertEqual(store.names, ["voice"])
        XCTAssertEqual(store.defaultAlarmSoundName, "voice")
    }

    /// 画面で選んだファイルは、変換して名前を付けると一覧に出る。登録できない名前では理由を返し、一覧を変えない
    @MainActor
    func testModelImportsAndRegistersASelectedFile() async throws {
        let model = AlarmSoundsModel(store: store)
        model.selectFile(result: .success(try makeAudioFile(seconds: 0.1)))
        XCTAssertNotNil(model.sourceURL)
        await model.convertSelectedFile()
        XCTAssertNil(model.sourceURL)
        XCTAssertNil(model.importError)
        let file = try XCTUnwrap(model.pendingFile)

        XCTAssertEqual(model.register(name: "my voice", file: file), .invalidName)
        XCTAssertTrue(model.names.isEmpty)
        XCTAssertNil(model.register(name: "voice", file: file))
        XCTAssertEqual(model.names, ["voice"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.url.path(percentEncoded: false)), "一時ディレクトリから置き場へ移る")

        model.selectFile(result: .success(try makeAudioFile(seconds: 0.1)))
        await model.convertSelectedFile()
        let duplicateFile = try XCTUnwrap(model.pendingFile)
        XCTAssertEqual(model.register(name: "voice", file: duplicateFile), .duplicateName)
        duplicateFile.removeConvertedFile()
        XCTAssertFalse(FileManager.default.fileExists(atPath: duplicateFile.url.path(percentEncoded: false)), "保存せずに閉じると消える")
        XCTAssertEqual(model.register(name: "other", file: duplicateFile), .unreadableFile, "変換したファイルが無くなっていた")
        XCTAssertEqual(model.names, ["voice"])
    }

    /// 選べなかったファイルと変換できないファイルは、理由だけを出して名前の入力へ進まない
    @MainActor
    func testModelShowsWhyAFileCannotBeImported() async throws {
        let model = AlarmSoundsModel(store: store)
        await model.convertSelectedFile()
        XCTAssertNil(model.importError, "ファイルを選んでいなければ何もしない")
        XCTAssertNil(model.pendingFile)

        model.selectFile(result: .failure(CocoaError(.fileReadNoPermission)))
        XCTAssertEqual(model.importError, .unreadableFile)
        XCTAssertNil(model.sourceURL)

        model.importError = nil
        model.selectFile(result: .success(try makeAudioFile(seconds: 30.1)))
        await model.convertSelectedFile()
        XCTAssertEqual(model.importError, .tooLong)
        XCTAssertNil(model.pendingFile)
        XCTAssertNil(model.sourceURL, "続けて別のファイルを選べる")
    }

    /// 既定の選択と削除は、保存先と画面の状態の両方に反映する
    @MainActor
    func testModelReflectsDefaultAndRemoval() throws {
        for name in ["voice", "other"] { try register(name: name) }
        let model = AlarmSoundsModel(store: store)
        model.reload()
        XCTAssertEqual(model.names, ["other", "voice"])
        XCTAssertNil(model.defaultAlarmSoundName)

        model.setDefaultAlarmSoundName(name: "voice")
        XCTAssertEqual(model.defaultAlarmSoundName, "voice")
        XCTAssertEqual(store.defaultAlarmSoundName, "voice")

        model.remove(name: "voice")
        XCTAssertEqual(model.names, ["other"])
        XCTAssertNil(model.defaultAlarmSoundName)
        XCTAssertEqual(store.names, ["other"])
    }

    /// 元のファイル名から、登録に使える文字と長さだけの名前の案を作る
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
