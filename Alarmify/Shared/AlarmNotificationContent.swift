import Foundation
import UserNotifications
import os

/// Notification Service Extension が受けた push の alarm 指示を AlarmKit に反映し、反映できなかった時だけ通知の副題に失敗を書き込む。
/// 反映できた時は副題を変えない (登録・取り消しのどちらになったかは、Functions が送る通知の本文が伝える)
/// - Parameters:
///   - request: push payload から作った alarm 指示
///   - notificationContent: 表示する通知の内容。副題 (`subtitle`) を書き換える
///   - dependencies: `AlarmKitScheduler.apply` に渡す外部リソース
///   - localizationBundle: 副題の文を表示言語で引くバンドル。既定の `.main` は Extension 自身のバンドルで、Localizable.xcstrings を Resources に持つ
func applyAlarmRequest(
    request: AlarmRequest,
    notificationContent: UNMutableNotificationContent,
    dependencies: AlarmSchedulerDependencies = .live,
    localizationBundle: Bundle = .main
) async {
    do {
        try await AlarmKitScheduler.apply(request, dependencies: dependencies)
    } catch {
        Logger.push.error("Applying alarm request in Notification Service Extension failed: \(error.localizedDescription)")
        // ja: アラームを反映できませんでした: \(error.localizedDescription)
        notificationContent.subtitle = String(localized: "Alarm failed: \(error.localizedDescription)", bundle: localizationBundle)
    }
}
