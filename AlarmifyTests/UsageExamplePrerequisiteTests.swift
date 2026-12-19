import AlarmKit
import UserNotifications
import XCTest
@testable import Alarmify

/// オンボーディングのトークンの画面で、例のリクエストを送る前に要る操作の判定のテスト
final class UsageExamplePrerequisiteTests: XCTestCase {
    /// 両方の権限があれば送ってよい。仮の許可 (provisional / ephemeral) の通知も届くため送ってよい
    func testReadyWhenAlarmsAndNotificationsAreAllowed() {
        for notification in [UNAuthorizationStatus.authorized, .provisional, .ephemeral] {
            XCTAssertEqual(UsageExamplePrerequisite.evaluate(alarm: .authorized, notification: notification), .ready, "\(notification.rawValue)")
        }
    }

    /// AlarmKit の権限が無ければ、通知の状態に関わらず先にアラームの権限を求める (拒否済みなら設定へ)
    func testAlarmAuthorizationIsCheckedFirst() {
        for notification in [UNAuthorizationStatus.authorized, .denied, .notDetermined] {
            XCTAssertEqual(UsageExamplePrerequisite.evaluate(alarm: .notDetermined, notification: notification), .requestAlarms, "\(notification.rawValue)")
            XCTAssertEqual(UsageExamplePrerequisite.evaluate(alarm: .denied, notification: notification), .openSettingsForAlarms, "\(notification.rawValue)")
        }
    }

    /// アラームの権限があっても、通知の権限が無ければ送らない (未確認なら求め、拒否済みなら設定へ)
    func testNotificationAuthorizationIsRequiredAfterAlarms() {
        XCTAssertEqual(UsageExamplePrerequisite.evaluate(alarm: .authorized, notification: .notDetermined), .requestNotifications)
        XCTAssertEqual(UsageExamplePrerequisite.evaluate(alarm: .authorized, notification: .denied), .openSettingsForNotifications)
    }
}
