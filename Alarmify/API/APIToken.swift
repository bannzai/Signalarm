import Foundation
import Security

/// バックエンドが発行した API トークン 1 件のメタデータ。
/// 平文の値はサーバーに保存されない (SHA-256 ハッシュと表示用プレフィックスだけを持つ) ため、
/// この型からは平文を復元できない。平文は発行の応答 (`IssuedAPIToken`) でだけ受け取り、発行した端末が `APITokenSecretStore` に保存する
struct APIToken: Identifiable, Equatable, Sendable, Decodable {
    let id: String
    /// 発行時に付ける、サービス名などの表示用の名前 (省略時はサーバー側の既定値 `default`)
    let name: String
    /// 一覧でトークンを見分けるための先頭部分 (例: `alm_9f2c`)
    let prefix: String
    let createdAt: Date
    /// 外部サービスから最後に使われた日時。一度も使われていなければ nil
    let lastUsedAt: Date?
    /// このトークンからのアラームを鳴らさない時間帯。設定していなければ nil (いつでも鳴らす)
    let quietHours: QuietHours?

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case prefix
        case createdAt = "created_at"
        case lastUsedAt = "last_used_at"
        case quietHours = "quiet_hours"
    }
}

/// API トークンごとの「アラームを鳴らさない時間帯」(サーバーの `apiTokens` の `quietHours`)。
/// 発火時刻を `timeZoneIdentifier` の壁時計で見て [`startMinute`, `endMinute`) に入るアラームは、
/// サーバーが受け付けても端末へ届けない (Issue #224)
struct QuietHours: Equatable, Sendable, Decodable {
    /// 時間帯の始まり (0 時からの経過分。この分を含む)
    let startMinute: Int
    /// 時間帯の終わり (0 時からの経過分。この分を含まない)。`startMinute` より小さい時は日付をまたぐ
    let endMinute: Int
    /// 時間帯を判定するタイムゾーンの IANA 名 (例: `Asia/Tokyo`)
    let timeZoneIdentifier: String

    /// `quiet_hours` の JSON のキー
    private enum CodingKeys: String, CodingKey {
        case startMinute = "start_minute"
        case endMinute = "end_minute"
        case timeZoneIdentifier = "time_zone"
    }

    /// 発火日時 `date` がこの時間帯に入るか (サーバーが受け付けても端末で鳴らさないか)。
    /// サーバーの判定 (`firebase/functions/src/lib/quietHours.ts` の `isInQuietHours`) と同じく、`date` を `timeZoneIdentifier` の壁時計で見た分で比べる。
    /// この端末が `timeZoneIdentifier` を知らず判定できない時は nil
    func contains(date: Date) -> Bool? {
        guard let timeZone = TimeZone(identifier: timeZoneIdentifier) else {
            return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = calendar.dateComponents([.hour, .minute], from: date)
        guard let hour = components.hour, let minute = components.minute else {
            return nil
        }
        let minuteOfDay = hour * 60 + minute
        return startMinute < endMinute
            ? minuteOfDay >= startMinute && minuteOfDay < endMinute
            : minuteOfDay >= startMinute || minuteOfDay < endMinute
    }
}

/// 発行の応答でだけ手に入る、平文の値つきの API トークン。
/// `secret` はサーバーから再取得できないため、発行した端末が `APITokenSecretStore` に保存して後から使う。
/// `POST /v1/api-tokens` の応答は入れ子のないオブジェクトのため、メタデータと平文へ分けて受け取る
struct IssuedAPIToken: Equatable, Sendable, Decodable {
    let token: APIToken
    /// 外部サービスの `Authorization: Bearer` に設定する平文の値
    let secret: String

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case prefix
        case createdAt = "created_at"
        /// 応答の `token` は平文の値。トークンのメタデータではない
        case secret = "token"
    }

    init(token: APIToken, secret: String) {
        self.token = token
        self.secret = secret
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // 発行直後は一度も使われておらず時間帯も未設定のため、lastUsedAt と quietHours は nil (応答にも含まれない)
        token = APIToken(
            id: try container.decode(String.self, forKey: .id),
            name: try container.decode(String.self, forKey: .name),
            prefix: try container.decode(String.self, forKey: .prefix),
            createdAt: try container.decode(Date.self, forKey: .createdAt),
            lastUsedAt: nil,
            quietHours: nil
        )
        secret = try container.decode(String.self, forKey: .secret)
    }
}

/// 発行したトークンをそのまま貼って使える `POST /v1/alarms` の curl の例。
/// 宛先は外部サービス向け API (`alarmsApi`)。表示は 1 行に収める (ユーザーがコピーしてそのまま実行できるようにするため)
enum APITokenUsageExample {
    /// 例の fire_in (受信から鳴るまでの秒数)。試した人が鳴るのを待てる長さにするため 1 分にする (owner の指定。2026-12-15)。
    /// 絶対時刻の fire_at にしないのは、コピーした時点の時刻が文字列に固定され、貼って実行するまでに API の下限
    /// (30 秒先。externalApi.ts の MIN_FIRE_AT_LEAD_SECONDS) を割って 400 になるため
    static let fireDelay: TimeInterval = 60

    /// 例に埋め込むアラームのタイトル。試しに送ったアラームだと通知とロック画面で分かる名前にする。外部サービスから送る値のため翻訳対象にしない
    static let title = "Signalarm test"

    /// アラームを登録する API のパス。API のベース URL (`AlarmifyBackend.alarmsAPIBaseURL`) に続ける
    static let path = "v1/alarms"

    /// 例のリクエストの本文 (JSON)。curl の例と、アプリから送る同じリクエスト (`request`) の両方がこの文字列を使う
    static let body = "{\"fire_in\":\(Int(fireDelay)),\"title\":\"\(title)\"}"

    /// - Parameters:
    ///   - secret: `Authorization: Bearer` に埋め込む値 (平文のトークンか、平文が無い時のプレースホルダ)
    static func curl(secret: String, backend: AlarmifyBackend) -> String {
        "curl -X POST \(backend.alarmsAPIBaseURL.absoluteString)/\(path) -H 'Authorization: Bearer \(secret)' -H 'Content-Type: application/json' -d '\(body)'"
    }

    /// curl の例と同じリクエスト。アプリからそのまま送る時に使う
    /// - Parameters:
    ///   - secret: `Authorization: Bearer` に設定する平文のトークン
    static func request(secret: String, backend: AlarmifyBackend) -> URLRequest {
        var request = URLRequest(url: backend.alarmsAPIBaseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(body.utf8)
        return request
    }

    /// 登録の応答からアラームの発火日時 (`fire_at`) を読む。成功 (2xx) でない応答は、アプリ向け API と同じくサーバーのエラー (`error.code` ごとの文) にし、
    /// 成功なのに `fire_at` を読めない応答は本文を添えたエラーにする。
    /// 成功でも `delivery.success_count` が 0 の応答 (push をどの端末にも渡せなかった) は、鳴らないので `notDelivered` にする
    /// (サーバーは配送に失敗しても 2xx を返す。docs/api.md の Response)。`delivery` の無い応答は届いたかが分からないため発火日時を返す
    /// - Parameters:
    ///   - data: 応答の本文。成功の時は `fire_at` (小数秒つきの UTC。docs/api.md の Response) を含む JSON
    ///   - statusCode: 応答の HTTP ステータス
    static func fireDate(responseData data: Data, statusCode: Int) throws -> Date {
        guard (200..<300).contains(statusCode) else {
            let error = URLSessionAlarmifyAPIClient.errorBody(from: data)
            throw AlarmifyAPIError.server(statusCode: statusCode, code: error.code, message: error.message)
        }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard let fireDate = (json?["fire_at"] as? String)
                  .flatMap({ try? Date($0, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) })
        else {
            throw AlarmifyAPIError.invalidResponse(detail: String(decoding: data, as: UTF8.self))
        }
        if let successCount = (json?["delivery"] as? [String: Any])?["success_count"] as? Int, successCount == 0 {
            throw AlarmifyAPIError.notDelivered
        }
        return fireDate
    }
}

/// 発行した API トークンの平文を、発行した端末に保存しておく置き場。
/// サーバーは平文を持たない (ハッシュだけ) ため、発行の画面を閉じた後にもトークンと値入りの curl・レシピをコピーできるよう、
/// 発行した端末の keychain にだけ残す (owner の決定 2026-12-15: https://github.com/bannzai/Signalarm/issues/14#issuecomment-7724226456 )。
/// 別の端末で発行したトークンと、keychain を扱えない構成 (署名なしのビルド等) では値が無く、画面はプレースホルダを出す
struct APITokenSecretStore: Sendable {
    /// トークンの id に平文を結び付けて保存する。同じ id への保存は上書きする (冪等)。保存できなかった時 (keychain を扱えない構成) は何もしない
    var save: @Sendable (_ secret: String, _ tokenID: String) -> Void
    /// トークンの id に結び付けた平文。保存していなければ nil
    var read: @Sendable (_ tokenID: String) -> String?
    /// トークンの id に結び付けた平文を消す。保存していなくても何もしない (冪等)
    var delete: @Sendable (_ tokenID: String) -> Void
    /// 保存した平文をすべて消す (アカウントを削除した時と、別のアカウントへ切り替えた時)
    var deleteAll: @Sendable () -> Void

    /// keychain の項目をこの置き場のものに絞る service 名。配布後に変えると保存済みの平文を読めなくなる
    private static let keychainService = "com.bannzai.Alarmify.apiTokenSecret"

    /// この置き場の項目を指す keychain の検索条件。`tokenID` が nil なら全件
    /// - Parameter service: 項目を絞る service 名。アプリは `keychainService`、テストはアプリの保存を消さないよう別の名前を渡す
    private static func keychainQuery(service: String, tokenID: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        if let tokenID {
            query[kSecAttrAccount as String] = tokenID
        }
        return query
    }

    /// この端末の keychain に保存する置き場。項目は service が `keychainService`、account がトークンの id、値が平文 (UTF-8)。
    /// 画面を開いている間 (ロック解除中) にしか読まないため WhenUnlocked、発行した端末でだけ使えればよく iCloud やバックアップの復元で
    /// 別の端末へ移す必要が無いため ThisDeviceOnly にする (同期もしない)
    static let keychain = keychainStore(service: keychainService)

    /// 指定した service 名の項目を使う keychain の置き場。アプリは `keychain` を使い、テストは別の service 名で作る
    /// - Parameter service: 項目を絞る service 名
    static func keychainStore(service: String) -> APITokenSecretStore {
        APITokenSecretStore(
        save: { secret, tokenID in
            var attributes = keychainQuery(service: service, tokenID: tokenID)
            attributes[kSecValueData as String] = Data(secret.utf8)
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            if SecItemAdd(attributes as CFDictionary, nil) == errSecDuplicateItem {
                _ = SecItemUpdate(keychainQuery(service: service, tokenID: tokenID) as CFDictionary, [kSecValueData as String: Data(secret.utf8)] as CFDictionary)
            }
        },
        read: { tokenID in
            var query = keychainQuery(service: service, tokenID: tokenID)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var item: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data, !data.isEmpty else { return nil }
            return String(decoding: data, as: UTF8.self)
        },
        delete: { tokenID in
            _ = SecItemDelete(keychainQuery(service: service, tokenID: tokenID) as CFDictionary)
        },
        deleteAll: {
            _ = SecItemDelete(keychainQuery(service: service, tokenID: nil) as CFDictionary)
        }
        )
    }

    /// 何も保存しない置き場。通信をスタブに差し替えている間 (開発者メニュー) に使い、偽のトークンを keychain に残さない
    static let disabled = APITokenSecretStore(save: { _, _ in }, read: { _ in nil }, delete: { _ in }, deleteAll: {})

    /// 画面が使う置き場。通信をスタブに差し替えている間は `disabled`、それ以外は `persistent`
    /// - Parameters:
    ///   - stubAPIClient: 開発者メニューの「通信をスタブに差し替える」の値。切り替わるため、呼ぶ側は保持せず毎回渡す
    ///   - persistent: スタブでない時に使う置き場。アプリは既定の `keychain` を使い、テストは keychain を扱えない構成でも確かめられるよう差し替える
    static func selected(stubAPIClient: Bool, persistent: APITokenSecretStore = .keychain) -> APITokenSecretStore {
        stubAPIClient ? .disabled : persistent
    }

    /// 一覧の順で最初に平文が保存されているトークンの平文。1 件も無ければ nil (別の端末で発行したトークンだけの時等)
    /// - Parameter tokens: サインイン中のアカウントのトークン一覧。連携レシピに埋める 1 件を選ぶのに使う
    func firstSecret(tokens: [APIToken]) -> String? {
        tokens.lazy.compactMap { read($0.id) }.first
    }
}
