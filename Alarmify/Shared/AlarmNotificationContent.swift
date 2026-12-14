import Foundation
import UserNotifications
import os

/// Notification Service Extension が受けた push の alarm 指示を AlarmKit に反映し、その結果を通知の副題に書き込む。
/// - Parameters:
///   - request: push payload から作った alarm 指示
///   - notificationContent: 表示する通知の内容。副題 (`subtitle`) を書き換える
///   - dependencies: `AlarmKitScheduler.apply` に渡す外部リソース
///   - localizationBundle: 副題の文を表示言語で引くバンドル
func applyAlarmRequest(
    request: AlarmRequest,
    notificationContent: UNMutableNotificationContent,
    dependencies: AlarmSchedulerDependencies = .live,
    localizationBundle: Bundle = .main
) async {
    do {
        try await AlarmKitScheduler.apply(request, dependencies: dependencies)
        // 検証中は通知本文に結果を出し、端末上で成否を目視できるようにする
        notificationContent.subtitle = "Alarm scheduled"
    } catch {
        Logger.push.error("Applying alarm request in Notification Service Extension failed: \(error.localizedDescription)")
        notificationContent.subtitle = "Alarm failed: \(error.localizedDescription)"
    }
}
