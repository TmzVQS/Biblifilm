import Combine
import Foundation

/// Where a viewer got to in one film, as the server keeps it.
struct ServerWatchState: Codable, Hashable, Sendable {
    var position: Double = 0        // seconds; 0 once finished, as Jellyfin's own apps leave it
    var played = false
    var lastPlayed: Date?

    /// Never touched on the server.
    var isBlank: Bool { position <= 0 && !played && lastPlayed == nil }

    func sameSpot(as other: ServerWatchState) -> Bool {
        played == other.played && abs(position - other.position) < 1
    }

    /// Dates are compared to the second: the server does not keep them to the last decimal.
    func matches(_ other: ServerWatchState) -> Bool {
        guard sameSpot(as: other) else { return false }
        switch (lastPlayed, other.lastPlayed) {
        case (nil, nil): return true
        case (let a?, let b?): return abs(a.timeIntervalSince(b)) < 1
        default: return false
        }
    }
}

extension ServerWatchState {
    init(_ record: WatchRecord) {
        self.init(position: record.isResumable ? record.position : 0,
                  played: record.watched, lastPlayed: record.lastPlayed)
    }

    /// The local record for this state. `previous` fills in what the server does not say.
    func record(runtime: Double, previous: WatchRecord?) -> WatchRecord {
        var record = previous ?? WatchRecord(lastPlayed: .distantPast)
        if record.duration <= 0 { record.duration = runtime }
        record.watched = played
        record.position = position > 0 ? position : (played ? record.duration : 0)
        if let lastPlayed { record.lastPlayed = lastPlayed }
        return record
    }
}

/// Keeps the history the same on every device signed in to the same Jellyfin account: a series
/// left on one Mac is picked up on another, or on the iPad, at the same second.
///
/// The local history stays the reference for the app, with or without a server; this only carries
/// changes both ways. A small ledger remembers what the server and this device both knew at the
/// last exchange, which tells who changed since: one side, and its state is taken as it is; both,
/// and the later viewing wins.
@MainActor
final class WatchSync: ObservableObject {
    static let shared = WatchSync(store: .shared,
                                  ledgerURL: AppSettings.supportDirectory.appendingPathComponent("watch-sync.json"))

    static let enabledKey = "serverSync"
    static var isEnabled: Bool {
        (UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true) && MediaServer.isSignedIn
    }

    struct Ledger: Codable, Equatable {
        struct Entry: Codable, Equatable {
            var server: ServerWatchState
            var local: Date
        }
        var userId = ""
        var items: [String: Entry] = [:]
    }

    @Published private(set) var lastSync: Date?
    @Published private(set) var problem: String?

    private let store: WatchStore
    private let ledgerURL: URL
    private(set) var ledger: Ledger
    /// The server's item for each file, as of the last full exchange.
    private var itemIds: [String: String] = [:]
    private var libraryPaths: [String] = []
    /// Files whose record changed here and has not been sent yet.
    private var dirty = Set<String>()
    private var pushTask: Task<Void, Never>?
    private var pushDue: Date?
    private var running: Task<Void, Never>?
    /// An exchange was asked for and has not begun yet: a film opened now must still wait for it.
    private var requested = false
    private var syncAgain = false
    private var timer: Timer?
    private var lastAttempt: Date = .distantPast
    private var serverObserver: NSObjectProtocol?

    init(store: WatchStore, ledgerURL: URL) {
        self.store = store
        self.ledgerURL = ledgerURL
        ledger = (try? Data(contentsOf: ledgerURL))
            .flatMap { try? JSONDecoder().decode(Ledger.self, from: $0) } ?? Ledger()
        store.onChange = { [weak self] path, routine in self?.changed(path, routine: routine) }
    }

    // MARK: When

    /// At launch: from then on, what other devices did is also looked at every two minutes.
    func start() {
        guard timer == nil else { return }
        // Signed in or out.
        serverObserver = NotificationCenter.default.addObserver(
            forName: MediaServer.libraryChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.accountChanged() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.syncIfStale() }
        }
        syncIfStale()
    }

    /// Back in the app, or time has passed. Nothing to fetch under a film that is playing.
    func syncIfStale(after seconds: TimeInterval = 10) {
        guard Date().timeIntervalSince(lastAttempt) > seconds, !PlayerModel.shared.isPlaying else { return }
        request()
    }

    private func request() {
        requested = true
        Task { await sync() }
    }

    func accountChanged() {
        problem = nil
        if Self.isEnabled { request() } else {
            itemIds = [:]
            dirty = []
            lastSync = nil
        }
    }

    /// The library was read: its films may have a history on the server.
    func libraryChanged(paths: [String]) {
        guard Set(paths) != Set(libraryPaths) else { return }
        libraryPaths = paths
        request()
    }

    private func changed(_ path: String, routine: Bool) {
        // Not a film of the server, or not signed in: nothing to tell. (Asking the Keychain here would
        // do it every two seconds of a film.)
        guard itemIds[path] != nil else { return }
        dirty.insert(path)
        // A film playing on is told every 15 seconds; a pause, a stop or "vu" within a second.
        let due = Date().addingTimeInterval(routine ? 15 : 1)
        if let pushDue, pushDue <= due { return }
        pushDue = due
        pushTask?.cancel()
        pushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, due.timeIntervalSinceNow) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.pushDue = nil
            await self.pushDirty()
        }
    }

    // MARK: Sending what changed here

    private func pushDirty() async {
        guard Self.isEnabled, running == nil else { return }   // a full exchange sends the rest when it ends
        let pending = takeDirty()
        await send(pending)
    }

    private struct Push: Sendable {
        let id: String
        let state: ServerWatchState
        let local: Date
    }

    /// The states to send. A file the server is not known to have is left to the next full exchange.
    private func takeDirty() -> [Push] {
        let paths = dirty
        dirty = []
        return paths.compactMap { path in
            guard let id = itemIds[path], let record = store.record(for: path) else { return nil }
            return Push(id: id, state: ServerWatchState(record), local: record.lastPlayed)
        }
    }

    /// Sends a few at a time. What fails is not lost: the ledger does not know it, so the next full
    /// exchange sees the change again.
    private func send(_ pushes: [Push]) async {
        guard !pushes.isEmpty else { return }
        var failure: String?
        await withTaskGroup(of: (Push, String?).self) { group in
            var waiting = pushes.makeIterator()
            func next() {
                guard let push = waiting.next() else { return }
                group.addTask {
                    do { try await MediaServer.saveWatchState(push.state, itemId: push.id); return (push, nil) }
                    catch { return (push, error.localizedDescription) }
                }
            }
            for _ in 0..<4 { next() }
            while let (push, error) = await group.next() {
                if let error { failure = error } else {
                    ledger.items[push.id] = .init(server: push.state, local: push.local)
                }
                // The server is gone: no use waiting for each of the others to time out.
                if failure == nil { next() }
            }
        }
        problem = failure
        if failure == nil { lastSync = .now }
        saveLedger()
    }

    /// The app is quitting or going to the background: what is left to send, as one piece of work
    /// the caller can wait for without the main thread.
    func flush() -> @Sendable () async -> Void {
        guard Self.isEnabled, !dirty.isEmpty else { return {} }
        pushTask?.cancel()
        pushDue = nil
        let pushes = takeDirty()
        return {
            await withTaskGroup(of: Void.self) { group in
                for push in pushes {
                    group.addTask { try? await MediaServer.saveWatchState(push.state, itemId: push.id) }
                }
            }
        }
    }

    // MARK: The full exchange

    func sync() async {
        requested = false
        guard Self.isEnabled else { return }
        if let running {
            syncAgain = true
            await running.value
            return
        }
        let task = Task {
            repeat {
                syncAgain = false
                await exchange()
            } while syncAgain
            running = nil
        }
        running = task
        await task.value
        if !dirty.isEmpty { await pushDirty() }
    }

    // MARK: Before a film opens

    /// Not asked again for a film opened right after an exchange, nor while the server is away.
    var needsCatchUp: Bool {
        guard requested || running != nil || Date().timeIntervalSince(lastAttempt) > (problem == nil ? 10 : 60) else { return false }
        return Self.isEnabled
    }

    /// Opening a film before the history has arrived would start it at the old spot, and then pass
    /// that off as the latest viewing. So it is waited for -- two seconds at most: a server that is
    /// slow or away must not hold the film back.
    func catchUp() async {
        var done = false
        Task { await sync(); done = true }
        let limit = Date().addingTimeInterval(2)
        while !done, Date() < limit, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    private func exchange() async {
        lastAttempt = .now
        guard let userId = MediaServer.userId else { return }
        let entries: [MediaServer.WatchEntry]
        do { entries = try await MediaServer.watchEntries() } catch {
            problem = error.localizedDescription
            return
        }
        // Another account has another history: nothing known about the first applies to it.
        if ledger.userId != userId { ledger = Ledger(userId: userId) }

        let records = store.records, paths = libraryPaths, known = ledger
        let plan = await Task.detached(priority: .utility) {
            Self.plan(entries: entries, records: records, libraryPaths: paths, ledger: known)
        }.value
        guard MediaServer.userId == userId else { return }   // signed out meanwhile

        itemIds = plan.itemIds
        var applied: [String: WatchRecord] = [:]
        for pull in plan.pulls {
            // Watched here while the server was answering: that is newer, the next exchange settles it.
            guard pull.paths.allSatisfy({ store.record(for: $0) == records[$0] }) else { syncAgain = true; continue }
            for path in pull.paths { applied[path] = pull.record }
            ledger.items[pull.id] = .init(server: pull.server, local: pull.record.lastPlayed)
        }
        for (id, entry) in plan.settled { ledger.items[id] = entry }
        if !applied.isEmpty {
            store.apply(applied)
            PlayerModel.shared.historyChanged(applied)
        }
        problem = nil
        lastSync = .now
        saveLedger()
        await send(plan.pushes.map { Push(id: $0.id, state: $0.state, local: $0.local) })
    }

    struct Plan: Sendable {
        var itemIds: [String: String] = [:]
        var pulls: [(id: String, paths: [String], record: WatchRecord, server: ServerWatchState)] = []
        var pushes: [(id: String, state: ServerWatchState, local: Date)] = []
        /// Already the same on both sides.
        var settled: [String: Ledger.Entry] = [:]
    }

    /// Who has the later word on each film. Touches nothing: tests call it directly.
    nonisolated static func plan(entries: [MediaServer.WatchEntry], records: [String: WatchRecord],
                                 libraryPaths: [String], ledger: Ledger) -> Plan {
        var plan = Plan()
        let byName = Dictionary(grouping: entries) { MediaServer.nameKey($0.path) }
        let library = Set(libraryPaths)
        var pathsOf: [String: [String]] = [:]
        for path in library.union(records.keys) {
            guard let candidates = byName[MediaServer.nameKey(path)],
                  let entry = match(path, duration: records[path]?.duration ?? 0, among: candidates) else { continue }
            plan.itemIds[path] = entry.id
            pathsOf[entry.id, default: []].append(path)
        }

        for entry in entries {
            guard let paths = pathsOf[entry.id]?.sorted() else { continue }
            let server = entry.state
            let local = paths.compactMap { records[$0] }.max { $0.lastPlayed < $1.lastPlayed }
            func pull() {
                let record = server.record(runtime: entry.runtime, previous: local)
                plan.pulls.append((entry.id, paths, record, server))
            }
            guard let local else {
                if !server.isBlank { pull() }
                continue
            }
            let mine = ServerWatchState(local)
            if mine.matches(server) {
                plan.settled[entry.id] = .init(server: server, local: local.lastPlayed)
                continue
            }
            let base = ledger.items[entry.id]
            let changedHere = base.map { abs($0.local.timeIntervalSince(local.lastPlayed)) > 0.001 } ?? true
            let changedThere = base.map { !$0.server.matches(server) } ?? true
            switch (changedHere, changedThere) {
            case (false, false):
                break
            case (false, true):
                pull()
            case (true, false):
                plan.pushes.append((entry.id, mine, local.lastPlayed))
            case (true, true):
                if let there = server.lastPlayed, there > local.lastPlayed { pull() }
                else { plan.pushes.append((entry.id, mine, local.lastPlayed)) }
            }
        }
        return plan
    }

    /// The server's item for a file, or nil when only the name says so and the name says little:
    /// "Episode 1.mkv" exists in many series, and a history must not land on the wrong one.
    nonisolated static func match(_ path: String, duration: Double,
                                  among candidates: [MediaServer.WatchEntry]) -> MediaServer.WatchEntry? {
        guard let id = MediaServer.bestCandidate(for: path, among: candidates.map { ($0.id, $0.path) }),
              let entry = candidates.first(where: { $0.id == id }) else { return nil }
        if entry.path == path { return entry }
        let knowsLength = duration > 0 && entry.runtime > 0
        let sameLength = abs(duration - entry.runtime) < max(5, entry.runtime * 0.01)
        if knowsLength && !sameLength { return nil }
        if MediaServer.sharedFolders(path, entry.path) >= 2 { return entry }
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        return candidates.count == 1 && (knowsLength || name.count >= 20) ? entry : nil
    }

    private func saveLedger() {
        guard let data = try? JSONEncoder().encode(ledger) else { return }
        try? data.write(to: ledgerURL, options: .atomic)
    }
}
