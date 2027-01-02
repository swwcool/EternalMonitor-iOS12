import XCTest
@testable import EternalMonitor12

/// Stage 4.6: quality modes (4:3, shared by Wi-Fi and USB).
final class QualityModeTests: XCTestCase {
    private var savedMode: String?

    override func setUp() {
        super.setUp()
        savedMode = UserDefaults.standard.string(forKey: EMQualityMode.defaultsKey)
    }

    override func tearDown() {
        if let savedMode {
            UserDefaults.standard.set(savedMode, forKey: EMQualityMode.defaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: EMQualityMode.defaultsKey)
        }
        super.tearDown()
    }

    func testModesAreFourByThreeAndExpectedSizes() {
        let expected: [(EMQualityMode, UInt16, UInt16, String)] = [
            (.smooth, 1024, 768, "流畅"),
            (.hd, 1280, 960, "高清"),
            (.ultra, 1600, 1200, "超清"),
            (.native, 2048, 1536, "原生")
        ]
        XCTAssertEqual(EMQualityMode.allCases.count, 4)
        for (mode, w, h, title) in expected {
            XCTAssertEqual(mode.width, w)
            XCTAssertEqual(mode.height, h)
            XCTAssertEqual(mode.title, title)
            XCTAssertEqual(mode.displayName, "\(title) \(w)×\(h)")
            // All four are exactly 4:3.
            XCTAssertEqual(Int(mode.width) * 3, Int(mode.height) * 4, "\(mode) must stay 4:3")
        }
    }

    func testMacroblocksMatchH264FrameSizes() {
        XCTAssertEqual(EMQualityMode.smooth.macroblocks, 64 * 48)
        XCTAssertEqual(EMQualityMode.hd.macroblocks, 80 * 60)
        XCTAssertEqual(EMQualityMode.ultra.macroblocks, 100 * 75)
        XCTAssertEqual(EMQualityMode.native.macroblocks, 128 * 96)
        // 1600x1200 fits H.264 Level 4.0's 8192 macroblocks; 2048x1536 does not.
        XCTAssertLessThanOrEqual(EMQualityMode.ultra.macroblocks, 8192)
        XCTAssertGreaterThan(EMQualityMode.native.macroblocks, 8192)
    }

    func testNextLowerWalksDownToSmooth() {
        XCTAssertEqual(EMQualityMode.native.nextLower, .ultra)
        XCTAssertEqual(EMQualityMode.ultra.nextLower, .hd)
        XCTAssertEqual(EMQualityMode.hd.nextLower, .smooth)
        XCTAssertNil(EMQualityMode.smooth.nextLower)
    }

    func testCurrentDefaultsToUltraAndPersists() {
        UserDefaults.standard.removeObject(forKey: EMQualityMode.defaultsKey)
        XCTAssertEqual(EMQualityMode.current, .ultra, "1600x1200 is the first mode to test on device")
        EMQualityMode.current = .hd
        XCTAssertEqual(EMQualityMode.current, .hd)
        XCTAssertEqual(UserDefaults.standard.string(forKey: EMQualityMode.defaultsKey), "hd")
        EMQualityMode.current = .smooth
        XCTAssertEqual(EMQualityMode.current, .smooth)
    }

    func testUnknownStoredValueFallsBackToUltra() {
        UserDefaults.standard.set("not-a-mode", forKey: EMQualityMode.defaultsKey)
        XCTAssertEqual(EMQualityMode.current, .ultra)
    }

    func testIdentityUsesChosenQualityForWiFiAndUSB() {
        for mode in EMQualityMode.allCases {
            let wifi = EMConnectionController.makeIdentity(isUSB: false, quality: mode)
            let usb = EMConnectionController.makeIdentity(isUSB: true, quality: mode)
            for identity in [wifi, usb] {
                XCTAssertEqual(identity.screenPxW, mode.width)
                XCTAssertEqual(identity.screenPxH, mode.height)
                XCTAssertEqual(identity.screenPtW, mode.width)
                XCTAssertEqual(identity.screenPtH, mode.height)
                XCTAssertEqual(identity.preferredFPS, 30, "quality must not trade away 30 fps")
                XCTAssertEqual(identity.decoderCaps, Hello2.capDecodeH264)
                XCTAssertEqual(identity.decoderCaps & Hello2.capDecodeHEVC, 0)
                XCTAssertEqual(identity.refreshHz, 60)
            }
            // Same resolution on both transports; only NACK/MediaSize differ.
            XCTAssertEqual(wifi.screenPxW, usb.screenPxW)
            XCTAssertEqual(wifi.screenPxH, usb.screenPxH)
            XCTAssertNotEqual(wifi.featureCaps & Hello2.featureSupportsNack, 0)
            XCTAssertNotEqual(wifi.featureCaps & Hello2.featureMediaSize, 0)
            XCTAssertEqual(usb.featureCaps & Hello2.featureSupportsNack, 0)
            XCTAssertEqual(usb.featureCaps & Hello2.featureMediaSize, 0)
        }
    }

    func testDefaultIdentityRemainsSmoothBaseline() {
        // Callers that do not pass a mode keep the original 1024x768 identity.
        let identity = EMConnectionController.makeIdentity()
        XCTAssertEqual(identity.screenPxW, 1024)
        XCTAssertEqual(identity.screenPxH, 768)
        let usb = EMConnectionController.makeIdentity(isUSB: true)
        XCTAssertEqual(usb.screenPxW, 1024)
        XCTAssertEqual(usb.screenPxH, 768)
    }

    func testMetalScalingKeepsFourByThreeFullFrame() {
        // 1600x1200 on the iPad's 2048x1536 drawable: both 4:3, no bars.
        let ultra = MetalRenderer.scale(.fit, video: CGSize(width: 1600, height: 1200),
                                        drawable: CGSize(width: 2048, height: 1536))
        XCTAssertEqual(ultra.x, 1, accuracy: 0.001)
        XCTAssertEqual(ultra.y, 1, accuracy: 0.001)
        let native = MetalRenderer.scale(.fill, video: CGSize(width: 2048, height: 1536),
                                         drawable: CGSize(width: 2048, height: 1536))
        XCTAssertEqual(native.x, 1, accuracy: 0.001)
        XCTAssertEqual(native.y, 1, accuracy: 0.001)
    }
}
