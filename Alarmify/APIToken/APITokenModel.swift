import Foundation
import Observation

/// API トークン画面の状態。一覧の取得・発行・失効を行い、エラーはサーバーのメッセージをそのまま保持する
@MainActor
@Observable
final class APITokenModel {
    private let session: AccountSession
    /// 一覧の取得・発行・失効・時間帯の保存に使う呼び出し口の差し替え。nil の間は `session.client` を使う
    /// (開発者メニューで差し替わるため、保持せず毎回読む)。テストは応答の順序を制御できる実装を渡す
    private let clientOverride: AlarmifyAPIClient?
    /// 平文の置き場の差し替え。nil の間は `secretStore` が設定から選ぶ。テストは keychain に触れない実装を渡す
    private let secretStoreOverride: APITokenSecretStore?
    /// 試しの送信 (`sendUsageExample`) で外部サービス向け API へ送る通信。テストは応答を差し替えられる設定の URLSession を渡す
    private let urlSession: URLSession
    /// 登録した音と、トークンごとの音の割り当ての保存先
    private let soundStore: AlarmSoundStore
    /// この iPhone に登録したアラーム音の名前。空ならトークンごとの音の行を出さない
    private(set) var soundNames: [String] = []
    /// トークンの id ごとに割り当てた音の名前。割り当てていないトークンは含まない
    private(set) var tokenSoundNames: [String: String] = [:]

    private(set) var tokens: [APIToken] = []
    /// `tokens` が、サーバーから取得できた今の一覧か。取得が済むまでと、取得の失敗・発行・アカウントの切り替えで今の一覧と言えなくなった間は false。
    /// 読み直しの間は、`tokens` と同じく前に取得できた結果のまま変えない (画面へ戻るたびに表示が切り替わるのを避けるため)
    /// `tokens` が空の時に、トークンが無いのか、まだ分からないのかを見分けるために持つ
    private var tokensFetched = false
    /// 一覧の取得の要求を送った回数。送った順の番号として、取得が重なった時に最後に送った要求の結果だけで `tokensFetched` を書き換えるために使う
    private var tokensFetchCount = 0
    /// `tokens` に反映した応答の要求の番号 (`tokensFetchCount`)。先に送った要求の応答が後から届いた時に、新しい一覧を古い一覧で上書きしないために持つ
    private var appliedTokensFetchNumber = 0
    /// 実行中の操作 (一覧の取得・発行・失効・時間帯の保存) の数。
    /// 操作ごとに数え、先に終わった操作が、まだ実行中の別の操作を終わったことにしないようにする
    private var runningOperationCount = 0
    /// `tokens` を発行・失効・時間帯の保存で書き換えた回数。
    /// 一覧の取得の応答は、取得の間に終わった書き換えより前の一覧の場合があるため、この値が取得の前後で変わっていたら捨てる
    private var tokensMutationCount = 0
    /// 直前の操作で発生したエラーの説明。成功したら nil に戻す
    private(set) var errorMessage: String?
    /// 失効は済んだ (か、アラームも取り消す失効の要求が失敗して済んだか分からない) が、アラームを取り消しきれなかったトークンの id。取り消しきれたトークンは除く。
    /// 失効したトークンは一覧に出なくなるため、取り消しをやり直す操作 (`retryCancellingAlarms`) の対象としてここに持つ。
    /// アプリを終了すると失われる (ホームのアラームの一覧から 1 件ずつ取り消せるため、端末に保存しない)
    private(set) var unfinishedAlarmCancelTokenIDs: Set<String> = []
    /// `unfinishedAlarmCancelTokenIDs` のうち、アラームも取り消す失効の要求が失敗して、失効が済んだか分からないトークンの id。
    /// やり直しでは、残りのアラームを数える前に失効の要求から送り直す (失効が済んでいなければ、残りが 0 でもトークンが有効なまま残るため)
    private var unconfirmedRevokeTokenIDs: Set<String> = []
    /// 画面が最後に知らせたサインイン中のアカウントの uid (`forgetPreviousAccountState(accountUID:)`)。
    /// `unfinishedAlarmCancelTokenIDs` と `tokensFetched` がどのアカウントのものかを照らすために持つ
    private var lastAccountUID: String?
    /// 発行直後のトークン。新しいトークンのカードを、画面から明示的に閉じるまで出すために保持する
    private(set) var issued: IssuedAPIToken?
    /// 表示中のペイウォールの文脈。発行が無料プランの上限 (`plan_limit_exceeded`) で拒否された時に立て、画面が sheet で開く。
    /// 閉じる操作で画面側から nil に戻すため設定可能にする
    var paywallTrigger: PaywallTrigger?

    /// 既定は共有のアカウント状態。テストは専用のインスタンスを渡す
    /// (既定値に `.shared` を直接書くと、既定値が nonisolated な文脈で評価されて main actor 隔離の警告になる)。
    /// `clientOverride` の既定の nil は、画面が使う本来の呼び出し口 (`session.client`) を選ぶ値。
    /// `secretStoreOverride` の既定の nil は、設定に応じた置き場 (`secretStore`) を選ぶ値。
    /// `urlSession` の既定は共有の URLSession。`soundStore` の既定は、アラームの登録が読むのと同じ保存先
    init(session: AccountSession? = nil, clientOverride: AlarmifyAPIClient? = nil, secretStoreOverride: APITokenSecretStore? = nil, urlSession: URLSession = .shared, soundStore: AlarmSoundStore = .shared) {
        self.session = session ?? .shared
        self.clientOverride = clientOverride
        self.secretStoreOverride = secretStoreOverride
        self.urlSession = urlSession
        self.soundStore = soundStore
    }

    /// 平文の置き場。通信をスタブに差し替えている間は保存しない (開発者メニューで切り替わるため、保持せず毎回選ぶ)
    private var secretStore: APITokenSecretStore {
        secretStoreOverride ?? .selected(stubAPIClient: session.settings.stubAPIClient)
    }

    /// トークンの平文。発行直後のものか、この端末で発行して保存してあるもの。どちらも無ければ nil (別の端末で発行したトークン等)
    func secret(token: APIToken) -> String? {
        if let issued, issued.token.id == token.id {
            return issued.secret
        }
        return secretStore.read(token.id)
    }

    /// トークンのカードの「トークンをコピー」でコピーする平文。nil の時はボタンを出さない。
    /// 発行直後のトークンは、画面の上の「新しいトークン」のカードに同じボタンがあるため、そのカードを閉じる (`dismissIssued`) まで nil にする
    /// (同じ値をコピーするボタンを 1 つの画面に 2 つ並べない。owner の指摘 2026-12-23)。平文が無いトークン (`secret(token:)` が nil) も nil
    func tokenCardCopySecret(token: APIToken) -> String? {
        issued?.token.id == token.id ? nil : secret(token: token)
    }

    /// 実行中の操作があるか。画面は二重送信を防ぐためにボタンを無効にする
    var loading: Bool {
        runningOperationCount > 0
    }

    /// 最初のトークンを作るよう促す空の状態を出すか。トークンが 1 つも無いと取得できていて、発行直後のトークンのカードが出ていない時だけ true
    var showsFirstTokenPrompt: Bool {
        tokensFetched && tokens.isEmpty && issued == nil
    }

    /// 一覧の代わりに進行中の表示を出すか。トークンがあるかまだ分からない取得の間だけ true。発行直後のカードが出ている間は、そのカードを見せる
    var showsListProgress: Bool {
        loading && !tokensFetched && tokens.isEmpty && issued == nil
    }

    /// API の呼び出し口。`clientOverride` が無ければ今の `session.client`
    private var client: AlarmifyAPIClient {
        clientOverride ?? session.client
    }

    /// 登録した音とトークンごとの割り当てを、保存先から読み直す
    func reloadSounds() {
        soundNames = soundStore.names
        tokenSoundNames = tokens.reduce(into: [:]) { $0[$1.id] = soundStore.name(tokenID: $1.id) }
    }

    /// トークンに音を割り当てる。nil ならアプリの既定に戻す
    func setSoundName(name: String?, tokenID: String) {
        soundStore.setName(name: name, tokenID: tokenID)
        reloadSounds()
    }

    /// 発行直後のトークンをそのまま使える curl の例
    /// - Parameter issued: 発行直後のトークン。呼び出し側で `issued` を unwrap した値を渡す
    func curlExample(issued: IssuedAPIToken) -> String {
        APITokenUsageExample.curl(secret: issued.secret, backend: session.settings.backend)
    }

    /// curl の例 (`APITokenUsageExample.curl`) と同じリクエストを、この端末から外部サービス向け API へ送る
    /// - Parameter issued: 発行直後のトークン。平文を `Authorization: Bearer` に使う
    /// - Returns: サーバーが決めたアラームの発火日時 (応答の `fire_at`)
    func sendUsageExample(issued: IssuedAPIToken) async throws -> Date {
        // 通信をスタブに差し替えている間 (開発者メニュー) はサーバーへ送れないため、同じ秒数後に鳴るアラームを端末の中で登録して代える。
        // この経路は push の配送と Notification Service Extension を通らない
        if session.settings.stubAPIClient {
            let fireDate = Date.now.addingTimeInterval(APITokenUsageExample.fireDelay)
            try await AlarmKitScheduler.schedule(id: UUID(), fireDate: fireDate, title: APITokenUsageExample.title)
            return fireDate
        }
        let (data, response) = try await urlSession.data(for: APITokenUsageExample.request(secret: issued.secret, backend: session.settings.backend))
        // HTTP でない応答は成功として扱わない (ステータス 0 は 2xx に入らない)
        return try APITokenUsageExample.fireDate(responseData: data, statusCode: (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// サインイン中のアカウントが accountUID に変わっていたら、取り消しきれなかったトークン (`unfinishedAlarmCancelTokenIDs`) と、一覧を取得できていること (`tokensFetched`) を忘れる。
    /// 切り替え前のアカウントのトークンは統合で消え、取り消しをやり直しても見つからないため。同じアカウントのままなら何もしない
    /// (別の画面から戻って一覧を読み直す時に、やり直しの対象を消さないため)
    func forgetPreviousAccountState(accountUID: String?) {
        guard accountUID != lastAccountUID else { return }
        lastAccountUID = accountUID
        unfinishedAlarmCancelTokenIDs = []
        unconfirmedRevokeTokenIDs = []
        tokensFetched = false
    }

    /// トークンの一覧を読み直す。サインイン中のアカウントが変わった時 (Sign in with Apple で既存の Apple アカウントへ切り替えた等) にも画面から呼ぶ
    func load() async {
        runningOperationCount += 1
        defer { runningOperationCount -= 1 }
        do {
            try await reloadTokens()
            // 切り替え前のアカウントで発行したトークンは統合で削除されるため、今のアカウントの一覧に無い平文を表示に残さない
            if let issued, !tokens.contains(where: { $0.id == issued.token.id }) {
                self.issued = nil
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 一覧を取得し直して `tokens` を置き換える。後から送った取得の応答を既に反映していたら、その一覧を残して終える。
    /// 取得の間に発行・失効・時間帯の保存が終わっていたら、
    /// 応答はその書き換えより前の一覧の場合があるため使わず、取得し直す。
    /// 捨てて終えると、取得の間にアカウントが切り替わった時に古いアカウントの一覧が残り、
    /// 呼び出し元が古い一覧で発行直後の平文の有無を判定するため、書き換えの後の一覧が届くまで続ける
    private func reloadTokens() async throws {
        var fetchNumber = 0
        do {
            while true {
                tokensFetchCount += 1
                fetchNumber = tokensFetchCount
                let mutationCountAtStart = tokensMutationCount
                let fetchedTokens = try await client.apiTokens()
                if tokensMutationCount == mutationCountAtStart {
                    if fetchNumber > appliedTokensFetchNumber {
                        appliedTokensFetchNumber = fetchNumber
                        tokens = fetchedTokens
                    }
                    if fetchNumber == tokensFetchCount {
                        tokensFetched = true
                    }
                    return
                }
            }
        } catch {
            if fetchNumber == tokensFetchCount {
                tokensFetched = false
            }
            throw error
        }
    }

    /// トークンを発行する。`name` は一覧で見分けるための名前で、空白だけなら名前を送らずサーバーの既定値にする
    func issue(name: String) async {
        runningOperationCount += 1
        defer { runningOperationCount -= 1 }
        do {
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let issuedToken = try await client.issueAPIToken(name: trimmedName.isEmpty ? nil : trimmedName)
            issued = issuedToken
            secretStore.save(issuedToken.secret, issuedToken.token.id)
            tokensMutationCount += 1
            tokensFetched = false
            try await reloadTokens()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            // 無料プランの上限で拒否された時はペイウォールへ誘導する (サーバーの上限判定が正で、アプリ側では数えない)
            if (error as? AlarmifyAPIError)?.isPlanLimitExceeded == true {
                paywallTrigger = .freeQuotaExceeded
            }
        }
    }

    /// そのトークンで登録して、まだ鳴っていないアラームの数。失効の確認に出す。取得に失敗したら `errorMessage` に残して nil を返す
    /// (数が分からないまま「アラームはありません」と同じ確認を出さないため)
    func pendingAlarmCount(tokenID: String) async -> Int? {
        runningOperationCount += 1
        defer { runningOperationCount -= 1 }
        do {
            defer { errorMessage = nil }
            return try await client.pendingAlarmCount(tokenID: tokenID).pendingAlarmCount
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    /// トークンを失効させる。`cancelsAlarms` が true なら、そのトークンで登録してまだ鳴っていないアラームも取り消す。
    /// サーバーは 1 回の要求で取り消す件数に上限を設けているため、残りが 0 になるか取り消しが進まなくなるまで失効の要求を送り直す。
    /// 進まなくなって残った時は、取り消しきれなかった数を `errorMessage` に出す。
    /// アラームも取り消す最初の要求が失敗した時は、サーバーで失効だけが済んでいる場合があるため、id を `unfinishedAlarmCancelTokenIDs` に残す
    func revoke(id: String, cancelsAlarms: Bool) async {
        runningOperationCount += 1
        defer { runningOperationCount -= 1 }
        errorMessage = await revokeAndCancelAlarms(id: id, cancelsAlarms: cancelsAlarms)
    }

    /// 失効の後に取り消しきれなかった `unfinishedAlarmCancelTokenIDs` のトークンのアラームを、トークンごとにもう一度取り消す。
    /// 失効が済んだか分からないトークン (`unconfirmedRevokeTokenIDs`) は、失効の要求から送り直す。
    /// すべて取り消しきれたら `errorMessage` を消し、まだ残るトークンがあれば取り消せなかったことを出す。対象が無ければ何もしない
    func retryCancellingAlarms() async {
        guard !unfinishedAlarmCancelTokenIDs.isEmpty else { return }
        runningOperationCount += 1
        defer { runningOperationCount -= 1 }
        var cancelErrorMessage: String?
        for tokenID in unfinishedAlarmCancelTokenIDs.sorted() where unfinishedAlarmCancelTokenIDs.contains(tokenID) {
            // 前のトークンを待つ間に、アラームを残すと選び直されて対象から外れたトークンは取り消さない
            cancelErrorMessage = await (unconfirmedRevokeTokenIDs.contains(tokenID)
                ? revokeAndCancelAlarms(id: tokenID, cancelsAlarms: true)
                : cancelRemainingAlarms(tokenID: tokenID)) ?? cancelErrorMessage
        }
        errorMessage = cancelErrorMessage
    }

    /// トークン id を失効させ、`cancelsAlarms` が true ならアラームも取り消して、一覧を読み直す。画面に出す説明を返し、すべて済んだら nil を返す。
    /// 失効の要求が失敗した時は一覧を読み直さずに説明を返し、`cancelsAlarms` が true なら id を失効が済んだか分からないトークンとしてやり直しの対象に残す。
    /// サーバーが失効させずに断った時 (`AlarmifyAPIError.rejectsAPITokenRevoke`) と、アラームを残す失効を要求した時 (成否を問わない) は、id をやり直しの対象から外す
    private func revokeAndCancelAlarms(id: String, cancelsAlarms: Bool) async -> String? {
        if !cancelsAlarms {
            // アラームを残すと選び直した時は、その要求が届いたか分からなくても、前に選んだ取り消しをやり直さない。
            // 応答を待つ間にやり直し (`retryCancellingAlarms`) が残すと選んだアラームを取り消さないよう、要求を送る前に外す
            unfinishedAlarmCancelTokenIDs.remove(id)
            unconfirmedRevokeTokenIDs.remove(id)
        }
        do {
            try await client.revokeAPIToken(id: id, cancelsAlarms: cancelsAlarms)
        } catch {
            if (error as? AlarmifyAPIError)?.rejectsAPITokenRevoke == true {
                // サーバーが失効させずに断った時は、送り直しても同じ応答になるため、やり直しの対象から外す
                unfinishedAlarmCancelTokenIDs.remove(id)
                unconfirmedRevokeTokenIDs.remove(id)
            } else if cancelsAlarms {
                // 応答の前に通信が切れた・時間切れになった時も、サーバーは失効を確定させた後に取り消している途中の場合がある。
                // 失効したトークンは一覧から消え、この画面から取り消しをやり直せなくなるため、やり直しの対象に残す
                unfinishedAlarmCancelTokenIDs.insert(id)
                unconfirmedRevokeTokenIDs.insert(id)
            }
            return error.localizedDescription
        }
        unconfirmedRevokeTokenIDs.remove(id)
        // ここから先はサーバーで失効が済んでいる。続きの取り消しに失敗しても、一覧は失効した状態に読み直す
        // 失効させたトークンの平文を表示にも端末にも残さない
        if issued?.token.id == id { issued = nil }
        secretStore.delete(id)
        soundStore.setName(name: nil, tokenID: id)
        tokensMutationCount += 1
        let cancelErrorMessage = cancelsAlarms ? await cancelRemainingAlarms(tokenID: id) : nil
        do {
            try await reloadTokens()
            return cancelErrorMessage
        } catch {
            return cancelErrorMessage ?? error.localizedDescription
        }
    }

    /// 失効済みのトークン tokenID の、取り消しが端末へ届いていないアラームの数を確かめ、0 になるか取り消しが進まなくなる (`cancelProgressed`) まで失効の要求を送り直して取り消す。
    /// 取り消しきれなければ `unfinishedAlarmCancelTokenIDs` に tokenID を残して説明を返し、取り消しきれたら tokenID を除いて nil を返す
    private func cancelRemainingAlarms(tokenID: String) async -> String? {
        do {
            var remainingAlarmCount = try await client.pendingAlarmCount(tokenID: tokenID)
            while remainingAlarmCount.pendingAlarmCount > 0 {
                try await client.revokeAPIToken(id: tokenID, cancelsAlarms: true)
                let previousRemainingAlarmCount = remainingAlarmCount
                remainingAlarmCount = try await client.pendingAlarmCount(tokenID: tokenID)
                guard Self.cancelProgressed(previous: previousRemainingAlarmCount, current: remainingAlarmCount) else { break }
            }
            if remainingAlarmCount.pendingAlarmCount > 0 {
                unfinishedAlarmCancelTokenIDs.insert(tokenID)
            } else {
                unfinishedAlarmCancelTokenIDs.remove(tokenID)
            }
            // ja: トークンを失効させましたが、%lld 件のアラームを取り消せませんでした。もう一度お試しください。
            return remainingAlarmCount.pendingAlarmCount > 0
                ? String(localized: "Revoked the token, but couldn't cancel \(remainingAlarmCount.pendingAlarmCount) alarms. Please try again.")
                : nil
        } catch {
            unfinishedAlarmCancelTokenIDs.insert(tokenID)
            // ja: トークンを失効させましたが、アラームを取り消せませんでした: %@
            return String(localized: "Revoked the token, but couldn't cancel its alarms: \(error.localizedDescription)")
        }
    }

    /// 失効の要求の前の件数 previous から後の件数 current までに取り消しが進んだか。合計か取り消し前の件数のどちらかが減っていれば true。
    /// 取り消しの通知が端末へ届かない間は、取り消しが確定しても合計は変わらず、取り消し前の件数だけが減る。
    /// どちらかの応答に取り消し前の件数が無い時 (サーバーが前の版の時) は、合計だけで決める
    private static func cancelProgressed(previous: PendingAlarmCount, current: PendingAlarmCount) -> Bool {
        if current.pendingAlarmCount < previous.pendingAlarmCount {
            return true
        }
        guard let previousScheduledAlarmCount = previous.scheduledAlarmCount, let currentScheduledAlarmCount = current.scheduledAlarmCount else {
            return false
        }
        return currentScheduledAlarmCount < previousScheduledAlarmCount
    }

    /// トークンの鳴らさない時間帯を保存する。nil で外す。成功したら一覧の該当トークンを応答で置き換える。
    /// 失敗はこの画面の `errorMessage` に残さず投げる (時間帯の画面が自分のエラーとして出し、一覧の画面へ持ち越さないため)
    func updateQuietHours(tokenID: String, quietHours: QuietHours?) async throws {
        runningOperationCount += 1
        defer { runningOperationCount -= 1 }
        let updatedToken = try await client.updateQuietHours(tokenID: tokenID, quietHours: quietHours)
        tokens = tokens.map { $0.id == updatedToken.id ? updatedToken : $0 }
        tokensMutationCount += 1
    }

    /// 発行直後のトークンの平文がこの端末に保存されているか。保存できなかった時 (keychain を扱えない構成、通信をスタブに差し替えている間) は false で、
    /// 画面は今のうちに控えるよう促す
    var issuedSecretSaved: Bool {
        issued.map { secretStore.read($0.token.id) != nil } ?? false
    }

    /// 発行直後の平文表示を閉じる
    func dismissIssued() {
        issued = nil
    }
}
