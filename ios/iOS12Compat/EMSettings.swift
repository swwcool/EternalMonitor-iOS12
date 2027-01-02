import Foundation
import UIKit

/// Frame rate options requested in HELLO2 (`preferredFPS`). The Host caps its
/// encoder frame rate by this value (`control.rs::effective_fps`).
enum EMFrameRate: Int, CaseIterable {
    case fps15 = 15
    case fps24 = 24
    case fps30 = 30

    var title: String { "\(rawValue) fps" }
    var fps: UInt8 { UInt8(rawValue) }
}

/// Client-side picture enhancement level. The Host H.264 bitrate is governed
/// by Host ABR and the Host "Quality limit" setting (not settable over v2),
/// so this level applies a luma sharpening filter in the Metal display pass:
/// a real, visible effect on text and edges without touching the stream.
enum EMPictureQuality: String, CaseIterable {
    case smooth
    case standard
    case high

    var title: String {
        switch self {
        case .smooth: return "流畅"
        case .standard: return "标准"
        case .high: return "高画质"
        }
    }

    /// Unsharp-mask amount passed to `display_fragment`.
    var sharpen: Float {
        switch self {
        case .smooth: return 0.0
        case .standard: return 0.22
        case .high: return 0.55
        }
    }
}

/// How the 4:3 video fits the screen.
enum EMFitMode: String, CaseIterable {
    case fit
    case fill

    var title: String {
        switch self {
        case .fit: return "保持比例"
        case .fill: return "铺满屏幕"
        }
    }

    var pictureFit: PictureFit {
        switch self {
        case .fit: return .fit
        case .fill: return .fill
        }
    }
}

/// Landscape-only orientations (the app does not lay out portrait).
enum EMScreenOrientation: String, CaseIterable {
    case landscapeLeft
    case landscapeRight

    var title: String {
        switch self {
        case .landscapeLeft: return "横屏左"
        case .landscapeRight: return "横屏右"
        }
    }

    var interfaceOrientation: UIInterfaceOrientation {
        switch self {
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        }
    }

    var mask: UIInterfaceOrientationMask {
        switch self {
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        }
    }
}

/// Which transport wins when both are available.
enum EMTransportPreference: String, CaseIterable {
    case usb
    case wifi

    var title: String {
        switch self {
        case .usb: return "USB 优先"
        case .wifi: return "Wi-Fi 优先"
        }
    }
}

/// Persisted 4.7 settings. All values live in UserDefaults so they survive
/// restarts and are shared by Wi-Fi and USB sessions.
enum EMSettings {
    private static let d = UserDefaults.standard

    private static let kFrameRate = "ios12.fps"
    private static let kPictureQuality = "ios12.pictureQuality"
    private static let kFitMode = "ios12.fitMode"
    private static let kOrientation = "ios12.orientation"
    private static let kUSBAutoListen = "ios12.usbAutoListen"
    private static let kWiFiAutoConnect = "ios12.wifiAutoConnect"
    private static let kRememberLastHost = "ios12.rememberLastHost"
    private static let kAutoReconnect = "ios12.autoReconnect"
    private static let kTransportPreference = "ios12.transportPreference"
    private static let kAutoQuality = "ios12.autoQuality"
    private static let kKeepAwake = "ios12.keepAwake"
    private static let kOverlayHideSeconds = "ios12.overlayHideSeconds"
    private static let kAutoFullscreen = "ios12.autoFullscreen"
    private static let kShowPerformanceHUD = "ios12.showPerformanceHUD"
    private static let kLastHost = "ios12.lastHost"
    private static let kLastPort = "ios12.lastPort"
    private static let kLastName = "ios12.lastHostName"
    private static let kLastIsUSB = "ios12.lastHostIsUSB"

    private static func bool(_ key: String, default value: Bool) -> Bool {
        guard d.object(forKey: key) != nil else { return value }
        return d.bool(forKey: key)
    }

    // MARK: Display

    /// Resolution mode (also stored under `EMQualityMode.defaultsKey`).
    static var resolution: EMQualityMode {
        get { EMQualityMode.current }
        set { EMQualityMode.current = newValue }
    }

    static var frameRate: EMFrameRate {
        get { EMFrameRate(rawValue: d.integer(forKey: kFrameRate)) ?? .fps30 }
        set { d.set(newValue.rawValue, forKey: kFrameRate) }
    }

    static var pictureQuality: EMPictureQuality {
        get { d.string(forKey: kPictureQuality).flatMap(EMPictureQuality.init(rawValue:)) ?? .standard }
        set { d.set(newValue.rawValue, forKey: kPictureQuality) }
    }

    static var fitMode: EMFitMode {
        get { d.string(forKey: kFitMode).flatMap(EMFitMode.init(rawValue:)) ?? .fit }
        set { d.set(newValue.rawValue, forKey: kFitMode) }
    }

    static var orientation: EMScreenOrientation {
        get { d.string(forKey: kOrientation).flatMap(EMScreenOrientation.init(rawValue:)) ?? .landscapeLeft }
        set { d.set(newValue.rawValue, forKey: kOrientation) }
    }

    // MARK: Connection

    static var usbAutoListen: Bool {
        get { bool(kUSBAutoListen, default: true) }
        set { d.set(newValue, forKey: kUSBAutoListen) }
    }

    static var wifiAutoConnect: Bool {
        get { bool(kWiFiAutoConnect, default: false) }
        set { d.set(newValue, forKey: kWiFiAutoConnect) }
    }

    static var rememberLastHost: Bool {
        get { bool(kRememberLastHost, default: true) }
        set { d.set(newValue, forKey: kRememberLastHost) }
    }

    static var autoReconnect: Bool {
        get { bool(kAutoReconnect, default: true) }
        set { d.set(newValue, forKey: kAutoReconnect) }
    }

    static var transportPreference: EMTransportPreference {
        get { d.string(forKey: kTransportPreference).flatMap(EMTransportPreference.init(rawValue:)) ?? .usb }
        set { d.set(newValue.rawValue, forKey: kTransportPreference) }
    }

    /// Automatic low-FPS downgrade and stable recovery.
    static var autoQuality: Bool {
        get { bool(kAutoQuality, default: true) }
        set { d.set(newValue, forKey: kAutoQuality) }
    }

    // MARK: System

    static var keepAwake: Bool {
        get { bool(kKeepAwake, default: true) }
        set { d.set(newValue, forKey: kKeepAwake) }
    }

    static let overlayHideOptions: [Double] = [2, 3, 5, 10]

    static var overlayHideSeconds: Double {
        get {
            let stored = d.double(forKey: kOverlayHideSeconds)
            return overlayHideOptions.contains(stored) ? stored : 3
        }
        set { d.set(newValue, forKey: kOverlayHideSeconds) }
    }

    static var autoFullscreen: Bool {
        get { bool(kAutoFullscreen, default: true) }
        set { d.set(newValue, forKey: kAutoFullscreen) }
    }

    // MARK: Diagnostics

    static var showPerformanceHUD: Bool {
        get { bool(kShowPerformanceHUD, default: false) }
        set { d.set(newValue, forKey: kShowPerformanceHUD) }
    }

    // MARK: Last host

    struct LastHost: Equatable {
        var host: String
        var port: UInt16
        var name: String
        var isUSB: Bool
    }

    static var lastHost: LastHost? {
        guard let host = d.string(forKey: kLastHost), !host.isEmpty else { return nil }
        let port = UInt16(exactly: d.integer(forKey: kLastPort)) ?? 9876
        let name = d.string(forKey: kLastName) ?? ""
        return LastHost(host: host, port: port, name: name, isUSB: d.bool(forKey: kLastIsUSB))
    }

    static func saveLastHost(host: String, port: UInt16, name: String, isUSB: Bool) {
        guard rememberLastHost else { return }
        d.set(host, forKey: kLastHost)
        d.set(Int(port), forKey: kLastPort)
        d.set(name, forKey: kLastName)
        d.set(isUSB, forKey: kLastIsUSB)
    }

    static func clearLastHost() {
        d.removeObject(forKey: kLastHost)
        d.removeObject(forKey: kLastPort)
        d.removeObject(forKey: kLastName)
        d.removeObject(forKey: kLastIsUSB)
    }
}
