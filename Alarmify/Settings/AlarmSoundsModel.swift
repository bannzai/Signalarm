import Foundation
import Observation

/// アラーム音の画面の状態。音声ファイルの変換・登録・削除と、アプリの既定の音の選択を行う
@MainActor
@Observable
final class AlarmSoundsModel {
    /// 登録した音と既定の音の保存先
    private let store: AlarmSoundStore

    /// 登録した音の名前
    private(set) var names: [String] = []
    /// アプリの既定の音の名前。標準の音なら nil
    private(set) var defaultAlarmSoundName: String?
    /// 変換している、選んだ音声ファイル。nil の間は変換していない
    private(set) var sourceURL: URL?
    /// 変換を終え、名前の入力を待っているファイル。nil の間は名前の入力を出さない。シートを閉じる操作で画面側から nil に戻すため設定可能にする
    var pendingFile: PendingAlarmSoundFile?
    /// ファイルを読み込めなかった理由。選び直す時に画面側から nil に戻すため設定可能にする
    var importError: AlarmSoundError?

    /// - Parameter store: 登録した音と既定の音の保存先
    init(store: AlarmSoundStore) {
        self.store = store
    }

    /// 保存先の値を画面の状態に反映する
    func reload() {
        names = store.names
        defaultAlarmSoundName = store.defaultAlarmSoundName
    }

    /// アプリの既定の音を変える。nil なら標準の音に戻す
    func setDefaultAlarmSoundName(name: String?) {
        store.setDefaultAlarmSoundName(name: name)
        reload()
    }

    /// 登録した音を消す
    func remove(name: String) {
        store.remove(name: name)
        reload()
    }

    /// ファイルを選ぶ画面の結果を受け取る。選べたら `convertSelectedFile` の対象にし、選べなければ理由を `importError` に入れる
    func selectFile(result: Result<URL, Error>) {
        switch result {
        case .success(let selectedURL):
            sourceURL = selectedURL
        case .failure:
            importError = .unreadableFile
        }
    }

    /// 選んだファイルを変換して `pendingFile` に入れる。失敗したら理由を `importError` に入れる。
    /// 変換の途中で呼び出し元のタスクが取り消されたら、どちらも変えない。選んだファイルが無ければ何もしない
    func convertSelectedFile() async {
        guard let sourceURL else { return }
        defer { self.sourceURL = nil }
        do {
            pendingFile = try await PendingAlarmSoundFile.converted(sourceURL: sourceURL)
        } catch {
            // 変換が投げるのは AlarmSoundError だけ。ほかのエラーでも、利用者にできるのは別のファイルを選ぶことのため、同じ案内にする
            importError = error as? AlarmSoundError ?? .unreadableFile
        }
    }

    /// 変換したファイルに名前を付けて登録する。登録できたら nil、できなければ理由を返す
    func register(name: String, file: PendingAlarmSoundFile) -> AlarmSoundError? {
        do {
            try store.register(name: name, fileURL: file.url)
            reload()
            return nil
        } catch {
            // 置き場へ移せない時 (変換したファイルを OS が消した等) も、利用者にできるのはファイルを選び直すことのため、同じ案内にする
            return error as? AlarmSoundError ?? .unreadableFile
        }
    }
}

/// 変換を終え、名前を付ければ登録できる音声ファイル
struct PendingAlarmSoundFile: Identifiable {
    /// 変換したファイルの場所
    let url: URL
    /// 名前の入力欄の初期値
    let suggestedName: String

    /// 変換のたびに別の場所へ書き出すため、場所をそのまま識別子に使う
    var id: URL { url }

    /// 選んだファイルを変換し、名前の案と一緒に返す。変換の間に呼び出し元のタスクが取り消されたら、変換したファイルを消して nil を返す。
    /// 変換できない時は `AlarmSoundError` を投げる
    static func converted(sourceURL: URL) async throws -> PendingAlarmSoundFile? {
        // 30 秒分の読み書きで画面を止めないよう、メインスレッドの外で変換する。呼び出し元が取り消されてもこの変換は最後まで走る
        let url = try await Task.detached {
            // ファイルアプリのファイルは、この宣言の間だけ読める。アプリの中のファイルでは false が返るが、そのまま読める
            let accessing = sourceURL.startAccessingSecurityScopedResource()
            defer { if accessing { sourceURL.stopAccessingSecurityScopedResource() } }
            return try AlarmSoundFile.convert(sourceURL: sourceURL)
        }.value
        guard !Task.isCancelled else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return PendingAlarmSoundFile(url: url, suggestedName: AlarmSoundFile.suggestedName(sourceURL: sourceURL))
    }

    /// 変換したファイルを一時ディレクトリから消す。登録で移した後と、2 回目の呼び出しでは何もしない (冪等)
    func removeConvertedFile() {
        try? FileManager.default.removeItem(at: url)
    }
}
