import AppKit
import Foundation
import Security

/// A Jellyfin server on this Mac, set up for someone who has never heard of one: fetched from
/// Jellyfin's own site, checked, installed, given an account and the library's folders, started with
/// the session. Everything it does by itself can also be done in Jellyfin's pages, a click away.
///
/// Jellyfin stays a separate program, with its own app, files and updates; Biblifilm only drives it.
@MainActor
final class HomeServer: ObservableObject {
    static let shared = HomeServer()

    enum State: Equatable {
        case checking
        /// No Jellyfin on this Mac.
        case absent
        /// Installed, not running.
        case stopped
        /// Running, never set up: no account yet.
        case needsSetup
        /// Running, with an account.
        case ready
    }

    enum Step: Int, CaseIterable {
        case download, install, start, account, folders, videos
        var title: String {
            switch self {
            case .download: return "Téléchargement de Jellyfin"
            case .install:  return "Vérification et installation"
            case .start:    return "Démarrage du serveur"
            case .account:  return "Création du compte"
            case .folders:  return "Ajout de vos dossiers"
            case .videos:   return "Recherche de vos vidéos"
            }
        }
    }

    @Published private(set) var state = State.checking
    @Published private(set) var step: Step?
    /// Of the download, 0...1.
    @Published private(set) var progress = 0.0
    @Published private(set) var problem: String?
    /// Folders the server reads, nil when it cannot be asked (not signed in to it).
    @Published private(set) var folders: [String]?
    /// Videos found at the end of a setup.
    @Published private(set) var videoCount: Int?
    @Published private(set) var busy = false
    /// Files Jellyfin left next to the films; nil until counted.
    @Published var clutter: Int?
    /// How far putting them away has got, 0...1.
    @Published var tidied: Double?

    /// Where things go; the tests give their own, so as never to touch a real server.
    struct Places {
        /// Jellyfin refuses to run from any other folder, ~/Applications included.
        var applications = URL(fileURLWithPath: "/Applications", isDirectory: true)
        var launchAgents = URL(fileURLWithPath: NSHomeDirectory() + "/Library/LaunchAgents", isDirectory: true)
        var data = ["/Library/Application Support/jellyfin", "/.local/share/jellyfin"].map { URL(fileURLWithPath: NSHomeDirectory() + $0, isDirectory: true) }
        /// Given to Jellyfin at launch.
        var environment: [String: String] = [:]
        /// Whether a Jellyfin installed elsewhere on this Mac counts.
        var looksEverywhere = true
        /// To the Trash: a mistake can be undone.
        var discard: ([URL]) async throws -> Void = { try await NSWorkspace.shared.recycle($0) }
    }
    private let places: Places
    func discard(_ files: [URL]) async throws { try await places.discard(files) }

    nonisolated static let bundleId = "Jellyfin.Server"
    /// The Jellyfin project's Apple developer team. An app signed by anyone else is refused.
    nonisolated static let team = "6YC6EAV7ES"
    static let localAddress = "http://127.0.0.1:8096"
    /// Changed by the tests only.
    static var base = URL(string: localAddress)!
    private static let library = "Films et séries"
    static let site = URL(string: "https://jellyfin.org/downloads/macos")!

    init(places: Places = Places()) { self.places = places }

    // MARK: What is there

    var app: URL? {
        let url = places.applications.appendingPathComponent("Jellyfin.app", isDirectory: true)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        return places.looksEverywhere ? NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleId) : nil
    }

    private var running: NSRunningApplication? {
        guard let app = app?.resolvingSymlinksInPath() else { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleId)
            .first { $0.bundleURL?.resolvingSymlinksInPath() == app }
    }

    /// Installed by Biblifilm or by hand, as an app it can start, stop and remove. A server run
    /// another way (Homebrew, a container) is used, never touched.
    var isManageable: Bool { app != nil }

    /// What to type on the iPad or another Mac.
    var addressForOthers: String? { MediaServer.localAddresses().first.map { "http://\($0):8096" } }

    /// Whether Biblifilm is signed in to the server of this Mac, rather than to another one.
    var isConnectedHere: Bool {
        guard MediaServer.isSignedIn, let host = MediaServer.baseURL(from: MediaServer.address)?.host else { return false }
        return Self.isThisMac(host)
    }

    static func isThisMac(_ host: String) -> Bool {
        ["127.0.0.1", "localhost", "::1"].contains(host.lowercased()) || MediaServer.localAddresses().contains(host)
    }

    /// What the server says of itself, once it really is there. While it starts, Jellyfin runs a small
    /// waiting server that already answers "System/Info/Public", then closes it: the branding is only
    /// known to the real one.
    private func info() async -> [String: Any]? {
        guard (try? await MediaServer.json(Self.base, "Branding/Configuration", token: nil, timeout: 3)) != nil else { return nil }
        return await publicInfo()
    }

    private func publicInfo() async -> [String: Any]? {
        guard let answer = try? await MediaServer.json(Self.base, "System/Info/Public", token: nil, timeout: 3),
              MediaServer.string(answer, "Id") != nil else { return nil }
        return answer
    }

    func refresh() async {
        if let info = await info() {
            state = MediaServer.bool(info, "StartupWizardCompleted") == false ? .needsSetup : .ready
        } else {
            state = app == nil ? .absent : .stopped
        }
        folders = state == .ready && isConnectedHere ? try? await serverFolders() : nil
    }

    // MARK: Setting up

    /// From nothing, or from wherever a previous attempt stopped, to a server that is ready and
    /// signed in to.
    func setUp(user: String, password: String, folders: [String]) async {
        await run { [self] in
            videoCount = nil
            await refresh()
            if state == .absent {
                try await install()
                state = .stopped
            }
            if state == .stopped {
                step = .start
                try await launch()
            }
            guard state == .needsSetup else {
                // Its account is not ours to create, nor its password to guess.
                throw MediaServer.Failure(message: "Ce serveur a déjà un compte. Connectez-vous avec, plus haut dans cette page.")
            }
            step = .account
            try await createAccount(user: user, password: password)
            try await MediaServer.signIn(address: Self.localAddress, user: user, password: password)
            UserDefaults.standard.set(true, forKey: MediaServer.enabledKey)
            state = .ready
            step = .folders
            for folder in folders { try await add(folder) }
            setStartsAtLogin(true)
            if !folders.isEmpty {
                step = .videos
                videoCount = await scan()
            }
            self.folders = try? await serverFolders()
            // The films were not there yet when signing in announced them.
            NotificationCenter.default.post(name: MediaServer.libraryChanged, object: nil)
        }
    }

    func run(_ work: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        problem = nil
        do { try await work() } catch { problem = error.localizedDescription }
        busy = false
        step = nil
    }

    private func createAccount(user: String, password: String) async throws {
        func post(_ path: String, _ body: [String: Any]) async throws {
            try await MediaServer.send(Self.base, path, method: "POST", body: body, token: nil)
        }
        let locale = Locale.current
        try await post("Startup/Configuration", [
            "ServerName": Host.current().localizedName ?? "Mac",
            "UICulture": locale.language.languageCode?.identifier ?? "fr",
            "MetadataCountryCode": locale.region?.identifier ?? "FR",
            "PreferredMetadataLanguage": locale.language.languageCode?.identifier ?? "fr",
        ])
        // Reading the first user is what creates it; it is then renamed.
        _ = try await MediaServer.json(Self.base, "Startup/User", token: nil)
        try await post("Startup/User", ["Name": user, "Password": password])
        // Reachable from the devices of the house; the router is not asked to open anything.
        try await post("Startup/RemoteAccess", ["EnableRemoteAccess": true, "EnableAutomaticPortMapping": false])
        try await post("Startup/Complete", [:])
    }

    // MARK: Download and install

    private func install() async throws {
        let target = places.applications
        // Before the download, not after.
        guard FileManager.default.isWritableFile(atPath: target.path) else {
            throw MediaServer.Failure(message: "Votre compte sur ce Mac ne peut pas ajouter d'application. Ouvrez Biblifilm depuis un compte administrateur pour installer Jellyfin.")
        }
        if let free = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, free < 1_500_000_000 {
            throw MediaServer.Failure(message: "Il faut au moins 1,5 Go de libre sur ce Mac pour installer Jellyfin.")
        }
        step = .download
        progress = 0
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("biblifilm-jellyfin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let image = work.appendingPathComponent("jellyfin.dmg")
        try await Self.download(try await Self.latestImage(), to: image) { [weak self] done in
            Task { @MainActor in self?.progress = done }
        }
        step = .install
        try await Task.detached { try Self.copyApp(from: image, work: work, to: target) }.value
    }

    #if arch(arm64)
    private nonisolated static let arch = "arm64"
    #else
    private nonisolated static let arch = "amd64"
    #endif

    /// The current stable version, as listed by Jellyfin's own download server.
    nonisolated static func latestImage() async throws -> URL {
        let folder = URL(string: "https://repo.jellyfin.org/files/server/macos/latest-stable/\(arch)/")!
        guard let (data, response) = try? await URLSession.shared.data(from: folder),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let name = imageName(in: String(decoding: data, as: UTF8.self)) else {
            throw MediaServer.Failure(message: "Le site de Jellyfin ne répond pas. Vérifiez la connexion à Internet, puis réessayez.")
        }
        return folder.appendingPathComponent(name)
    }

    nonisolated static func imageName(in page: String) -> String? {
        page.range(of: "jellyfin_[0-9][0-9.]*-\(arch)\\.dmg", options: .regularExpression).map { String(page[$0]) }
    }

    private nonisolated static func download(_ url: URL, to file: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        final class Watcher: NSObject, URLSessionTaskDelegate {
            var observation: NSKeyValueObservation?
            let report: @Sendable (Double) -> Void
            init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }
            func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
                observation = task.progress.observe(\.fractionCompleted) { [report] value, _ in report(value.fractionCompleted) }
            }
        }
        do {
            let (temporary, response) = try await URLSession.shared.download(from: url, delegate: Watcher(progress))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            try FileManager.default.moveItem(at: temporary, to: file)
        } catch {
            throw MediaServer.Failure(message: "Le téléchargement de Jellyfin a échoué : \(error.localizedDescription)")
        }
    }

    private nonisolated static func copyApp(from image: URL, work: URL, to folder: URL) throws {
        let mount = work.appendingPathComponent("image", isDirectory: true)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        try command("/usr/bin/hdiutil", "attach", "-nobrowse", "-readonly", "-noautoopen", "-quiet", "-mountpoint", mount.path, image.path)
        defer { try? command("/usr/bin/hdiutil", "detach", "-force", "-quiet", mount.path) }
        // Copied first, checked next, on the copy: what is checked is what will run.
        let copy = work.appendingPathComponent("Jellyfin.app", isDirectory: true)
        try command("/usr/bin/ditto", mount.appendingPathComponent("Jellyfin.app").path, copy.path)
        try verify(copy)
        let target = folder.appendingPathComponent("Jellyfin.app", isDirectory: true)
        try command("/usr/bin/ditto", copy.path, target.path)
    }

    /// Whole, unmodified, and signed by the Jellyfin project.
    nonisolated static func verify(_ app: URL) throws {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let rule = "anchor apple generic and identifier \"\(bundleId)\" and certificate leaf[subject.OU] = \"\(team)\""
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate), requirement) == errSecSuccess else {
            throw MediaServer.Failure(message: "Le fichier téléchargé n'est pas signé par Jellyfin : il n'a pas été installé.")
        }
    }

    private nonisolated static func command(_ tool: String, _ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw MediaServer.Failure(message: "L'installation de Jellyfin a échoué (\((tool as NSString).lastPathComponent), code \(process.terminationStatus)).")
        }
    }

    // MARK: Running

    func start() async { await run { [self] in step = .start; try await launch(); await refresh() } }

    func stop() async { await run { [self] in try await quit(); await refresh() } }

    private func launch() async throws {
        guard let app else { throw MediaServer.Failure(message: "Jellyfin n'est pas installé sur ce Mac.") }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.environment = places.environment
        _ = try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
        // The first start prepares its database: seconds on a recent Mac, more on a slow disk.
        for _ in 0..<120 {
            if let info = await info() {
                state = MediaServer.bool(info, "StartupWizardCompleted") == false ? .needsSetup : .ready
                return
            }
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
        throw MediaServer.Failure(message: "Jellyfin est lancé mais ne répond pas. Un autre programme utilise peut-être le port 8096.")
    }

    private func quit() async throws {
        guard let running else { return }
        running.terminate()
        for _ in 0..<40 {
            if running.isTerminated, await publicInfo() == nil { return }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        throw MediaServer.Failure(message: "Jellyfin ne s'est pas arrêté. Quittez-le depuis son icône dans la barre des menus, puis réessayez.")
    }

    // MARK: With the session

    private var agent: URL { places.launchAgents.appendingPathComponent("com.biblifilm.jellyfin.plist") }

    var startsAtLogin: Bool { FileManager.default.fileExists(atPath: agent.path) }

    func setStartsAtLogin(_ on: Bool) {
        objectWillChange.send()
        guard on, let app else { try? FileManager.default.removeItem(at: agent); return }
        let job: [String: Any] = ["Label": "com.biblifilm.jellyfin", "RunAtLoad": true,
                                  "ProgramArguments": ["/usr/bin/open", "-g", "-a", app.path]]
        try? FileManager.default.createDirectory(at: places.launchAgents, withIntermediateDirectories: true)
        try? PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0).write(to: agent, options: .atomic)
    }

    // MARK: Folders

    /// Folders of the library the server does not read yet. One inside another is read with it.
    func missing(from paths: [String]) -> [String] {
        guard let folders else { return [] }
        return paths.filter { path in !folders.contains { path == $0 || path.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") } }
    }

    func addFolders(_ paths: [String]) async {
        await run { [self] in
            step = .folders
            for path in paths { try await add(path) }
            step = .videos
            videoCount = await scan()
            folders = try await serverFolders()
            NotificationCenter.default.post(name: MediaServer.libraryChanged, object: nil)
        }
    }

    func removeFolder(_ path: String) async {
        await run { [self] in
            for library in try await libraries() where library.paths.contains(path) {
                // Jellyfin keeps an empty library otherwise.
                let whole = library.paths.count == 1
                let query = whole ? "name=\(Self.quoted(library.name))" : "name=\(Self.quoted(library.name))&path=\(Self.quoted(path))"
                try await MediaServer.send(Self.base, "Library/VirtualFolders\(whole ? "" : "/Paths")?\(query)&refreshLibrary=false",
                                           method: "DELETE", body: nil, token: MediaServer.token)
            }
            videoCount = await scan(expectsVideos: false)
            folders = try await serverFolders()
            NotificationCenter.default.post(name: MediaServer.libraryChanged, object: nil)
        }
    }

    private func libraries() async throws -> [(name: String, paths: [String])] {
        let data = try await MediaServer.send(Self.base, "Library/VirtualFolders", method: "GET", body: nil, token: MediaServer.token)
        let list = (try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
        return list.compactMap { entry in
            MediaServer.string(entry, "Name").map { ($0, MediaServer.value(entry, "Locations") as? [String] ?? []) }
        }
    }

    func serverFolders() async throws -> [String] { try await libraries().flatMap(\.paths) }

    private func add(_ path: String) async throws {
        let existing = try await libraries()
        guard !existing.contains(where: { $0.paths.contains(path) }) else { return }
        if existing.contains(where: { $0.name == Self.library }) {
            try await MediaServer.send(Self.base, "Library/VirtualFolders/Paths?refreshLibrary=false", method: "POST",
                                       body: ["Name": Self.library, "PathInfo": ["Path": path]], token: MediaServer.token)
        } else {
            // "Home videos": the one kind of library that lists every file as it is. The film and series
            // kinds leave out what they do not recognise, and fold several versions into one.
            // Biblifilm finds titles and posters by itself.
            let options: [String: Any] = ["PathInfos": [["Path": path]], "EnableRealtimeMonitor": true,
                                          // Its images and sheets stay with its own data, not among the films.
                                          "SaveLocalMetadata": false, "MetadataSavers": [String]()]
            try await MediaServer.send(Self.base, "Library/VirtualFolders?name=\(Self.quoted(Self.library))&collectionType=homevideos&refreshLibrary=false",
                                       method: "POST", body: ["LibraryOptions": options], token: MediaServer.token)
        }
    }

    private nonisolated static func quoted(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
    }

    /// Has the server look at its folders, and waits for the end, a minute or so at most: a large
    /// library goes on filling after that. Just after a folder is added, Jellyfin may look without
    /// seeing it yet, and find nothing: it is then asked again.
    private func scan(expectsVideos: Bool = true) async -> Int {
        var count = 0
        for _ in 0..<(expectsVideos ? 4 : 1) {
            _ = try? await MediaServer.send(Self.base, "Library/Refresh", method: "POST", body: nil, token: MediaServer.token)
            for _ in 0..<60 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if await isScanning() == false { break }
            }
            count = (try? await MediaServer.watchEntries().count) ?? count
            if count > 0 { break }
        }
        return count
    }

    private func isScanning() async -> Bool {
        guard let data = try? await MediaServer.send(Self.base, "ScheduledTasks", method: "GET", body: nil, token: MediaServer.token),
              let tasks = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return false }
        return tasks.contains { MediaServer.string($0, "Key") == "RefreshLibrary" && MediaServer.string($0, "State") != "Idle" }
    }

    // MARK: Removing

    /// Takes Jellyfin off this Mac; with `everything`, its accounts and settings too. The films are
    /// never touched, and Biblifilm keeps its own history.
    func remove(everything: Bool) async {
        await run { [self] in
            guard let app else { return }
            let wasHere = isConnectedHere
            try await quit()
            var targets = [app]
            if everything { targets += places.data.filter { FileManager.default.fileExists(atPath: $0.path) } }
            try await places.discard(targets)
            setStartsAtLogin(false)
            if wasHere {
                MediaServer.signOut()
                UserDefaults.standard.set(false, forKey: MediaServer.enabledKey)
            }
            videoCount = nil
            await refresh()
        }
    }
}
