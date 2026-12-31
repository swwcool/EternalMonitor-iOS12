import XCTest
@testable import EternalMonitor12

final class EMConnectionControllerTests: XCTestCase {
    func testHelloIdentityIsH264OnlyAnd1024x768At30FPS() {
        let identity = EMConnectionController.makeIdentity()
        XCTAssertEqual(identity.decoderCaps, Hello2.capDecodeH264)
        XCTAssertEqual(identity.decoderCaps & Hello2.capDecodeHEVC, 0, "A7 has no HEVC hardware decoder")
        XCTAssertEqual(identity.decoderCaps & Hello2.capDecodeHEVC10Bit, 0)
        XCTAssertEqual(identity.screenPxW, 1024)
        XCTAssertEqual(identity.screenPxH, 768)
        XCTAssertEqual(identity.preferredFPS, 30)
    }

    func testHelloIdentityDoesNotAdvertisePointerOrAudioOrInput() {
        let caps = EMConnectionController.makeIdentity().featureCaps
        XCTAssertEqual(caps & Hello2.featureWantsInput, 0)
        XCTAssertEqual(caps & Hello2.featureWantsAudio, 0)
        XCTAssertEqual(caps & Hello2.featureDrawsPointer, 0)
        XCTAssertEqual(caps & Hello2.featureDeck, 0)
        XCTAssertNotEqual(caps & Hello2.featureSupportsNack, 0)
    }

    func testDisconnectFromIdlePublishesIdle() {
        let controller = EMConnectionController()
        let expectation = self.expectation(description: "idle state published")
        controller.onStateChange = { state in
            if state == .idle { expectation.fulfill() }
        }
        controller.disconnect()
        wait(for: [expectation], timeout: 2)
    }
}
