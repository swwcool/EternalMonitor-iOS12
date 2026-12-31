import CoreVideo
import Foundation

/// CVPixelBuffer is not Sendable in strict concurrency. We wrap it in an
/// unchecked-Sendable box so the lock-protected slot can be shared across
/// queues safely (the lock serialises all access).
final class PixelBufferBox: @unchecked Sendable {
    let buffer: CVPixelBuffer

    init(_ buffer: CVPixelBuffer) {
        self.buffer = buffer
    }
}

/// Thread-safe single-slot pixel buffer, migrated from ConnectionManager.swift
/// to EMLock so the decoder and Metal renderer can share it on iOS 12.
final class FrameSlot: @unchecked Sendable {
    /// The frame waiting to be drawn, and the newest decode sequence ever
    /// accepted, which `take()` keeps.
    private struct Slot {
        var frame: PixelBufferBox?
        var newestSequence: UInt64 = 0
    }

    private let lock = EMLock(initialState: Slot())

    /// Holder so the redraw callback can be swapped under a lock. The Metal
    /// view attaches and detaches it on the main thread while the VideoToolbox
    /// decode thread is calling it.
    private struct CallbackHolder: @unchecked Sendable {
        var callback: (() -> Void)?
    }

    private let stored = EMLock(initialState: CallbackHolder())

    /// Fired (on the storing thread — the VideoToolbox callback) every time a
    /// frame lands, so the renderer can schedule an on-demand redraw.
    var onFrameStored: (() -> Void)? {
        get { stored.withLock { $0.callback } }
        set { stored.withLock { $0.callback = newValue } }
    }

    /// Stores the frame unless a frame submitted after it was already stored.
    @discardableResult
    func set(_ buffer: CVPixelBuffer, sequence: UInt64) -> Bool {
        let box = PixelBufferBox(buffer)
        let accepted = lock.withLock { slot in
            guard sequence >= slot.newestSequence else { return false }
            slot.newestSequence = sequence
            slot.frame = box
            return true
        }
        guard accepted else { return false }
        let callback = stored.withLock { $0.callback }
        callback?()
        return true
    }

    func take() -> CVPixelBuffer? {
        lock.withLock { slot in
            let wrapped = slot.frame
            slot.frame = nil
            return wrapped?.buffer
        }
    }
}
