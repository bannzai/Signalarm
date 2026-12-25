import StoreKit
import XCTest
@testable import Alarmify

/// 開発者メニューを解放する配布の判定のテスト。App Store 版で解放されると、検証用の操作が利用者に見えるため、環境ごとに確かめる
final class DeveloperMenuTests: XCTestCase {
    /// TestFlight の環境で解放する
    func testSandboxIsTestFlight() {
        XCTAssertTrue(DeveloperMenu.isTestFlight(environment: .sandbox))
    }

    /// App Store・Xcode・未知の環境では解放しない
    func testOtherEnvironmentsAreNotTestFlight() {
        for environment in [AppStore.Environment.production, .xcode, AppStore.Environment(rawValue: "Unknown")] {
            XCTAssertFalse(DeveloperMenu.isTestFlight(environment: environment), environment.rawValue)
        }
    }
}
