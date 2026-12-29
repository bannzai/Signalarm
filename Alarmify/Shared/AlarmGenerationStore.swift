import Foundation

/// この端末が最後に反映した指示を、世代 (`AlarmRequest.generation`) と内容ごと、アラームの id ごとに持つ記録。
/// APNs は同じ端末へ送った通知の順序を入れ替えることがある
/// (https://developer.apple.com/documentation/usernotifications/sending-notification-requests-to-apns )。後から届いた古い指示を見分け、古い指示が後から反映を終えた時に新しい指示へ戻すために使う。
/// app 本体と Notification Service Extension のどちらが受けた指示も同じ記録と比べるため、App Group コンテナに置く。
/// 他のプロセスが直前に書いた値を必ず読めるよう、UserDefaults (別プロセスの書き込みがいつ見えるかを確かめられていない) ではなく、ロックの中で読み書きするファイルにする
struct AlarmGenerationStore: Sendable {
    /// 記録を残す期間。FCM が配送できない通知を保持するのは最長 4 週間 (https://firebase.google.com/docs/cloud-messaging/customize-messages/setting-message-lifespan )
    /// のため、それより前の世代と比べる指示は届かない
    static let retention: TimeInterval = 30 * 24 * 60 * 60

    /// アラーム 1 つの、最後に反映した指示の記録
    struct Record: Codable, Equatable, Sendable {
        /// アラームの id (UUID の文字列)
        let id: String
        /// 指示の世代
        let date: Date
        /// 登録か取り消しか
        let action: AlarmRequest.Action
        /// 登録の発火日時。取り消しでは nil
        let fireDate: Date?
        /// 外部サービスが送ったタイトル。タイトルの無い登録と取り消しでは nil
        let title: String?
        /// 音を鳴らさない登録か
        let silent: Bool
        /// 登録の要求が指定した音の名前。指定の無い登録と取り消しでは nil
        let soundName: String?
        /// 登録した API トークンの id。指示に無い時と、アプリでの取り消しでは nil
        let tokenID: String?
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

    /// アラーム id で最後に反映した指示の記録。記録が無い時と読めない時は nil
    func latest(id: String) -> Record? {
        lock.withLock { try? readRecords() }?.first { $0.id == id }
    }

    /// 反映する指示 record を記録する。同じ id の記録済みの世代の方が新しければそのまま残す (何度呼んでも結果は同じ)。
    /// `retention` を過ぎた記録はここで消す
    /// - Returns: 記録する前の、同じ id の記録。無かった時と読めない時は nil。世代が record より新しければ、record は古い指示 (同じ世代は送り直しなので古くない)
    func save(record: Record, now: Date) -> Record? {
        lock.withLock {
            guard var records = try? readRecords() else { return nil }
            let previous = records.first { $0.id == record.id }
            records.removeAll { $0.id == record.id || $0.date <= now.addingTimeInterval(-Self.retention) }
            if let previous, record.date < previous.date {
                records.append(previous)
            } else {
                records.append(record)
            }
            write(records: records)
            return previous
        }
    }

    /// 反映できなかった指示 record の記録を、記録する前の previous (nil なら記録なし) に戻す。
    /// 記録の世代が record と違う時は、別の指示が書き換えた後なので何もしない
    /// - Parameter isRegistered: record の id と日時のアラームが登録済みか。true なら、重なった同じ指示の送り直しなどが登録し終えているため戻さない。
    ///   登録を終えた側は後から `save` で記録し直すので、記録のロックの中で確かめれば、登録がこの確認の前でも後でも記録が残る
    func revert(record: Record, previous: Record?, isRegistered: () -> Bool) {
        lock.withLock {
            guard var records = try? readRecords(),
                  let index = records.firstIndex(where: { $0.id == record.id && $0.date == record.date }),
                  !isRegistered() else { return }
            records.remove(at: index)
            if let previous {
                records.append(previous)
            }
            write(records: records)
        }
    }

    /// 記録のファイルを records で置き換える。置き場が無い時と書けない時は何もしない
    private func write(records: [Record]) {
        guard let fileURL else { return }
        try? JSONEncoder().encode(records).write(to: fileURL, options: .atomic)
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
