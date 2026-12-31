import XCTest
import CoreVideo
import VideoToolbox
@testable import EternalMonitor12

/// Runs the migrated VideoDecoder through the real VideoToolbox path against
/// the repository's 64x64 H.264 fixture. In the simulator this uses the
/// software decoder (the same fallback the EnableHardware specification is
/// designed to allow); on an A7 device it uses the hardware H.264 decoder.
final class VideoDecoderCompatTests: XCTestCase {
    func testDecodesH264FixtureToNV12() throws {
        let url = try XCTUnwrap(
            Bundle(for: VideoDecoderCompatTests.self).url(forResource: "single_idr_64x64", withExtension: "h264"),
            "single_idr_64x64.h264 missing from the test bundle"
        )
        let data = try Data(contentsOf: url)
        let decoder = VideoDecoder()
        defer { decoder.shutdown() }

        let decoded = expectation(description: "one H.264 frame decoded")
        var format: OSType = 0
        var width = 0
        var height = 0
        decoder.onFrameDecoded = { pixelBuffer, _, _ in
            format = CVPixelBufferGetPixelFormatType(pixelBuffer)
            width = CVPixelBufferGetWidth(pixelBuffer)
            height = CVPixelBufferGetHeight(pixelBuffer)
            decoded.fulfill()
        }
        decoder.decode(packet: FramePacket(
            seq: 1,
            timestampUs: 0,
            data: data,
            width: 64,
            height: 64,
            isKeyframe: true,
            streamEpoch: 0
        ))
        wait(for: [decoded], timeout: 15)
        XCTAssertEqual(width, 64)
        XCTAssertEqual(height, 64)
        XCTAssertEqual(format, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
    }
}
