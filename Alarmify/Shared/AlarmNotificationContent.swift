import Foundation
import UserNotifications
import os

/// Notification Service Extension が受けた push の alarm 指示を AlarmKit に反映し、結果を通知の副題に書き込む。
/// 登録できた時は鳴る日時を書く (本文は外部サービスが送ったタイトルだけで、通知を見てもいつ鳴るかが分からないため。owner の指摘 2026-12-15)。
/// 取り消しできた時は副題を変えない (取り消したことは Functions が送る通知の本文が伝える)。反映できなかった時は失敗を書く。
/// 古い指示として捨てた時も副題を変えない (その日時には鳴らないため)
/// - Parameters:
///   - request: push payload から作った alarm 指示
///   - notificationContent: 表示する通知の内容。副題 (`subtitle`) を書き換える
///   - dependencies: `AlarmKitScheduler.apply` に渡す外部リソース
///   - localizationBundle: 副題の文を表示言語で引くバンドル。既定の `.main` は Extension 自身のバンドルで、Localizable.xcstrings を Resources に持つ
///   - fireDateFormat: 副題に書く鳴る日時の書式。既定は端末のロケールとタイムゾーンで月日と時分を出す (別の日に鳴るアラームも区別できるよう日付を省かない)
func applyAlarmRequest(
    request: AlarmRequest,
    notificationContent: UNMutableNotificationContent,
    dependencies: AlarmSchedulerDependencies = .live,
    localizationBundle: Bundle = .main,
    fireDateFormat: Date.FormatStyle = .dateTime.month(.abbreviated).day().hour().minute()
) async {
    do {
        if try await AlarmKitScheduler.apply(request, dependencies: dependencies), request.action == .schedule, let fireDate = request.fireDate {
            // ja: %@ に鳴ります
            notificationContent.subtitle = String(localized: "Rings \(fireDate.formatted(fireDateFormat))", bundle: localizationBundle)
        }
    } catch {
        Logger.push.error("Applying alarm request in Notification Service Extension failed: \(error.localizedDescription)")
        // ja: アラームを反映できませんでした: \(error.localizedDescription)
        notificationContent.subtitle = String(localized: "Alarm failed: \(error.localizedDescription)", bundle: localizationBundle)
    }
}
