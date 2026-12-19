import Foundation

/// アプリ → バックエンドの通信で発生したエラー。
/// サーバーが返したメッセージは加工せずそのまま保持する。画面には `error.code` ごとの表示言語の文を出し、
/// アプリが知らない code の時だけサーバーのメッセージ (英語) を出す
enum AlarmifyAPIError: Error, Equatable, LocalizedError {
    /// Firebase Auth のサインインが終わっておらず、ID トークンを付けられない
    case notSignedIn
    /// HTTP のエラー応答。code はサーバーが返した `error.code` (`plan_limit_exceeded` 等。無ければ nil)、
    /// message はサーバーが返した内容 (JSON の `error.message`、無ければ body の生文字列)
    case server(statusCode: Int, code: String?, message: String)
    /// 応答が期待した JSON ではない
    case invalidResponse(detail: String)
    /// 外部サービス向け API (`POST /v1/alarms`) は受け付けたが、どの端末にも届けられなかった (応答の `delivery.success_count` が 0)
    case notDelivered

    /// プランの上限に達した応答のコード。無料プランのトークン数・月間のアラーム数の上限 (functions/src/lib/plan.ts) で返る
    static let planLimitExceededCode = "plan_limit_exceeded"

    /// アラームがサーバーに無い応答のコード (アプリからの取り消し `POST /v1/alarms/{id}/cancel` と適用結果の報告が返す)
    static let alarmNotFoundCode = "alarm_not_found"

    /// アラームがサーバーに無い応答かどうか。テストアラームなどサーバーを通さずに登録したアラームを取り消した時に返る
    var isAlarmNotFound: Bool {
        if case .server(404, Self.alarmNotFoundCode?, _) = self {
            return true
        }
        return false
    }

    /// プランの上限に達した応答かどうか。ペイウォールへ誘導する判定に使う
    var isPlanLimitExceeded: Bool {
        if case .server(_, Self.planLimitExceededCode?, _) = self {
            return true
        }
        return false
    }

    /// 適用結果の報告 (`POST /v1/alarms/{id}/device-reports`) をサーバーが受け付けない応答のコード。
    /// アラームがサーバーに無い (`alarm_not_found`)、この端末が登録されていない (`device_not_found`)、
    /// 再スケジュール後に届いた前の登録の報告 (`alarm_revision_mismatch`)、内容がスキーマに合わない (`invalid_argument`)
    static let alarmApplyReportRejectedCodes: Set<String> = [alarmNotFoundCode, "device_not_found", "alarm_revision_mismatch", "invalid_argument"]

    /// 適用結果の報告を送り直しても受け付けられない応答かどうか。報告をキューから捨ててよい判定に使う (残すと後ろの報告まで止める)。
    /// 同じ 404 でも code が `not_found` の応答はエンドポイント自体が無い古いデプロイの appApi から来るため対象にせず、報告を残して後で送り直す
    var rejectsAlarmApplyReport: Bool {
        if case .server(_, let code?, _) = self {
            return Self.alarmApplyReportRejectedCodes.contains(code)
        }
        return false
    }

    /// トークンの失効 (`DELETE /v1/api-tokens/{id}`) を、サーバーが失効させる前に断る応答のコード。
    /// トークンが無い (`not_found`)、問い合わせの値がスキーマに合わない (`invalid_argument`)
    static let apiTokenRevokeRejectedCodes: Set<String> = ["not_found", "invalid_argument"]

    /// トークンの失効を、サーバーが失効させずに断った応答かどうか。送り直しても同じ応答になるため、取り消しのやり直しの対象から外す判定に使う
    var rejectsAPITokenRevoke: Bool {
        if case .server(_, let code?, _) = self {
            return Self.apiTokenRevokeRejectedCodes.contains(code)
        }
        return false
    }

    /// 匿名アカウントの統合 (`POST /v1/account/merge`) をサーバーが受け付けない応答のコード。
    /// 統合元の ID トークンが期限切れ・匿名でない (`invalid_anonymous_id_token`)、統合先が匿名 (`merge_target_anonymous`)、
    /// 統合先が削除処理中 (`account_deleted`)、内容がスキーマに合わない (`invalid_argument`)
    static let anonymousAccountMergeRejectedCodes: Set<String> = ["invalid_anonymous_id_token", "merge_target_anonymous", "account_deleted", "invalid_argument"]

    /// 匿名アカウントの統合を送り直しても受け付けられない応答かどうか。送り直しを止めてよい判定に使う
    var rejectsAnonymousAccountMerge: Bool {
        if case .server(_, let code?, _) = self {
            return Self.anonymousAccountMergeRejectedCodes.contains(code)
        }
        return false
    }

    var errorDescription: String? {
        switch self {
        case .notSignedIn:
            // ja: サインインが完了していません
            return String(localized: "Not signed in")
        case .server(let statusCode, let code, let message):
            guard let resource = Self.serverErrorMessageResource(code: code) else {
                return "HTTP \(statusCode): \(message)"
            }
            return String(localized: resource)
        case .invalidResponse(let detail):
            return detail
        case .notDelivered:
            // ja: リクエストは受け付けられましたが、この iPhone に届けられませんでした。少し待ってからもう一度お試しください。
            return String(localized: "The request was accepted, but it couldn't reach this iPhone. Wait a moment and try again.")
        }
    }

    /// サーバーの `error.code` に対応する、画面に出す文。アプリが知らない code と code が無い応答には nil を返す
    static func serverErrorMessageResource(code: String?) -> LocalizedStringResource? {
        switch code {
        case "unauthenticated":
            // ja: サインインを確認できませんでした。時間をおいてもう一度お試しください。
            return LocalizedStringResource("Couldn't verify your sign-in. Please try again later.")
        case "app_check_required", "app_check_invalid":
            // ja: このアプリを確認できませんでした。最新版に更新してからもう一度お試しください。
            return LocalizedStringResource("Couldn't verify this app. Please update to the latest version and try again.")
        case planLimitExceededCode:
            // ja: 現在のプランの上限に達しました。
            return LocalizedStringResource("You've reached the limit of your current plan.")
        case "device_limit_exceeded":
            // ja: 登録できる端末の数の上限に達しました。
            return LocalizedStringResource("You've reached the maximum number of devices.")
        case "no_device_registered":
            // ja: この iPhone がまだ登録されていないため、アラームを届けられません。少し待ってからもう一度お試しください。
            return LocalizedStringResource("This iPhone isn't registered yet, so the alarm can't be delivered. Wait a moment and try again.")
        case "invalid_argument":
            // ja: リクエストに正しくない値が含まれています。
            return LocalizedStringResource("The request contains an invalid value.")
        case "rate_limited":
            // ja: リクエストが多すぎます。しばらく待ってからもう一度お試しください。
            return LocalizedStringResource("Too many requests. Please wait a moment and try again.")
        case "account_deleted":
            // ja: このアカウントは削除されています。
            return LocalizedStringResource("This account has been deleted.")
        case "internal":
            // ja: サーバーでエラーが発生しました。時間をおいてもう一度お試しください。
            return LocalizedStringResource("Something went wrong on the server. Please try again later.")
        default:
            return nil
        }
    }
}
