import Foundation
import Network

/// iOS 12-compatible network path classification.
///
/// The core Network.framework types used by the app (`NWConnection`,
/// `NWListener`, `NWParameters`, `NWPath.status`) are iOS 12.0+. Only
/// `NWPath.UnsatisfiedReason` (and `.localNetworkDenied`) requires iOS 14.2,
/// so that check is isolated behind an availability guard here.
public enum EMNetworkPath {
    public enum UnavailableKind: Equatable {
        /// No usable network path (Wi-Fi off, no route, etc.).
        case pathUnavailable
        /// iOS 14.2+ Local Network permission was denied. Never reported on iOS 12.
        case localNetworkDenied
    }

    /// Classifies why a path is not satisfied. `nil` is treated as unavailable.
    public static func unavailableKind(for path: NWPath?) -> UnavailableKind {
        guard let path, path.status != .satisfied else { return .pathUnavailable }
        if #available(iOS 14.2, *) {
            if path.unsatisfiedReason == .localNetworkDenied {
                return .localNetworkDenied
            }
        }
        return .pathUnavailable
    }

    /// True when there is no satisfied path (or no path at all).
    public static func isUnsatisfied(_ path: NWPath?) -> Bool {
        guard let path else { return true }
        return path.status != .satisfied
    }

    public static func isSatisfied(_ path: NWPath?) -> Bool {
        !isUnsatisfied(path)
    }
}
