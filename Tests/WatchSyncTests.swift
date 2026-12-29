import XCTest
@testable import Biblifilm

final class WatchSyncTests: XCTestCase {
    private let folder = "/Volumes/Disk/Medias/Films/The.Show.S04/"
    private func episode(_ n: Int) -> String { folder + "The.Show.S04E0\(n).FRENCH.720p.mkv" }
    private func date(_ s: Double) -> Date { Date(timeIntervalSince1970: 1_790_000_000 + s) }
    private func entry(_ path: String, _ state: ServerWatchState = .init(), id: String = "a") -> MediaServer.WatchEntry {
        .init(id: id, path: path, runtime: 3000, state: state)
    }
    private func record(_ position: Double, at: Double, watched: Bool = false) -> WatchRecord {
        WatchRecord(position: position, duration: 3000, watched: watched, lastPlayed: date(at))
    }

    // MARK: Who wins

    func testFirstExchangeSendsTheHistoryAndTakesTheOther() {
        let plan = WatchSync.plan(
            entries: [entry(episode(6), id: "six"),
                      entry(episode(7), .init(position: 435, lastPlayed: date(50)), id: "seven")],
            records: [episode(6): record(3000, at: 10, watched: true)],
            libraryPaths: [episode(6), episode(7)], ledger: .init())
        XCTAssertEqual(plan.pushes.map(\.id), ["six"])
        XCTAssertEqual(plan.pushes.first?.state, .init(position: 0, played: true, lastPlayed: date(10)))
        XCTAssertEqual(plan.pulls.map(\.id), ["seven"])
        XCTAssertEqual(plan.pulls.first?.record.position, 435)
        XCTAssertEqual(plan.pulls.first?.record.duration, 3000)
    }

    func testTheLaterViewingWinsWhenBothChanged() {
        let local = [episode(7): record(500, at: 100)]
        func winner(_ serverDate: Double) -> WatchSync.Plan {
            WatchSync.plan(entries: [entry(episode(7), .init(position: 900, lastPlayed: date(serverDate)))],
                           records: local, libraryPaths: [], ledger: .init())
        }
        XCTAssertEqual(winner(200).pulls.count, 1)
        XCTAssertEqual(winner(200).pushes.count, 0)
        XCTAssertEqual(winner(20).pushes.count, 1)
        XCTAssertEqual(winner(20).pulls.count, 0)
    }

    /// Jellyfin's web page clears the date when a film is marked unseen: the ledger tells that the
    /// change is the server's, where dates alone would send "seen" back.
    func testUnseenOnTheServerIsTaken() {
        let seen = ServerWatchState(position: 0, played: true, lastPlayed: date(10))
        let ledger = WatchSync.Ledger(items: ["a": .init(server: seen, local: date(10))])
        let plan = WatchSync.plan(entries: [entry(episode(7))], records: [episode(7): record(3000, at: 10, watched: true)],
                                  libraryPaths: [], ledger: ledger)
        XCTAssertTrue(plan.pushes.isEmpty)
        XCTAssertEqual(plan.pulls.first?.record.watched, false)
        XCTAssertEqual(plan.pulls.first?.record.position, 0)
    }

    func testNothingMovesOnceTheSame() {
        let state = ServerWatchState(position: 435.0004, lastPlayed: date(50.3))
        let plan = WatchSync.plan(entries: [entry(episode(7), state)], records: [episode(7): record(435, at: 50)],
                                  libraryPaths: [episode(7)], ledger: .init())
        XCTAssertTrue(plan.pushes.isEmpty && plan.pulls.isEmpty)
        XCTAssertNotNil(plan.settled["a"])
    }

    // MARK: The same film

    func testAFilmIsTheSameWhenMoreThanAShortNameSaysSo() {
        let one = [entry("/srv/Serie A/Episode 1.mkv")]
        XCTAssertNil(WatchSync.match("/Users/x/Serie B/Episode 1.mkv", duration: 0, among: one))
        XCTAssertNil(WatchSync.match("/Users/x/Serie B/Episode 1.mkv", duration: 1400, among: one))
        XCTAssertNotNil(WatchSync.match("/Users/x/Serie B/Episode 1.mkv", duration: 3001, among: one))
        XCTAssertNotNil(WatchSync.match("/Volumes/Autre/Serie A/Episode 1.mkv", duration: 0, among: one))
        XCTAssertNil(WatchSync.match("/Volumes/Autre/Serie A/Episode 1.mkv", duration: 5000, among: one), "another cut")
        let release = [entry(episode(7))]
        XCTAssertNotNil(WatchSync.match("/Users/x/" + (episode(7) as NSString).lastPathComponent, duration: 0, among: release))
    }

    func testDates() {
        let dates = MediaServer.ServerDates()
        XCTAssertEqual(dates.read("2026-12-29T20:16:34.5519821Z"), dates.read("2026-12-29T21:16:34.551+01:00"))
        XCTAssertNotNil(dates.read("2026-12-29T20:16:34Z"))
        XCTAssertNil(dates.read(nil))
    }

    // MARK: Two devices and a real server

    /// BIBLIFILM_JELLYFIN_SYNC="adresse|id utilisateur|jeton" -- a server made for the test: it writes
    /// to the account's history. Its library: The.Show.S04E05 to E08, 3000 s each.
    @MainActor
    func testTwoDevicesShareTheirHistory() async throws {
        guard let spec = ProcessInfo.processInfo.environment["BIBLIFILM_JELLYFIN_SYNC"] else { throw XCTSkip("pas de serveur") }
        let parts = spec.components(separatedBy: "|")
        let defaults = UserDefaults.standard
        let saved = [MediaServer.addressKey, MediaServer.userIdKey, WatchSync.enabledKey].map { ($0, defaults.object(forKey: $0)) }
        defer {
            MediaServer.e2eToken = nil
            for (key, value) in saved { defaults.set(value, forKey: key) }
        }
        MediaServer.e2eToken = parts[2]
        defaults.set(parts[0], forKey: MediaServer.addressKey)
        defaults.set(parts[1], forKey: MediaServer.userIdKey)
        defaults.removeObject(forKey: WatchSync.enabledKey)

        let paths = try await MediaServer.watchEntries().map(\.path).filter { $0.contains("The.Show") }.sorted()
        XCTAssertEqual(paths.count, 4)
        for item in try await MediaServer.watchEntries() { try await MediaServer.saveWatchState(.init(lastPlayed: date(0)), itemId: item.id) }

        func device() -> (WatchStore, WatchSync) {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sync-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let store = WatchStore(fileURL: dir.appendingPathComponent("watch-state.json"))
            return (store, WatchSync(store: store, ledgerURL: dir.appendingPathComponent("watch-sync.json")))
        }
        // The other device mounts the same films elsewhere.
        let there = paths.map { $0.replacingOccurrences(of: "/media/", with: "/Volumes/Partage/") }
        let (air, airSync) = device(), (mini, miniSync) = device()
        airSync.libraryChanged(paths: paths)
        miniSync.libraryChanged(paths: there)
        await airSync.sync(); await miniSync.sync()

        // Each episode keeps its own spot, though the server believes they are all the same film.
        air.apply([:])
        air.update(path: paths[1], position: 2990, duration: 3000)
        air.update(path: paths[2], position: 435.676, duration: 3000)
        await airSync.sync(); await miniSync.sync()
        XCTAssertNil(airSync.problem)
        XCTAssertEqual(mini.records[there[1]]?.watched, true)
        XCTAssertEqual(mini.records[there[2]]?.position ?? 0, 435.676, accuracy: 0.01)
        XCTAssertEqual(mini.records[there[2]]?.watched, false)
        XCTAssertEqual(mini.records[there[2]]!.lastPlayed.timeIntervalSince(air.records[paths[2]]!.lastPlayed), 0, accuracy: 0.01)
        XCTAssertNotEqual(mini.records[there[0]]?.watched, true)
        XCTAssertNotEqual(mini.records[there[3]]?.watched, true)

        // A spot in the first minute is kept too (Jellyfin's own reports drop it). Then back again.
        mini.update(path: there[2], position: 2990, duration: 3000)
        mini.update(path: there[3], position: 42, duration: 3000)
        await miniSync.sync(); await airSync.sync()
        XCTAssertEqual(air.records[paths[2]]?.watched, true)
        XCTAssertEqual(air.resumePosition(for: MediaItem(url: URL(fileURLWithPath: paths[3]),
            parsed: FilenameParser.parse(url: URL(fileURLWithPath: paths[3])), fileSize: 1, modified: .now)) ?? 0, 42, accuracy: 0.01)

        // A change is sent by itself, without a full exchange; so is the last one at quitting.
        air.update(path: paths[3], position: 100, duration: 3000)
        try await Task.sleep(nanoseconds: 2_500_000_000)
        await miniSync.sync()
        XCTAssertEqual(mini.records[there[3]]?.position ?? 0, 100, accuracy: 0.01)
        air.update(path: paths[3], position: 130, duration: 3000)
        await airSync.flush()()
        await miniSync.sync()
        XCTAssertEqual(mini.records[there[3]]?.position ?? 0, 130, accuracy: 0.01)

        // Nothing left to say: a new exchange changes nothing.
        await airSync.sync(); await miniSync.sync()
        let before = (air.records, mini.records)
        await airSync.sync(); await miniSync.sync()
        XCTAssertEqual(air.records, before.0)
        XCTAssertEqual(mini.records, before.1)

        // No server: the viewing stays here and is sent when it is back.
        defaults.set("http://127.0.0.1:1", forKey: MediaServer.addressKey)
        air.update(path: paths[0], position: 700, duration: 3000)
        await airSync.sync()
        XCTAssertNotNil(airSync.problem)
        defaults.set(parts[0], forKey: MediaServer.addressKey)
        await airSync.sync(); await miniSync.sync()
        XCTAssertNil(airSync.problem)
        XCTAssertEqual(mini.records[there[0]]?.position ?? 0, 700, accuracy: 0.01)
    }
}
