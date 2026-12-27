import Foundation

/// App Group を共有する app 本体と Notification Service Extension の間で、共有ストア (App Group の UserDefaults) の
/// 「読み取り → 変更 → 書き戻し」を 1 つずつ実行するための排他ロック。
/// UserDefaults は個々の読み書きはプロセスをまたいでも安全だが、この並びをひとまとまりとしては守らないため、
/// 2 つのプロセス (または同じプロセスの 2 つのタスク) が同時に書き換えると後から書いた側が相手の変更を消す。
/// App Group コンテナ内のロックファイルに flock(2) の排他ロックをかけて直列化する (flock はプロセスをまたいで効き、
/// 同じプロセス内でも open し直した記述子どうしは互いに待つ)
struct SharedStoreLock: Sendable {
    /// ロックファイルの場所。nil ならロックせずに実行する (ユニットテストの単独実行など、競合する相手がいない場合)
    let fileURL: URL?
    /// `withLockAcrossSuspension` が 1 回に待つ上限。10 秒は、最大 2 回待っても、Notification Service Extension が通知を書き換えられる約 30 秒
    /// (https://developer.apple.com/documentation/usernotifications/unnotificationserviceextension ) の中に反映の時間を残すための値
    var suspensionTimeout: Duration = .seconds(10)

    /// App Group コンテナのロック。コンテナが解決できない構成 (entitlements 不足) ではロックなしで動かす
    /// (ロックが無くても単体の読み書きは成立するため、`AppGroup.userDefaults` のように落とさない)
    static let appGroup = SharedStoreLock(
        fileURL: AppGroup.containerFileURL(fileName: "shared-store.lock")
    )

    /// アラームの指示の反映 (`AlarmKitScheduler.apply`) を、app 本体と Extension の間で 1 件ずつにするロック。
    /// 反映の途中で共有ストアを書き換える (`appGroup` のロックを取る) ため、別のファイルにする
    static let alarmApply = SharedStoreLock(
        fileURL: AppGroup.containerFileURL(fileName: "alarm-apply.lock")
    )

    /// body をロックの中で実行する。ロックファイルを開けない・ロックできない場合はロックなしで実行する
    /// (書き込みを止めるより、まれな競合で 1 件を失う方を選ぶ)。同じロックの中で再びこの関数を呼ぶと自分を待ち続けるため、入れ子にしない
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        guard let descriptor = openLockFile() else { return try body() }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { return try body() }
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }

    /// 途中で中断 (await) する body をロックの中で実行する。待つ間もスレッドを塞がない。
    /// ロックファイルを開けない時と、`suspensionTimeout` まで待ってもロックできない時は、ロックなしで実行する (アラームを登録しないより、まれな競合を許す方を選ぶ)。
    /// 待ちきれずに実行した時は、ロックを持っていた側が後から結果を上書きし得るため、もう一度 `suspensionTimeout` まで待ち、取れたらロックの中で body を実行し直す。
    /// そのため body は 2 回呼ばれることがあり、2 回実行しても結果が同じ処理だけを渡す。返す値と投げるエラーは最後に実行した回のもの
    func withLockAcrossSuspension<T, E: Error>(body: () async throws(E) -> T) async throws(E) -> T {
        guard let descriptor = openLockFile() else { return try await body() }
        // 閉じるとロックも外れる
        defer { close(descriptor) }
        if await acquire(descriptor: descriptor) { return try await body() }
        let unlockedResult: Result<T, E>
        do throws(E) {
            unlockedResult = .success(try await body())
        } catch {
            unlockedResult = .failure(error)
        }
        guard await acquire(descriptor: descriptor) else { return try unlockedResult.get() }
        return try await body()
    }

    /// 開いたロックファイル descriptor のロックを、`suspensionTimeout` まで待って取る。取れたら true
    private func acquire(descriptor: Int32) async -> Bool {
        let deadline = ContinuousClock.now + suspensionTimeout
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            // 20 ミリ秒は、`suspensionTimeout` に対して無視できる遅れで、待つ間の再試行を 1 秒に 50 回に抑える値
            guard errno == EWOULDBLOCK || errno == EINTR, ContinuousClock.now < deadline,
                  (try? await Task.sleep(for: .milliseconds(20))) != nil else { return false }
        }
        return true
    }

    /// ロックファイルを開き (無ければ作り)、呼び出し側が閉じる記述子を返す。ロックファイルが無い構成か、開けない時は nil
    private func openLockFile() -> Int32? {
        guard let fileURL else { return nil }
        let descriptor = open(fileURL.path(percentEncoded: false), O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
        return descriptor >= 0 ? descriptor : nil
    }
}
