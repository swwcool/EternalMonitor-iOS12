import XCTest
import Network
@testable import EternalMonitor12

final class EMNetworkPathTests: XCTestCase {
    func testNilPathIsUnsatisfiedAndUnavailable() {
        XCTAssertTrue(EMNetworkPath.isUnsatisfied(nil))
        XCTAssertFalse(EMNetworkPath.isSatisfied(nil))
        XCTAssertEqual(EMNetworkPath.unavailableKind(for: nil), .pathUnavailable)
    }

    func testLocalNetworkDeniedOnlyReportedOnIOS14_2AndLater() {
        let monitor = NWPathMonitor()
        let queue = DispatchQueue(label: "EMNetworkPathTests")
        let expectation = self.expectation(description: "path update")
        var observedPath: NWPath?

        monitor.pathUpdateHandler = { path in
            if observedPath == nil {
                observedPath = path
                expectation.fulfill()
            }
        }
        monitor.start(queue: queue)
        wait(for: [expectation], timeout: 5)
        monitor.cancel()

        guard let path = observedPath else {
            XCTFail("NWPathMonitor did not report a path")
            return
        }
        // On a simulator the path is satisfied; the compatibility helper must
        // agree with NWPath.status and must never report localNetworkDenied
        // unless the OS actually says so.
        XCTAssertEqual(EMNetworkPath.isUnsatisfied(path), path.status != .satisfied)
        if #available(iOS 14.2, *) {
            let expected: EMNetworkPath.UnavailableKind =
                (path.status != .satisfied && path.unsatisfiedReason == .localNetworkDenied)
                    ? .localNetworkDenied : .pathUnavailable
            XCTAssertEqual(EMNetworkPath.unavailableKind(for: path), expected)
        } else {
            XCTAssertEqual(EMNetworkPath.unavailableKind(for: path), .pathUnavailable)
        }
    }
}
