import UIKit

/// Minimal iOS 12 host screen: proves the target launches on iOS 12 and shows
/// the result of each compatibility component self-check.
final class CompatViewController: UIViewController {
    private let textView = UITextView()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.024, green: 0.027, blue: 0.031, alpha: 1)

        textView.frame = view.bounds
        textView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        textView.backgroundColor = .clear
        textView.textColor = UIColor(white: 0.92, alpha: 1)
        textView.font = UIFont(name: "Menlo", size: 13) ?? UIFont.systemFont(ofSize: 13)
        textView.isEditable = false
        textView.alwaysBounceVertical = true
        textView.textContainerInset = UIEdgeInsets(top: 48, left: 16, bottom: 32, right: 16)
        view.addSubview(textView)

        textView.text = Self.report()
    }

    private static func report() -> String {
        let device = UIDevice.current
        var lines: [String] = []
        lines.append("EternalMonitor iOS 12 Compatibility Target")
        lines.append("Device: \(device.model)  iOS \(device.systemVersion)")
        lines.append("Bundle: \(Bundle.main.bundleIdentifier ?? "-")")
        lines.append("")

        let results = EMSelfCheck.runAll()
        let passed = results.filter { $0.passed }.count
        lines.append("Self-checks: \(passed)/\(results.count) passed")
        lines.append("")
        for result in results {
            lines.append("[\(result.passed ? "PASS" : "FAIL")] \(result.name)")
            lines.append("       \(result.detail)")
        }
        return lines.joined(separator: "\n")
    }
}
