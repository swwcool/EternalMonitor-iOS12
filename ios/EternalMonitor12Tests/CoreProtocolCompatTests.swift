import XCTest
@testable import EternalMonitor12

/// Verifies that untouched pure-Foundation core modules (wire protocol v2 and
/// EMLINK framing) compile for iOS 12 and keep their byte-level contracts.
final class CoreProtocolCompatTests: XCTestCase {
    func testMediaHeaderRoundTripAndClassification() {
        let header = MediaHeader(
            sessionId: 0x1122_3344,
            streamEpoch: 7,
            frameSeq: 42,
            fragIndex: 0,
            fragCount: 1,
            isKeyframe: true,
            isRetransmit: false,
            captureTimestampUs: 123_456_789,
            payloadLen: 4
        )
        let datagram = header.encode(payload: Data([0x00, 0x00, 0x00, 0x01]))

        guard case .media(_) = Wire.classify(datagram) else {
            XCTFail("Expected media classification, got \(Wire.classify(datagram))")
            return
        }
        guard let decoded = MediaHeader.decode(datagram) else {
            XCTFail("MediaHeader.decode rejected a valid datagram")
            return
        }
        XCTAssertEqual(decoded.header.sessionId, header.sessionId)
        XCTAssertEqual(decoded.header.streamEpoch, header.streamEpoch)
        XCTAssertEqual(decoded.header.frameSeq, header.frameSeq)
        XCTAssertEqual(decoded.header.fragIndex, header.fragIndex)
        XCTAssertEqual(decoded.header.fragCount, header.fragCount)
        XCTAssertEqual(decoded.header.isKeyframe, true)
        XCTAssertEqual(decoded.header.captureTimestampUs, header.captureTimestampUs)
        XCTAssertEqual(datagram.subdata(in: decoded.payloadRange), Data([0x00, 0x00, 0x00, 0x01]))
    }

    func testMalformedMediaDatagramIsRejected() {
        XCTAssertNil(MediaHeader.decode(Data([0x00, 0x01, 0x02])))
        XCTAssertEqual(Wire.classify(Data("not-a-datagram".utf8)), .unknown)
    }

    func testEMLinkFramerRoundTripAndPreambleValidation() throws {
        let payload = Data((0..<32).map { UInt8($0) })
        let framed = try EMLinkFramer.encode(payload)
        var framer = EMLinkFramer(expectsPreamble: true)
        let stream = EMLinkFramer.preamble + framed
        let packets = try framer.append(stream)
        XCTAssertTrue(framer.preambleReceived)
        XCTAssertEqual(packets, [payload])

        var bad = EMLinkFramer(expectsPreamble: true)
        XCTAssertThrowsError(try bad.append(Data(repeating: 0, count: 8)))
    }
}
