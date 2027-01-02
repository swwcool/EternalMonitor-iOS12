import UIKit

/// Screen brightness helper for the full-screen control bar.
///
/// Captures the system brightness when the first session starts and restores
/// it when the session ends (or while the app is in the background), so a
/// temporary dimming/brightening never permanently overwrites the user's
/// original setting. Injectable get/set closures make it testable.
final class EMBrightnessController {
    private let getBrightness: () -> CGFloat
    private let setBrightness: (CGFloat) -> Void

    /// The user's system brightness before the app touched it.
    private(set) var originalBrightness: CGFloat?
    /// Brightness chosen in the control bar for this session.
    private(set) var sessionBrightness: CGFloat?

    init(
        get: @escaping () -> CGFloat = { UIScreen.main.brightness },
        set: @escaping (CGFloat) -> Void = { UIScreen.main.brightness = $0 }
    ) {
        self.getBrightness = get
        self.setBrightness = set
    }

    /// Call when a session becomes active (or the app becomes active with one).
    func beginSession() {
        if originalBrightness == nil {
            originalBrightness = getBrightness()
        }
        if sessionBrightness == nil {
            sessionBrightness = getBrightness()
        }
    }

    /// Slider moved: remember and apply immediately.
    func setSessionBrightness(_ value: CGFloat) {
        let clamped = min(1, max(0, value))
        if originalBrightness == nil {
            originalBrightness = getBrightness()
        }
        sessionBrightness = clamped
        setBrightness(clamped)
    }

    /// App went to the background: put the system brightness back.
    func restoreOnBackground() {
        if let original = originalBrightness {
            setBrightness(original)
        }
    }

    /// App returned to the foreground with a session: re-apply the slider value.
    func reapplyOnForeground() {
        if let chosen = sessionBrightness {
            setBrightness(chosen)
        }
    }

    /// Session ended: restore the original brightness and forget the session.
    func restoreOnDisconnect() {
        if let original = originalBrightness {
            setBrightness(original)
        }
        originalBrightness = nil
        sessionBrightness = nil
    }
}
