import UIKit

/// Navigation controller that follows the top view controller's supported
/// orientations (landscape-only settings in 4.7).
final class EMNavController: UINavigationController {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        topViewController?.supportedInterfaceOrientations ?? EMSettings.orientation.mask
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
}

/// Real-time performance monitor + diagnostics log export.
///
/// Shows only real values from the running session; unavailable values are
/// explicitly labelled "不可用". No data is invented.
final class EMDiagnosticsViewController: UIViewController {
    private let controller: EMConnectionController
    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    private var timer: Timer?

    private var valueLabels: [String: UILabel] = [:]
    private let autoEventsLabel = UILabel()

    init(controller: EMConnectionController) {
        self.controller = controller
        super.init(nibName: nil, bundle: nil)
        title = "诊断"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        timer?.invalidate()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.024, green: 0.027, blue: 0.031, alpha: 1)
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "关闭", style: .plain, target: self, action: #selector(closeTapped))

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 8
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
            stack.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -20),
            stack.widthAnchor.constraint(equalTo: scrollView.widthAnchor, constant: -40)
        ])

        let keys: [(String, String)] = [
            ("transport", "连接方式"),
            ("host", "Host 名称"),
            ("requested", "请求分辨率"),
            ("negotiated", "实际协商分辨率"),
            ("decodedFps", "解码 FPS"),
            ("receivedFps", "接收 FPS"),
            ("decodeLatency", "解码耗时（含排队）"),
            ("dropped", "丢帧数量（组帧）"),
            ("bitrate", "当前码率"),
            ("quality", "当前画质")
        ]
        for (key, title) in keys {
            stack.addArrangedSubview(makeRow(key: key, title: title))
        }

        autoEventsLabel.textColor = UIColor(white: 0.72, alpha: 1)
        autoEventsLabel.font = UIFont.systemFont(ofSize: 12)
        autoEventsLabel.numberOfLines = 0
        autoEventsLabel.text = "自动降级/恢复记录：无"
        stack.addArrangedSubview(autoEventsLabel)

        let buttonRow = UIStackView()
        buttonRow.axis = .horizontal
        buttonRow.spacing = 16
        buttonRow.distribution = .fillEqually
        buttonRow.addArrangedSubview(makeButton("查看诊断日志", action: #selector(logsTapped)))
        buttonRow.addArrangedSubview(makeButton("导出 TXT 日志", action: #selector(exportTapped)))
        stack.addArrangedSubview(buttonRow)

        let version = UILabel()
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        version.text = "版本 \(short) (\(build)) · iOS \(UIDevice.current.systemVersion) · \(UIDevice.current.model)"
        version.textColor = UIColor(white: 0.55, alpha: 1)
        version.font = UIFont.systemFont(ofSize: 12)
        version.numberOfLines = 0
        stack.addArrangedSubview(version)

        startRefreshTimer()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        startRefreshTimer()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        timer?.invalidate()
        timer = nil
    }

    /// Starts the 1 s refresh if needed; restarts it after returning from the
    /// log viewer (viewWillDisappear stopped it).
    private func startRefreshTimer() {
        refresh()
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { EMSettings.orientation.mask }

    private func makeRow(key: String, title: String) -> UIView {
        let name = UILabel()
        name.text = title
        name.textColor = UIColor(white: 0.65, alpha: 1)
        name.font = UIFont.systemFont(ofSize: 13)
        name.widthAnchor.constraint(equalToConstant: 180).isActive = true

        let value = UILabel()
        value.textColor = UIColor(white: 0.94, alpha: 1)
        value.font = UIFont.systemFont(ofSize: 14, weight: .medium)
        value.numberOfLines = 0
        valueLabels[key] = value

        let row = UIStackView(arrangedSubviews: [name, value])
        row.axis = .horizontal
        row.alignment = .top
        row.spacing = 12
        return row
    }

    private func makeButton(_ title: String, action: Selector) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.setTitleColor(UIColor(red: 0.45, green: 0.9, blue: 0.65, alpha: 1), for: .normal)
        button.titleLabel?.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        button.heightAnchor.constraint(equalToConstant: 38).isActive = true
        button.addTarget(self, action: action, for: .touchUpInside)
        return button
    }

    private func refresh() {
        let s = controller.performanceSnapshot()
        valueLabels["transport"]?.text = s.transport
        valueLabels["host"]?.text = s.hostName ?? "不可用"
        valueLabels["requested"]?.text = s.requestedResolution
        valueLabels["negotiated"]?.text = s.negotiatedResolution ?? "不可用（尚未协商）"
        valueLabels["decodedFps"]?.text = s.decodedFPS > 0 ? String(format: "%.1f", s.decodedFPS) : "不可用（尚无样本）"
        valueLabels["receivedFps"]?.text = s.receivedFPS > 0 ? String(format: "%.1f", s.receivedFPS) : "不可用（尚无样本）"
        valueLabels["decodeLatency"]?.text = s.decodeLatencyMs.map { String(format: "%.1f ms（组帧→解码，含排队）", $0) } ?? "不可用"
        valueLabels["dropped"]?.text = "\(s.framesDropped)"
        valueLabels["bitrate"]?.text = s.bitrateMbps.map { String(format: "%.1f Mbps（Host StreamConfig）", $0) } ?? "不可用（Host 未提供）"
        valueLabels["quality"]?.text = s.qualityDescription
        if s.autoQualityEvents.isEmpty {
            autoEventsLabel.text = "自动降级/恢复记录：无"
        } else {
            autoEventsLabel.text = "自动降级/恢复记录：\n" + s.autoQualityEvents.suffix(5).joined(separator: "\n")
        }
    }

    @objc private func logsTapped() {
        present(EMNavController(rootViewController: EMLogViewController()), animated: true)
    }

    @objc private func exportTapped() {
        let logs = SupportDiagnostics.shared.recentText(limit: 500)
        guard let url = EMLogExporter.writeTemporaryFile(logs: logs, performance: controller.performanceText()) else {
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

    @objc private func closeTapped() {
        dismiss(animated: true)
    }
}
