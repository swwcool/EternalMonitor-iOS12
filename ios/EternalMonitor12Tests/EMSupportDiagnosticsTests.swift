import XCTest
@testable import EternalMonitor12

/// Stage 4.6 test-assist: diagnostics lines must be timestamped and keep
/// level/category/transport so real-device logs can be read in the app.
final class EMSupportDiagnosticsTests: XCTestCase {
    func testRecentLinesCarryTimestampLevelCategoryAndTransport() {
        let marker = "diag-test-\(UUID().uuidString)"
        SupportDiagnostics.shared.record(
            "warning", "quality",
            "transport=usb event=auto_downgrade before_quality=超清 1600×1200 after_quality=高清 1280×960 \(marker)"
        )
        let lines = SupportDiagnostics.shared.recentLines(limit: 100)
        guard let line = lines.last(where: { $0.contains(marker) }) else {
            XCTFail("Recorded line not found in recentLines")
            return
        }
        let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true).map(String.init)
        XCTAssertEqual(parts.count, 4, "expected: time level [category] message, got: \(line)")
        XCTAssertNotNil(parts[0].range(of: #"^\d{2}:\d{2}:\d{2}\.\d{3}$"#, options: .regularExpression),
                        "timestamp prefix missing: \(line)")
        XCTAssertEqual(parts[1], "warning")
        XCTAssertEqual(parts[2], "[quality]")
        XCTAssertTrue(parts[3].contains("transport=usb"))
        XCTAssertTrue(parts[3].contains("before_quality="))
        XCTAssertTrue(parts[3].contains("after_quality="))
        XCTAssertTrue(SupportDiagnostics.shared.recentText(limit: 100).contains(marker))
    }

    func testWiFiAndUSBTagsAreDistinctInRecentLines() {
        let marker = "diag-tag-\(UUID().uuidString)"
        SupportDiagnostics.shared.record("info", "fps", "transport=wifi negotiated=1600x1200 decoded_fps=30.0 \(marker)")
        SupportDiagnostics.shared.record("info", "fps", "transport=usb negotiated=1600x1200 decoded_fps=29.8 \(marker)")
        let text = SupportDiagnostics.shared.recentText(limit: 50)
        XCTAssertTrue(text.contains("transport=wifi negotiated=1600x1200 decoded_fps=30.0 \(marker)"))
        XCTAssertTrue(text.contains("transport=usb negotiated=1600x1200 decoded_fps=29.8 \(marker)"))
    }
}
