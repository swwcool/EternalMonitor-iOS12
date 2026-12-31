import Foundation
import os

/// Drop-in replacement for `OSAllocatedUnfairLock` (iOS 16.0+) on iOS 12+.
///
/// `os_unfair_lock` is a value type in Swift; copying it invalidates the lock.
/// The lock therefore lives at a stable heap address and is never copied.
/// The protected state is stored next to it and only touched while locked.
public final class EMLock<State> {
    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private var state: State

    public init(initialState: State) {
        lock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
        state = initialState
    }

    deinit {
        lock.deinitialize(count: 1)
        lock.deallocate()
    }

    @discardableResult
    public func withLock<R>(_ body: (inout State) throws -> R) rethrows -> R {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return try body(&state)
    }
}
