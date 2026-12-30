import Foundation
import Network
import os

/// The way to the server: its address at home, or the one it has everywhere through Tailscale.
///
/// The Biblifilm of the Mac that runs the server finds that second address and leaves it in the
/// Jellyfin account; the others pick it up there, so nothing has to be typed. From then on each one
/// uses whichever answers, the home one first. An address is only used once the machine behind it has
/// given this server's identifier: 192.168.1.20 is another machine on another network, and must not
/// be sent the session.
///
/// Same file in the Mac and the iPad/iPhone app.
enum ServerRoute {
    static let remoteKey = "serverRemoteAddress"
    static let serverIdKey = "serverId"

    private static let defaults = UserDefaults.standard

    private struct State: Sendable {
        var usesRemote = false
        var checked: Date?                  // nil: to be looked at before the next request
        var lost = false                    // neither address answered last time
        var generation = 0                  // one more at each change of network
        var running: Task<Bool, Never>?
        var exchanged = Date.distantPast
        var monitor: NWPathMonitor?
    }
    private static let state = OSAllocatedUnfairLock(initialState: State())

    // MARK: The two addresses

    private static var home: URL? { MediaServer.baseURL(from: MediaServer.address) }

    /// nil when there is no second address to try.
    private static var remote: URL? {
        guard defaults.string(forKey: serverIdKey) != nil, !serverIsHere,
              let url = MediaServer.baseURL(from: defaults.string(forKey: remoteKey) ?? ""), url != home else { return nil }
        return url
    }
    static var hasRemote: Bool { remote != nil }
    static var usesRemote: Bool { state.withLock { $0.usesRemote } && hasRemote }

    /// `base`, or the address that replaces it for now.
    static func routed(_ base: URL) -> URL {
        guard state.withLock({ $0.usesRemote }), base == home, let remote else { return base }
        return remote
    }

    // MARK: Choosing

    /// Makes sure the address in use is one that answers. False when neither does.
    @discardableResult
    static func settle(force: Bool = false) async -> Bool {
        guard let home, let remote, let id = defaults.string(forKey: serverIdKey) else { return true }
        let task: Task<Bool, Never>? = state.withLock { state in
            if let running = state.running { return running }
            if !force, let checked = state.checked, Date().timeIntervalSince(checked) < 300 { return nil }
            let task = Task { await choose(home: home, remote: remote, id: id) }
            state.running = task
            return task
        }
        return await task?.value ?? true
    }

    private static func choose(home: URL, remote: URL, id: String) async -> Bool {
        let generation = state.withLock { $0.generation }
        async let far = answers(remote, id: id, timeout: 5)
        let picked: Bool?   // whether it is the remote one
        if await answers(home, id: id, timeout: 1.5) { picked = false }
        else if await far { picked = true }
        else if await answers(home, id: id, timeout: 5) { picked = false }   // slow to wake up
        else { picked = nil }
        let (moved, back) = state.withLock { state -> (Bool, Bool) in
            state.running = nil
            let moved = picked != nil && picked != state.usesRemote, back = picked != nil && state.lost
            if let picked { state.usesRemote = picked }
            state.lost = picked == nil
            // The network changed meanwhile: this answer may already be out of date.
            state.checked = picked != nil && state.generation == generation ? .now : nil
            return (moved, back)
        }
        // What the home Wi-Fi carries says nothing of a mobile network, and the other way round.
        if moved { for key in ["serverThroughput", "serverThroughputDate"] { defaults.removeObject(forKey: key) } }
        if back {
            await MainActor.run { NotificationCenter.default.post(name: MediaServer.libraryChanged, object: nil) }
        }
        return picked != nil
    }

    /// Whether this very server is at `base`. Asked without the session.
    static func answers(_ base: URL, id: String, timeout: TimeInterval) async -> Bool {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        guard let url = URL(string: base.absoluteString + "/System/Info/Public"),
              let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return MediaServer.string(info, "Id") == id
    }

    /// Watches for a change of network: leaving home, coming back, Tailscale turned on.
    static func start() {
        let monitor = NWPathMonitor()
        guard state.withLock({ state in
            guard state.monitor == nil else { return false }
            state.monitor = monitor
            return true
        }) else { return }
        monitor.pathUpdateHandler = { path in
            state.withLock { $0.checked = nil; $0.generation += 1 }
            guard path.status == .satisfied, MediaServer.isEnabled else { return }
            Task {
                if hasRemote { await settle() }
                // Tailscale just turned on, on the Mac with the films: the others may know.
                if serverIsHere { await exchange(force: true) }
            }
        }
        monitor.start(queue: .global(qos: .utility))
        // Whatever the settings of the history: this has nothing to do with it.
        Task {
            while true {
                if MediaServer.isEnabled { await exchange() }
                try? await Task.sleep(nanoseconds: 600_000_000_000)
            }
        }
    }

    static func forget() {
        for key in [remoteKey, serverIdKey] { defaults.removeObject(forKey: key) }
        state.withLock { $0.usesRemote = false; $0.checked = nil; $0.lost = false; $0.exchanged = .distantPast }
    }

    /// What to say when the server cannot be reached.
    static var advice: String? {
        hasRemote ? "Serveur injoignable. Hors de la maison, activez Tailscale sur cet appareil." : nil
    }

    // MARK: Passing the address on

    private static let sharedName = "remoteAddress"

    /// Leaves the server's Tailscale address in the account when the server is this Mac, else reads the
    /// one left there. A few minutes apart at least; failing is no matter, it is done again later.
    /// True when the account holds the address and this device knows it.
    @discardableResult
    static func exchange(force: Bool = false) async -> Bool {
        #if DEBUG
        if demoAddress != nil { return true }
        #endif
        guard let base = home, let token = MediaServer.token, let userId = MediaServer.userId,
              force || state.withLock({ Date().timeIntervalSince($0.exchanged) > 590 }) else { return false }
        let path = "DisplayPreferences/biblifilm?userId=\(userId)&client=Biblifilm"
        guard let info = try? await MediaServer.json(base, "System/Info/Public", token: token),
              let id = MediaServer.string(info, "Id"),
              var preferences = try? await MediaServer.json(base, path, token: token),
              MediaServer.userId == userId, home == base else { return false }
        defaults.set(id, forKey: serverIdKey)
        state.withLock { $0.exchanged = .now }
        let name = preferences.keys.first { $0.lowercased() == "customprefs" } ?? "CustomPrefs"
        var shared = preferences[name] as? [String: Any] ?? [:]
        let known = MediaServer.string(shared, sharedName)
        if serverIsHere {
            guard base.scheme == "http", let address = tailscaleAddress(),
                  let mine = URL(string: "http://\(address):\(base.port ?? 8096)"), await answers(mine, id: id, timeout: 3) else { return false }
            if mine.absoluteString == known { return true }
            shared = shared.filter { $0.key.lowercased() != sharedName.lowercased() }
            shared[sharedName] = mine.absoluteString
            preferences[name] = shared
            guard let body = try? JSONSerialization.data(withJSONObject: preferences) else { return false }
            return (try? await MediaServer.post(base, path, body: body, token: token)) != nil
        }
        guard let known, MediaServer.baseURL(from: known) != nil else { return false }
        if known != defaults.string(forKey: remoteKey) { defaults.set(known, forKey: remoteKey) }
        return true
    }

    /// Whether the server runs on this Mac.
    static var serverIsHere: Bool {
        #if os(macOS)
        #if DEBUG
        if let pretendsHere { return pretendsHere }
        #endif
        guard let host = home?.host?.lowercased() else { return false }
        return ["127.0.0.1", "localhost", "::1", ProcessInfo.processInfo.hostName.lowercased()].contains(host)
            || addresses().contains { $0.address == host }
        #else
        return false
        #endif
    }
    #if DEBUG
    nonisolated(unsafe) static var pretendsHere: Bool?
    /// For the pictures of the README: an address that is nobody's.
    nonisolated(unsafe) static var demoAddress: String?
    #endif

    /// This device's address in Tailscale: a tunnel with an address in 100.64.0.0/10.
    static func tailscaleAddress() -> String? {
        #if DEBUG
        if let demoAddress { return demoAddress }
        #endif
        return addresses().first { $0.interface.hasPrefix("utun") && isTailscale($0.address) }?.address
    }

    static func isTailscale(_ address: String) -> Bool {
        let parts = address.split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 && parts[0] == 100 && (64...127).contains(parts[1])
    }

    private static func addresses() -> [(interface: String, address: String)] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        return sequence(first: first, next: { $0.pointee.ifa_next }).compactMap { cursor in
            let entry = cursor.pointee
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  entry.ifa_flags & UInt32(IFF_UP) != 0 else { return nil }
            let text = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { String(cString: inet_ntoa($0.pointee.sin_addr)) }
            return (String(cString: entry.ifa_name), text)
        }
    }
}
