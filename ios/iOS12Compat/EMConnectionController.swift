import Foundation
import CoreVideo
import QuartzCore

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

    /// H.264 only, 30 fps; resolution comes from `EMQualityMode`.
    static let preferredFPS: UInt8 = 30
    /// Fixed loopback port the Host dials through Apple's USB service
    /// (matches Host `usbmuxd::APP_PORT` and `FramedLink.onListenerReady(9877)`).
    static let usbPort: UInt16 = 9877

    var onStateChange: ((State) -> Void)?
    var onUSBStateChange: ((USBState) -> Void)?
    /// Called on the main queue when the Host reports a new StreamConfig
    /// (e.g. after a display resize or encoder change mid-session).
    var onStreamConfigChange: ((StreamConfig) -> Void)?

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

    /// Last Wi-Fi target, so a performance downgrade can reconnect to it.
    private var lastWifiHost: String?
    private var lastWifiPort: UInt16 = 9876
    /// Decoded-frame rate watch used for automatic quality fallback.
    private var fpsTimer: DispatchSourceTimer?
    private var fpsSampleFrames: UInt64 = 0
    private var fpsSampleAt: CFTimeInterval = 0
    private var fpsSessionStart: CFTimeInterval = 0
    private var downgradedInSession = false
    /// Quality mode sent in the current/last HELLO2 (for logs and fallback).
    private var negotiatedQuality: EMQualityMode = .ultra

    private let metrics = ReceiverMetrics()

    deinit {
        fpsTimer?.cancel()
        fpsTimer = nil
        usbListener?.onState = nil
        usbListener?.onAccepted = nil
        usbListener?.stop()
        disconnect()
    }

    // MARK: - Identity

    /// HELLO2 identity for the iOS 12 client: H.264 only (no HEVC on A7),
    /// the chosen quality mode's 4:3 size, 30 fps, v2 path (no v3 bits).
    ///
    /// The Host sizes its virtual display to the screen size reported here
    /// (`display_profile::profile_for`), so `quality` is how Wi-Fi and USB
    /// both select the stream resolution without a protocol change.
    /// `quality` defaults to `.smooth` (1024x768) for callers that want the
    /// original baseline; live sessions pass `EMQualityMode.current`.
    ///
    /// Over USB the tunnel is reliable, so — like the original app — NACK
    /// and media-size negotiation are not advertised.
    static func makeIdentity(isUSB: Bool = false, quality: EMQualityMode = .smooth) -> ControlChannel.ClientIdentity {
        var featureCaps: UInt16 = Hello2.featureChecksUpdates
            | Hello2.featureStandbyStatus | Hello2.featurePowerBye
        if !isUSB {
            featureCaps |= Hello2.featureSupportsNack | Hello2.featureMediaSize
        }
        return ControlChannel.ClientIdentity(
            deviceName: "iPad (iOS 12)",
            screenPxW: quality.width,
            screenPxH: quality.height,
            screenPtW: quality.width,
            screenPtH: quality.height,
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
        lastWifiHost = trimmed
        lastWifiPort = port
        disconnect(notify: false)
        publish(.connecting("正在连接 \(trimmed):\(port)…"))
        SupportDiagnostics.shared.record("info", "conn", "time=\(Self.logTime()) transport=wifi connect host=\(trimmed) port=\(port) quality=\(EMQualityMode.current.displayName) requested=\(EMQualityMode.current.detail)")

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
        let requestedQuality = EMQualityMode.current
        negotiatedQuality = requestedQuality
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
            SupportDiagnostics.shared.record(
                "info", tag,
                "time=\(Self.logTime()) transport=\(tag) local_port=\(actualPort) quality=\(requestedQuality.displayName) requested=\(requestedQuality.detail) starting HELLO2"
            )
            channel?.startHandshake(listenPort: actualPort, identity: Self.makeIdentity(isUSB: isUSB, quality: requestedQuality))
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
            let negotiated = "\(info.streamConfig.width)x\(info.streamConfig.height)"
            SupportDiagnostics.shared.record(
                "info", "ctrl",
                "time=\(Self.logTime()) transport=\(tag) event=session_established session=\(info.sessionId) host=\(info.hostName) quality=\(requestedQuality.displayName) requested=\(requestedQuality.detail) negotiated=\(negotiated) fps=\(info.streamConfig.fps) codec=\(info.streamConfig.codec) bitrate=\(info.streamConfig.bitrateBps)"
            )
            Self.logResolutionMatch(
                transport: tag, negotiated: info.streamConfig, requested: requestedQuality,
                context: "session_established"
            )
            self?.publish(.connected(host: info.hostName, fps: info.streamConfig.fps))
            if isUSB {
                self?.publishUSB(.connected(host: info.hostName, fps: info.streamConfig.fps))
            }
            self?.startFPSMonitor()
        }
        channel.onStreamConfig = { [weak self, weak assembler] config in
            assembler?.framePeriodUs = 1_000_000 / UInt64(max(1, config.fps))
            self?.streamConfig = config
            SupportDiagnostics.shared.record(
                "info", "ctrl",
                "time=\(Self.logTime()) transport=\(tag) event=stream_config_changed negotiated=\(config.width)x\(config.height) fps=\(config.fps) codec=\(config.codec) bitrate=\(config.bitrateBps)"
            )
            Self.logResolutionMatch(transport: tag, negotiated: config, requested: requestedQuality, context: "stream_config_changed")
            DispatchQueue.main.async { [weak self] in
                self?.onStreamConfigChange?(config)
            }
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
            SupportDiagnostics.shared.record("info", "ctrl", "transport=\(tag) \(message)")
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
        assembler.onDiagnostic = { message in SupportDiagnostics.shared.record("info", "assembly", "transport=\(tag) \(message)") }
        assembler.onInfo = { message in SupportDiagnostics.shared.record("info", "assembly", "transport=\(tag) \(message)") }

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
        decoder.onEvent = { message in SupportDiagnostics.shared.record("info", "decode", "transport=\(tag) \(message)") }
        decoder.onFailure = { message in SupportDiagnostics.shared.record("error", "decode", "transport=\(tag) \(message)") }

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

    // MARK: - Diagnostics helpers

    private var transportTag: String {
        switch activeTransport {
        case .usb: return "usb"
        case .wifi: return "wifi"
        case .none: return "none"
        }
    }

    private static func logTime(_ date: Date = Date()) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    /// Logs whether the Host's negotiated stream size matches the requested
    /// quality mode. A mismatch is how a failed virtual display (Host falls
    /// back to mirroring the primary display) or a clamp shows up in logs.
    private static func logResolutionMatch(
        transport: String,
        negotiated config: StreamConfig,
        requested quality: EMQualityMode,
        context: String
    ) {
        let matches = config.width == quality.width && config.height == quality.height
        let verdict = matches ? "match" : "mismatch"
        let message = "time=\(logTime()) transport=\(transport) event=resolution_\(verdict) context=\(context) requested=\(quality.width)x\(quality.height) negotiated=\(config.width)x\(config.height) fps=\(config.fps)"
        if matches {
            SupportDiagnostics.shared.record("info", "quality", message)
        } else {
            SupportDiagnostics.shared.record(
                "warning", "quality",
                message + " note=Host may have fallen back to primary display mirror or clamped the virtual display size"
            )
        }
    }

    // MARK: - Performance fallback

    /// Watch decoded frame rate once a session is up. If it stays below
    /// 12 fps after the first 8 seconds, step the quality down one level
    /// (once per session) and reconnect so the Host re-negotiates the size.
    private func startFPSMonitor() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.stopFPSMonitor()
            self.downgradedInSession = false
            let now = CACurrentMediaTime()
            self.fpsSessionStart = now
            self.fpsSampleAt = now
            self.fpsSampleFrames = self.decodedFrames
            let timer = DispatchSource.makeTimerSource(queue: .main)
            timer.schedule(deadline: .now() + 1, repeating: 1)
            timer.setEventHandler { [weak self] in self?.tickFPS() }
            self.fpsTimer = timer
            timer.resume()
        }
    }

    private func stopFPSMonitor() {
        fpsTimer?.cancel()
        fpsTimer = nil
    }

    private func tickFPS() {
        guard activeTransport != .none else {
            stopFPSMonitor()
            return
        }
        let now = CACurrentMediaTime()
        let elapsed = now - fpsSampleAt
        guard elapsed >= 5 else { return }
        let frames = decodedFrames
        let delta = frames >= fpsSampleFrames ? frames - fpsSampleFrames : 0
        let fps = Double(delta) / elapsed
        fpsSampleFrames = frames
        fpsSampleAt = now
        let tag = transportTag
        let negotiated = streamConfig.map { "\($0.width)x\($0.height)" } ?? "unknown"
        SupportDiagnostics.shared.record(
            "info", "fps",
            "time=\(Self.logTime()) transport=\(tag) quality=\(negotiatedQuality.displayName) requested=\(negotiatedQuality.detail) negotiated=\(negotiated) decoded_fps=\(String(format: "%.1f", fps)) frames=\(delta) window=\(String(format: "%.1f", elapsed))s"
        )
        guard now - fpsSessionStart >= 8,
              !downgradedInSession,
              fps < 12,
              let lower = EMQualityMode.current.nextLower else { return }
        downgradedInSession = true
        let beforeQuality = negotiatedQuality
        EMQualityMode.current = lower
        SupportDiagnostics.shared.record(
            "warning", "quality",
            "time=\(Self.logTime()) event=auto_downgrade transport=\(tag) reason=decoded_fps_below_threshold measured_fps=\(String(format: "%.1f", fps)) threshold=12 window=\(String(format: "%.1f", elapsed))s session_age=\(String(format: "%.1f", now - fpsSessionStart))s before_quality=\(beforeQuality.displayName) before_resolution=\(negotiated) after_quality=\(lower.displayName) after_resolution=\(lower.detail)"
        )
        autoDowngrade(to: lower)
    }

    private func autoDowngrade(to mode: EMQualityMode) {
        let tag = transportTag
        let reconnectMode = tag == "usb" ? "wait_for_host_redial" : "reconnect_wifi"
        SupportDiagnostics.shared.record(
            "info", "quality",
            "time=\(Self.logTime()) event=auto_downgrade_reconnect transport=\(tag) target=\(mode.displayName) mode=\(reconnectMode)"
        )
        stopFPSMonitor()
        let message = "帧率偏低，画质已降为 \(mode.displayName)"
        if activeTransport == .wifi, let host = lastWifiHost {
            publish(.connecting("\(message)，正在重新连接…"))
            connect(host: host, port: lastWifiPort)
        } else if activeTransport == .usb, let link {
            finishLink(link, usb: .waiting(Self.usbPort), state: .connecting("\(message)，等待电脑重新连接…"))
        }
    }

    // MARK: - Teardown

    /// Stop the current session link (UDP or USB) without touching the USB
    /// listener or publishing state.
    private func stopSession(sendBye: Bool) {
        stopFPSMonitor()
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
        stopFPSMonitor()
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
