import XCTest
@testable import EternalMonitor12

final class EMCommonCryptoTests: XCTestCase {
    private func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    func testSHA256KnownVectors() {
        XCTAssertEqual(hex(EMCommonCrypto.sha256(Data())),
                       "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(hex(EMCommonCrypto.sha256(Data("abc".utf8))),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testHMACSHA256RFC4231Case1() {
        let mac = EMCommonCrypto.hmacSHA256(key: Data(repeating: 0x0b, count: 20),
                                             data: Data("Hi There".utf8))
        XCTAssertEqual(hex(mac), "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7")
        XCTAssertTrue(EMCommonCrypto.isValidHMACSHA256(mac,
                                                       key: Data(repeating: 0x0b, count: 20),
                                                       data: Data("Hi There".utf8)))
        XCTAssertFalse(EMCommonCrypto.isValidHMACSHA256(mac,
                                                        key: Data(repeating: 0x0b, count: 20),
                                                        data: Data("Hi There!".utf8)))
    }

    func testHKDFSHA256RFC5869Case1() {
        let okm = EMCommonCrypto.hkdfSHA256(
            inputKey: Data(repeating: 0x0b, count: 22),
            salt: Data([0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0a, 0x0b, 0x0c]),
            info: Data([0xf0, 0xf1, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8, 0xf9]),
            outputByteCount: 42
        )
        XCTAssertEqual(hex(okm),
                       "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865")
    }

    func testConstantTimeEquals() {
        XCTAssertTrue(EMCommonCrypto.constantTimeEquals(Data([1, 2, 3]), Data([1, 2, 3])))
        XCTAssertFalse(EMCommonCrypto.constantTimeEquals(Data([1, 2, 3]), Data([1, 2, 4])))
        XCTAssertFalse(EMCommonCrypto.constantTimeEquals(Data([1, 2]), Data([1, 2, 3])))
    }
}
