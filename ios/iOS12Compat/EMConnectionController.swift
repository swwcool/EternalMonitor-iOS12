import Foundation
import CoreVideo

/// Minimal iOS 12 Wi-Fi video client controller.
///
/// Wires the migrated core modules together using the existing protocol-v2
/// path only:
///
///   UDPReceiver (BSD socket) -> MediaDatagrams -> FrameAssembler -> VideoDecoder
///        |                                   \-> ControlChannel (HELLO2/heartbeat/NACK/keyframe)
///        \-> FrameSlot -> EMVideoView (Metal)
///
/// The v3 sealed transport (EternalTransportV3/PrivateConnection) is disabled
/// for the iOS 12 target; the Host still accepts this v2 client. Traffic on
/// the LAN is therefore not encrypted by v3 (same trust model as older v2
/// clients) — this is a deliberate stage-3 tradeoff.
final class EMConnectionController {
    enum State: Equatable {
        case idle
        case connecting(String)
        case connected(host: String, fps: UInt16)
        case failed(String)
    }

    /// Initial performance target: 1024x768, H.264 only, 30 fps.
    static let targetWidth: UInt16 = 1024
    static let targetHeight: UInt16 = 768
    static let preferredFPS: UInt8 = 30

    var onStateChange: ((State) -> Void)?

    let frameSlot = FrameSlot()
    let pointerOverlay = PointerOverlay()

    private(set) var state: State = .idle
    private(set) var streamConfig: StreamConfig?
    private(set) var decodedFrames: UInt64 = 0

    private var receiver: UDPReceiver?
    private var channel: ControlChannel?
    private var assembler: FrameAssembler?
    private var decoder: VideoDecoder?
    private let metrics = ReceiverMetrics()

    deinit {
        disconnect()
    }

    /// HELLO2 identity for the iOS 12 client: H.264 only (no HEVC on A7),
    /// 1024x768, 30 fps, v2 path (no v3 capability bits are sent).
    static func makeIdentity() -> ControlChannel.ClientIdentity {
        ControlChannel.ClientIdentity(
            deviceName: "iPad (iOS 12)",
            screenPxW: targetWidth,
            screenPxH: targetHeight,
            screenPtW: targetWidth,
            screenPtH: targetHeight,
            refreshHz: 60,
            decoderCaps: Hello2.capDecodeH264,
            featureCaps: Hello2.featureSupportsNack | Hello2.featureMediaSize
                | Hello2.featureChecksUpdates | Hello2.featureStandbyStatus | Hello2.featurePowerBye,
            deviceId: 0,
            preferredFPS: preferredFPS,
            authToken: Data(repeating: 0, count: 16),
            pairingCode: 0
        )
    }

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
        let assembler = FrameAssembler()
        let decoder = VideoDecoder()
        let pointer = pointerOverlay
        pointer.reset()
        receiver.assembler = assembler

        let toLink: (Data) -> Void = { [weak receiver] data in receiver?.send(data) }
        let channel = ControlChannel(queue: receiver.controlQueue, send: toLink)
        channel.pointer = pointer

        self.receiver = receiver
        self.channel = channel
        self.assembler = assembler
        self.decoder = decoder
        self.streamConfig = nil
        self.decodedFrames = 0

        receiver.onConnectionEstablished = {
            SupportDiagnostics.shared.record("info", "udp", "BSD UDP socket connected")
        }
        receiver.onListenerReady = { [weak channel] actualPort in
            SupportDiagnostics.shared.record("info", "udp", "local port \(actualPort); starting HELLO2")
            channel?.startHandshake(listenPort: actualPort, identity: Self.makeIdentity())
        }
        receiver.onControlDatagram = { [weak channel] data in
            channel?.handleControl(data)
        }
        receiver.onError = { [weak self] error in
            self?.publish(.failed(error.message))
        }

        channel.onSessionEstablished = { [weak self, weak receiver, weak assembler, weak decoder] info in
            assembler?.repairEnabled = info.hostCaps & HelloAck.hostCapNack != 0
            decoder?.setFrameSeqContiguous(info.hostCaps & HelloAck.hostCapContiguousFrameSeq != 0)
            assembler?.framePeriodUs = 1_000_000 / UInt64(max(1, info.streamConfig.fps))
            receiver?.setAcceptedSessionId(info.sessionId)
            self?.streamConfig = info.streamConfig
            SupportDiagnostics.shared.record("info", "ctrl", "session \(info.sessionId) with \(info.hostName) fps=\(info.streamConfig.fps) codec=\(info.streamConfig.codec)")
            self?.publish(.connected(host: info.hostName, fps: info.streamConfig.fps))
        }
        channel.onStreamConfig = { [weak self, weak assembler] config in
            assembler?.framePeriodUs = 1_000_000 / UInt64(max(1, config.fps))
            self?.streamConfig = config
        }
        channel.onPCNotStreaming = { [weak self] _, _ in
            self?.publish(.connecting("已找到电脑，等待它开始串流…"))
        }
        channel.onRejected = { [weak self] status in
            self?.publish(.failed("电脑拒绝连接 (status=\(status.rawValue))"))
        }
        channel.onHandshakeTimeout = { [weak self] in
            self?.publish(.failed("连接超时：没有收到电脑的 HELLO_ACK"))
        }
        channel.onBye = { [weak self] reason in
            self?.publish(.failed("电脑结束了会话 (reason=\(reason.rawValue))"))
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
        decoder.onStalled = { [weak self] in
            self?.publish(.failed("画面停滞超过 5 秒，请重新连接"))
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

        if !receiver.start(host: trimmed) {
            publish(.failed("无法启动 UDP 接收"))
        }
    }

    func disconnect(notify: Bool = true) {
        if let channel {
            channel.sendBye(.userDisconnect)
            channel.stop()
        }
        receiver?.stop()
        decoder?.shutdown()
        channel = nil
        receiver = nil
        assembler = nil
        decoder = nil
        streamConfig = nil
        pointerOverlay.reset()
        if notify {
            publish(.idle)
        }
    }

    /// Thread-safe state publication to the main queue.
    private func publish(_ newState: State) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.state = newState
            self.onStateChange?(newState)
        }
    }
}
