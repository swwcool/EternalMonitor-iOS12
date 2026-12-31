import XCTest
@testable import EternalMonitor12

final class EMLoggerTests: XCTestCase {
    func testAllLevelsEmitWithoutCrashing() {
        let logger = EMLogger(subsystem: "com.eternal.monitor.tests", category: "compat")
        logger.debug("debug message")
        logger.info("info message")
        logger.notice("notice message")
        logger.warning("warning message")
        logger.error("error message")
        logger.fault("fault message")
    }
}
