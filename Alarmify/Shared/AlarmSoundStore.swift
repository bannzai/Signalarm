import Foundation

/// 利用者がこの端末に登録したアラーム音と、アプリの既定の音・API トークンごとの音の割り当て。
/// 音声ファイルは端末の外へ出さず、サーバーとやり取りするのは音の名前だけにする (利用者の声などの個人のデータをサーバーに持たないため。#340)。
/// 名前と割り当ては App Group に置き、Notification Service Extension が登録するアラームの音も同じ値で決める。
/// Extension からはアプリ本体のコンテナのファイルを確かめられないため、音があるかは App Group の名前の一覧で判断する
struct AlarmSoundStore {
    /// 登録した音の名前からファイル名への辞書を保存するキー
    private static let alarmSoundFileNamesKey = "alarmSoundFileNames"
    /// アプリの既定の音の名前を保存するキー
    private static let defaultAlarmSoundNameKey = "defaultAlarmSoundName"
    /// API トークンの id から音の名前への辞書を保存するキー
    private static let apiTokenAlarmSoundNamesKey = "apiTokenAlarmSoundNames"

    /// 音の名前の長さの上限 (文字数)。API が受け付ける上限 (firebase/functions/src/schema/request.ts の alarmSoundNameSchema) と同じ値
    static let maximumNameLength = 64

    /// 名前と割り当ての保存先
    let userDefaults: UserDefaults
    /// 保存先の書き換えを直列化するロック
    let lock: SharedStoreLock
    /// 音声ファイルの置き場
    let directory: URL

    /// アプリが使う保存先。ファイルの置き場は `AlertSound.named` が探すアプリのコンテナの Library/Sounds
    /// (https://developer.apple.com/documentation/activitykit/alertconfiguration/alertsound/named(_:) )。
    /// Extension から登録したアラームでも、アプリ本体のコンテナのファイルが使われた (2026-12-28、iOS 26.5 の simulator の Share Extension で確認)。
    /// Extension のプロセスでは `directory` が Extension 自身のコンテナを指すため、`register` と `remove` は app 本体からだけ呼ぶ
    static let shared = AlarmSoundStore(
        userDefaults: AppGroup.userDefaults,
        lock: .appGroup,
        directory: .libraryDirectory.appending(path: "Sounds", directoryHint: .isDirectory)
    )

    /// 登録した音の名前 (辞書順)
    var names: [String] {
        alarmSoundFileNames.keys.sorted()
    }

    /// アプリの既定の音の名前。標準の音なら nil
    var defaultAlarmSoundName: String? {
        userDefaults.string(forKey: Self.defaultAlarmSoundNameKey)
    }

    /// API トークンに割り当てた音の名前。割り当てていなければ nil
    func name(tokenID: String) -> String? {
        apiTokenAlarmSoundNames[tokenID]
    }

    /// アプリの既定の音を変える。nil なら標準の音に戻す
    func setDefaultAlarmSoundName(name: String?) {
        lock.withLock { userDefaults.set(name, forKey: Self.defaultAlarmSoundNameKey) }
    }

    /// API トークンに音を割り当てる。nil なら割り当てを外す
    func setName(name: String?, tokenID: String) {
        lock.withLock {
            var apiTokenAlarmSoundNames = apiTokenAlarmSoundNames
            apiTokenAlarmSoundNames[tokenID] = name
            userDefaults.set(apiTokenAlarmSoundNames, forKey: Self.apiTokenAlarmSoundNamesKey)
        }
    }

    /// すべての API トークンの割り当てを外す。アカウントの削除・切り替えでトークンがまとめて無くなる時に呼ぶ
    func removeAllTokenAssignments() {
        lock.withLock { userDefaults.removeObject(forKey: Self.apiTokenAlarmSoundNamesKey) }
    }

    /// アラームに使う登録済みの音のファイル名。要求の指定 → トークンの割り当て → アプリの既定の順で、この端末に登録がある最初の音を選ぶ。
    /// どれも無ければ nil (標準の音)
    /// - Parameters:
    ///   - requestedName: API の要求が指定した音の名前。指定が無ければ nil
    ///   - tokenID: アラームを登録した API トークンの id。アプリ内からの登録では nil
    func fileName(requestedName: String?, tokenID: String?) -> String? {
        let alarmSoundFileNames = alarmSoundFileNames
        return [requestedName, tokenID.flatMap { name(tokenID: $0) }, defaultAlarmSoundName].lazy
            .compactMap { $0 }
            .compactMap { alarmSoundFileNames[$0] }
            .first
    }

    /// 音声ファイルを置き場へ移し、名前を付けて登録する。名前が使えない・登録済みの時は throw し、何も変えない。
    /// 同じ名前での 2 回目の呼び出しは上書きせずエラーにする (別の音を黙って消さないため、冪等にしない)
    /// - Parameter fileURL: `AlarmSoundFile.convert` が書き出したファイル
    func register(name: String, fileURL: URL) throws {
        guard Self.isValidName(name: name) else { throw AlarmSoundError.invalidName }
        try lock.withLock {
            var alarmSoundFileNames = alarmSoundFileNames
            guard alarmSoundFileNames[name] == nil else { throw AlarmSoundError.duplicateName }
            // ファイル名を音の名前にすると、バンドルの SilentAlarm.caf と重なる名前や、大文字小文字だけが違う名前が衝突するため UUID にする
            let fileName = "\(UUID().uuidString).\(fileURL.pathExtension)"
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: fileURL, to: directory.appending(path: fileName))
            alarmSoundFileNames[name] = fileName
            userDefaults.set(alarmSoundFileNames, forKey: Self.alarmSoundFileNamesKey)
        }
    }

    /// 登録した音と、その音を指す既定・トークンの割り当てを消す。登録が無ければ何もしない (冪等)
    func remove(name: String) {
        lock.withLock {
            var alarmSoundFileNames = alarmSoundFileNames
            guard let fileName = alarmSoundFileNames.removeValue(forKey: name) else { return }
            userDefaults.set(alarmSoundFileNames, forKey: Self.alarmSoundFileNamesKey)
            userDefaults.set(apiTokenAlarmSoundNames.filter { $0.value != name }, forKey: Self.apiTokenAlarmSoundNamesKey)
            if defaultAlarmSoundName == name {
                userDefaults.removeObject(forKey: Self.defaultAlarmSoundNameKey)
            }
            try? FileManager.default.removeItem(at: directory.appending(path: fileName))
        }
    }

    /// 音の名前に使えるか。API が受け付ける条件 (firebase/functions/src/schema/request.ts の alarmSoundNameSchema) と同じ
    static func isValidName(name: String) -> Bool {
        name.range(of: "\\A[A-Za-z0-9_-]{1,\(maximumNameLength)}\\z", options: .regularExpression) != nil
    }

    /// 音の名前からファイル名への辞書
    private var alarmSoundFileNames: [String: String] {
        userDefaults.dictionary(forKey: Self.alarmSoundFileNamesKey) as? [String: String] ?? [:]
    }

    /// API トークンの id から音の名前への辞書
    private var apiTokenAlarmSoundNames: [String: String] {
        userDefaults.dictionary(forKey: Self.apiTokenAlarmSoundNamesKey) as? [String: String] ?? [:]
    }
}

/// アラーム音の登録に失敗した理由
enum AlarmSoundError: Error, Equatable {
    /// API から指定できない名前
    case invalidName
    /// 同じ名前の音が登録済み
    case duplicateName
    /// 音声として読めない、または中身が空のファイル
    case unreadableFile
    /// `AlarmSoundFile.maximumDuration` より長い
    case tooLong
}
