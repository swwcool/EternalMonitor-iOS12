import Foundation
import os.log

/// iOS 12-compatible replacement for the app's SupportDiagnostics logger.
///
/// The full SupportDiagnostics.swift uses Swift Concurrency (async/await,
/// withCheckedContinuation), OSAllocatedUnfairLock and diagnostics upload,
/// none of which belong in the iOS 12 minimal target. Core modules only call
/// `shared.record(level, category, message)` and `notePCName(_:)`; this
/// implementation provides those calls with a real thread-safe ring buffer
/// and os_log output so migration keeps real logging.
final class SupportDiagnostics {
    static let shared = SupportDiagnostics()

    private struct Entry {
        let time: TimeInterval
        let level: String
        let category: String
        let message: String
    }

    private let lock = EMLock(initialState: [Entry]())
    private let maxEntries = 500
    private let logger = EMLogger(subsystem: "com.eternal.monitor", category: "support")

    private init() {}

    func record(_ level: String, _ category: String, _ message: String) {
        let entry = Entry(time: Date().timeIntervalSince1970, level: level, category: category, message: message)
        lock.withLock { entries in
            entries.append(entry)
            if entries.count > maxEntries {
                entries.removeFirst(entries.count - maxEntries)
            }
        }
        switch level {
        case "error", "fault":
            logger.error("[\(category)] \(message)")
        case "warning", "warn":
            logger.warning("[\(category)] \(message)")
        case "info":
            logger.info("[\(category)] \(message)")
        default:
            logger.debug("[\(category)] \(message)")
        }
    }

    /// Recent log lines, oldest first, each prefixed with local time.
    /// Used by the in-app diagnostics viewer and tests.
    func recentLines(limit: Int = 200) -> [String] {
        let entries = lock.withLock { Array($0.suffix(max(0, limit))) }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return entries.map { entry in
            let time = formatter.string(from: Date(timeIntervalSince1970: entry.time))
            return "\(time) \(entry.level) [\(entry.category)] \(entry.message)"
        }
    }

    /// All recent lines joined for display in the in-app log viewer.
    func recentText(limit: Int = 500) -> String {
        recentLines(limit: limit).joined(separator: "\n")
    }

    /// Mirrors the original static method used when a HELLO_ACK names the PC.
    private static let pcNameLock = EMLock(initialState: String?.none)
    static func notePCName(_ name: String) {
        pcNameLock.withLock { $0 = name }
        shared.record("info", "ctrl", "Connected to PC \(name)")
    }

    static var lastPCName: String? {
        pcNameLock.withLock { $0 }
    }
}
