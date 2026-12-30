import Foundation
import os
import Security

/// Playing a film through a Jellyfin server instead of reading the file across the network.
///
/// Reading a film over Wi-Fi means pulling its full bitrate -- 30 Mb/s for a 1080p, far more for a
/// 4K remux -- and any slowness shows as a stutter. A Jellyfin server on the machine that holds the
/// files can instead send it as an HLS stream at a bitrate the network can carry, re-encoding only
/// when it has to (it copies the picture when the codec and bitrate already fit). Biblifilm keeps
/// its own library, artwork and watch history: Jellyfin is only asked for the stream of a file.
///
/// Only the long-standing parts of Jellyfin's API are used -- the ones its own apps rely on: sign
/// in, list the items with their paths, ask for the playback info, play `master.m3u8`, stop the
/// encode. Answers are read whatever the casing of their keys (servers differ: "Id" or "id"), and an
/// answer missing something is treated as "no server", so the film is then read directly as before.
enum MediaServer {

    // MARK: Settings

    private static let defaults = UserDefaults.standard
    static let enabledKey = "serverStreaming"
    static let addressKey = "serverAddress"
    static let userKey = "serverUser"
    static let userIdKey = "serverUserId"
    static let qualityKey = "serverQuality"
    static let libraryKey = "serverLibrary"
    /// Posted when what the server adds to the library may have changed: signed in or out, the
    /// server turned on or off, its films shown or hidden.
    static let libraryChanged = Notification.Name("BiblifilmServerLibraryChanged")

    /// The bitrates offered, in bits per second. 0 is the file itself, sent as it is stored:
    /// nothing is encoded on the server, VLC reads the file by byte ranges as it would a local
    /// one, so a jump in the film is one request, not a fresh encode -- the default, and what a
    /// home network carries easily. The others are HLS streams the server encodes at that rate,
    /// for a weak connection.
    static let directQuality = 0
    /// What a film falls back to when the file itself will not play or keeps stalling.
    static let fallbackQuality = 20_000_000
    static let qualities: [(bitrate: Int, label: String)] = [
        (directQuality, "Fichier d'origine"),
        (20_000_000, "Haute (20 Mb/s)"),
        (8_000_000, "Moyenne (8 Mb/s)"),
        (4_000_000, "Faible (4 Mb/s)"),
    ]

    static var isEnabled: Bool { defaults.bool(forKey: enabledKey) }
    static var address: String { defaults.string(forKey: addressKey) ?? "" }
    static var user: String { defaults.string(forKey: userKey) ?? "" }
    static var quality: Int {
        migrateQuality()
        guard defaults.object(forKey: qualityKey) != nil else { return directQuality }
        let saved = defaults.integer(forKey: qualityKey)
        return qualities.contains { $0.bitrate == saved } ? saved : directQuality
    }
    static var isDirect: Bool { quality == directQuality }

    /// Before 1.4.7, "Qualité d'origine" was an HLS stream at 120 Mb/s: the server still cut the film
    /// into segments, and every jump in it restarted that work. It now means the file itself.
    static func migrateQuality() {
        guard !defaults.bool(forKey: "serverQualityDirect") else { return }
        defaults.set(true, forKey: "serverQualityDirect")
        let saved = defaults.integer(forKey: qualityKey)
        if saved == 120_000_000 || saved == 0 { defaults.set(directQuality, forKey: qualityKey) }
    }
    static var userId: String? { defaults.string(forKey: userIdKey) }
    static var isSignedIn: Bool { defaults.string(forKey: userIdKey) != nil && token != nil }
    /// The server's films are listed in the library, beside those of the folders: no share needs
    /// to be mounted to see them. On unless turned off.
    static var showsLibrary: Bool {
        isEnabled && isSignedIn && (defaults.object(forKey: libraryKey) as? Bool ?? true)
    }

    /// Whether `url` should be played through the server: only films read across the network --
    /// a file on a disk of this Mac plays best as it is.
    static func shouldStream(_ url: URL) -> Bool {
        isEnabled && isSignedIn && (PlayerModel.isRemote(url) || onNetworkFolder(url) || streamEverything
                                    || !FileManager.default.fileExists(atPath: url.path))
    }

    /// In a library folder that comes from a share -- even while the share is not mounted, which is
    /// exactly when the server is the only way to the film.
    static func onNetworkFolder(_ url: URL) -> Bool {
        let shares = defaults.dictionary(forKey: "remountURLs") as? [String: String] ?? [:]
        return shares.keys.contains { url.path.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }
    }

    /// End-to-end tests only: a local file is played through the server as if it were on a NAS.
    nonisolated(unsafe) static var streamEverything = false
    /// End-to-end tests only: the file itself cannot be had, so the encoded stream must take over.
    nonisolated(unsafe) static var breakDirect = false

    /// Stays the same for this Mac, so the server lists one device, not one per launch.
    static var deviceId: String {
        if let id = defaults.string(forKey: "serverDeviceId") { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: "serverDeviceId")
        return id
    }

    // MARK: Session token, in the Keychain

    /// What is kept between two questions, reached from the main thread and from the background.
    private struct Memory: Sendable {
        var token: String?
        var index: (built: Date, byName: [String: [(id: String, path: String)]])?
    }
    private static let memory = OSAllocatedUnfairLock(initialState: Memory())

    private static let keychainService = "Biblifilm · serveur multimédia"

    #if DEBUG
    /// End-to-end tests only: a session token given directly, kept in memory, never in the Keychain.
    nonisolated(unsafe) static var e2eToken: String? = isE2E
        ? ProcessInfo.processInfo.environment["BIBLIFILM_E2E_SERVER_TOKEN"]?.components(separatedBy: "|").last : nil
    /// The app of the end-to-end tests never opens the Keychain: the session there is the real app's,
    /// and asking for it stops the test at launch on a permission window.
    nonisolated(unsafe) static var isE2E = Bundle.main.bundleIdentifier == "com.biblifilm.e2e"
    #endif

    static var token: String? {
        #if DEBUG
        if isE2E || e2eToken != nil { return e2eToken }
        #endif
        // The views ask for it at every redraw: the Keychain, a question to another process each time,
        // is only opened once.
        if let known = memory.withLock({ $0.token }) { return known }
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data, let found = String(data: data, encoding: .utf8) else { return nil }
        memory.withLock { $0.token = found }
        return found
    }

    private static func saveToken(_ value: String?) {
        #if DEBUG
        if isE2E { e2eToken = value; return }
        #endif
        memory.withLock { $0.token = value }
        SecItemDelete(baseQuery as CFDictionary)
        guard let value else { return }
        var item = baseQuery
        item[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(item as CFDictionary, nil)
    }

    private static var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: keychainService,
         kSecAttrAccount as String: "jellyfin"]
    }

    // MARK: Errors

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    // MARK: Sign in

    /// "mac-mini.local", "192.168.1.20:8096" or a full URL: what is typed, made into a base URL.
    static func baseURL(from typed: String) -> URL? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "http://" + text }
        guard var parts = URLComponents(string: text), parts.host?.isEmpty == false else { return nil }
        if parts.port == nil && parts.scheme == "http" { parts.port = 8096 }
        if parts.path.hasSuffix("/") { parts.path.removeLast() }
        return parts.url
    }

    /// Signs in and keeps the session. Returns the server's name.
    @discardableResult
    static func signIn(address typed: String, user: String, password: String) async throws -> String {
        guard var base = baseURL(from: typed) else { throw Failure(message: "Adresse du serveur invalide.") }
        var info = try? await json(base, "System/Info/Public", token: nil)
        // "This Mac", but its server listens only on its network address -- or the other way round.
        if info == nil, let host = base.host, ["127.0.0.1", "localhost"].contains(host) || localAddresses().contains(host) {
            let port = base.port ?? 8096
            let others = (["127.0.0.1"] + localAddresses()).filter { $0 != host }.map { "http://\($0):\(port)" }
            if let other = await answering(others, timeout: 3).first.flatMap(baseURL(from:)) {
                base = other
                info = try? await json(base, "System/Info/Public", token: nil)
            }
        }
        let body = try JSONSerialization.data(withJSONObject: ["Username": user, "Pw": password])
        let answer: [String: Any]
        do {
            answer = try await json(base, "Users/AuthenticateByName", method: "POST", body: body, token: nil)
        } catch let failure as Failure where failure.message.contains("401") {
            throw Failure(message: "Nom d'utilisateur ou mot de passe incorrect.")
        }
        guard let token = string(answer, "AccessToken"),
              let userId = string(dict(answer, "User") ?? [:], "Id") else {
            throw Failure(message: "Le serveur a répondu, mais sans ouvrir de session.")
        }
        ServerRoute.forget()
        saveToken(token)
        defaults.set(base.absoluteString, forKey: addressKey)
        defaults.set(user, forKey: userKey)
        defaults.set(userId, forKey: userIdKey)
        index = nil
        Task { await ServerRoute.exchange(force: true) }
        NotificationCenter.default.post(name: libraryChanged, object: nil)
        return info.flatMap { string($0, "ServerName") } ?? base.host ?? "Jellyfin"
    }

    static func signOut() {
        if let base = baseURL(from: address), let token {
            let request = makeRequest(base, "Sessions/Logout", method: "POST", body: nil, token: token)
            URLSession.shared.dataTask(with: request).resume()
        }
        saveToken(nil)
        ServerRoute.forget()
        defaults.removeObject(forKey: userIdKey)
        index = nil
        NotificationCenter.default.post(name: libraryChanged, object: nil)
    }

    // MARK: The server's films, for the library

    struct LibraryFile: Sendable {
        let path: String
        let size: Int64
        let added: Date
    }

    /// Every video file the server has, with the folders of its libraries (a file's own folder is
    /// a hint for its name, the library's folder is not). Also refreshes the lookup index.
    static func libraryFiles() async throws -> (files: [LibraryFile], roots: [String]) {
        guard let base = baseURL(from: address), let token,
              let userId = defaults.string(forKey: userIdKey) else {
            throw Failure(message: "Pas connecté au serveur.")
        }
        let answer = try await json(base, "Users/\(userId)/Items?Recursive=true&IncludeItemTypes=Movie,Episode,Video"
                                    + "&Fields=Path,MediaSources,DateCreated&EnableImages=false", token: token)
        let dates = ServerDates()
        var files: [LibraryFile] = []
        var byName: [String: [(id: String, path: String)]] = [:]
        for item in array(answer, "Items") ?? [] {
            guard let id = string(item, "Id"), let path = string(item, "Path") else { continue }
            byName[key((path as NSString).lastPathComponent), default: []].append((id, path))
            let source = (array(item, "MediaSources") ?? []).first ?? [:]
            let size = (value(source, "Size") as? NSNumber)?.int64Value ?? 0
            let added = dates.read(string(item, "DateCreated")) ?? .distantPast
            files.append(LibraryFile(path: path, size: size, added: added))
        }
        index = (.now, byName)
        // The libraries' own folders; only an administrator may read them, and they are only a hint.
        var roots: [String] = []
        if let data = try? await URLSession.shared.data(for: makeRequest(base, "Library/VirtualFolders", method: "GET",
                                                                             body: nil, token: token)).0,
           let folders = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            roots = folders.flatMap { (value($0, "Locations") as? [String]) ?? [] }
        }
        return (files, roots)
    }

    // MARK: The history, shared between devices

    /// One video of the server, with how far this account got in it.
    struct WatchEntry: Sendable {
        let id: String
        let path: String
        let runtime: Double     // seconds, 0 when the server does not know
        let state: ServerWatchState
    }

    /// Jellyfin counts time in ticks of 100 ns.
    private static let ticksPerSecond = 10_000_000.0

    static func watchEntries() async throws -> [WatchEntry] {
        guard let base = baseURL(from: address), let token, let userId else {
            throw Failure(message: "Pas connecté au serveur.")
        }
        let answer = try await json(base, "Users/\(userId)/Items?Recursive=true&IncludeItemTypes=Movie,Episode,Video"
                                    + "&Fields=Path&EnableImages=false&EnableUserData=true", token: token)
        Task { await ServerRoute.exchange() }
        let dates = ServerDates()
        return (array(answer, "Items") ?? []).compactMap { item in
            guard let id = string(item, "Id"), let path = string(item, "Path") else { return nil }
            let data = dict(item, "UserData") ?? [:]
            let state = ServerWatchState(
                position: ((value(data, "PlaybackPositionTicks") as? NSNumber)?.doubleValue ?? 0) / ticksPerSecond,
                played: bool(data, "Played") ?? false,
                lastPlayed: dates.read(string(data, "LastPlayedDate")))
            return WatchEntry(id: id, path: path,
                              runtime: ((value(item, "RunTimeTicks") as? NSNumber)?.doubleValue ?? 0) / ticksPerSecond,
                              state: state)
        }
    }

    /// Written as a whole, with the date of the viewing. The "now playing" reports Jellyfin's own apps
    /// send would not do: they forget a spot in the first minutes, and date everything from now.
    static func saveWatchState(_ state: ServerWatchState, itemId: String) async throws {
        guard let base = baseURL(from: address), let token, let userId else {
            throw Failure(message: "Pas connecté au serveur.")
        }
        var body: [String: Any] = ["PlaybackPositionTicks": Int64(state.position * ticksPerSecond),
                                   "Played": state.played]
        if let date = state.lastPlayed { body["LastPlayedDate"] = ServerDates().write(date) }
        _ = try await json(base, "UserItems/\(itemId)/UserData?userId=\(userId)", method: "POST",
                           body: try JSONSerialization.data(withJSONObject: body), token: token)
    }

    struct ServerDates {
        private let precise = ISO8601DateFormatter()
        private let plain = ISO8601DateFormatter()
        init() { precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds] }

        /// Jellyfin writes seven decimals ("…:12.1234567Z"), which the formatter refuses: cut to three.
        func read(_ text: String?) -> Date? {
            guard var text else { return nil }
            if let dot = text.firstIndex(of: "."), let zone = text[dot...].firstIndex(where: { "Z+-".contains($0) }) {
                let fraction = text[text.index(after: dot)..<zone].prefix(3)
                text = String(text[..<dot]) + "." + fraction + String(text[zone...])
            }
            return precise.date(from: text) ?? plain.date(from: text)
        }
        func write(_ date: Date) -> String { precise.string(from: date) }
    }

    // MARK: Finding the server

    /// The Jellyfin servers within reach, each once, as addresses that answered: this Mac first (its own
    /// server never hears it call the network), then those that answer on the local network, and the
    /// machines the library's folders come from. If none does, every address of the network is tried on
    /// Jellyfin's usual port, for a server that keeps silent.
    static func guessAddresses(libraryPaths: [String]) async -> [String] {
        let mine = localAddresses()
        let neighbours = mine.flatMap { subnet(around: $0) }
        var candidates = (["127.0.0.1"] + mine).map { "http://\($0):8096" }
        candidates += await discover(among: neighbours)
        for path in libraryPaths {
            let url = URL(fileURLWithPath: path)
            guard let remount = try? url.resourceValues(forKeys: [.volumeURLForRemountingKey]).volumeURLForRemounting,
                  let host = remount.host, !host.isEmpty else { continue }
            candidates.append("http://\(host):8096")
        }
        let found = await answering(candidates, timeout: 3)
        return found.isEmpty ? await answering(neighbours.map { "http://\($0):8096" }, timeout: 1.5) : found
    }

    /// Those of `addresses` where a Jellyfin answers, in the same order; a server that has several
    /// addresses is kept once, under the first.
    static func answering(_ addresses: [String], timeout: TimeInterval) async -> [String] {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var ids: [Int: String] = [:]
        await withTaskGroup(of: (Int, String?).self) { group in
            var waiting = addresses.enumerated().makeIterator()
            func next() {
                guard let (position, address) = waiting.next() else { return }
                group.addTask {
                    guard let url = URL(string: address + "/System/Info/Public"),
                          let (data, response) = try? await session.data(from: url),
                          (response as? HTTPURLResponse)?.statusCode == 200,
                          let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          string(info, "ServerName") != nil || string(info, "ProductName") != nil else { return (position, nil) }
                    return (position, string(info, "Id"))
                }
            }
            for _ in 0..<64 { next() }
            while let (position, id) = await group.next() {
                if let id { ids[position] = id }
                next()
            }
        }
        var seen = Set<String>()
        return ids.keys.sorted().filter { seen.insert(ids[$0]!).inserted }.map { addresses[$0] }
    }

    /// This Mac's own IPv4 addresses, by cable and Wi-Fi.
    static func localAddresses() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        return sequence(first: first, next: { $0.pointee.ifa_next }).compactMap { cursor in
            let entry = cursor.pointee
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  entry.ifa_flags & UInt32(IFF_UP) != 0, String(cString: entry.ifa_name).hasPrefix("en") else { return nil }
            return address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { String(cString: inet_ntoa($0.pointee.sin_addr)) }
        }.filter { !$0.hasPrefix("169.254.") }
    }

    /// The 253 other addresses a home network can hold around this one.
    static func subnet(around address: String) -> [String] {
        let parts = address.split(separator: ".")
        guard parts.count == 4 else { return [] }
        let prefix = parts.prefix(3).joined(separator: ".")
        return (1...254).map { "\(prefix).\($0)" }.filter { $0 != address }
    }

    /// Jellyfin answers "Who is JellyfinServer?" on UDP 7359 with its address. Asked of the whole
    /// network at once, as its own apps do, and of each address in turn: many routers, and macOS
    /// itself, keep the first kind of call from arriving.
    private static func discover(among hosts: [String]) async -> [String] {
        await Task.detached { () -> [String] in
            let sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard sock >= 0 else { return [] }
            defer { close(sock) }
            var yes: Int32 = 1
            setsockopt(sock, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
            var timeout = timeval(tv_sec: 0, tv_usec: 300_000)
            setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            let message = Array("Who is JellyfinServer?".utf8)
            for host in ["255.255.255.255"] + hosts {
                var target = sockaddr_in()
                target.sin_family = sa_family_t(AF_INET)
                target.sin_port = UInt16(7359).bigEndian
                inet_pton(AF_INET, host, &target.sin_addr)
                _ = withUnsafePointer(to: &target) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(sock, message, message.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
                usleep(1_000)   // not all at once: the system drops what it cannot queue
            }
            var found: [String] = []
            let deadline = Date().addingTimeInterval(1.5)
            var buffer = [UInt8](repeating: 0, count: 2048)
            while Date() < deadline {
                var sender = sockaddr_in()
                var length = socklen_t(MemoryLayout<sockaddr_in>.size)
                let count = withUnsafeMutablePointer(to: &sender) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(sock, &buffer, buffer.count, 0, $0, &length) }
                }
                guard count > 0,
                      let object = try? JSONSerialization.jsonObject(with: Data(buffer[0..<count])) as? [String: Any],
                      let address = string(object, "Address") else { continue }
                // Where it says it is, then where the answer came from: in a container, it knows only
                // an address of its own.
                for candidate in [address, "http://\(String(cString: inet_ntoa(sender.sin_addr))):8096"]
                where !found.contains(candidate) { found.append(candidate) }
            }
            return found
        }.value
    }

    // MARK: Playing a file

    struct Track: Hashable {
        let index: Int
        let name: String
    }

    /// What the server knows of one file: its tracks, and how to ask for its stream.
    struct Stream {
        let itemId: String
        let sourceId: String
        let audio: [Track]
        let subtitles: [Track]
        let defaultAudio: Int?
        /// Subtitles kept beside the film (an .srt next to the .mkv): the file itself does not carry
        /// them, so in direct play they are fetched apart.
        let externalSubtitles: [(index: Int, format: String)]
        /// Size of the file in bytes and its length in seconds, when the server knows them: what
        /// turns bytes read into seconds of film loaded ahead.
        let size: Int64?
        let runtime: Double?
        let container: String?
        /// The picture's width over its height, as the server measured it.
        let aspect: Double?
        let base: URL
        let token: String

        /// The file itself, as stored: read by byte ranges, so a jump is one request.
        func directURL(session: String?) -> URL? {
            let name = "stream" + (container.map { "." + ($0.split(separator: ",").first.map(String.init) ?? $0) } ?? "")
            let id = MediaServer.breakDirect ? "0000" : itemId
            guard var parts = URLComponents(url: ServerRoute.routed(base).appendingPathComponent("Videos/\(id)/\(name)"),
                                            resolvingAgainstBaseURL: false) else { return nil }
            parts.queryItems = [
                .init(name: "static", value: "true"),
                .init(name: "MediaSourceId", value: sourceId),
                .init(name: "DeviceId", value: MediaServer.deviceId),
                .init(name: "api_key", value: token),
            ]
            if let session { parts.queryItems?.append(.init(name: "PlaySessionId", value: session)) }
            return parts.url
        }

        /// An external subtitle file, in its own format (SubRip when the server does not say).
        func subtitleURL(index: Int, format: String) -> URL? {
            guard var parts = URLComponents(
                url: ServerRoute.routed(base).appendingPathComponent("Videos/\(itemId)/\(sourceId)/Subtitles/\(index)/0/Stream.\(format)"),
                resolvingAgainstBaseURL: false) else { return nil }
            parts.queryItems = [.init(name: "api_key", value: token)]
            return parts.url
        }

        /// The HLS stream for the chosen tracks. A new play session each time, so a change of
        /// track starts a fresh encode instead of resuming the old one.
        func url(audio: Int?, subtitle: Int?, bitrate: Int, session: String) -> URL? {
            guard var parts = URLComponents(url: ServerRoute.routed(base).appendingPathComponent("Videos/\(itemId)/master.m3u8"),
                                            resolvingAgainstBaseURL: false) else { return nil }
            var query: [URLQueryItem] = [
                .init(name: "MediaSourceId", value: sourceId),
                .init(name: "DeviceId", value: MediaServer.deviceId),
                .init(name: "PlaySessionId", value: session),
                .init(name: "ApiKey", value: token),
                .init(name: "api_key", value: token),
                // VLC plays any of these, so the picture and the sound are copied when they fit.
                .init(name: "VideoCodec", value: "h264,hevc"),
                .init(name: "AudioCodec", value: "aac,ac3,eac3,mp3"),
                .init(name: "VideoBitrate", value: String(bitrate)),
                .init(name: "AudioBitrate", value: "384000"),
                .init(name: "MaxAudioChannels", value: "6"),
                .init(name: "TranscodingMaxAudioChannels", value: "6"),
                .init(name: "SegmentContainer", value: "ts"),
                .init(name: "Context", value: "Streaming"),
            ]
            if let audio { query.append(.init(name: "AudioStreamIndex", value: String(audio))) }
            if let subtitle {
                // Drawn into the picture: the only way every kind of subtitle survives a stream.
                query.append(.init(name: "SubtitleStreamIndex", value: String(subtitle)))
                query.append(.init(name: "SubtitleMethod", value: "Encode"))
            }
            parts.queryItems = query
            return parts.url
        }
    }

    /// The server's view of the file at `url`. `size` is the file's own, 0 when it is not known.
    static func stream(for url: URL, size: Int64 = 0) async throws -> Stream {
        guard let base = baseURL(from: address), let token,
              let userId = defaults.string(forKey: userIdKey) else {
            throw Failure(message: "Pas connecté au serveur.")
        }
        // A server that is off is known in a few seconds, not after the long wait an answer may need:
        // the file itself is then read. When only the server has it, it gets the time to wake up.
        _ = try await answer(base, "System/Ping", method: "GET", body: nil, token: nil,
                             timeout: FileManager.default.fileExists(atPath: url.path) ? 4 : 15)
        let candidates = try await candidates(for: url, base: base, token: token, userId: userId)
        guard !candidates.ids.isEmpty else {
            throw Failure(message: "Ce fichier n'est pas dans les bibliothèques du serveur.")
        }
        var match: (itemId: String, source: [String: Any], sourceId: String)?
        for id in candidates.ids.prefix(6) {
            let info = try await json(base, "Items/\(id)/PlaybackInfo?UserId=\(userId)",
                                      method: "POST", body: Data("{}".utf8), token: token)
            guard let source = (array(info, "MediaSources") ?? []).first,
                  let sourceId = string(source, "Id") else {
                throw Failure(message: "Le serveur ne sait pas lire ce fichier.")
            }
            let theirs = (value(source, "Size") as? NSNumber)?.int64Value ?? 0
            if isSameFile(size: size, theirs: theirs, sameFolder: candidates.sameFolder, alone: candidates.ids.count == 1) {
                match = (id, source, sourceId)
                break
            }
        }
        guard let (itemId, source, sourceId) = match else {
            throw Failure(message: "Le serveur a un autre fichier du même nom.")
        }
        var audio: [Track] = [], subtitles: [Track] = []
        var external: [(index: Int, format: String)] = []
        var defaultAudio: Int?
        var aspect: Double?
        for stream in array(source, "MediaStreams") ?? [] {
            if string(stream, "Type") == "Video", aspect == nil,
               let width = int(stream, "Width"), let height = int(stream, "Height"), width > 0, height > 0 {
                aspect = Double(width) / Double(height)
            }
            guard let index = int(stream, "Index") else { continue }
            var name = string(stream, "DisplayTitle") ?? string(stream, "Title") ?? "Piste \(index)"
            if let language = string(stream, "Language"), !language.isEmpty { name += " [\(language)]" }
            switch string(stream, "Type") {
            case "Audio":
                audio.append(Track(index: index, name: name))
                if bool(stream, "IsDefault") == true && defaultAudio == nil { defaultAudio = index }
            case "Subtitle":
                subtitles.append(Track(index: index, name: name))
                if bool(stream, "IsExternal") == true {
                    external.append((index, subtitleFormat(string(stream, "Codec"))))
                }
            default: break
            }
        }
        let ticks = (value(source, "RunTimeTicks") as? NSNumber)?.doubleValue
        return Stream(itemId: itemId, sourceId: sourceId, audio: audio, subtitles: subtitles,
                      defaultAudio: defaultAudio ?? audio.first?.index, externalSubtitles: external,
                      size: (value(source, "Size") as? NSNumber)?.int64Value,
                      runtime: ticks.map { $0 / 10_000_000 },
                      container: string(source, "Container"), aspect: aspect, base: base, token: token)
    }

    /// The extension the server converts an external subtitle to: its own when VLC reads it as is.
    static func subtitleFormat(_ codec: String?) -> String {
        switch codec?.lowercased() {
        case "ass", "ssa": return codec!.lowercased()
        case "vtt", "webvtt": return "vtt"
        default: return "srt"
        }
    }

    /// Whether the server hands out the file itself: one byte of it, asked for as VLC would. VLC
    /// takes its time to give up on a refusal; this answers in a fraction of a second on a LAN.
    static func canReadDirectly(_ stream: Stream) async -> Bool {
        guard let url = stream.directURL(session: nil) else { return false }
        var request = URLRequest(url: url, timeoutInterval: 6)
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode else { return false }
        return (200..<300).contains(status)
    }

    /// Lets the server stop encoding a film that is no longer watched.
    static func stop(session: String) {
        guard let base = baseURL(from: address), let token else { return }
        let path = "Videos/ActiveEncodings?DeviceId=\(deviceId)&PlaySessionId=\(session)"
        URLSession.shared.dataTask(with: makeRequest(base, path, method: "DELETE", body: nil, token: token)).resume()
    }

    // MARK: Which item is this file

    /// Every video the server has, by file name, refreshed every few minutes.
    private static var index: (built: Date, byName: [String: [(id: String, path: String)]])? {
        get { memory.withLock { $0.index } }
        set { memory.withLock { $0.index = newValue } }
    }

    private static func candidates(for url: URL, base: URL, token: String,
                                   userId: String) async throws -> (ids: [String], sameFolder: Bool) {
        let known = lookup(url)
        if !known.ids.isEmpty { return known }
        try await buildIndex(base: base, token: token, userId: userId)
        return lookup(url)
    }

    /// Whether a file of the server is the one here. Its name is already the same; every series may
    /// have its "Episode 1.mkv", though, and the wrong one must not play: the size settles it, else
    /// the folder.
    static func isSameFile(size: Int64, theirs: Int64, sameFolder: Bool, alone: Bool) -> Bool {
        if alone && sameFolder { return true }
        if size > 0, theirs > 0 { return size == theirs }
        return alone || sameFolder
    }

    /// Lists the server's videos ahead of time, at launch, so the first film does not wait for it.
    static func warmUp() {
        ServerRoute.start()
        guard isEnabled, let base = baseURL(from: address), let token,
              let userId = defaults.string(forKey: userIdKey) else { return }
        Task.detached { try? await buildIndex(base: base, token: token, userId: userId) }
    }

    private static func buildIndex(base: URL, token: String, userId: String) async throws {
        let answer = try await json(base, "Users/\(userId)/Items?Recursive=true&IncludeItemTypes=Movie,Episode,Video&Fields=Path",
                                    token: token)
        var byName: [String: [(id: String, path: String)]] = [:]
        for item in array(answer, "Items") ?? [] {
            guard let id = string(item, "Id"), let path = string(item, "Path") else { continue }
            byName[key((path as NSString).lastPathComponent), default: []].append((id, path))
        }
        index = (.now, byName)
    }

    private static func lookup(_ url: URL) -> (ids: [String], sameFolder: Bool) {
        guard let index, Date().timeIntervalSince(index.built) < 600,
              let candidates = index.byName[key(url.lastPathComponent)], !candidates.isEmpty else { return ([], false) }
        return bestCandidates(for: url.path, among: candidates)
    }

    /// Those sharing the most folders with `path`: several when nothing tells them apart.
    static func bestCandidates(for path: String, among candidates: [(id: String, path: String)]) -> (ids: [String], sameFolder: Bool) {
        let scored = candidates.map { (id: $0.id, common: sharedFolders(path, $0.path)) }
        let best = scored.map(\.common).max() ?? 0
        return (scored.filter { $0.common == best }.map(\.id), best >= 2)
    }

    /// The same file seen from two machines has the same name and, going up, the same folders until
    /// the mount point ("/Volumes/Medias/Films/x.mkv" here, "/Volumes/Disk/Medias/Films/x.mkv" on the
    /// server): the candidate sharing the most trailing folders wins.
    static func bestCandidate(for path: String, among candidates: [(id: String, path: String)]) -> String? {
        let mine = path.split(separator: "/").reversed().map { key(String($0)) }
        return candidates.max { a, b in
            shared(mine, a.path) < shared(mine, b.path)
        }?.id
    }

    /// What two paths have in common from the end: 1 is the file name alone, 2 its folder too.
    static func sharedFolders(_ a: String, _ b: String) -> Int {
        shared(a.split(separator: "/").reversed().map { key(String($0)) }, b)
    }

    static func nameKey(_ path: String) -> String { key((path as NSString).lastPathComponent) }

    private static func shared(_ mine: [String], _ path: String) -> Int {
        let theirs = path.split(separator: "/").reversed().map { key(String($0)) }
        return zip(mine, theirs).prefix { $0 == $1 }.count
    }

    private static func key(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.lowercased()
    }

    // MARK: HTTP and JSON

    private static func makeRequest(_ base: URL, _ path: String, method: String, body: Data?, token: String?) -> URLRequest {
        let base = ServerRoute.routed(base)
        let url = URL(string: base.absoluteString + "/" + path) ?? base
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = method
        request.httpBody = body
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1"
        var auth = "MediaBrowser Client=\"Biblifilm\", Device=\"Mac\", DeviceId=\"\(deviceId)\", Version=\"\(version)\""
        if let token { auth += ", Token=\"\(token)\"" }
        request.setValue(auth, forHTTPHeaderField: "Authorization")
        return request
    }

    static func json(_ base: URL, _ path: String, method: String = "GET", body: Data? = nil,
                     token: String?, timeout: TimeInterval = 15) async throws -> [String: Any] {
        let data = try await answer(base, path, method: method, body: body, token: token, timeout: timeout)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure(message: "Réponse du serveur illisible.")
        }
        return object
    }

    /// A request whose answer may be empty, or a list.
    @discardableResult
    static func send(_ base: URL, _ path: String, method: String, body: [String: Any]?, token: String?) async throws -> Data {
        try await answer(base, path, method: method, body: try body.map { try JSONSerialization.data(withJSONObject: $0) },
                         token: token, timeout: 30)
    }

    /// A request whose answer does not matter.
    static func post(_ base: URL, _ path: String, body: Data, token: String) async throws {
        _ = try await answer(base, path, method: "POST", body: body, token: token, timeout: 15)
    }

    private static func answer(_ base: URL, _ path: String, method: String, body: Data?,
                               token: String?, timeout: TimeInterval, retried: Bool = false) async throws -> Data {
        // Which of its two addresses answers, before the session is sent there.
        if token != nil, !(await ServerRoute.settle()), let advice = ServerRoute.advice { throw Failure(message: advice) }
        let used = ServerRoute.routed(base)
        let data: Data, response: URLResponse
        do {
            var request = makeRequest(base, path, method: method, body: body, token: token)
            request.timeoutInterval = timeout
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            // Gone from home in the middle of it: once more, by the other way.
            if token != nil, !retried, !Task.isCancelled, ServerRoute.hasRemote,
               await ServerRoute.settle(force: true), ServerRoute.routed(base) != used {
                return try await answer(base, path, method: method, body: body, token: token, timeout: timeout, retried: true)
            }
            let place = used.host.map { host in used.port.map { "\(host):\($0)" } ?? host } ?? used.absoluteString
            throw Failure(message: "Serveur injoignable (\(place)) : \(error.localizedDescription)")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Failure(message: "Le serveur a refusé (\(status)).") }
        return data
    }

    /// The value for `key` in `object`, whatever the casing the server uses.
    static func value(_ object: [String: Any], _ key: String) -> Any? {
        if let direct = object[key] { return direct }
        let lowered = key.lowercased()
        return object.first { $0.key.lowercased() == lowered }?.value
    }
    static func string(_ o: [String: Any], _ k: String) -> String? { value(o, k) as? String }
    static func int(_ o: [String: Any], _ k: String) -> Int? { (value(o, k) as? NSNumber)?.intValue }
    static func bool(_ o: [String: Any], _ k: String) -> Bool? { (value(o, k) as? NSNumber)?.boolValue }
    static func dict(_ o: [String: Any], _ k: String) -> [String: Any]? { value(o, k) as? [String: Any] }
    static func array(_ o: [String: Any], _ k: String) -> [[String: Any]]? { value(o, k) as? [[String: Any]] }
}
