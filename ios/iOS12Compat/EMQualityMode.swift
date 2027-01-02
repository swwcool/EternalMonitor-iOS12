import Foundation

/// Picture quality modes shared by Wi-Fi and USB.
///
/// The chosen mode is sent to the Windows Host as the HELLO2 screen size
/// (`screenPxW` x `screenPxH`). The Host sizes its second-screen virtual
/// display to the panel the client reports (`display_profile::profile_for`)
/// and encodes that display's pixels, so no wire-protocol change is needed.
/// A new mode takes effect on the next connection (reconnect or replug).
enum EMQualityMode: String, CaseIterable {
    /// 1024x768 — safest for A7, baseline that already worked on device.
    case smooth
    /// 1280x960 — 4:3, H.264 Level 3.1 frame size.
    case hd
    /// 1600x1200 — 4:3, within H.264 Level 4.0 frame size (~1080p pixels).
    case ultra
    /// 2048x1536 — native panel, H.264 Level 5.0 frame size; experimental on A7.
    case native

    static let defaultsKey = "ios12.qualityMode"

    /// Default is the mode this stage is meant to test first on device.
    static var current: EMQualityMode {
        get {
            UserDefaults.standard.string(forKey: defaultsKey)
                .flatMap(EMQualityMode.init(rawValue:)) ?? .ultra
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey)
        }
    }

    var width: UInt16 {
        switch self {
        case .smooth: return 1024
        case .hd: return 1280
        case .ultra: return 1600
        case .native: return 2048
        }
    }

    var height: UInt16 {
        switch self {
        case .smooth: return 768
        case .hd: return 960
        case .ultra: return 1200
        case .native: return 1536
        }
    }

    /// Short segment title.
    var title: String {
        switch self {
        case .smooth: return "流畅"
        case .hd: return "高清"
        case .ultra: return "超清"
        case .native: return "原生"
        }
    }

    /// "1600×1200"
    var detail: String { "\(width)×\(height)" }

    /// Label shown in the quality row: "超清 1600×1200".
    var displayName: String { "\(title) \(detail)" }

    /// One step down for performance fallback; nil at the floor.
    var nextLower: EMQualityMode? {
        switch self {
        case .smooth: return nil
        case .hd: return .smooth
        case .ultra: return .hd
        case .native: return .ultra
        }
    }

    /// One step up for stable recovery; nil at the ceiling.
    var nextHigher: EMQualityMode? {
        switch self {
        case .smooth: return .hd
        case .hd: return .ultra
        case .ultra: return .native
        case .native: return nil
        }
    }

    /// H.264 macroblock count (16x16) for this frame size.
    var macroblocks: Int {
        let w = (Int(width) + 15) / 16
        let h = (Int(height) + 15) / 16
        return w * h
    }
}
