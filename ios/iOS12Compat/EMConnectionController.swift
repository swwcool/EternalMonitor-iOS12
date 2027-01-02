import Foundation
import CoreVideo
import QuartzCore

/// Real-time performance snapshot for the diagnostics screen and log export.
struct EMPerformanceSnapshot {
    var transport: String
    var hostName: String?
    var requestedResolution: String
    var negotiatedResolution: String?
    var decodedFPS: Double
    var receivedFPS: Double
    /// Time from assembled frame to decoded frame, including queue wait.
    /// Nil until a frame has been decoded.
    var decodeLatencyMs: Double?
    var framesDropped: UInt64
    /// Host ABR target from StreamConfig; nil when the Host did not report it.
    var bitrateMbps: Double?
    var qualityDescription: String
    var autoQualityEvents: [String]
}

/// iOS 12 video client controller for Wi-Fi (UDP) and USB (EMLINK tunnel).
///
/// Both transports share `attach(link:isUSB:)`:
///
///   link -> MediaDatagrams -> FrameAssembler -> VideoDecoder -> FrameSlot -> EMVideoView
///        \-> ControlChannel (HELLO2 / heartbeat / reports / keyframe requests / BYE)
///
/// 4.7 adds persisted quality/fps settings, bounded Wi-Fi reconnect, USB
/// redial recovery, low-FPS downgrade with stable recovery (anti-oscillation
/// policy), last-host memory and a diagnostics snapshot.
///
/// The v3 sealed transport remains disabled for the iOS 12 target; the Host
/// accepts this v2 client (plaintext, same trust model as earlier stages).
final class EMConnectionController {
    enum State: Equatable {
        case idle
        case connecting(String)
        case connected(host: String, fps: UInt16)
        case failed(String)
    }

    /// USB link lifecycle shown by the UI.
    enum USBState: Equatable {
        case stopped
        case listening(UInt16)
        case waiting(UInt16)
        case connecting
        case connected(host: String, fps: UInt16)
        case disconnected
        case failed(String)
    }

    enum Transport: Equatable {
        case none
        case wifi
        case usb
    }

    /// H.264 only, 30 fps default; resolution/fps come from `EMSettings`.
    static let preferredFPS: UInt8 = 30
    /// Fixed loopback port the Host dials through Apple's USB service
    /// (matches Host `usbmuxd::APP_PORT` and `FramedLink.onListenerReady(9877)`).
    static let usbPort: UInt16 = 9877

    var onStateChange: ((State) -> Void)?
    var onUSBStateChange: ((USBState) -> Void)?
    /// Called on the main queue when the Host reports a new StreamConfig
    /// (e.g. after a display resize, ABR step or encoder change).
    var onStreamConfigChange: ((StreamConfig) -> Void)?

    let frameSlot = FrameSlot()
    let pointerOverlay = PointerOverlay()

    private(set) var state: State = .idle
    private(set) var usbState: USBState = .stopped
    private(set) var activeTransport: Transport = .none
    private(set) var streamConfig: StreamConfig?
    private(set) var hostName: String?
    private(set) var lastDecodedFPS: Double = 0
    private(set) var lastReceivedFPS: Double = 0
    private(set) var autoQualityEvents: [String] = []

    /// Decode counters are written on the VideoToolbox output thread and read
    /// on the main queue (FPS window and diagnostics snapshot), so they live
    /// behind a lock.
    private struct DecodeStats {
        var frames: UInt64 = 0
        var latencyMs: Double?
    }
    private let decodeStats = EMLock(initialState: DecodeStats())
    /// Decoded frames in the current session.
    var decodedFrames: UInt64 { decodeStats.withLock { $0.frames } }

    /// Current session link (UDPReceiver on Wi-Fi, FramedLink on USB).
    private var link: MediaLink?
    private var channel: ControlChannel?
    private var assembler: FrameAssembler?
    private var decoder: VideoDecoder?

    private var usbListener: USBListener?
    /// The user (or foreground recovery) wants USB listening to run.
    private var usbWanted = false
    private var usbListenerRetries = 0
    private var usbListenerRetryWork: DispatchWorkItem?

    /// Last Wi-Fi target, so reconnects and quality changes can re-dial it.
    private var lastWifiHost: String?
    private var lastWifiPort: UInt16 = 9876
    private var userDisconnected = false
    private var reconnectPolicy = EMReconnectPolicy()
    private var reconnectWork: DispatchWorkItem?

    /// Decoded-frame rate watch and automatic quality policy.
    private var fpsTimer: DispatchSourceTimer?
    private var fpsSampleFrames: UInt64 = 0
    private var fpsSampleComplete: UInt64 = 0
    private var fpsSampleAt: CFTimeInterval = 0
    private var fpsSessionStart: CFTimeInterval = 0
    private var autoPolicy = EMAutoQualityPolicy()
    /// Quality mode sent in the current/last HELLO2.
    private var negotiatedQuality: EMQualityMode = .ultra
    private let assembledAt = EMLock<CFTimeInterval>(initialState: 0)

    private let metrics = ReceiverMetrics()

    deinit {
        fpsTimer?.cancel()
        fpsTimer = nil
        reconnectWork?.cancel()
        reconnectWork = nil
        usbListenerRetryWork?.cancel()
        usbListenerRetryWork = nil
        usbListener?.onState = nil
        usbListener?.onAccepted = nil
        usbListener?.stop()
        disconnect()
    }

    // MARK: - Identity

    /// HELLO2 identity for the iOS 12 client: H.264 only (no HEVC on A7),
    /// the chosen quality mode's 4:3 size, chosen fps (default 30), v2 path.
    ///
    /// The Host sizes its virtual display to `screenPxW/H`
    /// (`display_profile::profile_for`) and caps its frame rate by
    /// `preferredFPS` (`control.rs::effective_fps`), so resolution and fps
    /// need no protocol change. Over USB NACK/MediaSize are not advertised.
    ///
    /// `quality` and `fps` default to the original baseline so existing
    /// callers/tests keep 1024x768@30; live sessions pass `EMSettings`.
    static func makeIdentity(
        isUSB: Bool = false,
        quality: EMQualityMode = .smooth,
        fps: UInt8 = 30
    ) -> ControlChannel.ClientIdentity {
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
            preferredFPS: fps,
            authToken: Data(repeating: 0, count: 16),
            pairingCode: 0
        )
    }

    // MARK: - Wi-Fi

    /// User-initiated Wi-Fi connection.
    func connect(host: String, port: UInt16 = 9876) {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            publish(.failed("请输入 Windows 电脑的 IP 地址"))
            return
        }
        userDisconnected = false
        cancelReconnect()
        reconnectPolicy.reset()
        autoPolicy.resetForNewSession()
        startWifi(host: trimmed, port: port)
    }

    /// Internal start used by user connects and automatic reconnects; does
    /// not reset reconnect/auto-quality state.
    private func startWifi(host trimmed: String, port: UInt16) {
        lastWifiHost = trimmed
        lastWifiPort = port
        let requested = EMSettings.resolution
        let fps = EMSettings.frameRate
        if self.link != nil || channel != nil {
            let wasUSB = activeTransport == .usb
            stopSession(sendBye: true)
            // A manual Wi-Fi connect while a USB session is live drops the USB
            // link; keep the USB state label truthful (listener keeps running).
            if wasUSB, usbWanted {
                publishUSB(.waiting(Self.usbPort))
            }
        }
        publish(.connecting("正在连接 \(trimmed):\(port)…"))
        SupportDiagnostics.shared.record(
            "info", "conn",
            "time=\(Self.logTime()) transport=wifi connect host=\(trimmed) port=\(port) quality=\(requested.displayName) fps=\(fps.rawValue) requested=\(requested.detail)"
        )

        let receiver = UDPReceiver(port: port, backend: .bsd)
        attach(link: receiver, isUSB: false)

        if !receiver.start(host: trimmed) {
            handleWifiFailure("无法启动 UDP 接收")
        }
    }

    // MARK: - USB

    /// Whether USB listening is currently wanted (listener running or about
    /// to be restarted after returning to the foreground).
    var isUSBEnabled: Bool { usbWanted }

    /// Entry point: enable USB listening if it is not already running.
    func connectUSB() {
        usbWanted = true
        if usbListener == nil {
            autoPolicy.resetForNewSession()
            startUSBListening()
        }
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
                    self.usbListenerRetries = 0
                    SupportDiagnostics.shared.record("info", "usb", "listening on 127.0.0.1:\(port)")
                    if self.activeTransport != .usb {
                        self.publishUSB(.waiting(port))
                    }
                case .failed(let message):
                    SupportDiagnostics.shared.record("error", "usb", "listener failed: \(message)")
                    self.stopUSBListening()
                    if EMSettings.usbAutoListen, self.usbWanted, self.usbListenerRetries < 3 {
                        self.usbListenerRetries += 1
                        let delay = Double(self.usbListenerRetries) * 2
                        self.publishUSB(.listening(Self.usbPort))
                        let work = DispatchWorkItem { [weak self] in
                            guard let self, self.usbWanted, self.usbListener == nil else { return }
                            self.startUSBListening()
                        }
                        self.usbListenerRetryWork?.cancel()
                        self.usbListenerRetryWork = work
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
                    } else {
                        self.usbWanted = false
                        self.publishUSB(.failed(message))
                    }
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
        usbListenerRetries = 0
        usbListenerRetryWork?.cancel()
        usbListenerRetryWork = nil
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
    /// A cable takes over from Wi-Fi when USB is the preferred transport;
    /// with Wi-Fi preferred the dial-in is refused so only one session runs.
    func acceptUSBLink(_ link: FramedLink) {
        guard activeTransport != .usb else {
            link.stop()
            return
        }
        if activeTransport == .wifi, EMSettings.transportPreference == .wifi {
            SupportDiagnostics.shared.record("info", "usb", "USB dial-in refused: Wi-Fi is preferred and active")
            link.stop()
            return
        }
        if self.link != nil {
            // Drop the Wi-Fi session cleanly before using the cable.
            stopSession(sendBye: true)
        }
        cancelReconnect()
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
        usbListenerRetries = 0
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
        let requestedQuality = EMSettings.resolution
        let requestedFPS = EMSettings.frameRate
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
        self.hostName = nil
        self.decodeStats.withLock { $0 = DecodeStats() }
        self.lastDecodedFPS = 0
        self.lastReceivedFPS = 0

        let tag = isUSB ? "usb" : "udp"

        link.onConnectionEstablished = {
            SupportDiagnostics.shared.record("info", tag, isUSB ? "USB tunnel established" : "BSD UDP socket connected")
        }
        link.onListenerReady = { [weak self, weak link, weak channel] actualPort in
            guard let self, let link, self.link === link else { return }
            SupportDiagnostics.shared.record(
                "info", tag,
                "time=\(Self.logTime()) transport=\(tag) local_port=\(actualPort) quality=\(requestedQuality.displayName) requested=\(requestedQuality.detail) fps=\(requestedFPS.rawValue) starting HELLO2"
            )
            channel?.startHandshake(
                listenPort: actualPort,
                identity: Self.makeIdentity(isUSB: isUSB, quality: requestedQuality, fps: requestedFPS.fps)
            )
        }
        link.onControlDatagram = { [weak channel] data in
            channel?.handleControl(data)
        }
        link.onError = { [weak self, weak link] error in
            guard let self, let link, self.link === link else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.link === link else { return }
                if isUSB {
                    // Keep the listener; the Host re-dials when the cable or
                    // service comes back.
                    self.finishLink(link, usb: .waiting(Self.usbPort), state: .connecting("USB 连接中断，等待电脑重新连接…"))
                } else {
                    self.handleWifiFailure(error.message)
                }
            }
        }
        if isUSB {
            link.onClosed = { [weak self, weak link] in
                guard let self, let link, self.link === link else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.link === link else { return }
                    self.finishLink(link, usb: .waiting(Self.usbPort), state: .connecting("USB 已断开，等待电脑重新连接…"))
                }
            }
        }

        let fail: (String) -> Void = { [weak self, weak link] message in
            // Control-channel and decoder callbacks arrive on their own queues;
            // session state, reconnect state and the auto-quality watch are
            // main-thread owned, so every failure is handled on main.
            DispatchQueue.main.async { [weak self] in
                guard let self, let link, self.link === link else { return }
                if isUSB {
                    self.finishLink(link, usb: .waiting(Self.usbPort), state: .connecting("\(message)，等待电脑重新连接…"))
                } else {
                    self.handleWifiFailure(message)
                }
            }
        }

        channel.onSessionEstablished = { [weak self, weak link, weak assembler, weak decoder] info in
            assembler?.repairEnabled = info.hostCaps & HelloAck.hostCapNack != 0
            decoder?.setFrameSeqContiguous(info.hostCaps & HelloAck.hostCapContiguousFrameSeq != 0)
            assembler?.framePeriodUs = 1_000_000 / UInt64(max(1, info.streamConfig.fps))
            link?.setAcceptedSessionId(info.sessionId)
            // Main-thread owned properties: publish(.connected) below is
            // enqueued after this block, so the UI already sees the config.
            DispatchQueue.main.async { [weak self] in
                self?.streamConfig = info.streamConfig
                self?.hostName = info.hostName
            }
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
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.reconnectPolicy.reset()
                if isUSB {
                    EMSettings.saveLastHost(host: "USB", port: Self.usbPort, name: info.hostName, isUSB: true)
                } else if let host = self.lastWifiHost {
                    EMSettings.saveLastHost(host: host, port: self.lastWifiPort, name: info.hostName, isUSB: false)
                }
                self.startFPSMonitor()
            }
        }
        channel.onStreamConfig = { [weak self, weak assembler] config in
            assembler?.framePeriodUs = 1_000_000 / UInt64(max(1, config.fps))
            self?.applyStreamConfig(config, transport: tag, requested: requestedQuality, context: "stream_config_changed")
        }
        channel.onHeartbeat = { [weak self, weak assembler] heartbeat in
            DispatchQueue.main.async { [weak self] in
                guard let self, let current = self.streamConfig else { return }
                let next = heartbeat.streamConfig
                guard next != current else { return }
                assembler?.framePeriodUs = 1_000_000 / UInt64(max(1, next.fps))
                self.applyStreamConfig(next, transport: tag, requested: requestedQuality, context: "heartbeat_stream_config")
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
        channel.onBye = { [weak self, weak link] reason in
            if !isUSB, reason == .userDisconnect || reason == .hostDisconnected {
                // Host-side end: tear the session down so the FPS watch or the
                // decoder cannot fire later and reconnect on their own.
                DispatchQueue.main.async { [weak self] in
                    guard let self, let link, self.link === link else { return }
                    self.stopSession(sendBye: false)
                    self.publish(.failed("电脑结束了会话 (reason=\(reason.rawValue))"))
                }
            } else {
                fail("电脑结束了会话 (reason=\(reason.rawValue))")
            }
        }
        channel.onDiagnostic = { message in
            SupportDiagnostics.shared.record("info", "ctrl", "transport=\(tag) \(message)")
        }

        assembler.onFrameAssembled = { [weak self, weak decoder, weak assembler, weak channel] data, seq, captureTsUs, isKeyframe in
            if isKeyframe { channel?.noteKeyframeAssembled() }
            self?.assembledAt.withLock { $0 = CACurrentMediaTime() }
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
            let assembled = self.assembledAt.withLock { $0 }
            let latency: Double? = assembled > 0 ? (CACurrentMediaTime() - assembled) * 1000 : nil
            self.decodeStats.withLock { stats in
                stats.frames &+= 1
                if let latency { stats.latencyMs = latency }
            }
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

    private func applyStreamConfig(
        _ config: StreamConfig,
        transport tag: String,
        requested: EMQualityMode,
        context: String
    ) {
        SupportDiagnostics.shared.record(
            "info", "ctrl",
            "time=\(Self.logTime()) transport=\(tag) event=\(context) negotiated=\(config.width)x\(config.height) fps=\(config.fps) codec=\(config.codec) bitrate=\(config.bitrateBps)"
        )
        Self.logResolutionMatch(transport: tag, negotiated: config, requested: requested, context: context)
        DispatchQueue.main.async { [weak self] in
            self?.streamConfig = config
            self?.onStreamConfigChange?(config)
        }
    }

    // MARK: - Wi-Fi reconnect

    private func handleWifiFailure(_ message: String) {
        // A stale Wi-Fi failure must never tear down a live USB session.
        guard activeTransport != .usb else { return }
        guard !userDisconnected,
              EMSettings.autoReconnect,
              lastWifiHost != nil else {
            // Terminal failure: drop the link, decoder and FPS watch so the
            // auto-quality policy cannot reconnect after we gave up.
            stopSession(sendBye: false)
            publish(.failed(message))
            return
        }
        scheduleWifiReconnect(reason: message)
    }

    private func scheduleWifiReconnect(reason: String) {
        guard let delay = reconnectPolicy.nextDelay() else {
            SupportDiagnostics.shared.record(
                "warning", "conn",
                "time=\(Self.logTime()) transport=wifi event=reconnect_exhausted attempts=\(reconnectPolicy.attempts) reason=\(reason)"
            )
            stopSession(sendBye: false)
            publish(.failed("自动重连失败（已尝试 \(reconnectPolicy.attempts) 次）：\(reason)"))
            return
        }
        let attempt = reconnectPolicy.attempts
        let maxAttempts = reconnectPolicy.maxAttempts
        SupportDiagnostics.shared.record(
            "info", "conn",
            "time=\(Self.logTime()) transport=wifi event=reconnect_scheduled attempt=\(attempt)/\(maxAttempts) delay=\(Int(delay))s reason=\(reason)"
        )
        publish(.connecting("连接断开，\(Int(delay)) 秒后重连（\(attempt)/\(maxAttempts)）…"))
        // Stop the dead link/decoder/FPS watch while waiting so nothing else
        // can start a parallel reconnect during the backoff delay.
        stopSession(sendBye: false)
        reconnectWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.userDisconnected, self.activeTransport != .usb, let host = self.lastWifiHost else { return }
            self.startWifi(host: host, port: self.lastWifiPort)
        }
        reconnectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cancelReconnect() {
        reconnectWork?.cancel()
        reconnectWork = nil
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

    // MARK: - Performance fallback / recovery

    /// Watch decoded frame rate once a session is up. Each 5 s window feeds
    /// `EMAutoQualityPolicy`; a change reconnects so the Host re-negotiates.
    private func startFPSMonitor() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.stopFPSMonitor()
            let now = CACurrentMediaTime()
            self.fpsSessionStart = now
            self.fpsSampleAt = now
            self.fpsSampleFrames = self.decodedFrames
            self.fpsSampleComplete = self.assembler?.counters.withLock { $0.framesComplete } ?? 0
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

    /// User picked resolution/fps/picture quality: pin the session so the
    /// automatic policy cannot immediately override the choice.
    func noteManualQualityChange() {
        autoPolicy.pinForSession()
        SupportDiagnostics.shared.record(
            "info", "quality",
            "time=\(Self.logTime()) event=manual_quality_pin transport=\(transportTag) quality=\(EMSettings.resolution.displayName) fps=\(EMSettings.frameRate.rawValue)"
        )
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
        let complete = assembler?.counters.withLock { $0.framesComplete } ?? 0
        let completeDelta = complete >= fpsSampleComplete ? complete - fpsSampleComplete : 0
        let receivedFPS = Double(completeDelta) / elapsed
        fpsSampleFrames = frames
        fpsSampleComplete = complete
        fpsSampleAt = now
        lastDecodedFPS = fps
        lastReceivedFPS = receivedFPS

        let tag = transportTag
        let negotiated = streamConfig.map { "\($0.width)x\($0.height)" } ?? "unknown"
        SupportDiagnostics.shared.record(
            "info", "fps",
            "time=\(Self.logTime()) transport=\(tag) quality=\(negotiatedQuality.displayName) requested=\(negotiatedQuality.detail) negotiated=\(negotiated) decoded_fps=\(String(format: "%.1f", fps)) received_fps=\(String(format: "%.1f", receivedFPS)) frames=\(delta) window=\(String(format: "%.1f", elapsed))s"
        )

        let action = autoPolicy.record(
            fps: fps,
            now: now,
            current: EMSettings.resolution,
            enabled: EMSettings.autoQuality
        )
        guard let action else { return }
        switch action {
        case .downgrade(let lower):
            applyAutoQualityChange(
                to: lower,
                event: "auto_downgrade",
                reason: "decoded_fps_below_threshold",
                fps: fps,
                now: now,
                sessionAge: now - fpsSessionStart
            )
        case .upgrade(let higher):
            applyAutoQualityChange(
                to: higher,
                event: "auto_upgrade",
                reason: "stable_recovery",
                fps: fps,
                now: now,
                sessionAge: now - fpsSessionStart
            )
        }
    }

    private func applyAutoQualityChange(
        to mode: EMQualityMode,
        event: String,
        reason: String,
        fps: Double,
        now: Double,
        sessionAge: Double
    ) {
        let tag = transportTag
        let beforeQuality = EMSettings.resolution
        let negotiated = streamConfig.map { "\($0.width)x\($0.height)" } ?? "unknown"
        EMSettings.resolution = mode
        let record = "time=\(Self.logTime()) event=\(event) transport=\(tag) reason=\(reason) measured_fps=\(String(format: "%.1f", fps)) before_quality=\(beforeQuality.displayName) before_resolution=\(negotiated) after_quality=\(mode.displayName) after_resolution=\(mode.detail) session_age=\(String(format: "%.1f", sessionAge))s"
        SupportDiagnostics.shared.record(event == "auto_upgrade" ? "info" : "warning", "quality", record)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.autoQualityEvents.append(record)
            if self.autoQualityEvents.count > 20 { self.autoQualityEvents.removeFirst(self.autoQualityEvents.count - 20) }
        }
        stopFPSMonitor()
        let message = event == "auto_upgrade"
            ? "帧率稳定，画质已恢复为 \(mode.displayName)"
            : "帧率偏低，画质已降为 \(mode.displayName)"
        if activeTransport == .wifi, let host = lastWifiHost {
            publish(.connecting("\(message)，正在重新连接…"))
            startWifi(host: host, port: lastWifiPort)
        } else if activeTransport == .usb, let link {
            finishLink(link, usb: .waiting(Self.usbPort), state: .connecting("\(message)，等待电脑重新连接…"))
        }
    }

    // MARK: - Snapshot

    /// Snapshot for the diagnostics UI (called on main).
    func performanceSnapshot() -> EMPerformanceSnapshot {
        let counters = assembler?.counters.withLock { $0 }
        let transport: String
        switch activeTransport {
        case .usb: transport = "USB"
        case .wifi: transport = "Wi-Fi"
        case .none: transport = "未连接"
        }
        let bitrate: Double? = {
            guard let bps = streamConfig?.bitrateBps, bps > 0 else { return nil }
            return Double(bps) / 1_000_000.0
        }()
        return EMPerformanceSnapshot(
            transport: transport,
            hostName: hostName,
            requestedResolution: negotiatedQuality.detail,
            negotiatedResolution: streamConfig.map { "\($0.width)×\($0.height)" },
            decodedFPS: lastDecodedFPS,
            receivedFPS: lastReceivedFPS,
            decodeLatencyMs: decodeStats.withLock { $0.latencyMs },
            framesDropped: counters?.framesDropped ?? 0,
            bitrateMbps: bitrate,
            qualityDescription: "\(EMSettings.resolution.displayName) · \(EMSettings.frameRate.rawValue)fps · \(EMSettings.pictureQuality.title)",
            autoQualityEvents: autoQualityEvents
        )
    }

    /// Text block for log export; unavailable values are marked explicitly.
    func performanceText() -> String {
        let s = performanceSnapshot()
        let latency = s.decodeLatencyMs.map { String(format: "%.1f ms (assemble→decode, includes queue)", $0) } ?? "不可用"
        let bitrate = s.bitrateMbps.map { String(format: "%.1f Mbps (Host StreamConfig)", $0) } ?? "不可用（Host 未提供）"
        return [
            "transport=\(s.transport)",
            "host=\(s.hostName ?? "不可用")",
            "requested_resolution=\(s.requestedResolution)",
            "negotiated_resolution=\(s.negotiatedResolution ?? "不可用")",
            "decoded_fps=\(String(format: "%.1f", s.decodedFPS))",
            "received_fps=\(String(format: "%.1f", s.receivedFPS))",
            "decode_latency=\(latency)",
            "frames_dropped=\(s.framesDropped) (assembler)",
            "bitrate=\(bitrate)",
            "quality=\(s.qualityDescription)",
            "auto_quality_events=\(s.autoQualityEvents.count)"
        ].joined(separator: "\n")
    }

    // MARK: - Teardown

    /// Forget per-session counters so a disconnected snapshot never shows
    /// stale values.
    private func resetSessionMetrics() {
        decodeStats.withLock { $0 = DecodeStats() }
        lastDecodedFPS = 0
        lastReceivedFPS = 0
    }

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
        hostName = nil
        activeTransport = .none
        resetSessionMetrics()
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
        hostName = nil
        activeTransport = .none
        resetSessionMetrics()
        pointerOverlay.reset()
        state = newState
        onStateChange?(newState)
        usbState = usb
        onUSBStateChange?(usb)
    }

    func disconnect(notify: Bool = true) {
        userDisconnected = true
        cancelReconnect()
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
