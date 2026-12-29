import Foundation

/// サーバーからの push に含まれる、AlarmKit へ反映する 1 件のアラーム指示。
/// push payload の `alarm` キー配下の JSON を表す。schedule は fire_at 必須、cancel は id だけで足りる
///
/// ```json
/// { "alarm": { "id": "<UUID>", "action": "schedule", "fire_at": "2026-09-03T07:00:00Z", "title": "Deploy finished", "sound": "my_voice", "token_id": "<API トークンの id>", "generation": "2026-09-02T00:00:00.123Z" } }
/// ```
struct AlarmRequest: Equatable, Sendable {
    /// Codable は適用結果の報告 (`AlarmApplyReport`) の保存と、履歴 (`AlarmHistoryEntry`) の受信で使う
    enum Action: String, Codable, Sendable {
        case schedule
        case cancel
    }

    static let payloadKey = "alarm"

    var id: UUID
    var action: Action
    /// schedule の発火日時 (ISO 8601 の `fire_at`)。cancel では nil
    var fireDate: Date?
    var title: String?
    /// 音を鳴らさず、画面とバイブだけで知らせるアラームか。payload の `silent` が無い時は false (`AlarmSoundStore.fileName` が選ぶ音で鳴らす)
    var silent: Bool
    /// この指示を決めた、サーバー側のアラームの状態の世代 (ミリ秒までの ISO 8601 の `generation`)。同じ id の指示の新旧を比べるのに使う。
    /// 世代を送らないサーバーの payload では nil
    var generation: Date?
    /// API の要求が指定した、アプリに登録した音の名前。指定が無ければ nil
    var soundName: String?
    /// アラームを登録した API トークンの id。payload の `token_id` が無い時は nil (トークンに割り当てた音を使わない)
    var tokenID: String?

    /// push の userInfo 全体から生成する。`alarm` キーが無い・形式不正なら nil
    init?(userInfo: [AnyHashable: Any]) {
        guard let payload = userInfo[Self.payloadKey] as? [String: Any] else { return nil }
        self.init(payload: payload)
    }

    /// `alarm` キー配下の辞書から生成する。必須項目の欠落・型不一致・日時の形式不正は nil
    init?(payload: [String: Any]) {
        guard let idString = payload["id"] as? String, let id = UUID(uuidString: idString) else { return nil }
        guard let actionString = payload["action"] as? String, let action = Action(rawValue: actionString) else { return nil }
        var fireDate: Date?
        if let fireAt = payload["fire_at"] {
            guard let fireAtString = fireAt as? String, let date = ISO8601DateFormatter().date(from: fireAtString) else { return nil }
            fireDate = date
        }
        if action == .schedule && fireDate == nil { return nil }
        var silent = false
        if let silentValue = payload["silent"] {
            guard let isSilent = silentValue as? Bool else { return nil }
            silent = isSilent
        }
        var generation: Date?
        if let generationValue = payload["generation"] {
            guard let generationString = generationValue as? String,
                  let date = try? Date(generationString, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) else { return nil }
            generation = date
        }
        self.id = id
        self.action = action
        self.fireDate = fireDate
        self.title = payload["title"] as? String
        self.silent = silent
        self.generation = generation
        // 音を選ぶ手掛かりだけの値のため、文字列でなくても指示を弾かず、次の優先の音で鳴らす
        self.soundName = payload["sound"] as? String
        self.tokenID = payload["token_id"] as? String
    }
}
