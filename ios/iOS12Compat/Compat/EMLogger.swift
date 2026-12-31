import Foundation
import os.log

/// iOS 12-compatible logging facade.
///
/// `os.Logger` is iOS 14.0+; `OSLog` / `os_log` are iOS 10.0+ and work on
/// iOS 12.5.5. The call sites keep the same subsystem/category and level names
/// as the original `os.Logger` usage so migrating a file only changes the
/// type name.
public struct EMLogger {
    private let log: OSLog

    public init(subsystem: String = "com.eternal.monitor", category: String) {
        log = OSLog(subsystem: subsystem, category: category)
    }

    public func debug(_ message: @autoclosure () -> String) {
        emit(message(), type: .debug)
    }

    public func info(_ message: @autoclosure () -> String) {
        emit(message(), type: .info)
    }

    public func notice(_ message: @autoclosure () -> String) {
        emit(message(), type: .default)
    }

    public func warning(_ message: @autoclosure () -> String) {
        emit(message(), type: .default)
    }

    public func error(_ message: @autoclosure () -> String) {
        emit(message(), type: .error)
    }

    public func fault(_ message: @autoclosure () -> String) {
        emit(message(), type: .fault)
    }

    private func emit(_ message: String, type: OSLogType) {
        os_log("%{public}@", log: log, type: type, message)
    }
}
