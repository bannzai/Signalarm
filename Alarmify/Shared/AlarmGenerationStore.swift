import Foundation

/// この端末が最後に反映した指示の世代 (`AlarmRequest.updatedAt`) を、アラームの id ごとに持つ記録。
/// APNs は同じ端末へ送った通知の順序を入れ替えることがある
/// (https://developer.apple.com/documentation/usernotifications/sending-notification-requests-to-apns )。後から届いた古い指示を見分けるために使う。
/// app 本体と Notification Service Extension のどちらが受けた指示も同じ記録と比べるため、App Group コンテナに置く。
/// 他のプロセスが直前に書いた値を必ず読めるよう、UserDefaults (別プロセスの書き込みがいつ見えるかを確かめられていない) ではなく、ロックの中で読み書きするファイルにする
struct AlarmGenerationStore: Sendable {
    /// 記録を残す期間。FCM が配送できない通知を保持するのは最長 4 週間 (https://firebase.google.com/docs/cloud-messaging/customize-messages/setting-message-lifespan )
    /// のため、それより前の世代と比べる指示は届かない
    static let retention: TimeInterval = 30 * 24 * 60 * 60

    /// アラーム 1 つの記録
    private struct Record: Codable {
        /// アラームの id (UUID の文字列)
        let id: String
        /// その id で最後に反映した指示の世代
        let date: Date
    }

    /// 記録のファイル。中身は `Record` の配列の JSON で、同じ id の記録は 1 件だけ持つ。
    /// nil (コンテナが解決できない構成) と読み書きに失敗した時は、比べる記録が無いものとして、どの指示も古くないと答える (アラームを登録しないより、まれな順序の入れ替わりを許す方を選ぶ)。
    /// ファイルがあるのに読めない時は、ほかの id の記録を消さないよう書き戻さない。中身が JSON として壊れている時は、空の記録から作り直す
    let fileURL: URL?
    /// 記録の読み取りと書き戻しを app 本体と Extension の間で直列化するロック
    let lock: SharedStoreLock

    /// app 本体と Extension が共有する、App Group コンテナの記録
    static let appGroup = AlarmGenerationStore(
        fileURL: AppGroup.containerFileURL(fileName: "alarm-generations.json"),
        lock: .appGroup
    )

    /// 世代 generation の指示が、アラーム id で最後に反映した指示より古いか。同じ世代は送り直しなので古くない。記録が無い時と読めない時は false
    func isStale(generation: Date, id: UUID) -> Bool {
        lock.withLock {
            guard let recorded = (try? readRecords())?.first(where: { $0.id == id.uuidString })?.date else { return false }
            return generation < recorded
        }
    }

    /// アラーム id で反映した指示の世代 generation を記録する。記録済みの世代の方が新しければそのまま残す (何度呼んでも結果は同じ)。
    /// `retention` を過ぎた記録はここで消す
    /// - Returns: 記録する前の世代。記録が無かった時と読めない時は nil
    @discardableResult
    func record(generation: Date, id: UUID, now: Date) -> Date? {
        guard let fileURL else { return nil }
        return lock.withLock {
            guard var records = try? readRecords() else { return nil }
            let previous = records.first { $0.id == id.uuidString }?.date
            records.removeAll { $0.id == id.uuidString || $0.date <= now.addingTimeInterval(-Self.retention) }
            records.append(Record(id: id.uuidString, date: max(generation, previous ?? generation)))
            try? JSONEncoder().encode(records).write(to: fileURL, options: .atomic)
            return previous
        }
    }

    /// 反映できなかった指示の世代 generation の記録を、記録する前の世代 previous (nil なら記録なし) に戻す。
    /// 記録が generation と違う時は、別の指示が書き換えた後なので何もしない
    func revert(generation: Date, id: UUID, to previous: Date?) {
        guard let fileURL else { return }
        lock.withLock {
            guard var records = try? readRecords(),
                  let index = records.firstIndex(where: { $0.id == id.uuidString && $0.date == generation }) else { return }
            records.remove(at: index)
            if let previous {
                records.append(Record(id: id.uuidString, date: previous))
            }
            try? JSONEncoder().encode(records).write(to: fileURL, options: .atomic)
        }
    }

    /// 記録済みの全件。まだ 1 件も記録していない時と、中身が JSON として壊れている時は空。ファイルがあるのに読めない時は throw する
    private func readRecords() throws -> [Record] {
        guard let fileURL else { return [] }
        do {
            return try JSONDecoder().decode([Record].self, from: Data(contentsOf: fileURL))
        } catch CocoaError.fileReadNoSuchFile, is DecodingError {
            return []
        }
    }
}
