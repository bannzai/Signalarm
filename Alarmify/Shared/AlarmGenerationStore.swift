import Foundation

/// この端末が最後に受け入れた指示の世代 (`AlarmRequest.updatedAt`) を、アラームの id ごとに持つ記録。
/// APNs は同じ端末へ送った通知の順序を入れ替えることがある
/// (https://developer.apple.com/documentation/usernotifications/sending-notification-requests-to-apns )。後から届いた古い指示を見分けるために使う。
/// app 本体と Notification Service Extension のどちらが受けた指示も同じ記録と比べるため、App Group コンテナに置く。
/// 他のプロセスが直前に書いた値を必ず読めるよう、UserDefaults (別プロセスの書き込みがいつ見えるかを確かめられていない) ではなく、ロックの中で読み書きするファイルにする
struct AlarmGenerationStore: Sendable {
    /// 記録を残す期間。FCM が配送できない通知を保持するのは最長 4 週間 (https://firebase.google.com/docs/cloud-messaging/customize-messages/setting-message-lifespan )
    /// のため、それより前の世代と比べる指示は届かない
    static let retention: TimeInterval = 30 * 24 * 60 * 60

    /// 記録のファイル。中身は id の文字列をキー、世代を値にした JSON。
    /// nil (コンテナが解決できない構成) と読み書きに失敗した時は、比べる記録が無いものとして指示を受け入れる (アラームを登録しないより、まれな順序の入れ替わりを許す方を選ぶ)。
    /// ファイルがあるのに読めない時は、ほかの id の記録を消さないよう書き戻さない。中身が JSON として壊れている時は、空の記録から作り直す
    let fileURL: URL?
    /// 記録の読み取り・比較・書き戻しを app 本体と Extension の間で直列化するロック
    let lock: SharedStoreLock

    /// app 本体と Extension が共有する、App Group コンテナの記録
    static let appGroup = AlarmGenerationStore(
        fileURL: FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.identifier)?
            .appending(path: "alarm-generations.json"),
        lock: .appGroup
    )

    /// 世代 generation の指示を受け入れるなら記録して true を返す。記録済みの世代より古ければ、記録を変えずに false を返す。
    /// 同じ世代は送り直しなので受け入れる。比較と記録は 1 つのロックの中で行い、`retention` を過ぎた記録はここで消す
    func accept(generation: Date, id: UUID, now: Date) -> Bool {
        guard let fileURL else { return true }
        return lock.withLock {
            var generations: [String: Date] = [:]
            do {
                generations = try JSONDecoder().decode([String: Date].self, from: Data(contentsOf: fileURL))
            } catch CocoaError.fileReadNoSuchFile, is DecodingError {
                // まだ 1 件も記録していないか、中身が壊れている。空の記録から作る
            } catch {
                return true
            }
            if let accepted = generations[id.uuidString], generation < accepted { return false }
            generations = generations.filter { $0.value > now.addingTimeInterval(-Self.retention) }
            generations[id.uuidString] = generation
            try? JSONEncoder().encode(generations).write(to: fileURL, options: .atomic)
            return true
        }
    }
}
