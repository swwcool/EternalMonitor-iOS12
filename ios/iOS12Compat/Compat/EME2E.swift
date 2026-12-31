import Foundation

/// Minimal iOS 12-compatible E2E milestone emitter.
///
/// The original E2ESignpost.swift imports EternalTransportV3 (CryptoKit) and
/// uses os.Logger; core modules only use `E2E.enabled` and `E2E.emit(_:)`.
/// This keeps the same two calls and writes to os_log only when EM_E2E_LOG=1.
enum E2E {
    static let enabled = ProcessInfo.processInfo.environment["EM_E2E_LOG"] == "1"
    private static let logger = EMLogger(subsystem: "com.eternal.monitor.e2e", category: "milestone")

    static func emit(_ message: String) {
        guard enabled else { return }
        logger.info(message)
    }
}
