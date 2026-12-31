import XCTest
@testable import EternalMonitor12

final class EMSelfCheckTests: XCTestCase {
    func testAllSelfChecksPass() {
        let results = EMSelfCheck.runAll()
        XCTAssertFalse(results.isEmpty)
        for result in results {
            XCTAssertTrue(result.passed, "\(result.name) failed: \(result.detail)")
        }
    }
}
