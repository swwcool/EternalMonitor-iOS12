import UIKit

/// iOS 12 connection screen plus immersive full-screen video mode.
///
/// Layout: the video view always fills the whole window behind everything.
/// A dark setup panel (Wi-Fi discovery/connect, USB entry/status, quality
/// selector) covers it until a session is connected. On connection the app
/// enters immersive mode: setup panel and status bar are hidden, the video
/// fills the screen, and a tap reveals a control bar that auto-hides after
/// 3 seconds. Hiding UI never stops the controller, USBListener or UDPReceiver.
final class CompatViewController: UIViewController, UITextFieldDelegate {
    // Setup panel controls (kept intact; only hidden while immersive).
    private let setupPanel = UIView()
    private let statusLabel = UILabel()
    private let hostField = UITextField()
    private let scanButton = UIButton(type: .system)
    private let connectButton = UIButton(type: .system)
    private let discoveredLabel = UILabel()
    private let usbStatusLabel = UILabel()
    private let usbButton = UIButton(type: .system)
    private let qualityTitleLabel = UILabel()
    private let qualityControl = UISegmentedControl(items: EMQualityMode.allCases.map { $0.title as Any })
    private let qualityHintLabel = UILabel()
    private let fullscreenButton = UIButton(type: .system)
    private let logButton = UIButton(type: .system)

    // Immersive overlay control bar.
    private let overlayBar = UIView()
    private let overlayTransportLabel = UILabel()
    private let overlayDetailLabel = UILabel()
    private let overlayExitButton = UIButton(type: .system)
    private let overlayLogButton = UIButton(type: .system)
    private let overlayDisconnectButton = UIButton(type: .system)

    private let controller = EMConnectionController()
    private lazy var videoView = EMVideoView(frameSlot: controller.frameSlot, pointer: controller.pointerOverlay)
    private let discovery = EMHostDiscovery()

    private var isImmersive = false
    /// The user pressed "退出全屏" for this session; do not auto re-enter
    /// until they ask for full screen again or reconnect.
    private var userExitedFullscreen = false
    private var overlayHideWork: DispatchWorkItem?

    deinit {
        overlayHideWork?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Status bar / home indicator

    override var prefersStatusBarHidden: Bool { isImmersive }
    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .fade }
    override var prefersHomeIndicatorAutoHidden: Bool { isImmersive }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.024, green: 0.027, blue: 0.031, alpha: 1)
        buildUI()
        wireController()
        wireDiscovery()

        let checks = EMSelfCheck.runAll()
        let passed = checks.filter { $0.passed }.count
        statusLabel.text = "就绪 · 自检 \(passed)/\(checks.count) · H.264 · 30fps · 画质 \(EMQualityMode.current.displayName)"

        if let saved = UserDefaults.standard.string(forKey: "ios12.lastHost"), !saved.isEmpty {
            hostField.text = saved
        }
        syncQualitySelection()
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

    // MARK: - UI construction

    private func buildUI() {
        videoView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(videoView)
        NSLayoutConstraint.activate([
            videoView.topAnchor.constraint(equalTo: view.topAnchor),
            videoView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            videoView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            videoView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        let tap = UITapGestureRecognizer(target: self, action: #selector(videoTapped))
        tap.cancelsTouchesInView = false
        videoView.addGestureRecognizer(tap)

        buildSetupPanel()
        buildOverlayBar()
    }

    private func buildSetupPanel() {
        setupPanel.backgroundColor = UIColor(red: 0.024, green: 0.027, blue: 0.031, alpha: 1)
        setupPanel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(setupPanel)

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

        qualityTitleLabel.text = "画质"
        qualityTitleLabel.textColor = UIColor(white: 0.78, alpha: 1)
        qualityTitleLabel.font = UIFont.systemFont(ofSize: 13, weight: .medium)
        qualityTitleLabel.translatesAutoresizingMaskIntoConstraints = false

        qualityControl.selectedSegmentIndex = 0
        qualityControl.tintColor = UIColor(red: 0.45, green: 0.75, blue: 1.0, alpha: 1)
        qualityControl.addTarget(self, action: #selector(qualityChanged), for: .valueChanged)
        qualityControl.translatesAutoresizingMaskIntoConstraints = false

        qualityHintLabel.textColor = UIColor(white: 0.62, alpha: 1)
        qualityHintLabel.font = UIFont.systemFont(ofSize: 11)
        qualityHintLabel.numberOfLines = 2
        qualityHintLabel.translatesAutoresizingMaskIntoConstraints = false

        fullscreenButton.setTitle("全屏显示", for: .normal)
        fullscreenButton.setTitleColor(UIColor(red: 0.45, green: 0.9, blue: 0.65, alpha: 1), for: .normal)
        fullscreenButton.titleLabel?.font = UIFont.systemFont(ofSize: 14, weight: .semibold)
        fullscreenButton.addTarget(self, action: #selector(fullscreenTapped), for: .touchUpInside)
        fullscreenButton.isHidden = true
        fullscreenButton.translatesAutoresizingMaskIntoConstraints = false

        logButton.setTitle("诊断日志", for: .normal)
        logButton.setTitleColor(UIColor(white: 0.75, alpha: 1), for: .normal)
        logButton.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        logButton.addTarget(self, action: #selector(logTapped), for: .touchUpInside)
        logButton.translatesAutoresizingMaskIntoConstraints = false

        [statusLabel, hostField, scanButton, connectButton, discoveredLabel,
         usbStatusLabel, usbButton, qualityTitleLabel, qualityControl,
         qualityHintLabel, fullscreenButton, logButton].forEach { setupPanel.addSubview($0) }

        let guide = setupPanel.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            setupPanel.topAnchor.constraint(equalTo: view.topAnchor),
            setupPanel.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            setupPanel.trailingAnchor.constraint(equalTo: view.trailingAnchor),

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

            qualityTitleLabel.topAnchor.constraint(equalTo: usbButton.bottomAnchor, constant: 10),
            qualityTitleLabel.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 12),

            qualityControl.centerYAnchor.constraint(equalTo: qualityTitleLabel.centerYAnchor),
            qualityControl.leadingAnchor.constraint(equalTo: qualityTitleLabel.trailingAnchor, constant: 8),
            qualityControl.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -12),

            qualityHintLabel.topAnchor.constraint(equalTo: qualityControl.bottomAnchor, constant: 6),
            qualityHintLabel.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 12),
            qualityHintLabel.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -12),

            fullscreenButton.topAnchor.constraint(equalTo: qualityHintLabel.bottomAnchor, constant: 6),
            fullscreenButton.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -12),
            fullscreenButton.heightAnchor.constraint(equalToConstant: 32),

            logButton.centerYAnchor.constraint(equalTo: fullscreenButton.centerYAnchor),
            logButton.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 12),
            logButton.heightAnchor.constraint(equalToConstant: 32),

            setupPanel.bottomAnchor.constraint(equalTo: fullscreenButton.bottomAnchor, constant: 10)
        ])
    }

    private func buildOverlayBar() {
        overlayBar.backgroundColor = UIColor(white: 0.04, alpha: 0.84)
        overlayBar.layer.cornerRadius = 10
        overlayBar.layer.borderWidth = 1
        overlayBar.layer.borderColor = UIColor(white: 1, alpha: 0.12).cgColor
        overlayBar.isHidden = true
        overlayBar.alpha = 0
        overlayBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(overlayBar)

        overlayTransportLabel.textColor = UIColor(white: 0.95, alpha: 1)
        overlayTransportLabel.font = UIFont.systemFont(ofSize: 15, weight: .semibold)

        overlayDetailLabel.textColor = UIColor(white: 0.78, alpha: 1)
        overlayDetailLabel.font = UIFont.systemFont(ofSize: 12)
        overlayDetailLabel.numberOfLines = 2
        overlayTransportLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        overlayDetailLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        overlayExitButton.setTitle("退出全屏", for: .normal)
        overlayExitButton.setTitleColor(UIColor(red: 0.45, green: 0.75, blue: 1.0, alpha: 1), for: .normal)
        overlayExitButton.titleLabel?.font = UIFont.systemFont(ofSize: 14, weight: .semibold)
        overlayExitButton.addTarget(self, action: #selector(overlayExitTapped), for: .touchUpInside)

        overlayLogButton.setTitle("日志", for: .normal)
        overlayLogButton.setTitleColor(UIColor(white: 0.78, alpha: 1), for: .normal)
        overlayLogButton.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        overlayLogButton.addTarget(self, action: #selector(overlayLogTapped), for: .touchUpInside)

        overlayDisconnectButton.setTitle("断开连接", for: .normal)
        overlayDisconnectButton.setTitleColor(UIColor(red: 1.0, green: 0.45, blue: 0.42, alpha: 1), for: .normal)
        overlayDisconnectButton.titleLabel?.font = UIFont.systemFont(ofSize: 14, weight: .semibold)
        overlayDisconnectButton.addTarget(self, action: #selector(overlayDisconnectTapped), for: .touchUpInside)

        let row1 = UIStackView(arrangedSubviews: [overlayTransportLabel, overlayLogButton, overlayExitButton])
        row1.axis = .horizontal
        row1.alignment = .center
        row1.spacing = 10

        let row2 = UIStackView(arrangedSubviews: [overlayDetailLabel, overlayDisconnectButton])
        row2.axis = .horizontal
        row2.alignment = .center
        row2.spacing = 10

        let stack = UIStackView(arrangedSubviews: [row1, row2])
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        overlayBar.addSubview(stack)

        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            overlayBar.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
            overlayBar.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 12),
            overlayBar.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -12),

            stack.topAnchor.constraint(equalTo: overlayBar.topAnchor, constant: 10),
            stack.leadingAnchor.constraint(equalTo: overlayBar.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: overlayBar.trailingAnchor, constant: -12),
            stack.bottomAnchor.constraint(equalTo: overlayBar.bottomAnchor, constant: -10)
        ])
    }

    // MARK: - Wiring

    private func wireController() {
        controller.onStateChange = { [weak self] state in
            guard let self else { return }
            switch state {
            case .idle:
                self.statusLabel.text = "已断开"
                self.connectButton.setTitle("连接", for: .normal)
                self.userExitedFullscreen = false
                self.leaveImmersive(showSetup: true)
                self.fullscreenButton.isHidden = true
            case .connecting(let message):
                self.statusLabel.text = message
                self.connectButton.setTitle("断开", for: .normal)
                if self.isImmersive {
                    self.leaveImmersive(showSetup: true)
                }
                self.fullscreenButton.isHidden = true
            case .connected(let host, let fps):
                if let config = self.controller.streamConfig {
                    self.statusLabel.text = "已连接 \(host) · Host 协商 \(config.width)×\(config.height) · H.264 · \(fps) fps"
                } else {
                    self.statusLabel.text = "已连接 \(host) · 等待 Host 协商分辨率 · H.264 · \(fps) fps"
                }
                self.connectButton.setTitle("断开", for: .normal)
                if self.userExitedFullscreen {
                    self.fullscreenButton.isHidden = false
                } else {
                    self.enterImmersiveIfNeeded()
                }
                if self.isImmersive {
                    self.updateOverlayText()
                }
            case .failed(let message):
                self.statusLabel.text = "错误: \(message)"
                self.connectButton.setTitle("连接", for: .normal)
                self.userExitedFullscreen = false
                self.leaveImmersive(showSetup: true)
                self.fullscreenButton.isHidden = true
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
            if self.isImmersive {
                self.updateOverlayText()
            }
        }
        controller.onStreamConfigChange = { [weak self] config in
            guard let self else { return }
            if case .connected(let host, let fps) = self.controller.state {
                self.statusLabel.text = "已连接 \(host) · Host 协商 \(config.width)×\(config.height) · H.264 · \(fps) fps"
            }
            if self.isImmersive {
                self.updateOverlayText()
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

    // MARK: - Immersive full-screen mode

    private func enterImmersiveIfNeeded() {
        guard controller.activeTransport != .none, !isImmersive, !userExitedFullscreen else { return }
        isImmersive = true
        setupPanel.isHidden = true
        overlayBar.isHidden = true
        overlayBar.alpha = 0
        overlayHideWork?.cancel()
        overlayHideWork = nil
        fullscreenButton.isHidden = true
        UIApplication.shared.isIdleTimerDisabled = true
        setNeedsStatusBarAppearanceUpdate()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
        SupportDiagnostics.shared.record("info", "ui", "entered immersive fullscreen")
    }

    private func leaveImmersive(showSetup: Bool) {
        overlayHideWork?.cancel()
        overlayHideWork = nil
        let wasImmersive = isImmersive
        isImmersive = false
        overlayBar.isHidden = true
        overlayBar.alpha = 0
        UIApplication.shared.isIdleTimerDisabled = false
        if showSetup {
            setupPanel.isHidden = false
        }
        setNeedsStatusBarAppearanceUpdate()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
        if wasImmersive {
            SupportDiagnostics.shared.record("info", "ui", "left immersive fullscreen")
        }
    }

    @objc private func videoTapped() {
        guard isImmersive else { return }
        showOverlayTemporarily()
    }

    private func showOverlayTemporarily() {
        guard isImmersive else { return }
        updateOverlayText()
        overlayBar.isHidden = false
        overlayBar.alpha = 1
        view.bringSubviewToFront(overlayBar)
        scheduleOverlayHide()
    }

    /// Control bar hides after 3 seconds without interaction.
    private func scheduleOverlayHide() {
        overlayHideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isImmersive else { return }
            UIView.animate(withDuration: 0.2, animations: {
                self.overlayBar.alpha = 0
            }, completion: { _ in
                if self.isImmersive && self.overlayBar.alpha == 0 {
                    self.overlayBar.isHidden = true
                }
            })
        }
        overlayHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: work)
    }

    private func updateOverlayText() {
        switch controller.activeTransport {
        case .usb: overlayTransportLabel.text = "USB 有线连接"
        case .wifi: overlayTransportLabel.text = "Wi-Fi 无线连接"
        case .none: overlayTransportLabel.text = "未连接"
        }
        var parts: [String] = []
        switch controller.state {
        case .connected(let host, let fps):
            parts.append(host)
            if let config = controller.streamConfig {
                parts.append("Host 协商 \(config.width)×\(config.height)")
            } else {
                parts.append("等待 Host 协商分辨率")
            }
            parts.append("\(fps) fps")
            parts.append("H.264")
        case .connecting(let message):
            parts.append(message)
        case .idle:
            parts.append("已断开")
        case .failed(let message):
            parts.append(message)
        }
        overlayDetailLabel.text = parts.joined(separator: " · ")
    }

    @objc private func logTapped() {
        presentLogViewer()
    }

    @objc private func overlayLogTapped() {
        presentLogViewer()
        scheduleOverlayHide()
    }

    private func presentLogViewer() {
        let nav = UINavigationController(rootViewController: EMLogViewController())
        present(nav, animated: true)
    }

    @objc private func overlayExitTapped() {
        // Leave fullscreen but keep the session alive; the setup panel shows
        // "全屏显示" to return.
        userExitedFullscreen = true
        leaveImmersive(showSetup: true)
        fullscreenButton.isHidden = false
    }

    @objc private func overlayDisconnectTapped() {
        controller.disconnect()
    }

    @objc private func fullscreenTapped() {
        guard controller.activeTransport != .none else { return }
        userExitedFullscreen = false
        enterImmersiveIfNeeded()
    }

    // MARK: - Quality selection

    private func syncQualitySelection() {
        if let index = EMQualityMode.allCases.firstIndex(of: EMQualityMode.current) {
            qualityControl.selectedSegmentIndex = index
        }
        updateQualityHint(connected: controller.activeTransport != .none)
    }

    private func updateQualityHint(connected: Bool) {
        let mode = EMQualityMode.current
        var text = "当前画质 \(mode.displayName) · 30fps"
        if mode == .native {
            text += " · 原生为实验项，A7 硬解可能不支持"
        }
        if connected {
            text += " · 下次连接生效"
        }
        qualityHintLabel.text = text
    }

    @objc private func qualityChanged() {
        let modes = EMQualityMode.allCases
        let index = qualityControl.selectedSegmentIndex
        guard index >= 0, index < modes.count else { return }
        EMQualityMode.current = modes[index]
        updateQualityHint(connected: controller.activeTransport != .none)
        SupportDiagnostics.shared.record("info", "ui", "quality selected \(modes[index].displayName)")
    }

    // MARK: - Actions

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
        if isImmersive {
            setNeedsStatusBarAppearanceUpdate()
            setNeedsUpdateOfHomeIndicatorAutoHidden()
            overlayBar.isHidden = true
            overlayBar.alpha = 0
        }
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
