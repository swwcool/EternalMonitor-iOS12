import Foundation
import UIKit

/// Builds the TXT diagnostics export and writes it to a temporary file for
/// the iOS share sheet. Never includes passwords, pairing codes or keys.
enum EMLogExporter {
    static func timestamp(_ date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter.string(from: date)
    }

    static func fileTimestamp(_ date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }

    static func deviceSummary() -> String {
        let device = UIDevice.current
        let bundle = Bundle.main
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "app=\(version)(\(build)) ios=\(device.systemVersion) model=\(device.model) name=\(device.name)"
    }

    static func settingsSummary() -> String {
        let resolution = EMSettings.resolution
        let last = EMSettings.lastHost
        let lastText = last.map { "\($0.name.isEmpty ? "?" : $0.name) @ \($0.host):\($0.port) \($0.isUSB ? "USB" : "WiFi")" } ?? "none"
        return [
            "resolution=\(resolution.displayName)",
            "fps=\(EMSettings.frameRate.rawValue)",
            "picture=\(EMSettings.pictureQuality.title)(sharpen=\(EMSettings.pictureQuality.sharpen))",
            "fit=\(EMSettings.fitMode.title)",
            "orientation=\(EMSettings.orientation.title)",
            "usbAutoListen=\(EMSettings.usbAutoListen)",
            "wifiAutoConnect=\(EMSettings.wifiAutoConnect)",
            "rememberLastHost=\(EMSettings.rememberLastHost)",
            "autoReconnect=\(EMSettings.autoReconnect)",
            "transportPreference=\(EMSettings.transportPreference.title)",
            "autoQuality=\(EMSettings.autoQuality)",
            "keepAwake=\(EMSettings.keepAwake)",
            "overlayHideSeconds=\(EMSettings.overlayHideSeconds)",
            "autoFullscreen=\(EMSettings.autoFullscreen)",
            "lastHost=\(lastText)"
        ].joined(separator: "\n")
    }

    /// Header + logs. `performance` is an optional snapshot block.
    static func exportText(
        logs: String,
        performance: String? = nil,
        date: Date = Date()
    ) -> String {
        var lines: [String] = []
        lines.append("EternalMonitor iOS 12 diagnostics")
        lines.append("exported_at=\(timestamp(date))")
        lines.append("device: \(deviceSummary())")
        lines.append("--- settings ---")
        lines.append(settingsSummary())
        if let performance, !performance.isEmpty {
            lines.append("--- performance ---")
            lines.append(performance)
        }
        lines.append("--- logs (transport=wifi|usb) ---")
        lines.append(logs.isEmpty ? "(no log lines)" : logs)
        lines.append("--- end ---")
        return lines.joined(separator: "\n")
    }

    /// Writes the export to a temporary .txt file and returns its URL.
    static func writeTemporaryFile(
        logs: String,
        performance: String? = nil,
        date: Date = Date()
    ) -> URL? {
        let text = exportText(logs: logs, performance: performance, date: date)
        let name = "EternalMonitor-log-\(fileTimestamp(date)).txt"
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(name)
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }
}
