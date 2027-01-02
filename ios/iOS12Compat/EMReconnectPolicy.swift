import Foundation

/// Bounded Wi-Fi reconnect backoff: 1, 2, 4, 8, 15 seconds, then give up.
struct EMReconnectPolicy {
    let maxAttempts: Int
    let delays: [Double]
    private(set) var attempts = 0

    init(maxAttempts: Int = 5, delays: [Double] = [1, 2, 4, 8, 15]) {
        self.maxAttempts = maxAttempts
        self.delays = delays.isEmpty ? [1] : delays
    }

    var canRetry: Bool { attempts < maxAttempts }

    /// Next delay and increments the attempt counter; nil once exhausted.
    mutating func nextDelay() -> Double? {
        guard attempts < maxAttempts else { return nil }
        let delay = delays[min(attempts, delays.count - 1)]
        attempts += 1
        return delay
    }

    mutating func reset() {
        attempts = 0
    }
}
