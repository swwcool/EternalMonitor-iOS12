import Foundation
import CoreVideo

/// Minimal iOS 12 video client controller for both transports.
///
/// Wi-Fi (unchanged from stage 3):
///
///   UDPReceiver (BSD socket) -> MediaDatagrams -> FrameAssembler -> VideoDecoder
///        |                                   \-> ControlChannel (HELLO2/heartbeat/NACK/keyframe)
///        \-> FrameSlot -> EMVideoView (Metal)
///
/// USB (stage 4.5-A, reusing the Host's usbmuxd port forward):
///
///   USBListener (NWListener on 127.0.0.1:9877, dialled by the Windows Host
///   through Apple's usbmuxd) -> FramedLink (EMLINK v1 framing)
///        -> MediaDatagrams -> FrameAssembler -> VideoDecoder
///        \-> ControlChannel (same HELLO2/HELLO_ACK protocol, no NACK/MediaSize bits)
///        \-> FrameSlot -> EMVideoView (Metal)
///
/// The v3 sealed transport (EternalTransportV3/PrivateConnection) is disabled
/// for the iOS 12 target; the Host still accepts this v2 client. Traffic on
/// the LAN and over the USB tunnel is therefore not encrypted by v3 (same
/// trust model as older v2 clients) — this is a deliberate tradeoff.
final class EMConnectionController {
    enum State: Equatable {
        case idle
        case connecting(String)
        case connected(host: String, fps: UInt16)
        case failed(String)
    }

    /// USB link lifecycle shown by the UI.
    enum USBState: Equatable {
        /// USB is off (not enabled by the user).
        case stopped
        /// Listener is starting on the fixed loopback port.
        case listening(UInt16)
        /// Listener is ready; waiting for the Windows Host to dial in.
        case waiting(UInt16)
        /// A tunnel was accepted; waiting for the preamble / HELLO_ACK.
        case connecting
        /// Session established over USB.
        case connected(host: String, fps: UInt16)
        /// A previously established USB link closed.
        case disconnected
        /// Listener or link failed.
        case failed(String)
    }

    enum Transport: Equatable {
        case none
        case wifi
        case usb
    }

    /// Initial performance target: 1024x768, H.264 only, 30 fps.
    static let targetWidth: UInt16 = 1024
    static let targetHeight: UInt16 = 768
    static let preferredFPS: UInt8 = 30
    /// Fixed loopback port the Host dials through Apple's USB service
    /// (matches Host `usbmuxd::APP_PORT` and `FramedLink.onListenerReady(9877)`).
    static let usbPort: UInt16 = 9877

    var onStateChange: ((State) -> Void)?
    var onUSBStateChange: ((USBState) -> Void)?

    let frameSlot = FrameSlot()
    let pointerOverlay = PointerOverlay()

    private(set) var state: State = .idle
    private(set) var usbState: USBState = .stopped
    private(set) var activeTransport: Transport = .none
    private(set) var streamConfig: StreamConfig?
    private(set) var decodedFrames: UInt64 = 0

    /// Current session link (UDPReceiver on Wi-Fi, FramedLink on USB).
    private var link: MediaLink?
    private var channel: ControlChannel?
    private var assembler: FrameAssembler?
    private var decoder: VideoDecoder?

    private var usbListener: USBListener?
    /// The user (or foreground recovery) wants USB listening to run.
    private var usbWanted = false

    private let metrics = ReceiverMetrics()

    deinit {
        usbListener?.onState = nil
        usbListener?.onAccepted = nil
        usbListener?.stop()
        disconnect()
    }

    // MARK: - Identity

    /// HELLO2 identity for the iOS 12 client: H.264 only (no HEVC on A7),
    /// 1024x768, 30 fps, v2 path (no v3 capability bits are sent).
    ///
    /// Over USB the tunnel is reliable, so — like the original app — NACK
    /// and media-size negotiation are not advertised.
    static func makeIdentity(isUSB: Bool = false) -> ControlChannel.ClientIdentity {
        var featureCaps: UInt16 = Hello2.featureChecksUpdates
            | Hello2.featureStandbyStatus | Hello2.featurePowerBye
        if !isUSB {
            featureCaps |= Hello2.featureSupportsNack | Hello2.featureMediaSize
        }
        return ControlChannel.ClientIdentity(
            deviceName: "iPad (iOS 12)",
            screenPxW: targetWidth,
            screenPxH: targetHeight,
            screenPtW: targetWidth,
            screenPtH: targetHeight,
            refreshHz: 60,
            decoderCaps: Hello2.capDecodeH264,
            featureCaps: featureCaps,
            deviceId: 0,
            preferredFPS: preferredFPS,
            authToken: Data(repeating: 0, count: 16),
            pairingCode: 0
        )
    }

    // MARK: - Wi-Fi

    func connect(host: String, port: UInt16 = 9876) {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            publish(.failed("请输入 Windows 电脑的 IP 地址"))
            return
        }
        disconnect(notify: false)
        publish(.connecting("正在连接 \(trimmed):\(port)…"))
        SupportDiagnostics.shared.record("info", "conn", "connect host=\(trimmed) port=\(port)")

        let receiver = UDPReceiver(port: port, backend: .bsd)
        attach(link: receiver, isUSB: false)

        if !receiver.start(host: trimmed) {
            publish(.failed("无法启动 UDP 接收"))
        }
    }

    // MARK: - USB

    /// Whether USB listening is currently wanted (listener running or about
    /// to be restarted after returning to the foreground).
    var isUSBEnabled: Bool { usbWanted }

    /// Entry point: enable USB listening if it is not already running.
    func connectUSB() {
        usbWanted = true
        guard usbListener == nil else { return }
        startUSBListening()
    }

    /// Start (or restart) the loopback USB listener on port 9877.
    func startUSBListening() {
        usbWanted = true
        guard usbListener == nil else { return }
        let listener = USBListener(port: Self.usbPort)
        usbListener = listener
        publishUSB(.listening(Self.usbPort))

        listener.onState = { [weak self, weak listener] listenerState in
            DispatchQueue.main.async { [weak self] in
                guard let self, let listener, self.usbListener === listener else { return }
                switch listenerState {
                case .listening(let port):
                    SupportDiagnostics.shared.record("info", "usb", "listening on 127.0.0.1:\(port)")
                    if self.activeTransport != .usb {
                        self.publishUSB(.waiting(port))
                    }
                case .failed(let message):
                    SupportDiagnostics.shared.record("error", "usb", "listener failed: \(message)")
                    self.stopUSBListening()
                    self.usbWanted = false
                    self.publishUSB(.failed(message))
                case .stopped:
                    if self.activeTransport != .usb {
                        self.publishUSB(.stopped)
                    }
                }
            }
        }
        listener.onAccepted = { [weak self, weak listener] link in
            DispatchQueue.main.async { [weak self] in
                guard let self, let listener, self.usbListener === listener else {
                    link.stop()
                    return
                }
                self.acceptUSBLink(link)
            }
        }
        listener.start()
    }

    /// Stop listening for USB dial-ins. Any active USB session is stopped
    /// with a BYE first.
    func stopUSB() {
        usbWanted = false
        if activeTransport == .usb, let link {
            finishLink(link, usb: .stopped, state: .idle)
        }
        stopUSBListening()
        publishUSB(.stopped)
        if case .failed = state {
            publish(.idle)
        }
    }

    /// A USB tunnel was accepted (preamble already validated by USBListener).
    /// A cable takes over from Wi-Fi, mirroring the original app.
    func acceptUSBLink(_ link: FramedLink) {
        guard activeTransport != .usb else {
            link.stop()
            return
        }
        if self.link != nil {
            // Drop the Wi-Fi session cleanly before using the cable.
            stopSession(sendBye: true)
        }
        SupportDiagnostics.shared.record("info", "usb", "cable accepted; starting EMLINK session")
        publish(.connecting("USB 已接入，正在握手…"))
        publishUSB(.connecting)

        attach(link: link, isUSB: true)
        guard link.start(host: "USB") else {
            DispatchQueue.main.async { [weak self, weak link] in
                guard let self, let link, self.link === link else { return }
                self.finishLink(link, usb: .failed("USB 链路启动失败"), state: .failed("USB 链路启动失败"))
            }
            return
        }
    }

    /// Called when the app goes to the background: iOS suspends loopback
    /// listeners, so stop cleanly and remember that USB is wanted.
    func suspendUSB() {
        if activeTransport == .usb, let link {
            finishLink(link, usb: .disconnected, state: .idle)
        }
        stopUSBListening()
        if usbWanted {
            publishUSB(.disconnected)
        }
    }

    /// Called when the app returns to the foreground: restore listening if
    /// USB was enabled.
    func resumeUSBListeningIfNeeded() {
        guard usbWanted, usbListener == nil else { return }
        startUSBListening()
    }

    private func stopUSBListening() {
        guard let listener = usbListener else { return }
        usbListener = nil
        listener.onState = nil
        listener.onAccepted = nil
        listener.stop()
    }

    // MARK: - Shared session wiring

    /// Wire one media link (UDP on Wi-Fi, EMLINK-framed TCP tunnel on USB)
    /// into the shared ControlChannel / FrameAssembler / VideoDecoder chain.
    private func attach(link: MediaLink, isUSB: Bool) {
        let assembler = FrameAssembler()
        let decoder = VideoDecoder()
        let pointer = pointerOverlay
        pointer.reset()
        link.assembler = assembler

        let toLink: (Data) -> Void = { [weak link] data in link?.send(data) }
        let channel = ControlChannel(queue: link.controlQueue, send: toLink)
        channel.pointer = pointer

        self.link = link
        self.channel = channel
        self.assembler = assembler
        self.decoder = decoder
        self.activeTransport = isUSB ? .usb : .wifi
        self.streamConfig = nil
        self.decodedFrames = 0

        let tag = isUSB ? "usb" : "udp"

        link.onConnectionEstablished = {
            SupportDiagnostics.shared.record("info", tag, isUSB ? "USB tunnel established" : "BSD UDP socket connected")
        }
        link.onListenerReady = { [weak self, weak link, weak channel] actualPort in
            guard let self, let link, self.link === link else { return }
            SupportDiagnostics.shared.record("info", tag, "local port \(actualPort); starting HELLO2")
            channel?.startHandshake(listenPort: actualPort, identity: Self.makeIdentity(isUSB: isUSB))
        }
        link.onControlDatagram = { [weak channel] data in
            channel?.handleControl(data)
        }
        link.onError = { [weak self, weak link] error in
            guard let self, let link, self.link === link else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.link === link else { return }
                if isUSB {
                    self.finishLink(link, usb: .failed(error.message), state: .failed(error.message))
                } else {
                    self.publish(.failed(error.message))
                }
            }
        }
        if isUSB {
            link.onClosed = { [weak self, weak link] in
                guard let self, let link, self.link === link else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.link === link else { return }
                    self.finishLink(link, usb: .disconnected, state: .failed("USB 连接已断开"))
                }
            }
        }

        let fail: (String) -> Void = { [weak self, weak link] message in
            if isUSB {
                DispatchQueue.main.async { [weak self] in
                    guard let self, let link = link, self.link === link else { return }
                    self.finishLink(link, usb: .failed(message), state: .failed(message))
                }
            } else {
                self?.publish(.failed(message))
            }
        }

        channel.onSessionEstablished = { [weak self, weak link, weak assembler, weak decoder] info in
            assembler?.repairEnabled = info.hostCaps & HelloAck.hostCapNack != 0
            decoder?.setFrameSeqContiguous(info.hostCaps & HelloAck.hostCapContiguousFrameSeq != 0)
            assembler?.framePeriodUs = 1_000_000 / UInt64(max(1, info.streamConfig.fps))
            link?.setAcceptedSessionId(info.sessionId)
            self?.streamConfig = info.streamConfig
            SupportDiagnostics.shared.record("info", "ctrl", "session \(info.sessionId) with \(info.hostName) fps=\(info.streamConfig.fps) codec=\(info.streamConfig.codec)")
            self?.publish(.connected(host: info.hostName, fps: info.streamConfig.fps))
            if isUSB {
                self?.publishUSB(.connected(host: info.hostName, fps: info.streamConfig.fps))
            }
        }
        channel.onStreamConfig = { [weak self, weak assembler] config in
            assembler?.framePeriodUs = 1_000_000 / UInt64(max(1, config.fps))
            self?.streamConfig = config
        }
        channel.onPCNotStreaming = { [weak self] _, _ in
            self?.publish(.connecting("已找到电脑，等待它开始串流…"))
        }
        channel.onRejected = { status in
            fail("电脑拒绝连接 (status=\(status.rawValue))")
        }
        channel.onHandshakeTimeout = {
            fail("连接超时：没有收到电脑的 HELLO_ACK")
        }
        channel.onBye = { reason in
            fail("电脑结束了会话 (reason=\(reason.rawValue))")
        }
        channel.onDiagnostic = { message in
            SupportDiagnostics.shared.record("info", "ctrl", message)
        }

        assembler.onFrameAssembled = { [weak decoder, weak assembler, weak channel] data, seq, captureTsUs, isKeyframe in
            if isKeyframe { channel?.noteKeyframeAssembled() }
            let epoch = assembler?.counters.withLock { $0.streamEpoch } ?? 0
            decoder?.decode(packet: FramePacket(
                seq: seq,
                timestampUs: captureTsUs,
                data: data,
                width: 0,
                height: 0,
                isKeyframe: isKeyframe,
                streamEpoch: epoch
            ))
        }
        assembler.onNack = { [weak channel] nack in channel?.sendNack(nack) }
        assembler.onNeedsKeyframe = { [weak channel] epoch, seq in
            channel?.sendKeyframeRequest(streamEpoch: epoch, lastCompleteSeq: seq, reason: .gapLoss)
        }
        assembler.onNoFrameYet = { [weak channel] epoch, _ in
            channel?.sendKeyframeRequest(streamEpoch: epoch, lastCompleteSeq: 0, reason: .startup)
        }
        assembler.rttUs = { [weak channel] in
            channel?.clockSnapshot.withLock { $0.rttUs } ?? 10_000
        }
        assembler.onDiagnostic = { message in SupportDiagnostics.shared.record("info", "assembly", message) }
        assembler.onInfo = { message in SupportDiagnostics.shared.record("info", "assembly", message) }

        decoder.onFrameDecoded = { [weak self] pixelBuffer, timestampUs, sequence in
            guard let self else { return }
            _ = self.frameSlot.set(pixelBuffer, sequence: sequence)
            self.metrics.recordDecoded(at: ControlChannel.clientNowUs(), captureUs: timestampUs)
            self.decodedFrames &+= 1
        }
        decoder.onNeedsKeyframe = { [weak channel] in
            channel?.sendKeyframeRequest(streamEpoch: 0, lastCompleteSeq: 0, reason: .decodeError)
        }
        decoder.onRestartStream = { [weak channel] in
            channel?.sendKeyframeRequest(streamEpoch: 0, lastCompleteSeq: 0, reason: .resume)
        }
        decoder.onStalled = {
            fail("画面停滞超过 5 秒，请重新连接")
        }
        decoder.onEvent = { message in SupportDiagnostics.shared.record("info", "decode", message) }
        decoder.onFailure = { message in SupportDiagnostics.shared.record("error", "decode", message) }

        channel.reportProvider = { [weak self, weak assembler, weak decoder, weak channel] in
            guard let self else { return ReceiverReport() }
            var report = self.metrics.makeReport(
                assembler: assembler?.counters.withLock { $0 } ?? .init(),
                decodeDepth: decoder?.decodeDepth ?? 0,
                clock: channel?.clockSnapshot.withLock { $0 } ?? .init(),
                now: ControlChannel.clientNowUs()
            )
            report.pointerShapeId = channel?.pointer?.completeShapeId ?? 0
            return report
        }
    }

    // MARK: - Teardown

    /// Stop the current session link (UDP or USB) without touching the USB
    /// listener or publishing state.
    private func stopSession(sendBye: Bool) {
        let oldLink = link
        if sendBye { channel?.sendBye(.userDisconnect) }
        channel?.stop()
        oldLink?.stop()
        decoder?.shutdown()
        link = nil
        channel = nil
        assembler = nil
        decoder = nil
        streamConfig = nil
        activeTransport = .none
        pointerOverlay.reset()
    }

    /// Tear down one link that failed or closed. Must run on the main queue.
    private func finishLink(_ finished: MediaLink, usb: USBState, state newState: State) {
        guard link === finished else { return }
        channel?.stop()
        finished.stop()
        decoder?.shutdown()
        link = nil
        channel = nil
        assembler = nil
        decoder = nil
        streamConfig = nil
        activeTransport = .none
        pointerOverlay.reset()
        state = newState
        onStateChange?(newState)
        usbState = usb
        onUSBStateChange?(usb)
    }

    func disconnect(notify: Bool = true) {
        let wasUSB = activeTransport == .usb
        stopSession(sendBye: true)
        if wasUSB {
            publishUSB(.disconnected)
        }
        if notify {
            publish(.idle)
        }
    }

    // MARK: - State publication

    /// Thread-safe state publication to the main queue.
    private func publish(_ newState: State) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.state = newState
            self.onStateChange?(newState)
        }
    }

    /// Thread-safe USB state publication to the main queue.
    private func publishUSB(_ newState: USBState) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.usbState = newState
            self.onUSBStateChange?(newState)
        }
    }
}
