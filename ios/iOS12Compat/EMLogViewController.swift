import UIKit

/// In-app diagnostics viewer for real-device testing.
///
/// Shows the SupportDiagnostics ring buffer (timestamped), including quality
/// mode, requested/negotiated resolution, decoded fps samples and automatic
/// downgrade events. Read-only; refreshed on demand.
final class EMLogViewController: UIViewController {
    private let textView = UITextView()

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { EMSettings.orientation.mask }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "诊断日志"
        view.backgroundColor = UIColor(red: 0.024, green: 0.027, blue: 0.031, alpha: 1)
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "关闭", style: .plain, target: self, action: #selector(closeTapped))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "刷新", style: .plain, target: self, action: #selector(refresh))

        textView.isEditable = false
        textView.isSelectable = true
        textView.backgroundColor = UIColor(red: 0.05, green: 0.055, blue: 0.06, alpha: 1)
        textView.textColor = UIColor(white: 0.9, alpha: 1)
        textView.font = UIFont(name: "Menlo", size: 10) ?? UIFont.systemFont(ofSize: 10)
        textView.textContainerInset = UIEdgeInsets(top: 8, left: 6, bottom: 8, right: 6)
        textView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(textView)

        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: guide.topAnchor),
            textView.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: guide.bottomAnchor)
        ])
        refresh()
    }

    @objc private func refresh() {
        textView.text = SupportDiagnostics.shared.recentText(limit: 500)
        if textView.text.count > 0 {
            textView.scrollRangeToVisible(NSRange(location: textView.text.count - 1, length: 1))
        }
    }

    @objc private func closeTapped() {
        dismiss(animated: true)
    }
}
