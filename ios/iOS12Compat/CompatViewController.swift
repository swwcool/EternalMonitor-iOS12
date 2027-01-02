import UIKit

/// Minimal iOS 12 connection screen: Bonjour discovery, manual host entry,
/// Wi-Fi connect/disconnect, USB cable entry/status, and the Metal video view
/// for the Windows extended desktop stream.
final class CompatViewController: UIViewController, UITextFieldDelegate {
    private let statusLabel = UILabel()
    private let hostField = UITextField()
    private let scanButton = UIButton(type: .system)
    private let connectButton = UIButton(type: .system)
    private let discoveredLabel = UILabel()
    private let usbStatusLabel = UILabel()
    private let usbButton = UIButton(type: .system)
    private let controller = EMConnectionController()
    private lazy var videoView = EMVideoView(frameSlot: controller.frameSlot, pointer: controller.pointerOverlay)
    private let discovery = EMHostDiscovery()

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.024, green: 0.027, blue: 0.031, alpha: 1)
        buildUI()
        wireController()
        wireDiscovery()

        let checks = EMSelfCheck.runAll()
        let passed = checks.filter { $0.passed }.count
        statusLabel.text = "就绪 · 自检 \(passed)/\(checks.count) · 目标 1024×768 H.264 30fps"

        if let saved = UserDefaults.standard.string(forKey: "ios12.lastHost"), !saved.isEmpty {
            hostField.text = saved
        }
        discovery.start()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appWillEnterForeground),
            name: UIApplication.willEnterForegroundNotification,
            object: nil
        )

        // Automation hooks: EM_AUTOCONNECT=host:port connects over Wi-Fi
        // immediately; EM_USB_AUTOCONNECT=1 starts the USB listener at launch.
        if ProcessInfo.processInfo.environment["EM_USB_AUTOCONNECT"] == "1" {
            controller.connectUSB()
        }
        if let target = ProcessInfo.processInfo.environment["EM_AUTOCONNECT"], !target.isEmpty {
            hostField.text = target
            connectTapped()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        discovery.stop()
    }

    private func buildUI() {
        statusLabel.textColor = UIColor(white: 0.92, alpha: 1)
        statusLabel.font = UIFont.systemFont(ofSize: 14, weight: .medium)
        statusLabel.numberOfLines = 2
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        hostField.textColor = UIColor(white: 0.92, alpha: 1)
        hostField.backgroundColor = UIColor(white: 0.12, alpha: 1)
        hostField.layer.cornerRadius = 6
        hostField.autocapitalizationType = .none
        hostField.autocorrectionType = .no
        hostField.keyboardType = .numbersAndPunctuation
        hostField.returnKeyType = .done
        hostField.delegate = self
        hostField.placeholder = "Windows 电脑 IP（如 192.168.1.10 或 ip:port）"
        hostField.translatesAutoresizingMaskIntoConstraints = false
        hostField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
        hostField.leftViewMode = .always

        scanButton.setTitle("扫描局域网", for: .normal)
        scanButton.setTitleColor(UIColor(red: 0.45, green: 0.75, blue: 1.0, alpha: 1), for: .normal)
        scanButton.titleLabel?.font = UIFont.systemFont(ofSize: 14, weight: .semibold)
        scanButton.addTarget(self, action: #selector(scanTapped), for: .touchUpInside)
        scanButton.translatesAutoresizingMaskIntoConstraints = false

        connectButton.setTitle("连接", for: .normal)
        connectButton.setTitleColor(UIColor(red: 0.45, green: 0.9, blue: 0.65, alpha: 1), for: .normal)
        connectButton.titleLabel?.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        connectButton.addTarget(self, action: #selector(connectTapped), for: .touchUpInside)
        connectButton.translatesAutoresizingMaskIntoConstraints = false

        discoveredLabel.textColor = UIColor(white: 0.65, alpha: 1)
        discoveredLabel.font = UIFont.systemFont(ofSize: 12)
        discoveredLabel.numberOfLines = 2
        discoveredLabel.translatesAutoresizingMaskIntoConstraints = false

        usbStatusLabel.textColor = UIColor(white: 0.78, alpha: 1)
        usbStatusLabel.font = UIFont.systemFont(ofSize: 12, weight: .medium)
        usbStatusLabel.numberOfLines = 2
        usbStatusLabel.text = "USB 未启用"
        usbStatusLabel.translatesAutoresizingMaskIntoConstraints = false

        usbButton.setTitle("USB 连接", for: .normal)
        usbButton.setTitleColor(UIColor(red: 1.0, green: 0.78, blue: 0.42, alpha: 1), for: .normal)
        usbButton.titleLabel?.font = UIFont.systemFont(ofSize: 14, weight: .semibold)
        usbButton.addTarget(self, action: #selector(usbTapped), for: .touchUpInside)
        usbButton.translatesAutoresizingMaskIntoConstraints = false

        videoView.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(statusLabel)
        view.addSubview(hostField)
        view.addSubview(scanButton)
        view.addSubview(connectButton)
        view.addSubview(discoveredLabel)
        view.addSubview(usbStatusLabel)
        view.addSubview(usbButton)
        view.addSubview(videoView)

        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            statusLabel.topAnchor.constraint(equalTo: guide.topAnchor, constant: 10),
            statusLabel.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 12),
            statusLabel.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -12),

            hostField.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 8),
            hostField.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 12),
            hostField.heightAnchor.constraint(equalToConstant: 36),

            scanButton.centerYAnchor.constraint(equalTo: hostField.centerYAnchor),
            scanButton.leadingAnchor.constraint(equalTo: hostField.trailingAnchor, constant: 8),
            scanButton.widthAnchor.constraint(equalToConstant: 88),

            connectButton.centerYAnchor.constraint(equalTo: hostField.centerYAnchor),
            connectButton.leadingAnchor.constraint(equalTo: scanButton.trailingAnchor, constant: 8),
            connectButton.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -12),
            connectButton.widthAnchor.constraint(equalToConstant: 64),

            discoveredLabel.topAnchor.constraint(equalTo: hostField.bottomAnchor, constant: 4),
            discoveredLabel.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 12),
            discoveredLabel.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -12),

            usbButton.topAnchor.constraint(equalTo: discoveredLabel.bottomAnchor, constant: 6),
            usbButton.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -12),
            usbButton.widthAnchor.constraint(equalToConstant: 96),
            usbButton.heightAnchor.constraint(equalToConstant: 32),

            usbStatusLabel.centerYAnchor.constraint(equalTo: usbButton.centerYAnchor),
            usbStatusLabel.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 12),
            usbStatusLabel.trailingAnchor.constraint(equalTo: usbButton.leadingAnchor, constant: -8),

            videoView.topAnchor.constraint(equalTo: usbButton.bottomAnchor, constant: 6),
            videoView.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            videoView.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            videoView.bottomAnchor.constraint(equalTo: guide.bottomAnchor)
        ])
    }

    private func wireController() {
        controller.onStateChange = { [weak self] state in
            guard let self else { return }
            switch state {
            case .idle:
                self.statusLabel.text = "已断开"
                self.connectButton.setTitle("连接", for: .normal)
            case .connecting(let message):
                self.statusLabel.text = message
                self.connectButton.setTitle("断开", for: .normal)
            case .connected(let host, let fps):
                self.statusLabel.text = "已连接 \(host) · H.264 · 请求 \(fps) fps"
                self.connectButton.setTitle("断开", for: .normal)
            case .failed(let message):
                self.statusLabel.text = "错误: \(message)"
                self.connectButton.setTitle("连接", for: .normal)
            }
        }
        controller.onUSBStateChange = { [weak self] state in
            guard let self else { return }
            switch state {
            case .stopped:
                self.usbStatusLabel.text = "USB 已关闭（未启用）"
                self.usbButton.setTitle("USB 连接", for: .normal)
            case .listening(let port):
                self.usbStatusLabel.text = "USB 监听中 127.0.0.1:\(port)…"
                self.usbButton.setTitle("停止 USB", for: .normal)
            case .waiting(let port):
                self.usbStatusLabel.text = "USB 监听中 127.0.0.1:\(port) · 等待电脑连接"
                self.usbButton.setTitle("停止 USB", for: .normal)
            case .connecting:
                self.usbStatusLabel.text = "USB 已接入，等待电脑握手…"
                self.usbButton.setTitle("停止 USB", for: .normal)
            case .connected(let host, let fps):
                self.usbStatusLabel.text = "USB 已连接 \(host) · H.264 · \(fps) fps"
                self.usbButton.setTitle("停止 USB", for: .normal)
            case .disconnected:
                self.usbStatusLabel.text = "USB 已断开"
                self.usbButton.setTitle(self.controller.isUSBEnabled ? "停止 USB" : "USB 连接", for: .normal)
            case .failed(let message):
                self.usbStatusLabel.text = "USB 连接失败: \(message)"
                self.usbButton.setTitle("USB 连接", for: .normal)
            }
        }
    }

    private func wireDiscovery() {
        discovery.onChange = { [weak self] hosts in
            guard let self else { return }
            guard let first = hosts.first else {
                self.discoveredLabel.text = "未发现电脑（可手动输入 IP）"
                return
            }
            let text = hosts.prefix(3).map { "\($0.name) @ \($0.address):\($0.port)" }.joined(separator: "  |  ")
            self.discoveredLabel.text = "发现: \(text)"
            if (self.hostField.text ?? "").isEmpty {
                self.hostField.text = "\(first.address):\(first.port)"
            }
        }
        discovery.onProblem = { [weak self] message in
            self?.discoveredLabel.text = message
        }
    }

    @objc private func scanTapped() {
        discovery.stop()
        discoveredLabel.text = "正在扫描局域网…"
        discovery.start()
    }

    @objc private func usbTapped() {
        if controller.isUSBEnabled {
            controller.stopUSB()
        } else {
            controller.connectUSB()
        }
    }

    @objc private func appDidEnterBackground() {
        controller.suspendUSB()
    }

    @objc private func appWillEnterForeground() {
        controller.resumeUSBListeningIfNeeded()
    }

    @objc private func connectTapped() {
        if case .idle = controller.state {
            connect()
        } else if case .failed = controller.state {
            connect()
        } else {
            controller.disconnect()
        }
    }

    private func connect() {
        view.endEditing(true)
        let raw = (hostField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            statusLabel.text = "请输入电脑 IP，或等待自动发现"
            return
        }
        UserDefaults.standard.set(raw, forKey: "ios12.lastHost")
        var host = raw
        var port: UInt16 = 9876
        if let colon = raw.lastIndex(of: ":"), let parsed = UInt16(raw[raw.index(after: colon)...]) {
            host = String(raw[..<colon])
            port = parsed
        }
        controller.connect(host: host, port: port)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        connect()
        return true
    }
}
