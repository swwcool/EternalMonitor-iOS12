import Foundation

/// Low-frame-rate downgrade and stable-recovery policy.
///
/// Pure value type so the anti-oscillation rules can be unit tested without a
/// device. The controller feeds one decoded-FPS sample per 5 s window.
///
/// Rules:
/// - A single dip never triggers: `consecutiveLowSamples` (2) low windows in a
///   row below `lowFPSThreshold` are required.
/// - After any change, `minCooldown` must pass before another change.
/// - Recovery (step up) needs `recoveryFPSThreshold` held for
///   `stableSecondsForUpgrade` AND `upgradeCooldownAfterDowngrade` since the
///   last change.
/// - If an upgrade is followed by another downgrade within `failedUpgradeWindow`,
///   recovery is locked out for `failedUpgradeLockout` seconds, so downgrade
///   and recovery can never ping-pong.
/// - A manual quality change pins the current quality for the session.
struct EMAutoQualityPolicy {
    enum Action: Equatable {
        case downgrade(EMQualityMode)
        case upgrade(EMQualityMode)
    }

    struct Config: Equatable {
        var lowFPSThreshold: Double = 12
        var recoveryFPSThreshold: Double = 24
        var consecutiveLowSamples: Int = 2
        var minCooldown: Double = 30
        var upgradeCooldownAfterDowngrade: Double = 120
        var stableSecondsForUpgrade: Double = 60
        var failedUpgradeWindow: Double = 120
        var failedUpgradeLockout: Double = 600
    }

    var config = Config()

    private(set) var lowStreak = 0
    private(set) var stableSince: Double?
    private(set) var lastChangeAt: Double = -.greatestFiniteMagnitude
    private(set) var lastChangeWasUpgrade = false
    private(set) var lockoutUntil: Double = -.greatestFiniteMagnitude
    private(set) var pinned = false

    /// User picked a quality manually: stop automatic changes for this session.
    mutating func pinForSession() {
        pinned = true
        lowStreak = 0
        stableSince = nil
    }

    /// New user-initiated connection: forget previous session history.
    mutating func resetForNewSession() {
        pinned = false
        lowStreak = 0
        stableSince = nil
        lastChangeAt = -.greatestFiniteMagnitude
        lastChangeWasUpgrade = false
        lockoutUntil = -.greatestFiniteMagnitude
    }

    /// Feed one decoded-FPS sample. `now` is monotonic seconds
    /// (`CACurrentMediaTime()`). Returns a change to apply, or nil.
    mutating func record(
        fps: Double,
        now: Double,
        current: EMQualityMode,
        enabled: Bool
    ) -> Action? {
        guard enabled, !pinned else { return nil }

        if fps < config.lowFPSThreshold {
            lowStreak += 1
            stableSince = nil
        } else {
            lowStreak = 0
            if fps >= config.recoveryFPSThreshold {
                if stableSince == nil { stableSince = now }
            } else {
                stableSince = nil
            }
        }

        // Downgrade: sustained low FPS, not during cooldown or lockout.
        if lowStreak >= config.consecutiveLowSamples,
           now >= lockoutUntil,
           now - lastChangeAt >= config.minCooldown,
           let lower = current.nextLower {
            // A failed upgrade (low FPS again soon after stepping up) locks
            // recovery out instead of stepping straight back up later.
            if lastChangeWasUpgrade, now - lastChangeAt < config.failedUpgradeWindow {
                lockoutUntil = now + config.failedUpgradeLockout
            }
            lowStreak = 0
            stableSince = nil
            lastChangeAt = now
            lastChangeWasUpgrade = false
            return .downgrade(lower)
        }

        // Recovery: long stable run at a good rate, after cooldown and lockout.
        if let since = stableSince,
           now - since >= config.stableSecondsForUpgrade,
           now - lastChangeAt >= config.upgradeCooldownAfterDowngrade,
           now >= lockoutUntil,
           let higher = current.nextHigher {
            stableSince = nil
            lowStreak = 0
            lastChangeAt = now
            lastChangeWasUpgrade = true
            return .upgrade(higher)
        }
        return nil
    }
}
