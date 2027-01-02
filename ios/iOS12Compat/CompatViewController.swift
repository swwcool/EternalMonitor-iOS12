import UIKit

/// EternalMonitor 4.7 main screen + immersive landscape full-screen mode.
///
/// The video view always fills the window behind everything. A compact setup
/// card (Wi-Fi entry, USB entry, last host, quality summary, settings and
/// diagnostics entries) covers it until a session connects. On connection the
/// app enters landscape immersive mode: setup card and status bar hide, the
/// video fills the screen, and a tap shows the floating control bar (transport,
/// Host, Host-negotiated resolution, fps, brightness slider, log, exit
/// fullscreen, disconnect) which auto-hides after the configured delay.
/// Hiding UI never stops the controller, USBListener or UDPReceiver.
final class CompatViewController: UIViewController, UITextFieldDelegate {
    // Setup card.
    private let setupPanel = UIView()
    private let panelStack = UIStackView()
    private let titleLabel = UILabel()
    private let statusLabel = UILabel()
    private let lastHostLabel = UILabel()
    private let lastHostButton = UIButton(type: .system)
    private let hostField = UITextField()
    private let scanButton = UIButton(type: .system)
    private let connectButton = UIButton(type: .system)
    private let discoveredLabel = UILabel()
    private let usbStatusLabel = UILabel()
    private let usbButton = UIButton(type: .system)
    private let qualitySummaryLabel = UILabel()
    private let settingsButton = UIButton(type: .system)
    private let diagnosticsButton = UIButton(type: .system)
    private let logButton = UIButton(type: .system)
    private let fullscreenButton = UIButton(type: .system)

    // Floating control bar (immersive).
    private let overlayBar = UIView()
    private let overlayTransportLabel = UILabel()
    private let overlayDetailLabel = UILabel()
    private let overlayLogButton = UIButton(type: .system)
    private let overlayExitButton = UIButton(type: .system)
    private let overlayDisconnectButton = UIButton(type: .system)
    private let brightnessTitleLabel = UILabel()
    private let brightnessSlider = UISlider()

    // Optional performance HUD.
    private let hudContainer = UIView()
    private let hudLabel = UILabel()

    private let controller = EMConnectionController()
    private lazy var videoView = EMVideoView(frameSlot: controller.frameSlot, pointer: controller.pointerOverlay)
    private let discovery = EMHostDiscovery()
    private let brightness = EMBrightnessController()

    private var isImmersive = false
    /// The user pressed "退出全屏" for this session; do not auto re-enter
    /// until they ask for full screen again or reconnect.
    private var userExitedFullscreen = false
    private var overlayHideWork: DispatchWorkItem?
    private var hudTimer: Timer?
    private var appliedOrientation: EMScreenOrientation?
    private var lastAppliedResolution = EMSettings.resolution
    private var lastAppliedFPS = EMSettings.frameRate
    private var lastAppliedPicture = EMSettings.pictureQuality
    private var didAutoConnect = false
    /// Unit tests run inside the app (TEST_HOST); auto-listen/auto-connect
    /// must not bind port 9877 or dial hosts during tests.
    private let isRunningTests: Bool = {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }()

    deinit {
        overlayHideWork?.cancel()
        hudTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Status bar / orientation

    override var prefersStatusBarHidden: Bool { isImmersive }
    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .fade }
    override var prefersHomeIndicatorAutoHidden: Bool { isImmersive }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { EMSettings.orientation.mask }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation {
        EMSettings.orientation.interfaceOrientation
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.024, green: 0.027, blue: 0.031, alpha: 1)
        buildUI()
        wireController()
        wireDiscovery()
        applySettings(initial: true)
        applyOrientationIfNeeded(force: true)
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

        // Automation hooks (kept from earlier stages).
        if ProcessInfo.processInfo.environment["EM_USB_AUTOCONNECT"] == "1" {
            controller.connectUSB()
        }
        if let target = ProcessInfo.processInfo.environment["EM_AUTOCONNECT"], !target.isEmpty {
            hostField.text = target
            connect()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // Restart Bonjour discovery after returning from the settings, log or
        // diagnostics screens (viewWillDisappear stopped it).
        discovery.start()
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
        buildHUD()
    }

    private func makeRow(_ views: [UIView]) -> UIStackView {
        let row = UIStackView(arrangedSubviews: views)
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        return row
    }

    private func styleActionButton(_ button: UIButton, _ title: String, color: UIColor) {
        button.setTitle(title, for: .normal)
        button.setTitleColor(color, for: .normal)
        button.titleLabel?.font = UIFont.systemFont(ofSize: 14, weight: .semibold)
    }

    private func buildSetupPanel() {
        setupPanel.backgroundColor = UIColor(red: 0.045, green: 0.05, blue: 0.058, alpha: 0.97)
        setupPanel.layer.cornerRadius = 14
        setupPanel.layer.borderWidth = 1
        setupPanel.layer.borderColor = UIColor(white: 1, alpha: 0.1).cgColor
        setupPanel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(setupPanel)

        panelStack.axis = .vertical
        panelStack.spacing = 8
        panelStack.alignment = .fill
        panelStack.translatesAutoresizingMaskIntoConstraints = false
        setupPanel.addSubview(panelStack)

        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            setupPanel.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
            setupPanel.topAnchor.constraint(greaterThanOrEqualTo: guide.topAnchor, constant: 12),
            setupPanel.centerYAnchor.constraint(equalTo: guide.centerYAnchor),
            setupPanel.widthAnchor.constraint(lessThanOrEqualToConstant: 700),
            setupPanel.leadingAnchor.constraint(greaterThanOrEqualTo: guide.leadingAnchor, constant: 16),
            setupPanel.trailingAnchor.constraint(lessThanOrEqualTo: guide.trailingAnchor, constant: -16),
            setupPanel.bottomAnchor.constraint(lessThanOrEqualTo: guide.bottomAnchor, constant: -12),

            panelStack.topAnchor.constraint(equalTo: setupPanel.topAnchor, constant: 14),
            panelStack.leadingAnchor.constraint(equalTo: setupPanel.leadingAnchor, constant: 14),
            panelStack.trailingAnchor.constraint(equalTo: setupPanel.trailingAnchor, constant: -14),
            panelStack.bottomAnchor.constraint(equalTo: setupPanel.bottomAnchor, constant: -14)
        ])
        let preferredWidth = setupPanel.widthAnchor.constraint(equalTo: guide.widthAnchor, multiplier: 0.86)
        preferredWidth.priority = UILayoutPriority(500)
        preferredWidth.isActive = true

        titleLabel.text = "EternalMonitor · iPad 副屏"
        titleLabel.textColor = UIColor(white: 0.96, alpha: 1)
        titleLabel.font = UIFont.systemFont(ofSize: 17, weight: .bold)

        statusLabel.textColor = UIColor(white: 0.86, alpha: 1)
        statusLabel.font = UIFont.systemFont(ofSize: 13, weight: .medium)
        statusLabel.numberOfLines = 2

        lastHostLabel.textColor = UIColor(white: 0.68, alpha: 1)
        lastHostLabel.font = UIFont.systemFont(ofSize: 12)
        lastHostLabel.numberOfLines = 1
        lastHostLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        styleActionButton(lastHostButton, "连接上次", color: UIColor(red: 0.45, green: 0.75, blue: 1.0, alpha: 1))
        lastHostButton.addTarget(self, action: #selector(lastHostTapped), for: .touchUpInside)
        lastHostButton.setContentHuggingPriority(.required, for: .horizontal)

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
        hostField.heightAnchor.constraint(equalToConstant: 36).isActive = true
        hostField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
        hostField.leftViewMode = .always

        styleActionButton(scanButton, "扫描局域网", color: UIColor(red: 0.45, green: 0.75, blue: 1.0, alpha: 1))
        scanButton.addTarget(self, action: #selector(scanTapped), for: .touchUpInside)
        scanButton.widthAnchor.constraint(equalToConstant: 84).isActive = true
        scanButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        styleActionButton(connectButton, "连接", color: UIColor(red: 0.45, green: 0.9, blue: 0.65, alpha: 1))
        connectButton.titleLabel?.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        connectButton.addTarget(self, action: #selector(connectTapped), for: .touchUpInside)
        connectButton.widthAnchor.constraint(equalToConstant: 60).isActive = true
        connectButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        discoveredLabel.textColor = UIColor(white: 0.62, alpha: 1)
        discoveredLabel.font = UIFont.systemFont(ofSize: 12)
        discoveredLabel.numberOfLines = 2

        usbStatusLabel.textColor = UIColor(white: 0.8, alpha: 1)
        usbStatusLabel.font = UIFont.systemFont(ofSize: 12, weight: .medium)
        usbStatusLabel.numberOfLines = 2
        usbStatusLabel.text = "USB 未启用"
        usbStatusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        styleActionButton(usbButton, "USB 连接", color: UIColor(red: 1.0, green: 0.78, blue: 0.42, alpha: 1))
        usbButton.addTarget(self, action: #selector(usbTapped), for: .touchUpInside)
        usbButton.widthAnchor.constraint(equalToConstant: 92).isActive = true
        usbButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        qualitySummaryLabel.textColor = UIColor(white: 0.78, alpha: 1)
        qualitySummaryLabel.font = UIFont.systemFont(ofSize: 12)
        qualitySummaryLabel.numberOfLines = 2

        styleActionButton(settingsButton, "设置", color: UIColor(white: 0.88, alpha: 1))
        settingsButton.addTarget(self, action: #selector(settingsTapped), for: .touchUpInside)
        settingsButton.heightAnchor.constraint(equalToConstant: 34).isActive = true
        styleActionButton(diagnosticsButton, "诊断", color: UIColor(white: 0.88, alpha: 1))
        diagnosticsButton.addTarget(self, action: #selector(diagnosticsTapped), for: .touchUpInside)
        diagnosticsButton.heightAnchor.constraint(equalToConstant: 34).isActive = true
        styleActionButton(logButton, "日志", color: UIColor(white: 0.78, alpha: 1))
        logButton.addTarget(self, action: #selector(logTapped), for: .touchUpInside)
        logButton.heightAnchor.constraint(equalToConstant: 34).isActive = true
        styleActionButton(fullscreenButton, "全屏显示", color: UIColor(red: 0.45, green: 0.9, blue: 0.65, alpha: 1))
        fullscreenButton.addTarget(self, action: #selector(fullscreenTapped), for: .touchUpInside)
        fullscreenButton.isHidden = true
        fullscreenButton.heightAnchor.constraint(equalToConstant: 34).isActive = true

        let actionsRow = makeRow([settingsButton, diagnosticsButton, logButton, UIView(), fullscreenButton])

        panelStack.addArrangedSubview(titleLabel)
        panelStack.addArrangedSubview(statusLabel)
        panelStack.addArrangedSubview(makeRow([lastHostLabel, lastHostButton]))
        panelStack.addArrangedSubview(makeRow([hostField, scanButton, connectButton]))
        panelStack.addArrangedSubview(discoveredLabel)
        panelStack.addArrangedSubview(makeRow([usbStatusLabel, usbButton]))
        panelStack.addArrangedSubview(qualitySummaryLabel)
        panelStack.addArrangedSubview(actionsRow)
    }

    private func buildOverlayBar() {
        overlayBar.backgroundColor = UIColor(white: 0.04, alpha: 0.86)
        overlayBar.layer.cornerRadius = 10
        overlayBar.layer.borderWidth = 1
        overlayBar.layer.borderColor = UIColor(white: 1, alpha: 0.12).cgColor
        overlayBar.isHidden = true
        overlayBar.alpha = 0
        overlayBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(overlayBar)

        overlayTransportLabel.textColor = UIColor(white: 0.95, alpha: 1)
        overlayTransportLabel.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        overlayTransportLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        overlayDetailLabel.textColor = UIColor(white: 0.78, alpha: 1)
        overlayDetailLabel.font = UIFont.systemFont(ofSize: 12)
        overlayDetailLabel.numberOfLines = 2
        overlayDetailLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        styleActionButton(overlayExitButton, "退出全屏", color: UIColor(red: 0.45, green: 0.75, blue: 1.0, alpha: 1))
        overlayExitButton.addTarget(self, action: #selector(overlayExitTapped), for: .touchUpInside)
        styleActionButton(overlayLogButton, "日志", color: UIColor(white: 0.78, alpha: 1))
        overlayLogButton.addTarget(self, action: #selector(overlayLogTapped), for: .touchUpInside)
        styleActionButton(overlayDisconnectButton, "断开连接", color: UIColor(red: 1.0, green: 0.45, blue: 0.42, alpha: 1))
        overlayDisconnectButton.addTarget(self, action: #selector(overlayDisconnectTapped), for: .touchUpInside)

        brightnessTitleLabel.text = "亮度"
        brightnessTitleLabel.textColor = UIColor(white: 0.78, alpha: 1)
        brightnessTitleLabel.font = UIFont.systemFont(ofSize: 12)
        brightnessTitleLabel.widthAnchor.constraint(equalToConstant: 36).isActive = true
        brightnessSlider.minimumValue = 0
        brightnessSlider.maximumValue = 1
        brightnessSlider.addTarget(self, action: #selector(brightnessChanged), for: .valueChanged)

        let row1 = makeRow([overlayTransportLabel, overlayLogButton, overlayExitButton])
        let row2 = makeRow([overlayDetailLabel, overlayDisconnectButton])
        let row3 = makeRow([brightnessTitleLabel, brightnessSlider])

        let stack = UIStackView(arrangedSubviews: [row1, row2, row3])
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

    private func buildHUD() {
        hudContainer.backgroundColor = UIColor(white: 0.03, alpha: 0.72)
        hudContainer.layer.cornerRadius = 8
        hudContainer.isHidden = true
        hudContainer.isUserInteractionEnabled = false
        hudContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hudContainer)

        hudLabel.textColor = UIColor(white: 0.9, alpha: 1)
        hudLabel.font = UIFont(name: "Menlo", size: 11) ?? UIFont.systemFont(ofSize: 11)
        hudLabel.numberOfLines = 0
        hudLabel.translatesAutoresizingMaskIntoConstraints = false
        hudContainer.addSubview(hudLabel)

        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            hudContainer.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 12),
            hudContainer.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -12),
            hudLabel.topAnchor.constraint(equalTo: hudContainer.topAnchor, constant: 6),
            hudLabel.bottomAnchor.constraint(equalTo: hudContainer.bottomAnchor, constant: -6),
            hudLabel.leadingAnchor.constraint(equalTo: hudContainer.leadingAnchor, constant: 8),
            hudLabel.trailingAnchor.constraint(equalTo: hudContainer.trailingAnchor, constant: -8)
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
                self.brightness.restoreOnDisconnect()
                self.applyIdleTimer()
            case .connecting(let message):
                self.statusLabel.text = message
                self.connectButton.setTitle("断开", for: .normal)
                if self.isImmersive {
                    self.leaveImmersive(showSetup: true)
                }
                self.fullscreenButton.isHidden = true
                self.applyIdleTimer()
            case .connected(let host, let fps):
                self.statusLabel.text = self.connectedStatusText(host: host, fps: fps)
                self.connectButton.setTitle("断开", for: .normal)
                self.brightness.beginSession()
                self.brightnessSlider.value = Float(UIScreen.main.brightness)
                if EMSettings.autoFullscreen, !self.userExitedFullscreen {
                    self.enterImmersiveIfNeeded()
                } else {
                    self.fullscreenButton.isHidden = false
                }
                self.applyIdleTimer()
                if self.isImmersive {
                    self.updateOverlayText()
                }
            case .failed(let message):
                self.statusLabel.text = "错误: \(message)"
                self.connectButton.setTitle("连接", for: .normal)
                self.userExitedFullscreen = false
                self.leaveImmersive(showSetup: true)
                self.fullscreenButton.isHidden = true
                self.brightness.restoreOnDisconnect()
                self.applyIdleTimer()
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
                self.statusLabel.text = self.connectedStatusText(host: host, fps: fps)
            }
            if self.isImmersive {
                self.updateOverlayText()
            }
            self.updateHUD()
        }
    }

    private func connectedStatusText(host: String, fps: UInt16) -> String {
        if let config = controller.streamConfig {
            return "已连接 \(host) · Host 协商 \(config.width)×\(config.height) · H.264 · \(fps) fps"
        }
        return "已连接 \(host) · 等待 Host 协商分辨率 · H.264 · \(fps) fps"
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

    // MARK: - Settings application

    private func applySettings(initial: Bool = false) {
        let resolution = EMSettings.resolution
        let fps = EMSettings.frameRate
        let picture = EMSettings.pictureQuality
        let qualityChanged = resolution != lastAppliedResolution || fps != lastAppliedFPS || picture != lastAppliedPicture
        lastAppliedResolution = resolution
        lastAppliedFPS = fps
        lastAppliedPicture = picture

        videoView.pictureFit = EMSettings.fitMode.pictureFit
        videoView.sharpenAmount = picture.sharpen
        updateQualitySummary()
        updateLastHostLabel()
        applyOrientationIfNeeded(force: initial)
        applyIdleTimer()
        updateHUDVisibility()
        if !initial, qualityChanged, controller.activeTransport != .none {
            controller.noteManualQualityChange()
        }

        guard !isRunningTests else { return }

        // USB auto listen: start at launch/foreground when enabled; stop only
        // when idle (never tear down an active USB session from here).
        if EMSettings.usbAutoListen {
            if !controller.isUSBEnabled {
                controller.connectUSB()
            }
        } else if controller.isUSBEnabled, controller.activeTransport != .usb {
            controller.stopUSB()
        }

        // Optional Wi-Fi auto connect (once per launch).
        if !didAutoConnect, EMSettings.wifiAutoConnect, let last = EMSettings.lastHost, !last.isUSB {
            didAutoConnect = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                // USB listening alone must not block Wi-Fi auto-connect: the
                // listener is idle until the Host dials in. Only skip when a
                // session (USB or Wi-Fi) is already active.
                guard let self, self.controller.activeTransport == .none else { return }
                self.hostField.text = "\(last.host):\(last.port)"
                self.connect()
            }
        } else if EMSettings.wifiAutoConnect {
            didAutoConnect = true
        }
    }

    private func updateQualitySummary() {
        let resolution = EMSettings.resolution
        var text = "当前画质 \(resolution.displayName) · \(EMSettings.frameRate.rawValue)fps · \(EMSettings.pictureQuality.title) · \(EMSettings.fitMode.title)"
        if resolution == .native {
            text += " · 原生为实验项"
        }
        if controller.activeTransport != .none {
            text += " · 下次连接生效"
        }
        qualitySummaryLabel.text = text
    }

    private func updateLastHostLabel() {
        if let last = EMSettings.lastHost {
            let name = last.name.isEmpty ? "未知电脑" : last.name
            let where_ = last.isUSB ? "USB" : "\(last.host):\(last.port)"
            lastHostLabel.text = "上次连接：\(name) · \(where_)"
            lastHostButton.isHidden = false
        } else {
            lastHostLabel.text = "上次连接：无"
            lastHostButton.isHidden = true
        }
    }

    private func applyOrientationIfNeeded(force: Bool) {
        let wanted = EMSettings.orientation
        guard force || appliedOrientation != wanted else { return }
        appliedOrientation = wanted
        if #available(iOS 16.0, *) {
            setNeedsUpdateOfSupportedInterfaceOrientations()
        } else {
            UIDevice.current.setValue(NSNumber(value: wanted.interfaceOrientation.rawValue), forKey: "orientation")
            UIViewController.attemptRotationToDeviceOrientation()
        }
    }

    private func applyIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = controller.activeTransport != .none && EMSettings.keepAwake
    }

    // MARK: - Immersive full-screen mode

    private func enterImmersiveIfNeeded(force: Bool = false) {
        guard controller.activeTransport != .none, !isImmersive else { return }
        if !force, userExitedFullscreen || !EMSettings.autoFullscreen { return }
        isImmersive = true
        setupPanel.isHidden = true
        overlayBar.isHidden = true
        overlayBar.alpha = 0
        overlayHideWork?.cancel()
        overlayHideWork = nil
        fullscreenButton.isHidden = true
        applyIdleTimer()
        setNeedsStatusBarAppearanceUpdate()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
        updateHUDVisibility()
        SupportDiagnostics.shared.record("info", "ui", "entered immersive fullscreen")
    }

    private func leaveImmersive(showSetup: Bool) {
        overlayHideWork?.cancel()
        overlayHideWork = nil
        let wasImmersive = isImmersive
        isImmersive = false
        overlayBar.isHidden = true
        overlayBar.alpha = 0
        updateHUDVisibility()
        if showSetup {
            setupPanel.isHidden = false
            fullscreenButton.isHidden = controller.activeTransport == .none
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
        brightnessSlider.value = Float(UIScreen.main.brightness)
        overlayBar.isHidden = false
        overlayBar.alpha = 1
        view.bringSubviewToFront(overlayBar)
        scheduleOverlayHide()
    }

    /// Control bar hides after the configured delay without interaction.
    private func scheduleOverlayHide() {
        overlayHideWork?.cancel()
        let delay = EMSettings.overlayHideSeconds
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
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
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

    // MARK: - HUD

    private func updateHUDVisibility() {
        let show = isImmersive && EMSettings.showPerformanceHUD
        hudContainer.isHidden = !show
        if show {
            updateHUD()
            if hudTimer == nil {
                hudTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                    self?.updateHUD()
                }
            }
        } else {
            hudTimer?.invalidate()
            hudTimer = nil
        }
    }

    private func updateHUD() {
        guard !hudContainer.isHidden else { return }
        let s = controller.performanceSnapshot()
        let res = s.negotiatedResolution ?? "未协商"
        let bitrate = s.bitrateMbps.map { String(format: "%.1fM", $0) } ?? "码率不可用"
        let latency = s.decodeLatencyMs.map { String(format: "%.0fms", $0) } ?? "延迟不可用"
        hudLabel.text = "\(s.transport) · \(s.hostName ?? "-") · \(res)\n解码 \(String(format: "%.1f", s.decodedFPS))fps · 接收 \(String(format: "%.1f", s.receivedFPS))fps · \(latency)\n\(bitrate) · 丢帧 \(s.framesDropped) · \(s.qualityDescription)"
    }

    // MARK: - Actions

    @objc private func logTapped() {
        presentLogViewer()
    }

    @objc private func overlayLogTapped() {
        presentLogViewer()
        scheduleOverlayHide()
    }

    private func presentLogViewer() {
        present(EMNavController(rootViewController: EMLogViewController()), animated: true)
    }

    @objc private func settingsTapped() {
        let settings = EMSettingsViewController()
        settings.onSettingsChanged = { [weak self] in
            self?.applySettings()
        }
        settings.performanceTextProvider = { [weak self] in
            self?.controller.performanceText() ?? ""
        }
        settings.brightnessValueProvider = { UIScreen.main.brightness }
        settings.brightnessSetter = { [weak self] value in
            self?.brightness.setSessionBrightness(value)
        }
        let nav = EMNavController(rootViewController: settings)
        nav.modalPresentationStyle = .fullScreen
        present(nav, animated: true)
    }

    @objc private func diagnosticsTapped() {
        let diagnostics = EMDiagnosticsViewController(controller: controller)
        let nav = EMNavController(rootViewController: diagnostics)
        nav.modalPresentationStyle = .fullScreen
        present(nav, animated: true)
    }

    @objc private func overlayExitTapped() {
        // Leave fullscreen but keep the session alive; the setup card shows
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
        enterImmersiveIfNeeded(force: true)
    }

    @objc private func brightnessChanged() {
        brightness.setSessionBrightness(CGFloat(brightnessSlider.value))
        scheduleOverlayHide()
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

    @objc private func lastHostTapped() {
        guard let last = EMSettings.lastHost else { return }
        if last.isUSB {
            controller.connectUSB()
        } else {
            hostField.text = "\(last.host):\(last.port)"
            connect()
        }
    }

    @objc private func appDidEnterBackground() {
        controller.suspendUSB()
        brightness.restoreOnBackground()
        if isImmersive {
            overlayBar.isHidden = true
            overlayBar.alpha = 0
        }
    }

    @objc private func appWillEnterForeground() {
        controller.resumeUSBListeningIfNeeded()
        if controller.activeTransport != .none {
            brightness.reapplyOnForeground()
        }
        if isImmersive {
            setNeedsStatusBarAppearanceUpdate()
            setNeedsUpdateOfHomeIndicatorAutoHidden()
            overlayBar.isHidden = true
            overlayBar.alpha = 0
            updateHUDVisibility()
            updateOverlayText()
        }
        applyIdleTimer()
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
