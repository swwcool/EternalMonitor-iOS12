import UIKit
import MetalKit
import CoreVideo

/// UIKit container for the Metal renderer (iOS 12+).
///
/// Replaces the SwiftUI `MetalView` wrapper from Render/MetalView.swift for
/// the iOS 12 target. It uses the same `MetalRenderer` and shaders; frames
/// arrive through `FrameSlot` and redraws are coalesced with EMLock.
final class EMVideoView: UIView, MTKViewDelegate {
    private let mtkView = MTKView()
    private var renderer: MetalRenderer?
    private let frameSlot: FrameSlot
    private let pointer: PointerOverlay?
    private let redrawPending = EMLock(initialState: false)
    private var memoryWarning: NSObjectProtocol?

    var pictureFit: PictureFit = .fit {
        didSet {
            renderer?.pictureFit = pictureFit
            mtkView.setNeedsDisplay()
        }
    }

    /// Luma sharpening from the picture-quality setting (0 = off).
    var sharpenAmount: Float = 0 {
        didSet {
            renderer?.sharpen = sharpenAmount
            mtkView.setNeedsDisplay()
        }
    }

    init(frameSlot: FrameSlot, pointer: PointerOverlay? = nil) {
        self.frameSlot = frameSlot
        self.pointer = pointer
        super.init(frame: .zero)
        backgroundColor = UIColor(red: 0.024, green: 0.027, blue: 0.031, alpha: 1)
        mtkView.frame = bounds
        mtkView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        mtkView.backgroundColor = backgroundColor
        mtkView.clearColor = MTLClearColor(red: 0.024, green: 0.027, blue: 0.031, alpha: 1)
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.framebufferOnly = true
        mtkView.isPaused = true
        mtkView.enableSetNeedsDisplay = true
        addSubview(mtkView)

        if let device = MTLCreateSystemDefaultDevice() {
            mtkView.device = device
            let renderer = MetalRenderer(device: device, view: mtkView)
            renderer.pictureFit = pictureFit
            renderer.sharpen = sharpenAmount
            self.renderer = renderer
            mtkView.delegate = self
        } else {
            SupportDiagnostics.shared.record("error", "render", "Metal is not available on this device")
        }

        frameSlot.onFrameStored = { [weak self] in self?.scheduleRedraw() }
        pointer?.onChange = { [weak self] in self?.scheduleRedraw() }
        memoryWarning = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil
        ) { [weak self] _ in
            self?.renderer?.releaseCachedFrame()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        frameSlot.onFrameStored = nil
        pointer?.onChange = nil
        if let memoryWarning {
            NotificationCenter.default.removeObserver(memoryWarning)
        }
    }

    /// Called from the VideoToolbox callback thread on every stored frame.
    private func scheduleRedraw() {
        let shouldSchedule = redrawPending.withLock { pending -> Bool in
            if pending { return false }
            pending = true
            return true
        }
        guard shouldSchedule else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.redrawPending.withLock { $0 = false }
            self.mtkView.setNeedsDisplay()
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        view.setNeedsDisplay()
    }

    func draw(in view: MTKView) {
        guard let renderer else { return }
        let pixelBuffer = frameSlot.take()
        renderer.draw(in: view, pixelBuffer: pixelBuffer, pointer: pointer)
    }
}
