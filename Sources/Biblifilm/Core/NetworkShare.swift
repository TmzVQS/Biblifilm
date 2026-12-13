import Foundation
import NetFS
import Network

/// Network shares (a NAS, another Mac, a Windows PC) that hold library folders.
enum NetworkShare {
    /// Mounts `url` where macOS would (smb://mac-mini.local/Medias → /Volumes/Medias), and returns
    /// the mount points. With `askUser`, macOS shows its own windows when needed: name and password
    /// (with "remember in keychain"), and the list of shares when `url` names only a computer.
    /// Without it, only a password saved in the keychain is used: nothing pops up by itself.
    static func mount(_ url: URL, askUser: Bool = false) -> (ok: Bool, mountPoints: [URL]) {
        let open = NSMutableDictionary()
        open[kNAUIOptionKey] = askUser ? kNAUIOptionAllowUI : kNAUIOptionNoUI
        var mountPoints: Unmanaged<CFArray>?
        let status = NetFSMountURLSync(url as CFURL, nil, nil, nil, open, nil, &mountPoints)
        let points = (mountPoints?.takeRetainedValue() as? [String] ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) }
        return (status == 0 || status == EEXIST, points)
    }

    /// "mac-mini.local", "192.168.1.20", "PC-SALON" or a full smb:// address → smb://host
    static func serverURL(from typed: String) -> URL? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        text = text.replacingOccurrences(of: "\\\\", with: "").replacingOccurrences(of: "\\", with: "/")
        if !text.lowercased().hasPrefix("smb://") { text = "smb://" + text }
        guard let url = URL(string: text), url.host != nil else { return nil }
        return url
    }
}

/// Lists the computers that share files on the local network (Bonjour _smb._tcp): Macs, most NAS,
/// some PCs. A PC that does not announce itself can still be typed by name or address.
@MainActor
final class ShareBrowser: ObservableObject {
    struct Computer: Identifiable, Hashable {
        let name: String
        var id: String { name }
    }

    /// The computer's address (mac-mini.local), found by resolving its Bonjour service.
    func url(of computer: Computer) async -> URL? {
        let resolver = ServiceResolver(name: computer.name)
        guard let host = await resolver.resolve() else { return nil }
        return NetworkShare.serverURL(from: host.hasSuffix(".") ? String(host.dropLast()) : host)
    }

    @Published private(set) var computers: [Computer] = []
    private var browser: NWBrowser?

    func start() {
        guard browser == nil else { return }
        let b = NWBrowser(for: .bonjour(type: "_smb._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            let names = results.compactMap { r -> String? in
                if case let .service(name, _, _, _) = r.endpoint { return name }
                return nil
            }
            let me = Host.current().localizedName
            Task { @MainActor in
                self?.computers = Set(names).filter { $0 != me }.sorted().map(Computer.init)
            }
        }
        b.start(queue: .main)
        browser = b
    }

    func stop() { browser?.cancel(); browser = nil }
}

/// Resolves one Bonjour SMB service to its host name.
private final class ServiceResolver: NSObject, NetServiceDelegate {
    private let service: NetService
    private var continuation: CheckedContinuation<String?, Never>?

    init(name: String) { service = NetService(domain: "local.", type: "_smb._tcp.", name: name) }

    @MainActor
    func resolve() async -> String? {
        await withCheckedContinuation { c in
            continuation = c
            service.delegate = self
            service.resolve(withTimeout: 5)
        }
    }

    func netServiceDidResolveAddress(_ sender: NetService) { finish(sender.hostName) }
    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) { finish(nil) }

    private func finish(_ host: String?) {
        continuation?.resume(returning: host)
        continuation = nil
        service.stop()
    }
}
