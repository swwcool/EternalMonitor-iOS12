import XCTest
@testable import EternalMonitor12

final class EMLockTests: XCTestCase {
    func testConcurrentIncrementsAreSerialized() {
        let lock = EMLock(initialState: 0)
        DispatchQueue.concurrentPerform(iterations: 10_000) { _ in
            lock.withLock { $0 += 1 }
        }
        XCTAssertEqual(lock.withLock { $0 }, 10_000)
    }

    func testWithLockReturnsValueAndPropagatesThrows() {
        let lock = EMLock(initialState: "a")
        let value = lock.withLock { state -> String in
            state += "b"
            return state
        }
        XCTAssertEqual(value, "ab")
        XCTAssertEqual(lock.withLock { $0 }, "ab")

        enum SampleError: Error { case expected }
        XCTAssertThrowsError(try lock.withLock { _ -> Void in throw SampleError.expected })
        XCTAssertEqual(lock.withLock { $0 }, "ab")
    }

    func testProtectedStateIsNotCopiedWithLock() {
        let lock = EMLock(initialState: [Int]())
        let alias = lock
        lock.withLock { $0.append(1) }
        alias.withLock { $0.append(2) }
        XCTAssertEqual(lock.withLock { $0 }, [1, 2])
    }
}
