import XCTest
import Network
@testable import EternalMonitor12

/// Stage 4.5-A: iOS 12 USB link tests.
///
/// These run on the simulator against the real loopback listener and real
/// EMLINK framing; they do not replace iPad mini 2 device verification.
///
/// The listener port is fixed at 9877. On the simulator the first bind can
/// take several seconds and a just-cancelled listener may hold the port for a
/// moment, so listener starts are retried with a generous timeout.
final class USBLinkTests: XCTestCase {
    private var listener: USBListener?
    private var connections: [NWConnection] = []
    private var links: [FramedLink] = []
    private var controllers: [EMConnectionController] = []

    override func tearDown() {
        controllers.forEach { $0.stopUSB() }
        controllers.removeAll()
        links.forEach { $0.stop() }
        links.removeAll()
        connections.forEach { $0.cancel() }
        connections.removeAll()
        listener?.onState = nil
        listener?.onAccepted = nil
        listener?.stop()
        listener = nil
        super.tearDown()
    }

    // MARK: - Helpers

    @discardableResult
    private func track(_ connection: NWConnection) -> NWConnection {
        connections.append(connection)
        return connection
    }

    @discardableResult
    private func track(_ link: FramedLink) -> FramedLink {
        links.append(link)
        return link
    }

    @discardableResult
    private func track(_ controller: EMConnectionController) -> EMConnectionController {
        controllers.append(controller)
        return controller
    }

    /// Starts a USBListener on 9877, retrying while the simulator releases a
    /// previous listener or warms up its first bind.
    @discardableResult
    private func startListener(onAccepted: ((FramedLink) -> Void)? = nil) -> USBListener {
        let deadline = Date().addingTimeInterval(30)
        var lastError = "unknown"
        while Date() < deadline {
            let listener = USBListener(port: 9877)
            let settled = expectation(description: "listener settled")
            var listening = false
            listener.onState = { state in
                switch state {
                case .listening(let port):
                    listening = (port == 9877)
                    settled.fulfill()
                case .failed(let message):
                    lastError = message
                    settled.fulfill()
                default:
                    break
                }
            }
            listener.onAccepted = onAccepted
            listener.start()
            wait(for: [settled], timeout: 20)
            if listening {
                self.listener = listener
                return listener
            }
            listener.onState = nil
            listener.onAccepted = nil
            listener.stop()
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        XCTFail("USB listener did not bind 127.0.0.1:9877: \(lastError)")
        let fallback = USBListener(port: 9877)
        self.listener = fallback
        return fallback
    }

    private func connectLoopback() -> NWConnection {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let connection = NWConnection(host: NWEndpoint.Host("127.0.0.1"), port: NWEndpoint.Port(rawValue: 9877)!, using: params)
        let ready = expectation(description: "loopback client ready")
        connection.stateUpdateHandler = { state in
            if case .ready = state { ready.fulfill() }
        }
        connection.start(queue: DispatchQueue(label: "usb.test.client"))
        wait(for: [ready], timeout: 10)
        return track(connection)
    }

    /// Enables the controller's USB listener and waits until it is ready to
    /// accept Host dial-ins, retrying if the simulator has not released the
    /// fixed port yet.
    private func connectControllerUSBWaiting(_ controller: EMConnectionController) {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            let settled = expectation(description: "controller USB listener settled")
            var waiting = false
            controller.onUSBStateChange = { state in
                switch state {
                case .waiting(let port):
                    XCTAssertEqual(port, 9877)
                    waiting = true
                    settled.fulfill()
                case .failed:
                    settled.fulfill()
                default:
                    break
                }
            }
            controller.connectUSB()
            wait(for: [settled], timeout: 20)
            if waiting { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        XCTFail("Controller USB listener did not become ready on 9877")
    }

    private func makeUSBHello2Datagram(nonce: UInt32 = 0xA1B2_C3D4) -> (Hello2, Data) {
        let identity = EMConnectionController.makeIdentity(isUSB: true)
        let hello = Hello2(
            clientNonce: nonce,
            listenPort: 9877,
            decoderCaps: identity.decoderCaps,
            featureCaps: identity.featureCaps,
            screenPxW: identity.screenPxW,
            screenPxH: identity.screenPxH,
            screenPtW: identity.screenPtW,
            screenPtH: identity.screenPtH,
            refreshHz: identity.refreshHz,
            deviceName: identity.deviceName,
            deviceId: identity.deviceId,
            preferredFPS: identity.preferredFPS,
            authToken: identity.authToken,
            pairingCode: identity.pairingCode
        )
        let datagram = Wire.encodeControl(sessionId: 0, msgSeq: 1, message: .hello2(hello))
        return (hello, datagram)
    }

    // MARK: - 1. Listener binds the fixed loopback port 9877

    func testUSBListenerListensOn9877() {
        let listener = startListener()
        XCTAssertNotNil(listener)
        // startListener only returns after a `.listening(9877)` state.
    }

    // MARK: - 2. TCP loopback connection + 3. EMLINK preamble validation

    func testUSBListenerRejectsBadPreamble() {
        let accepted = expectation(description: "bad preamble must not be accepted")
        accepted.isInverted = true
        _ = startListener { _ in accepted.fulfill() }

        let connection = connectLoopback()
        connection.send(content: Data(repeating: 0x00, count: 8), completion: .contentProcessed { _ in })

        wait(for: [accepted], timeout: 1.5)
    }

    func testUSBListenerAcceptsValidPreambleAndStartsFramedLink() {
        let accepted = expectation(description: "valid preamble accepted")
        var acceptedLink: FramedLink?
        _ = startListener { link in
            DispatchQueue.main.async {
                acceptedLink = link
                accepted.fulfill()
            }
        }

        let connection = connectLoopback()
        connection.send(content: EMLinkFramer.preamble, completion: .contentProcessed { _ in })
        wait(for: [accepted], timeout: 10)

        guard let link = acceptedLink else {
            XCTFail("No FramedLink accepted")
            return
        }
        track(link)

        let established = expectation(description: "connection established")
        let ready = expectation(description: "listener ready on 9877")
        link.onConnectionEstablished = { established.fulfill() }
        link.onListenerReady = { port in
            XCTAssertEqual(port, 9877)
            ready.fulfill()
        }
        XCTAssertTrue(link.start(host: "USB"))
        wait(for: [established, ready], timeout: 10)
    }

    // MARK: - 4. FramedLink delivers an EMLINK-framed HELLO2

    func testFramedLinkDeliversEMLinkFramedHello2() throws {
        let accepted = expectation(description: "accepted")
        var acceptedLink: FramedLink?
        _ = startListener { link in
            DispatchQueue.main.async {
                acceptedLink = link
                accepted.fulfill()
            }
        }

        let connection = connectLoopback()

        let (_, helloDatagram) = makeUSBHello2Datagram()
        let framed = try EMLinkFramer.encode(helloDatagram)
        var payload = EMLinkFramer.preamble
        payload.append(framed)
        // Send preamble + HELLO2 before the link is started; FramedLink must
        // buffer and then deliver it once started.
        connection.send(content: payload, completion: .contentProcessed { _ in })
        wait(for: [accepted], timeout: 10)

        guard let link = acceptedLink else {
            XCTFail("No FramedLink accepted")
            return
        }
        track(link)

        let control = expectation(description: "HELLO2 control datagram delivered")
        link.onControlDatagram = { data in
            XCTAssertEqual(data, helloDatagram)
            if let (_, message) = Wire.parseControl(data), case .hello2(let hello) = message {
                XCTAssertEqual(hello.protoMin, 2)
                XCTAssertEqual(hello.protoMax, 2)
                XCTAssertEqual(hello.listenPort, 9877)
                XCTAssertEqual(hello.decoderCaps, Hello2.capDecodeH264)
                XCTAssertEqual(hello.featureCaps & Hello2.featureSupportsNack, 0)
                XCTAssertEqual(hello.featureCaps & Hello2.featureMediaSize, 0)
            } else {
                XCTFail("FramedLink delivered a non-HELLO2 datagram")
            }
            control.fulfill()
        }
        XCTAssertTrue(link.start(host: "USB"))
        wait(for: [control], timeout: 10)
    }

    // MARK: - 5. USB HELLO2 capability bits

    func testUSBHelloIdentityIsH264OnlyWithoutNackOrMediaSize() {
        let usb = EMConnectionController.makeIdentity(isUSB: true)
        XCTAssertEqual(usb.decoderCaps, Hello2.capDecodeH264)
        XCTAssertEqual(usb.decoderCaps & Hello2.capDecodeHEVC, 0)
        XCTAssertEqual(usb.decoderCaps & Hello2.capDecodeHEVC10Bit, 0)
        XCTAssertEqual(usb.featureCaps & Hello2.featureSupportsNack, 0, "USB tunnel is reliable; no NACK")
        XCTAssertEqual(usb.featureCaps & Hello2.featureMediaSize, 0, "USB tunnel needs no media-size negotiation")
        XCTAssertNotEqual(usb.featureCaps & Hello2.featureChecksUpdates, 0)
        XCTAssertNotEqual(usb.featureCaps & Hello2.featureStandbyStatus, 0)
        XCTAssertNotEqual(usb.featureCaps & Hello2.featurePowerBye, 0)
        XCTAssertEqual(usb.featureCaps & Hello2.featureWantsInput, 0)
        XCTAssertEqual(usb.featureCaps & Hello2.featureWantsAudio, 0)
        XCTAssertEqual(usb.screenPxW, 1024)
        XCTAssertEqual(usb.screenPxH, 768)
        XCTAssertEqual(usb.preferredFPS, 30)
        XCTAssertEqual(usb.authToken, Data(repeating: 0, count: 16))
        XCTAssertEqual(usb.pairingCode, 0)
    }

    func testWiFiHelloIdentityStillAdvertisesNackAndMediaSize() {
        let wifi = EMConnectionController.makeIdentity()
        XCTAssertNotEqual(wifi.featureCaps & Hello2.featureSupportsNack, 0)
        XCTAssertNotEqual(wifi.featureCaps & Hello2.featureMediaSize, 0)
        XCTAssertEqual(wifi.decoderCaps, Hello2.capDecodeH264)
        XCTAssertEqual(wifi.preferredFPS, 30)
    }

    // MARK: - 6. EMLINK split / coalesced framing

    func testEMLinkFramerHandlesSplitAndCoalescedFrames() throws {
        let first = Data((0..<10).map { UInt8($0) })
        let second = Data(repeating: 0xAB, count: EMLinkFramer.maximumLength)

        var stream = EMLinkFramer.preamble
        stream.append(try EMLinkFramer.encode(first))
        stream.append(try EMLinkFramer.encode(second))

        // One byte at a time: preamble, lengths and payloads all split.
        var byteByByte = EMLinkFramer(expectsPreamble: true)
        var packets: [Data] = []
        for byte in stream {
            packets += try byteByByte.append(Data([byte]))
        }
        XCTAssertTrue(byteByByte.preambleReceived)
        XCTAssertEqual(packets, [first, second])

        // Everything coalesced in a single TCP read.
        var coalesced = EMLinkFramer(expectsPreamble: true)
        XCTAssertEqual(try coalesced.append(stream), [first, second])

        // Preamble split across two reads, then a frame in the same read.
        var splitPreamble = EMLinkFramer(expectsPreamble: true)
        XCTAssertEqual(try splitPreamble.append(Data(EMLinkFramer.preamble.prefix(4))), [])
        XCTAssertFalse(splitPreamble.preambleReceived)
        var tail = Data(EMLinkFramer.preamble.suffix(4))
        tail.append(try EMLinkFramer.encode(first))
        XCTAssertEqual(try splitPreamble.append(tail), [first])
        XCTAssertTrue(splitPreamble.preambleReceived)
    }

    func testEMLinkFramerRejectsOversizedAndInvalidLength() {
        var framer = EMLinkFramer(expectsPreamble: false)
        // Length 0 is invalid (valid range is 1...maximumLength).
        XCTAssertThrowsError(try framer.append(Data([0x00, 0x00])))
        var tooLarge = EMLinkFramer(expectsPreamble: false)
        let big = EMLinkFramer.maximumLength + 1
        XCTAssertThrowsError(try tooLarge.append(Data([UInt8(big & 0xFF), UInt8(big >> 8)])))
    }

    // MARK: - Controller USB lifecycle

    func testControllerUSBListenerStartsAndStops() {
        let controller = track(EMConnectionController())
        connectControllerUSBWaiting(controller)
        XCTAssertTrue(controller.isUSBEnabled)

        let stopped = expectation(description: "USB stopped")
        controller.onUSBStateChange = { state in
            if state == .stopped { stopped.fulfill() }
        }
        controller.stopUSB()
        wait(for: [stopped], timeout: 10)
        XCTAssertFalse(controller.isUSBEnabled)
    }

    func testControllerAcceptsUSBLinkAndSendsEMLinkFramedHello2() throws {
        let controller = track(EMConnectionController())
        connectControllerUSBWaiting(controller)

        let connecting = expectation(description: "USB connecting")
        controller.onUSBStateChange = { state in
            if state == .connecting { connecting.fulfill() }
            if case .failed(let message) = state { XCTFail("USB link failed: \(message)") }
        }

        let connection = connectLoopback()

        var framer = EMLinkFramer(expectsPreamble: false)
        let received = expectation(description: "HELLO2 frame received from controller")

        func receiveMore() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, complete, error in
                if let data, !data.isEmpty {
                    if let packets = try? framer.append(data) {
                        for packet in packets {
                            if let (_, message) = Wire.parseControl(packet), case .hello2(let hello) = message {
                                XCTAssertEqual(hello.listenPort, 9877)
                                XCTAssertEqual(hello.decoderCaps, Hello2.capDecodeH264)
                                XCTAssertEqual(hello.featureCaps & Hello2.featureSupportsNack, 0)
                                XCTAssertEqual(hello.featureCaps & Hello2.featureMediaSize, 0)
                                received.fulfill()
                                return
                            }
                        }
                    }
                    receiveMore()
                } else if error == nil && !complete {
                    receiveMore()
                }
            }
        }
        receiveMore()
        connection.send(content: EMLinkFramer.preamble, completion: .contentProcessed { _ in })

        wait(for: [connecting, received], timeout: 10)
        XCTAssertEqual(controller.activeTransport, .usb)
        XCTAssertNotEqual(controller.usbState, .stopped)
    }
}
