import Foundation
import MobileVLCKit
import Network
import Security

/// Les films d'un partage de fichiers (SMB) d'un NAS ou d'un ordinateur, lus directement par VLC, sans
/// serveur. C'est le « NAS ou PC » de Biblifilm pour Mac : sur iPad, rien ne se monte comme un disque,
/// c'est VLC qui liste les dossiers du partage et lit le film.
///
/// Le mot de passe reste dans le trousseau de l'iPad ; les adresses des films n'en contiennent jamais.
enum SMBLibrary {

    /// Un dossier d'un partage, ajouté à la bibliothèque.
    struct Share: Codable, Hashable, Identifiable {
        var host: String
        /// Le chemin dans le serveur : « Medias/Films » (partage « Medias », dossier « Films »).
        var path: String
        var user: String
        var id: String { "smb://\(host)/\(path)" }
        var url: URL? { URL(string: "smb://\(host)/" + path.split(separator: "/").map {
            String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0)
        }.joined(separator: "/")) }
        var label: String { "\(path.split(separator: "/").last.map(String.init) ?? path) · \(host)" }
    }

    private static let key = "smbShares"

    static var shares: [Share] {
        get {
            guard let data = UserDefaults.standard.data(forKey: key),
                  let list = try? JSONDecoder().decode([Share].self, from: data) else { return [] }
            return list
        }
        set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key)
            NotificationCenter.default.post(name: MediaServer.libraryChanged, object: nil)
        }
    }

    static func add(_ share: Share, password: String) {
        savePassword(password, host: share.host, user: share.user)
        var list = shares
        // Un dossier déjà couvert par un autre du même serveur ne serait que lu deux fois.
        if list.contains(where: { $0.host == share.host && (share.path == $0.path || share.path.hasPrefix($0.path + "/")) }) { return }
        list.removeAll { $0.host == share.host && $0.path.hasPrefix(share.path + "/") }
        list.append(share)
        shares = list
    }

    static func remove(_ share: Share) {
        shares = shares.filter { $0 != share }
        if !shares.contains(where: { $0.host == share.host && $0.user == share.user }) {
            savePassword(nil, host: share.host, user: share.user)
        }
    }

    // MARK: Options VLC

    /// Ce que VLC doit savoir pour ouvrir un fichier de ce serveur : le nom et le mot de passe, donnés
    /// à part (jamais dans l'adresse).
    static func options(for url: URL) -> [String] {
        guard url.scheme == "smb", let host = url.host else { return [] }
        // Le serveur peut avoir été donné avec son port (« nas.local:445 ») : on compare le nom seul.
        guard let share = shares.first(where: {
            (URL(string: "smb://\($0.host)")?.host ?? $0.host).caseInsensitiveCompare(host) == .orderedSame
        }), !share.user.isEmpty else { return [] }
        return [":smb-user=\(share.user)", ":smb-pwd=\(password(host: share.host, user: share.user) ?? "")"]
    }

    // MARK: Lister

    struct Entry: Hashable, Sendable {
        let name: String
        let url: URL
        let isFolder: Bool
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Ce que contient un dossier du serveur (ou la liste des partages pour « smb://hôte/ »).
    static func list(_ url: URL, user: String, password: String, timeout: Int = 12) async throws -> [Entry] {
        let media = VLCMedia(url: url)
        if !user.isEmpty {
            media.addOptions(["smb-user": user, "smb-pwd": password])
        }
        let status = await parse(media, timeout: timeout)
        guard status == .done else {
            throw Failure(message: status == .timeout
                          ? "\(url.host ?? "Le serveur") ne répond pas."
                          : "Accès refusé ou dossier illisible. Vérifiez le nom d'utilisateur et le mot de passe.")
        }
        var out: [Entry] = []
        if let list = media.subitems {
            for i in 0..<list.count {
                guard let sub = list.media(at: UInt(i)), let u = sub.url else { continue }
                let name = u.lastPathComponent.removingPercentEncoding ?? u.lastPathComponent
                if name.hasPrefix(".") || name.hasSuffix("$") { continue }   // cachés, partages d'administration
                out.append(Entry(name: name, url: u, isFolder: sub.mediaType == .directory))
            }
        }
        return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// VLC lit le dossier en tâche de fond : on attend la fin.
    private static func parse(_ media: VLCMedia, timeout: Int) async -> VLCMediaParsedStatus {
        let options = VLCMediaParsingOptions([.parseNetwork])
        _ = media.parse(options: options, timeout: Int32(timeout * 1000))
        let deadline = Date().addingTimeInterval(Double(timeout) + 2)
        while Date() < deadline {
            let s = media.parsedStatus
            if s == .done || s == .failed || s == .timeout || s == .skipped { return s }
            // Annulée (bibliothèque relue entre-temps) : on arrête VLC et on sort, au lieu de tourner
            // à vide (Task.sleep rend la main tout de suite une fois la tâche annulée).
            do { try await Task.sleep(nanoseconds: 150_000_000) } catch {
                media.parseStop()
                return .skipped
            }
        }
        media.parseStop()
        return .timeout
    }

    /// Les films de tous les dossiers ajoutés, sous-dossiers compris (quatre niveaux). Nil quand aucun
    /// serveur n'a pu être lu : la bibliothèque garde alors ceux de la dernière fois.
    /// Les extraits et bandes-annonces rangés avec les films, reconnus à un mot entier du nom.
    static let extraPattern = "(?i)(^|[^\\p{L}])(sample|trailer|bande[- ]annonce|extrait)([^\\p{L}]|$)"

    static func items(options: LibraryScanner.Options) async -> [MediaItem]? {
        let all = shares
        guard !all.isEmpty else { return [] }
        var found: [MediaItem] = []
        var reached = false
        for share in all {
            guard let root = share.url else { continue }
            let pwd = password(host: share.host, user: share.user) ?? ""
            var queue: [(URL, Int)] = [(root, 0)]
            var rootOK = false
            while let (folder, depth) = queue.first {
                queue.removeFirst()
                if Task.isCancelled { return nil }
                guard let entries = try? await list(folder, user: share.user, password: pwd) else { continue }
                if folder == root { rootOK = true }
                for e in entries {
                    if e.isFolder {
                        if depth < 4 { queue.append((e.url, depth + 1)) }
                        continue
                    }
                    let ext = e.url.pathExtension.lowercased()
                    let isVideo = FilenameParser.videoExtensions.contains(ext)
                    guard isVideo || (FilenameParser.audioExtensions.contains(ext) && options.includeAudio) else { continue }
                    // Les extraits et bandes-annonces sont reconnus à leur nom (la taille n'est pas donnée).
                    if options.skipSmallFiles, isVideo,
                       e.name.range(of: Self.extraPattern, options: .regularExpression) != nil { continue }
                    let parent = e.url.deletingLastPathComponent()
                    let hint = folder == root ? nil : (parent.lastPathComponent.removingPercentEncoding ?? parent.lastPathComponent)
                    found.append(MediaItem(url: e.url, parsed: FilenameParser.parse(url: e.url, folderHint: hint),
                                           fileSize: 0, modified: .distantPast))
                }
            }
            if rootOK { reached = true }
        }
        return reached ? found : nil
    }

    // MARK: Trouver les ordinateurs

    /// Les ordinateurs et NAS qui partagent des fichiers sur le Wi-Fi (Bonjour _smb._tcp).
    @MainActor
    final class Browser: ObservableObject {
        struct Computer: Identifiable, Hashable {
            let name: String
            let endpoint: NWEndpoint
            var id: String { name }
        }

        @Published private(set) var computers: [Computer] = []
        private var browser: NWBrowser?

        func start() {
            stop()
            let b = NWBrowser(for: .bonjour(type: "_smb._tcp", domain: nil), using: .tcp)
            b.browseResultsChangedHandler = { [weak self] results, _ in
                let list = results.compactMap { r -> Computer? in
                    guard case .service(let name, _, _, _) = r.endpoint else { return nil }
                    return Computer(name: name, endpoint: r.endpoint)
                }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                Task { @MainActor in self?.computers = list }
            }
            b.start(queue: .main)
            browser = b
        }

        func stop() { browser?.cancel(); browser = nil }

        /// Laisse passer un seul appel, d'où qu'il vienne (réponse, délai dépassé).
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func claim() -> Bool { lock.withLock { defer { done = true }; return !done } }
    }

    /// L'adresse de l'ordinateur (nom.local ou IP), trouvée en s'y connectant un instant. En IPv4 quand
    /// on le demande : un serveur (Jellyfin) n'écoute souvent qu'en IPv4, et l'adresse IPv6 de lien
    /// local qu'iOS choisit d'abord ne le joint pas.
        func host(of computer: Computer, ipv4: Bool = false) async -> String? {
            await withCheckedContinuation { (done: CheckedContinuation<String?, Never>) in
                let parameters = NWParameters.tcp
                if ipv4, let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
                    ip.version = .v4
                }
                let connection = NWConnection(to: computer.endpoint, using: parameters)
                let once = Once()
                let finish: @Sendable (String?) -> Void = { value in
                    guard once.claim() else { return }
                    connection.cancel()
                    done.resume(returning: value)
                }
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        if case .hostPort(let host, _) = connection.currentPath?.remoteEndpoint {
                            var text = "\(host)"
                            if let pct = text.firstIndex(of: "%") { text = String(text[..<pct]) }   // IPv6 : %en0
                            if text.contains(":") { text = "[\(text)]" }
                            finish(text)
                        } else { finish(nil) }
                    case .failed, .cancelled: finish(nil)
                    default: break
                    }
                }
                connection.start(queue: .main)
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) { finish(nil) }
            }
        }
    }

    // MARK: Trousseau

    private static func query(host: String, user: String) -> [String: Any] {
        [kSecClass as String: kSecClassInternetPassword,
         kSecAttrServer as String: host.lowercased(),
         kSecAttrAccount as String: user,
         kSecAttrProtocol as String: kSecAttrProtocolSMB]
    }

    static func password(host: String, user: String) -> String? {
        var q = query(host: host, user: user)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func savePassword(_ value: String?, host: String, user: String) {
        SecItemDelete(query(host: host, user: user) as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var item = query(host: host, user: user)
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(item as CFDictionary, nil)
    }
}

/// Les adresses (nom.local) des appareils qui annoncent un service sur le Wi-Fi.
enum BonjourHosts {
    @MainActor
    static func find(types: [String], seconds: Double) async -> [String] {
        var browsers: [NWBrowser] = []
        var endpoints: [NWEndpoint] = []
        for type in types {
            let b = NWBrowser(for: .bonjour(type: type, domain: nil), using: .tcp)
            b.browseResultsChangedHandler = { results, _ in
                MainActor.assumeIsolated { endpoints += results.map(\.endpoint) }
            }
            b.start(queue: .main)
            browsers.append(b)
        }
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        browsers.forEach { $0.cancel() }
        // Chaque ordinateur (souvent annoncé une fois par interface) résolu en même temps que les autres.
        var hosts: [String] = []
        await withTaskGroup(of: String?.self) { group in
            for endpoint in endpoints {
                guard case .service(let name, _, _, _) = endpoint else { continue }
                let probe = SMBLibrary.Browser.Computer(name: name, endpoint: endpoint)
                group.addTask { @MainActor in await SMBLibrary.Browser().host(of: probe, ipv4: true) }
            }
            for await host in group { if let host, !hosts.contains(host) { hosts.append(host) } }
        }
        return hosts
    }
}
