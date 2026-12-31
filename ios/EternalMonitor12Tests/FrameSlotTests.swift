import XCTest
import CoreVideo
@testable import EternalMonitor12

final class FrameSlotTests: XCTestCase {
    private func makeBuffer(_ width: Int = 16, _ height: Int = 16) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                         kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                         nil, &buffer)
        XCTAssertEqual(status, kCVReturnSuccess)
        return try XCTUnwrap(buffer)
    }

    func testStoresAndTakesNewestFrame() throws {
        let slot = FrameSlot()
        let first = try makeBuffer(16, 16)
        let second = try makeBuffer(32, 32)
        XCTAssertTrue(slot.set(first, sequence: 1))
        XCTAssertTrue(slot.set(second, sequence: 2))
        let taken = try XCTUnwrap(slot.take())
        XCTAssertEqual(CVPixelBufferGetWidth(taken), 32)
        XCTAssertNil(slot.take(), "take() consumes the pending frame")
    }

    func testRejectsOutOfOrderFrame() throws {
        let slot = FrameSlot()
        let newer = try makeBuffer(32, 32)
        let older = try makeBuffer(16, 16)
        XCTAssertTrue(slot.set(newer, sequence: 5))
        XCTAssertFalse(slot.set(older, sequence: 4))
        let taken = try XCTUnwrap(slot.take())
        XCTAssertEqual(CVPixelBufferGetWidth(taken), 32)
    }

    func testOnFrameStoredFiresOnlyWhenAccepted() throws {
        let slot = FrameSlot()
        var calls = 0
        slot.onFrameStored = { calls += 1 }
        let buffer = try makeBuffer()
        XCTAssertTrue(slot.set(buffer, sequence: 10))
        XCTAssertFalse(slot.set(buffer, sequence: 9))
        XCTAssertEqual(calls, 1)
    }
}
