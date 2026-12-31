import XCTest
import CoreMedia
import VideoToolbox
@testable import EternalMonitor12

final class EMVideoToolboxCompatTests: XCTestCase {
    func testDecoderSpecificationMatchesAvailability() {
        let specification = EMVideoToolboxCompat.decoderSpecification(enableHardware: true)
        if #available(iOS 17.0, *) {
            let dictionary = specification as? [String: Bool]
            XCTAssertEqual(dictionary?.count, 1)
            XCTAssertEqual(dictionary?.keys.first,
                           kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder as String)
            XCTAssertEqual(dictionary?.values.first, true)
        } else {
            XCTAssertNil(specification)
        }
    }

    func testCreateDecompressionSessionReportsFailureForInvalidFormat() throws {
        guard let format = try makePlaceholderFormat() else {
            throw XCTSkip("Placeholder H.264 parameter sets were rejected before session creation")
        }
        let result = EMVideoToolboxCompat.createDecompressionSession(
            formatDescription: format,
            imageBufferAttributes: nil
        )
        XCTAssertNotEqual(result.status, noErr)
    }

    private func makePlaceholderFormat() throws -> CMVideoFormatDescription? {
        let sps: [UInt8] = [0x67, 0x42, 0x00, 0x0a]
        let pps: [UInt8] = [0x68, 0xce, 0x38, 0x80]
        var format: CMVideoFormatDescription?
        let status = sps.withUnsafeBufferPointer { spsBuffer in
            pps.withUnsafeBufferPointer { ppsBuffer -> OSStatus in
                var pointers: [UnsafePointer<UInt8>] = [spsBuffer.baseAddress!, ppsBuffer.baseAddress!]
                var sizes: [Int] = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: &pointers,
                    parameterSetSizes: &sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &format
                )
            }
        }
        guard status == noErr else { return nil }
        return format
    }
}
