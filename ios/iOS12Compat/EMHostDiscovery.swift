import Foundation

/// A Windows PC found through Bonjour on the local network.
struct EMDiscoveredHost: Equatable {
    let name: String
    let address: String
    let port: UInt16
}

/// iOS 12-compatible Bonjour discovery for `_eternaldisplay._udp.`.
///
/// The original NetworkScanner.swift is a SwiftUI ObservableObject driven by
/// @MainActor + Task.sleep and also resolves PC names/versions; it remains in
/// the repo for the iOS 17 target. This class performs the same Bonjour browse
/// and IPv4 resolution with NetServiceBrowser + NetService callbacks on the
/// main queue, without Swift Concurrency.
final class EMHostDiscovery: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    /// Called on the main queue whenever the list changes.
    var onChange: (([EMDiscoveredHost]) -> Void)?
    var onProblem: ((String) -> Void)?

    private let browser = NetServiceBrowser()
    private var resolving: [String: NetService] = [:]
    private var hosts: [String: EMDiscoveredHost] = [:]
    private var started = false

    override init() {
        super.init()
        browser.delegate = self
    }

    func start() {
        guard !started else { return }
        started = true
        hosts.removeAll()
        browser.searchForServices(ofType: "_eternaldisplay._udp.", inDomain: "local.")
    }

    func stop() {
        browser.stop()
        for service in resolving.values {
            service.delegate = nil
            service.stop()
        }
        resolving.removeAll()
        started = false
    }

    private func publish() {
        let list = hosts.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        DispatchQueue.main.async { [weak self] in
            self?.onChange?(list)
        }
    }

    // MARK: - NetServiceBrowserDelegate

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        let key = "\(service.name)|\(service.type)|\(service.domain)"
        guard resolving[key] == nil else { return }
        service.delegate = self
        resolving[key] = service
        service.resolve(withTimeout: 4)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        let key = "\(service.name)|\(service.type)|\(service.domain)"
        if let pending = resolving.removeValue(forKey: key) {
            pending.delegate = nil
            pending.stop()
        }
        hosts.removeValue(forKey: service.name)
        publish()
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        DispatchQueue.main.async { [weak self] in
            self?.onProblem?("Bonjour 搜索失败: \(errorDict)")
        }
    }

    // MARK: - NetServiceDelegate

    func netServiceDidResolveAddress(_ sender: NetService) {
        let key = "\(sender.name)|\(sender.type)|\(sender.domain)"
        guard let addresses = sender.addresses else { return }
        var found: String?
        for data in addresses {
            if let ip = Self.ipv4String(from: data) {
                found = ip
                break
            }
        }
        guard let address = found else { return }
        let port = sender.port > 0 ? UInt16(clamping: sender.port) : 9876
        hosts[sender.name] = EMDiscoveredHost(name: sender.name, address: address, port: port)
        resolving.removeValue(forKey: key)
        sender.delegate = nil
        sender.stop()
        publish()
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        let key = "\(sender.name)|\(sender.type)|\(sender.domain)"
        resolving.removeValue(forKey: key)
    }

    /// Extracts an IPv4 address string from a resolved sockaddr Data.
    static func ipv4String(from data: Data) -> String? {
        var storage = sockaddr_storage()
        let size = min(data.count, MemoryLayout<sockaddr_storage>.size)
        guard size >= MemoryLayout<sockaddr>.size else { return nil }
        data.withUnsafeBytes { raw in
            withUnsafeMutableBytes(of: &storage) { destination in
                destination.copyMemory(from: UnsafeRawBufferPointer(rebasing: raw.prefix(size)))
            }
        }
        let family = Int32(storage.ss_family)
        guard family == AF_INET else { return nil }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let result = withUnsafePointer(to: &storage) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                getnameinfo(sockaddrPointer, socklen_t(size), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            }
        }
        guard result == 0 else { return nil }
        let ip = String(cString: host)
        guard !ip.hasPrefix("127."), ip != "0.0.0.0" else { return nil }
        return ip
    }
}
