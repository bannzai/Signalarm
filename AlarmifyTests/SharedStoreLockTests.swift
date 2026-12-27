import XCTest
import os
@testable import Alarmify

/// App Group の共有ストアの書き換えを直列化するロックのテスト。
/// flock は同じプロセス内でも open し直した記述子どうしで待ち合うため、2 つのスレッドで重ねて取り合って順序を確かめる
final class SharedStoreLockTests: XCTestCase {
    func testWithLockRunsOverlappingCallersOneAtATime() {
        let lock = SharedStoreLock(
            fileURL: FileManager.default.temporaryDirectory.appending(path: "SharedStoreLockTests.\(UUID().uuidString).lock")
        )
        let order = OSAllocatedUnfairLock(initialState: [String]())
        let firstEntered = expectation(description: "first entered the lock")
        let secondFinished = expectation(description: "second finished")
        let workers = DispatchQueue(label: "SharedStoreLockTests", attributes: .concurrent)

        workers.async {
            lock.withLock {
                order.withLock { $0.append("first-begin") }
                firstEntered.fulfill()
                Thread.sleep(forTimeInterval: 0.3)
                order.withLock { $0.append("first-end") }
            }
        }
        wait(for: [firstEntered], timeout: 2)
        workers.async {
            lock.withLock {
                order.withLock { $0.append("second") }
            }
            secondFinished.fulfill()
        }
        wait(for: [secondFinished], timeout: 2)

        XCTAssertEqual(order.withLock { $0 }, ["first-begin", "first-end", "second"])
    }

    /// 相手がロックを持ち続けても、timeout を過ぎたらロックなしで実行する (アラームの登録を止めない)
    func testWithLockAcrossSuspensionRunsTheBodyAfterTheTimeout() async {
        let lock = SharedStoreLock(
            fileURL: FileManager.default.temporaryDirectory.appending(path: "SharedStoreLockTests.\(UUID().uuidString).lock"),
            // 待ちきれずに実行するまでを短くするための、テストの待ち時間
            suspensionTimeout: .milliseconds(200)
        )
        let start = ContinuousClock.now

        let elapsed = await lock.withLockAcrossSuspension {
            await lock.withLockAcrossSuspension { ContinuousClock.now - start }
        }

        XCTAssertGreaterThanOrEqual(elapsed, .milliseconds(200))
        XCTAssertLessThan(elapsed, .seconds(5))
    }

    /// 待ちきれずに実行した body の失敗は、その後もロックを取れなければそのまま投げる
    func testWithLockAcrossSuspensionRethrowsTheUnlockedFailureWhileTheLockIsHeld() async {
        let lock = SharedStoreLock(
            fileURL: FileManager.default.temporaryDirectory.appending(path: "SharedStoreLockTests.\(UUID().uuidString).lock"),
            // 待ちきれずに実行するまでを短くするための、テストの待ち時間
            suspensionTimeout: .milliseconds(100)
        )
        let runCount = OSAllocatedUnfairLock(initialState: 0)

        await lock.withLockAcrossSuspension {
            do {
                try await lock.withLockAcrossSuspension {
                    runCount.withLock { $0 += 1 }
                    throw CancellationError()
                }
                XCTFail("Expected the body's error to be rethrown")
            } catch {
                XCTAssertTrue(error is CancellationError)
            }
        }

        XCTAssertEqual(runCount.withLock { $0 }, 1)
    }

    /// 待ちきれずに実行した body が失敗しても、その後にロックを取れたら実行し直し、後の回の結果を返す
    func testWithLockAcrossSuspensionReturnsTheRetriedResultAfterAnUnlockedFailure() async throws {
        let lock = SharedStoreLock(
            fileURL: FileManager.default.temporaryDirectory.appending(path: "SharedStoreLockTests.\(UUID().uuidString).lock"),
            // 待ちきれずに実行するまでを短くするための、テストの待ち時間
            suspensionTimeout: .milliseconds(500)
        )
        let runCount = OSAllocatedUnfairLock(initialState: 0)
        let holderEntered = expectation(description: "holder entered")
        let holder = Task {
            await lock.withLockAcrossSuspension {
                holderEntered.fulfill()
                while runCount.withLock({ $0 }) == 0 {
                    try? await Task.sleep(for: .milliseconds(10))
                }
            }
        }
        await fulfillment(of: [holderEntered], timeout: 2)

        let result = try await lock.withLockAcrossSuspension {
            let count = runCount.withLock { $0 += 1; return $0 }
            if count == 1 { throw CancellationError() }
            return count
        }
        await holder.value

        XCTAssertEqual(result, 2)
    }

    /// ロックファイルを開けない時 (置き場のディレクトリが無い) も、ロックなしで実行する
    func testWithLockAcrossSuspensionRunsTheBodyWhenTheFileCannotBeOpened() async {
        let isRun = await SharedStoreLock(
            fileURL: FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/missing.lock")
        ).withLockAcrossSuspension { true }

        XCTAssertTrue(isRun)
    }

    func testWithLockWithoutAFileRunsTheBodyDirectly() {
        XCTAssertEqual(SharedStoreLock(fileURL: nil).withLock { 42 }, 42)
    }
}
