import UIKit

/// Independent settings screen (landscape, iOS 12 UIKit only).
///
/// Every control writes straight to `EMSettings` (UserDefaults) and calls
/// `onSettingsChanged` so the main screen can apply display settings live;
/// connection settings take effect on the next connection.
final class EMSettingsViewController: UIViewController {
    var onSettingsChanged: (() -> Void)?
    var performanceTextProvider: (() -> String)?
    var brightnessValueProvider: (() -> CGFloat)?
    var brightnessSetter: ((CGFloat) -> Void)?

    private let scrollView = UIScrollView()
    private let stack = UIStackView()

    private let resolutionControl = UISegmentedControl(items: EMQualityMode.allCases.map { "\($0.title) \($0.detail)" as Any })
    private let fpsControl = UISegmentedControl(items: EMFrameRate.allCases.map { $0.title as Any })
    private let pictureControl = UISegmentedControl(items: EMPictureQuality.allCases.map { $0.title as Any })
    private let fitControl = UISegmentedControl(items: EMFitMode.allCases.map { $0.title as Any })
    private let orientationControl = UISegmentedControl(items: EMScreenOrientation.allCases.map { $0.title as Any })
    private let brightnessSlider = UISlider()
    private let usbAutoSwitch = UISwitch()
    private let wifiAutoSwitch = UISwitch()
    private let rememberSwitch = UISwitch()
    private let reconnectSwitch = UISwitch()
    private let priorityControl = UISegmentedControl(items: EMTransportPreference.allCases.map { $0.title as Any })
    private let autoQualitySwitch = UISwitch()
    private let keepAwakeSwitch = UISwitch()
    private let overlayHideControl = UISegmentedControl(items: EMSettings.overlayHideOptions.map { "\(Int($0)) 秒" as Any })
    private let autoFullscreenSwitch = UISwitch()
    private let hudSwitch = UISwitch()
    private let lastHostLabel = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "设置"
        view.backgroundColor = UIColor(red: 0.024, green: 0.027, blue: 0.031, alpha: 1)
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "完成", style: .done, target: self, action: #selector(doneTapped))

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 18
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        scrollView.addSubview(stack)

        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: guide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: guide.bottomAnchor),

            stack.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: -24),
            stack.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -24),
            stack.widthAnchor.constraint(equalTo: scrollView.widthAnchor, constant: -48)
        ])

        buildDisplaySection()
        buildConnectionSection()
        buildSystemSection()
        buildDiagnosticsSection()
        syncFromSettings()
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { EMSettings.orientation.mask }
    override var prefersStatusBarHidden: Bool { false }

    // MARK: - Building helpers

    private func makeSectionHeader(_ title: String) -> UILabel {
        let label = UILabel()
        label.text = title
        label.textColor = UIColor(red: 0.45, green: 0.75, blue: 1.0, alpha: 1)
        label.font = UIFont.systemFont(ofSize: 15, weight: .bold)
        return label
    }

    private func makeRow(_ title: String, _ control: UIView) -> UIView {
        let label = UILabel()
        label.text = title
        label.textColor = UIColor(white: 0.9, alpha: 1)
        label.font = UIFont.systemFont(ofSize: 14)
        label.numberOfLines = 0
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [label, control])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        return row
    }

    private func makeButtonRow(_ title: String, action: Selector) -> UIView {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.setTitleColor(UIColor(red: 0.45, green: 0.9, blue: 0.65, alpha: 1), for: .normal)
        button.titleLabel?.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        button.contentHorizontalAlignment = .left
        button.addTarget(self, action: action, for: .touchUpInside)
        button.heightAnchor.constraint(equalToConstant: 34).isActive = true
        return button
    }

    private func makeDivider() -> UIView {
        let line = UIView()
        line.backgroundColor = UIColor(white: 1, alpha: 0.08)
        line.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return line
    }

    private func configureControl(_ control: UISegmentedControl, action: Selector) {
        control.addTarget(self, action: action, for: .valueChanged)
        control.setContentHuggingPriority(.required, for: .horizontal)
    }

    // MARK: - Sections

    private func buildDisplaySection() {
        stack.addArrangedSubview(makeSectionHeader("显示"))
        configureControl(resolutionControl, action: #selector(resolutionChanged))
        stack.addArrangedSubview(makeRow("分辨率", resolutionControl))
        configureControl(fpsControl, action: #selector(fpsChanged))
        stack.addArrangedSubview(makeRow("帧率", fpsControl))
        configureControl(pictureControl, action: #selector(pictureChanged))
        stack.addArrangedSubview(makeRow("画质（边缘锐化）", pictureControl))
        configureControl(fitControl, action: #selector(fitChanged))
        stack.addArrangedSubview(makeRow("显示比例", fitControl))
        configureControl(orientationControl, action: #selector(orientationChanged))
        stack.addArrangedSubview(makeRow("屏幕方向", orientationControl))

        brightnessSlider.minimumValue = 0
        brightnessSlider.maximumValue = 1
        brightnessSlider.addTarget(self, action: #selector(brightnessChanged), for: .valueChanged)
        brightnessSlider.widthAnchor.constraint(equalToConstant: 260).isActive = true
        stack.addArrangedSubview(makeRow("屏幕亮度", brightnessSlider))
        stack.addArrangedSubview(makeDivider())
    }

    private func buildConnectionSection() {
        stack.addArrangedSubview(makeSectionHeader("连接"))
        usbAutoSwitch.addTarget(self, action: #selector(switchChanged), for: .valueChanged)
        stack.addArrangedSubview(makeRow("USB 自动监听", usbAutoSwitch))
        wifiAutoSwitch.addTarget(self, action: #selector(switchChanged), for: .valueChanged)
        stack.addArrangedSubview(makeRow("Wi-Fi 自动连接", wifiAutoSwitch))
        rememberSwitch.addTarget(self, action: #selector(switchChanged), for: .valueChanged)
        stack.addArrangedSubview(makeRow("记住上次 Host", rememberSwitch))
        reconnectSwitch.addTarget(self, action: #selector(switchChanged), for: .valueChanged)
        stack.addArrangedSubview(makeRow("断线自动重连", reconnectSwitch))
        configureControl(priorityControl, action: #selector(priorityChanged))
        stack.addArrangedSubview(makeRow("USB / Wi-Fi 优先级", priorityControl))
        autoQualitySwitch.addTarget(self, action: #selector(switchChanged), for: .valueChanged)
        stack.addArrangedSubview(makeRow("自动画质管理（低帧率降级/稳定恢复）", autoQualitySwitch))

        lastHostLabel.textColor = UIColor(white: 0.65, alpha: 1)
        lastHostLabel.font = UIFont.systemFont(ofSize: 12)
        lastHostLabel.numberOfLines = 2
        stack.addArrangedSubview(lastHostLabel)
        stack.addArrangedSubview(makeButtonRow("清除上次连接记录", action: #selector(clearLastHostTapped)))
        stack.addArrangedSubview(makeDivider())
    }

    private func buildSystemSection() {
        stack.addArrangedSubview(makeSectionHeader("系统"))
        keepAwakeSwitch.addTarget(self, action: #selector(switchChanged), for: .valueChanged)
        stack.addArrangedSubview(makeRow("连接时防止息屏", keepAwakeSwitch))
        configureControl(overlayHideControl, action: #selector(overlayHideChanged))
        stack.addArrangedSubview(makeRow("控制栏自动隐藏时间", overlayHideControl))
        autoFullscreenSwitch.addTarget(self, action: #selector(switchChanged), for: .valueChanged)
        stack.addArrangedSubview(makeRow("启动自动进入全屏", autoFullscreenSwitch))
        stack.addArrangedSubview(makeDivider())
    }

    private func buildDiagnosticsSection() {
        stack.addArrangedSubview(makeSectionHeader("诊断"))
        hudSwitch.addTarget(self, action: #selector(switchChanged), for: .valueChanged)
        stack.addArrangedSubview(makeRow("实时性能数据（全屏 HUD）", hudSwitch))
        stack.addArrangedSubview(makeButtonRow("查看诊断日志", action: #selector(viewLogsTapped)))
        stack.addArrangedSubview(makeButtonRow("导出诊断日志（TXT 分享）", action: #selector(exportLogsTapped)))

        let version = UILabel()
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        version.text = "EternalMonitor12 \(short) (\(build)) · iOS \(UIDevice.current.systemVersion) · \(UIDevice.current.model)"
        version.textColor = UIColor(white: 0.6, alpha: 1)
        version.font = UIFont.systemFont(ofSize: 12)
        version.numberOfLines = 0
        stack.addArrangedSubview(version)
    }

    // MARK: - Sync

    private func syncFromSettings() {
        if let i = EMQualityMode.allCases.firstIndex(of: EMSettings.resolution) {
            resolutionControl.selectedSegmentIndex = i
        }
        if let i = EMFrameRate.allCases.firstIndex(of: EMSettings.frameRate) {
            fpsControl.selectedSegmentIndex = i
        }
        if let i = EMPictureQuality.allCases.firstIndex(of: EMSettings.pictureQuality) {
            pictureControl.selectedSegmentIndex = i
        }
        if let i = EMFitMode.allCases.firstIndex(of: EMSettings.fitMode) {
            fitControl.selectedSegmentIndex = i
        }
        if let i = EMScreenOrientation.allCases.firstIndex(of: EMSettings.orientation) {
            orientationControl.selectedSegmentIndex = i
        }
        brightnessSlider.value = Float(brightnessValueProvider?() ?? UIScreen.main.brightness)
        usbAutoSwitch.isOn = EMSettings.usbAutoListen
        wifiAutoSwitch.isOn = EMSettings.wifiAutoConnect
        rememberSwitch.isOn = EMSettings.rememberLastHost
        reconnectSwitch.isOn = EMSettings.autoReconnect
        if let i = EMTransportPreference.allCases.firstIndex(of: EMSettings.transportPreference) {
            priorityControl.selectedSegmentIndex = i
        }
        autoQualitySwitch.isOn = EMSettings.autoQuality
        keepAwakeSwitch.isOn = EMSettings.keepAwake
        if let i = EMSettings.overlayHideOptions.firstIndex(of: EMSettings.overlayHideSeconds) {
            overlayHideControl.selectedSegmentIndex = i
        }
        autoFullscreenSwitch.isOn = EMSettings.autoFullscreen
        hudSwitch.isOn = EMSettings.showPerformanceHUD
        updateLastHostLabel()
    }

    private func updateLastHostLabel() {
        if let last = EMSettings.lastHost {
            let name = last.name.isEmpty ? "未知电脑" : last.name
            let where_ = last.isUSB ? "USB" : "\(last.host):\(last.port)"
            lastHostLabel.text = "上次连接：\(name) · \(where_)"
        } else {
            lastHostLabel.text = "上次连接：无"
        }
    }

    // MARK: - Actions

    @objc private func resolutionChanged() {
        let i = resolutionControl.selectedSegmentIndex
        guard i >= 0, i < EMQualityMode.allCases.count else { return }
        EMSettings.resolution = EMQualityMode.allCases[i]
        notifyChanged()
    }

    @objc private func fpsChanged() {
        let i = fpsControl.selectedSegmentIndex
        guard i >= 0, i < EMFrameRate.allCases.count else { return }
        EMSettings.frameRate = EMFrameRate.allCases[i]
        notifyChanged()
    }

    @objc private func pictureChanged() {
        let i = pictureControl.selectedSegmentIndex
        guard i >= 0, i < EMPictureQuality.allCases.count else { return }
        EMSettings.pictureQuality = EMPictureQuality.allCases[i]
        notifyChanged()
    }

    @objc private func fitChanged() {
        let i = fitControl.selectedSegmentIndex
        guard i >= 0, i < EMFitMode.allCases.count else { return }
        EMSettings.fitMode = EMFitMode.allCases[i]
        notifyChanged()
    }

    @objc private func orientationChanged() {
        let i = orientationControl.selectedSegmentIndex
        guard i >= 0, i < EMScreenOrientation.allCases.count else { return }
        EMSettings.orientation = EMScreenOrientation.allCases[i]
        notifyChanged()
    }

    @objc private func brightnessChanged() {
        brightnessSetter?(CGFloat(brightnessSlider.value))
    }

    @objc private func priorityChanged() {
        let i = priorityControl.selectedSegmentIndex
        guard i >= 0, i < EMTransportPreference.allCases.count else { return }
        EMSettings.transportPreference = EMTransportPreference.allCases[i]
        notifyChanged()
    }

    @objc private func overlayHideChanged() {
        let i = overlayHideControl.selectedSegmentIndex
        guard i >= 0, i < EMSettings.overlayHideOptions.count else { return }
        EMSettings.overlayHideSeconds = EMSettings.overlayHideOptions[i]
        notifyChanged()
    }

    @objc private func switchChanged() {
        EMSettings.usbAutoListen = usbAutoSwitch.isOn
        EMSettings.wifiAutoConnect = wifiAutoSwitch.isOn
        EMSettings.rememberLastHost = rememberSwitch.isOn
        EMSettings.autoReconnect = reconnectSwitch.isOn
        EMSettings.autoQuality = autoQualitySwitch.isOn
        EMSettings.keepAwake = keepAwakeSwitch.isOn
        EMSettings.autoFullscreen = autoFullscreenSwitch.isOn
        EMSettings.showPerformanceHUD = hudSwitch.isOn
        notifyChanged()
    }

    @objc private func clearLastHostTapped() {
        EMSettings.clearLastHost()
        updateLastHostLabel()
        notifyChanged()
    }

    private func notifyChanged() {
        onSettingsChanged?()
    }

    @objc private func viewLogsTapped() {
        present(EMNavController(rootViewController: EMLogViewController()), animated: true)
    }

    @objc private func exportLogsTapped() {
        let logs = SupportDiagnostics.shared.recentText(limit: 500)
        guard let url = EMLogExporter.writeTemporaryFile(logs: logs, performance: performanceTextProvider?()) else {
            let alert = UIAlertController(title: "导出失败", message: "无法写入日志文件", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default))
            present(alert, animated: true)
            return
        }
        let share = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        share.popoverPresentationController?.sourceView = view
        share.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        present(share, animated: true)
    }

    @objc private func doneTapped() {
        onSettingsChanged?()
        dismiss(animated: true)
    }
}
