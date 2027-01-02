import XCTest
@testable import EternalMonitor12

/// Stage 4.7: settings persistence, fps options, reconnect policy,
/// auto-quality downgrade/recovery anti-oscillation, brightness restore and
/// diagnostics export.
final class EMSettingsAndPoliciesTests: XCTestCase {
    private var saved: [String: Any?] = [:]
    private let keys = [
        "ios12.qualityMode", "ios12.fps", "ios12.pictureQuality", "ios12.fitMode",
        "ios12.orientation", "ios12.usbAutoListen", "ios12.wifiAutoConnect",
        "ios12.rememberLastHost", "ios12.autoReconnect", "ios12.transportPreference",
        "ios12.autoQuality", "ios12.keepAwake", "ios12.overlayHideSeconds",
        "ios12.autoFullscreen", "ios12.showPerformanceHUD",
        "ios12.lastHost", "ios12.lastPort", "ios12.lastHostName", "ios12.lastHostIsUSB"
    ]

    override func setUp() {
        super.setUp()
        for key in keys {
            saved[key] = UserDefaults.standard.object(forKey: key)
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    override func tearDown() {
        for key in keys {
            if let value = saved[key], let v = value {
                UserDefaults.standard.set(v, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        saved.removeAll()
        super.tearDown()
    }

    // MARK: - Settings defaults & persistence

    func testDefaultSettingsMatchStage47Spec() {
        XCTAssertEqual(EMSettings.resolution, .ultra)
        XCTAssertEqual(EMSettings.resolution.width, 1600)
        XCTAssertEqual(EMSettings.resolution.height, 1200)
        XCTAssertEqual(EMSettings.frameRate, .fps30)
        XCTAssertEqual(EMSettings.pictureQuality, .standard)
        XCTAssertEqual(EMSettings.fitMode, .fit)
        XCTAssertEqual(EMSettings.orientation, .landscapeLeft)
        XCTAssertTrue(EMSettings.usbAutoListen)
        XCTAssertFalse(EMSettings.wifiAutoConnect)
        XCTAssertTrue(EMSettings.rememberLastHost)
        XCTAssertTrue(EMSettings.autoReconnect)
        XCTAssertEqual(EMSettings.transportPreference, .usb)
        XCTAssertTrue(EMSettings.autoQuality)
        XCTAssertTrue(EMSettings.keepAwake)
        XCTAssertEqual(EMSettings.overlayHideSeconds, 3)
        XCTAssertTrue(EMSettings.autoFullscreen)
        XCTAssertFalse(EMSettings.showPerformanceHUD)
    }

    func testSettingsPersistAcrossReads() {
        EMSettings.resolution = .hd
        EMSettings.frameRate = .fps24
        EMSettings.pictureQuality = .high
        EMSettings.fitMode = .fill
        EMSettings.orientation = .landscapeRight
        EMSettings.usbAutoListen = false
        EMSettings.wifiAutoConnect = true
        EMSettings.rememberLastHost = false
        EMSettings.autoReconnect = false
        EMSettings.transportPreference = .wifi
        EMSettings.autoQuality = false
        EMSettings.keepAwake = false
        EMSettings.overlayHideSeconds = 5
        EMSettings.autoFullscreen = false
        EMSettings.showPerformanceHUD = true

        XCTAssertEqual(EMSettings.resolution, .hd)
        XCTAssertEqual(EMSettings.frameRate, .fps24)
        XCTAssertEqual(EMSettings.pictureQuality, .high)
        XCTAssertEqual(EMSettings.fitMode, .fill)
        XCTAssertEqual(EMSettings.orientation, .landscapeRight)
        XCTAssertFalse(EMSettings.usbAutoListen)
        XCTAssertTrue(EMSettings.wifiAutoConnect)
        XCTAssertFalse(EMSettings.rememberLastHost)
        XCTAssertFalse(EMSettings.autoReconnect)
        XCTAssertEqual(EMSettings.transportPreference, .wifi)
        XCTAssertFalse(EMSettings.autoQuality)
        XCTAssertFalse(EMSettings.keepAwake)
        XCTAssertEqual(EMSettings.overlayHideSeconds, 5)
        XCTAssertFalse(EMSettings.autoFullscreen)
        XCTAssertTrue(EMSettings.showPerformanceHUD)
        // Raw values really are in UserDefaults.
        XCTAssertEqual(UserDefaults.standard.integer(forKey: "ios12.fps"), 24)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "ios12.orientation"), "landscapeRight")
    }

    func testOverlayHideSecondsRejectsUnknownValues() {
        UserDefaults.standard.set(7.0, forKey: "ios12.overlayHideSeconds")
        XCTAssertEqual(EMSettings.overlayHideSeconds, 3)
        for option in EMSettings.overlayHideOptions {
            EMSettings.overlayHideSeconds = option
            XCTAssertEqual(EMSettings.overlayHideSeconds, option)
        }
    }

    func testLastHostSaveDisplayAndClear() {
        XCTAssertNil(EMSettings.lastHost)
        EMSettings.saveLastHost(host: "192.168.1.50", port: 9876, name: "Studio PC", isUSB: false)
        let savedHost = EMSettings.lastHost
        XCTAssertEqual(savedHost?.host, "192.168.1.50")
        XCTAssertEqual(savedHost?.port, 9876)
        XCTAssertEqual(savedHost?.name, "Studio PC")
        XCTAssertEqual(savedHost?.isUSB, false)
        EMSettings.clearLastHost()
        XCTAssertNil(EMSettings.lastHost)
    }

    func testRememberLastHostOffSkipsSaving() {
        EMSettings.rememberLastHost = false
        EMSettings.saveLastHost(host: "10.0.0.2", port: 9876, name: "PC", isUSB: false)
        XCTAssertNil(EMSettings.lastHost)
    }

    // MARK: - Frame rate & picture options

    func testFrameRateOptionsMapToHello2PreferredFPS() {
        XCTAssertEqual(EMFrameRate.allCases.map { $0.rawValue }, [15, 24, 30])
        for rate in EMFrameRate.allCases {
            let wifi = EMConnectionController.makeIdentity(isUSB: false, quality: .ultra, fps: rate.fps)
            let usb = EMConnectionController.makeIdentity(isUSB: true, quality: .ultra, fps: rate.fps)
            XCTAssertEqual(wifi.preferredFPS, UInt8(rate.rawValue))
            XCTAssertEqual(usb.preferredFPS, UInt8(rate.rawValue))
            XCTAssertEqual(wifi.screenPxW, 1600)
            XCTAssertEqual(wifi.screenPxH, 1200)
            XCTAssertEqual(usb.screenPxW, 1600)
            XCTAssertEqual(usb.screenPxH, 1200)
        }
    }

    func testPictureQualityHasDistinctRealSharpenAmounts() {
        XCTAssertEqual(EMPictureQuality.allCases.map { $0.title }, ["流畅", "标准", "高画质"])
        XCTAssertLessThan(EMPictureQuality.smooth.sharpen, EMPictureQuality.standard.sharpen)
        XCTAssertLessThan(EMPictureQuality.standard.sharpen, EMPictureQuality.high.sharpen)
        XCTAssertEqual(EMPictureQuality.smooth.sharpen, 0)
    }

    func testFitModeMapsToPictureFit() {
        XCTAssertEqual(EMFitMode.fit.pictureFit, PictureFit.fit)
        XCTAssertEqual(EMFitMode.fill.pictureFit, PictureFit.fill)
    }

    func testOrientationMasksAreLandscapeOnly() {
        XCTAssertEqual(EMScreenOrientation.landscapeLeft.mask, .landscapeLeft)
        XCTAssertEqual(EMScreenOrientation.landscapeRight.mask, .landscapeRight)
        XCTAssertEqual(EMScreenOrientation.landscapeLeft.interfaceOrientation, .landscapeLeft)
        XCTAssertEqual(EMScreenOrientation.landscapeRight.interfaceOrientation, .landscapeRight)
        XCTAssertEqual(EMScreenOrientation.allCases.count, 2)
    }

    // MARK: - Reconnect policy

    func testReconnectPolicyBacksOffThenGivesUp() {
        var policy = EMReconnectPolicy()
        XCTAssertTrue(policy.canRetry)
        XCTAssertEqual(policy.nextDelay(), 1)
        XCTAssertEqual(policy.nextDelay(), 2)
        XCTAssertEqual(policy.nextDelay(), 4)
        XCTAssertEqual(policy.nextDelay(), 8)
        XCTAssertEqual(policy.nextDelay(), 15)
        XCTAssertNil(policy.nextDelay(), "must stop after maxAttempts")
        XCTAssertFalse(policy.canRetry)
        XCTAssertEqual(policy.attempts, 5)
        policy.reset()
        XCTAssertTrue(policy.canRetry)
        XCTAssertEqual(policy.nextDelay(), 1)
    }

    // MARK: - Auto quality downgrade / recovery

    func testSingleLowSampleDoesNotDowngrade() {
        var policy = EMAutoQualityPolicy()
        XCTAssertNil(policy.record(fps: 8, now: 10, current: .ultra, enabled: true))
        // Recovered before a second low window.
        XCTAssertNil(policy.record(fps: 29, now: 15, current: .ultra, enabled: true))
        XCTAssertNil(policy.record(fps: 8, now: 20, current: .ultra, enabled: true))
        XCTAssertNil(policy.record(fps: 29, now: 25, current: .ultra, enabled: true))
    }

    func testTwoConsecutiveLowSamplesDowngradeOneStep() {
        var policy = EMAutoQualityPolicy()
        XCTAssertNil(policy.record(fps: 9, now: 10, current: .ultra, enabled: true))
        XCTAssertEqual(policy.record(fps: 7, now: 15, current: .ultra, enabled: true), .downgrade(.hd))
        XCTAssertFalse(policy.pinned)
    }

    func testDowngradeRespectsFloorAndDisabledAndPin() {
        var floorPolicy = EMAutoQualityPolicy()
        XCTAssertNil(floorPolicy.record(fps: 5, now: 10, current: .smooth, enabled: true))
        XCTAssertNil(floorPolicy.record(fps: 5, now: 15, current: .smooth, enabled: true))

        var disabled = EMAutoQualityPolicy()
        XCTAssertNil(disabled.record(fps: 5, now: 10, current: .ultra, enabled: false))
        XCTAssertNil(disabled.record(fps: 5, now: 15, current: .ultra, enabled: false))

        var pinned = EMAutoQualityPolicy()
        pinned.pinForSession()
        XCTAssertNil(pinned.record(fps: 5, now: 10, current: .ultra, enabled: true))
        XCTAssertNil(pinned.record(fps: 5, now: 15, current: .ultra, enabled: true))
    }

    func testRecoveryNeedsStableRunAndCooldown() {
        var policy = EMAutoQualityPolicy()
        XCTAssertNil(policy.record(fps: 8, now: 10, current: .ultra, enabled: true))
        XCTAssertEqual(policy.record(fps: 8, now: 15, current: .ultra, enabled: true), .downgrade(.hd))
        // Good frames start at t=20; stable window is 60 s, cooldown 120 s.
        XCTAssertNil(policy.record(fps: 30, now: 20, current: .hd, enabled: true))
        XCTAssertNil(policy.record(fps: 30, now: 60, current: .hd, enabled: true))
        XCTAssertNil(policy.record(fps: 30, now: 100, current: .hd, enabled: true), "still in cooldown")
        XCTAssertNil(policy.record(fps: 30, now: 130, current: .hd, enabled: true), "cooldown 120 after downgrade at 15 => 135")
        XCTAssertNil(policy.record(fps: 30, now: 134, current: .hd, enabled: true), "one second before cooldown ends")
        XCTAssertEqual(policy.record(fps: 30, now: 136, current: .hd, enabled: true), .upgrade(.ultra))
    }

    func testFailedUpgradeLocksOutRecoveryToPreventPingPong() {
        var policy = EMAutoQualityPolicy()
        // Downgrade at t=15 (ultra -> hd).
        XCTAssertNil(policy.record(fps: 8, now: 10, current: .ultra, enabled: true))
        XCTAssertEqual(policy.record(fps: 8, now: 15, current: .ultra, enabled: true), .downgrade(.hd))
        // Stable for 60s, upgrade at t=140 (hd -> ultra).
        XCTAssertNil(policy.record(fps: 30, now: 20, current: .hd, enabled: true))
        XCTAssertEqual(policy.record(fps: 30, now: 140, current: .hd, enabled: true), .upgrade(.ultra))
        // Upgrade fails quickly: low samples at 150/155 are held by the 30 s
        // min cooldown; at 170 the downgrade fires and locks recovery out for
        // 600 s (until t=770).
        XCTAssertNil(policy.record(fps: 7, now: 150, current: .ultra, enabled: true))
        XCTAssertNil(policy.record(fps: 7, now: 155, current: .ultra, enabled: true), "min cooldown after upgrade at 140")
        XCTAssertEqual(policy.record(fps: 7, now: 170, current: .ultra, enabled: true), .downgrade(.hd))
        // Even after stable frames, no upgrade while locked out (600 s from 170).
        XCTAssertNil(policy.record(fps: 30, now: 200, current: .hd, enabled: true))
        XCTAssertNil(policy.record(fps: 30, now: 400, current: .hd, enabled: true))
        XCTAssertNil(policy.record(fps: 30, now: 700, current: .hd, enabled: true))
        XCTAssertNil(policy.record(fps: 30, now: 760, current: .hd, enabled: true), "still inside lockout")
        // After lockout ends recovery may try once more.
        XCTAssertEqual(policy.record(fps: 30, now: 830, current: .hd, enabled: true), .upgrade(.ultra))
    }

    func testManualPinResetAllowsAutoAgainOnNextSession() {
        var policy = EMAutoQualityPolicy()
        policy.pinForSession()
        XCTAssertNil(policy.record(fps: 5, now: 10, current: .ultra, enabled: true))
        policy.resetForNewSession()
        XCTAssertNil(policy.record(fps: 5, now: 15, current: .ultra, enabled: true))
        XCTAssertEqual(policy.record(fps: 5, now: 20, current: .ultra, enabled: true), .downgrade(.hd))
    }

    // MARK: - Brightness

    func testBrightnessRestoresOriginalOnBackgroundAndDisconnect() {
        var current: CGFloat = 0.5
        let controller = EMBrightnessController(get: { current }, set: { current = $0 })
        controller.beginSession()
        XCTAssertEqual(controller.originalBrightness, 0.5)
        controller.setSessionBrightness(0.9)
        XCTAssertEqual(current, 0.9, accuracy: 0.001)
        controller.restoreOnBackground()
        XCTAssertEqual(current, 0.5, accuracy: 0.001, "background restores system brightness")
        controller.reapplyOnForeground()
        XCTAssertEqual(current, 0.9, accuracy: 0.001, "foreground re-applies slider value")
        controller.restoreOnDisconnect()
        XCTAssertEqual(current, 0.5, accuracy: 0.001, "disconnect restores original")
        XCTAssertNil(controller.originalBrightness)
        XCTAssertNil(controller.sessionBrightness)
    }

    func testBrightnessClampsAndCapturesOriginalLazily() {
        var current: CGFloat = 0.3
        let controller = EMBrightnessController(get: { current }, set: { current = $0 })
        controller.setSessionBrightness(1.8)
        XCTAssertEqual(current, 1, accuracy: 0.001)
        XCTAssertEqual(controller.originalBrightness, 0.3)
        controller.setSessionBrightness(-0.2)
        XCTAssertEqual(current, 0, accuracy: 0.001)
        XCTAssertEqual(controller.originalBrightness, 0.3, "original never overwritten")
        controller.restoreOnDisconnect()
        XCTAssertEqual(current, 0.3, accuracy: 0.001)
    }

    // MARK: - Diagnostics export

    func testLogExportContainsHeaderSettingsPerformanceAndLogs() {
        EMSettings.resolution = .ultra
        let logs = "12:00:00.000 info [fps] transport=usb negotiated=1600x1200 decoded_fps=29.9"
        let text = EMLogExporter.exportText(
            logs: logs,
            performance: "transport=USB\nbitrate=不可用（Host 未提供）",
            date: Date(timeIntervalSince1970: 1_700_000_000)
        )
        XCTAssertTrue(text.contains("EternalMonitor iOS 12 diagnostics"))
        XCTAssertTrue(text.contains("exported_at="))
        XCTAssertTrue(text.contains("resolution=超清 1600×1200"))
        XCTAssertTrue(text.contains("fps=30"))
        XCTAssertTrue(text.contains("--- performance ---"))
        XCTAssertTrue(text.contains("bitrate=不可用（Host 未提供）"))
        XCTAssertTrue(text.contains("transport=usb negotiated=1600x1200"))
        XCTAssertFalse(text.contains("authToken"))
        XCTAssertFalse(text.contains("password"))
    }

    func testLogExportWritesTemporaryTxtFile() throws {
        let url = try XCTUnwrap(EMLogExporter.writeTemporaryFile(logs: "line1\ntransport=wifi", performance: "p"))
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(url.pathExtension, "txt")
        let content = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(content.contains("line1"))
        XCTAssertTrue(content.contains("transport=wifi"))
        XCTAssertTrue(content.contains("--- end ---"))
    }

    // MARK: - Performance snapshot (no fabricated data)

    func testIdleSnapshotMarksUnknownDataUnavailable() {
        let controller = EMConnectionController()
        let snapshot = controller.performanceSnapshot()
        XCTAssertEqual(snapshot.transport, "未连接")
        XCTAssertNil(snapshot.hostName)
        XCTAssertNil(snapshot.negotiatedResolution)
        XCTAssertNil(snapshot.bitrateMbps)
        XCTAssertNil(snapshot.decodeLatencyMs)
        XCTAssertEqual(snapshot.framesDropped, 0)
        let text = controller.performanceText()
        XCTAssertTrue(text.contains("negotiated_resolution=不可用"))
        XCTAssertTrue(text.contains("bitrate=不可用"))
        XCTAssertTrue(text.contains("host=不可用"))
    }
}
