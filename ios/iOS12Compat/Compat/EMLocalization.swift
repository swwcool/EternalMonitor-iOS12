import Foundation

/// iOS 12 fallback for the app's localization helper used by core files
/// (for example VersionMismatch.swift). The original helper lives in the
/// SwiftUI Language.swift and depends on String(localized:) (iOS 15+).
/// For the minimal target the English key itself is the user-facing text.
func L(_ key: String) -> String {
    key
}
