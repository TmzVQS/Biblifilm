import XCTest
@testable import Biblifilm

/// The library's lists, the answers of the metadata services, and which file of the server is ours.
final class AuditTests: XCTestCase {
    private func item(_ path: String, _ title: String, kind: MediaKind = .movie, season: Int? = nil, episode: Int? = nil,
                      modified: TimeInterval = 0, series: String? = nil) -> MediaItem {
        var item = MediaItem(url: URL(fileURLWithPath: path),
                             parsed: ParsedName(title: title, kind: kind, season: season, episode: episode),
                             fileSize: 1, modified: Date(timeIntervalSince1970: modified))
        if let series { item.metadata = MediaMetadata(seriesTitle: series) }
        return item
    }

    // MARK: Lists

    @MainActor func testSearchWorksInRecentAdditionsAndInASeries() {
        let model = LibraryModel()
        let selection = model.selection
        defer { model.selection = selection }
        model.replaceItems([item("/a/Alien.mkv", "Alien", modified: 1), item("/a/Zodiac.mkv", "Zodiac", modified: 3),
                            item("/a/Brazil.mkv", "Brazil", modified: 2),
                            item("/s/x.S01E01.mkv", "Serie", kind: .episode, season: 1, episode: 1),
                            item("/s/pilote.S01E02.mkv", "Serie", kind: .episode, season: 1, episode: 2)])
        model.selection = .recent
        XCTAssertEqual(model.visibleEntries.prefix(3).map(\.displayTitle), ["Zodiac", "Brazil", "Alien"], "newest first")
        model.searchText = "bra"
        XCTAssertEqual(model.visibleItems.map(\.parsed.title), ["Brazil"])
        model.selection = .series("Serie")
        model.searchText = "pilote"
        XCTAssertEqual(model.visibleItems.map(\.filename), ["pilote.S01E02.mkv"])
    }

    /// The lists are kept between two redraws: they must still follow every change.
    @MainActor func testKeptListsFollowTheLibraryAndTheHistory() {
        let model = LibraryModel()
        let selection = model.selection
        defer { model.selection = selection }
        model.selection = .all
        let film = item("/audit/\(UUID().uuidString).mkv", "Alien")
        model.replaceItems([film])
        XCTAssertEqual(model.counts[.all], 1)
        XCTAssertEqual(model.visibleEntries.count, 1)
        XCTAssertEqual(model.counts[.continueWatching], 0)
        WatchStore.shared.update(path: film.id, position: 600, duration: 6000, routine: true)
        XCTAssertEqual(model.counts[.continueWatching], 1)
        WatchStore.shared.clearProgress(for: film)
        XCTAssertEqual(model.counts[.continueWatching], 0)
        model.replaceItems([film, item("/audit/b.mkv", "Brazil")])
        XCTAssertEqual(model.visibleEntries.count, 2)
        model.searchText = "alien"
        XCTAssertEqual(model.visibleEntries.count, 1)
    }

    func testAFilmJoinsTheSagaItsTitleStartsWith() {
        func film(_ title: String, saga: String? = nil) -> MediaItem {
            var f = item("/f/\(title).mkv", title, series: title)
            f.metadata?.collectionName = saga
            return f
        }
        let entries = LibraryEntry.build(from: [film("Vendredi 13", saga: "Vendredi 13 - Saga"), film("Vendredi 13 : Le retour"),
                                                film("Vendredi 130")])
        XCTAssertEqual(entries.compactMap { if case .season(let g) = $0 { return g.episodes.count } else { return nil } }, [2])
    }

    // MARK: Scan

    func testAFolderNamedLikeTheLibraryIsStillAHint() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "/Dark")
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let inner = root.appendingPathComponent("Dark")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        try Data([1]).write(to: inner.appendingPathComponent("01.mkv"))
        try Data([1]).write(to: root.appendingPathComponent("02.mkv"))
        let found = LibraryScanner.scan(root: root, options: .init(skipSmallFiles: false))
        XCTAssertEqual(found.first { $0.filename == "01.mkv" }?.parsed,
                       FilenameParser.parse(url: inner.appendingPathComponent("01.mkv"), folderHint: "Dark"))
        XCTAssertEqual(found.first { $0.filename == "02.mkv" }?.parsed,
                       FilenameParser.parse(url: root.appendingPathComponent("02.mkv"), folderHint: nil))
    }

    /// A folder removed while the library is being read again must not come back with the reading.
    @MainActor func testARemovedFolderStaysRemoved() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: base) }
        for (folder, count) in [("A", 1500), ("B", 3)] {
            let dir = base.appendingPathComponent(folder)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for i in 0..<count { try Data([1]).write(to: dir.appendingPathComponent("Film \(folder) \(i).mkv")) }
        }
        let settings = AppSettings.shared
        let before = (settings.libraryPaths, settings.autoFetchMetadata, settings.skipSmallFiles, settings.watchFolder)
        settings.libraryPaths = ["A", "B"].map { base.appendingPathComponent($0).path }
        settings.autoFetchMetadata = false
        settings.skipSmallFiles = false
        settings.watchFolder = false
        defer { (settings.libraryPaths, settings.autoFetchMetadata, settings.skipSmallFiles, settings.watchFolder) = before }
        let model = LibraryModel()
        func settle() async throws { repeat { try await Task.sleep(nanoseconds: 100_000_000) } while model.isScanning }
        model.rescan()
        try await settle()
        XCTAssertEqual(model.items.count, 1503)
        // Read again, with something new to say so; the folder goes while it is at it.
        try Data([1]).write(to: base.appendingPathComponent("A/Nouveau.mkv"))
        model.refreshIncrementally()
        try await Task.sleep(nanoseconds: 5_000_000)
        model.removeFolder(settings.libraryPaths[0])
        try await settle()
        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertEqual(model.items.count, 3)
        // The last folder too, in the middle of a scan: the app is not left "analysing".
        model.rescan()
        model.removeFolder(settings.libraryPaths[0])
        XCTAssertFalse(model.isScanning)
        XCTAssertEqual(model.items.count, 0)
    }

    // MARK: Metadata

    private final class Source: MetadataProvider, @unchecked Sendable {
        let name = "essai"
        var answer: Result<MediaMetadata?, Error>
        var asked = 0
        init(_ answer: Result<MediaMetadata?, Error>) { self.answer = answer }
        func lookup(_ parsed: ParsedName, language: String) async throws -> MediaMetadata? {
            asked += 1
            return try answer.get()
        }
    }

    func testAFailureIsNotRememberedAsUnknown() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        let source = Source(.failure(URLError(.notConnectedToInternet)))
        let service = MetadataService(cacheURL: file) { _ in [source] }
        let settings = MetadataSettings(tmdbKey: nil, language: "fr-FR")
        let film = ParsedName(title: "Alien", kind: .movie)
        do { _ = try await service.metadata(for: film, settings: settings); XCTFail("offline must be said") } catch {}
        let kept = await service.cached(film, language: "fr-FR")
        XCTAssertNil(kept, "offline is not an answer")

        source.answer = .success(MediaMetadata(seriesTitle: "Alien"))
        let found = try await service.metadata(for: film, settings: settings)
        XCTAssertEqual(found?.seriesTitle, "Alien")

        // A real "nobody knows it" is remembered, and not asked twice.
        let other = ParsedName(title: "Inconnu", kind: .movie)
        source.answer = .success(nil)
        source.asked = 0
        _ = try await service.metadata(for: other, settings: settings)
        let miss = await service.cached(other, language: "fr-FR")
        XCTAssertEqual(miss?.matched, false)
        _ = try await service.metadata(for: other, settings: settings)
        XCTAssertEqual(source.asked, 1)
    }

    func testTheSecondChoiceIsNotKeptWhenTheFirstFailed() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        let first = Source(.failure(MetadataError.badResponse(500))), second = Source(.success(MediaMetadata(seriesTitle: "The Sopranos")))
        let service = MetadataService(cacheURL: file) { _ in [first, second] }
        let settings = MetadataSettings(tmdbKey: "x", language: "fr-FR")
        let show = ParsedName(title: "Sopranos", kind: .episode, season: 1, episode: 1)
        let shown = try await service.metadata(for: show, settings: settings)
        XCTAssertEqual(shown?.seriesTitle, "The Sopranos")
        first.answer = .success(MediaMetadata(seriesTitle: "Les Soprano"))
        let better = try await service.metadata(for: show, settings: settings)
        XCTAssertEqual(better?.seriesTitle, "Les Soprano")
    }

    // MARK: Which file of the server

    func testAnotherSeriesEpisodeOfTheSameNameIsRefused() {
        let one = [(id: "a", path: "/srv/Serie A/Episode 1.mkv")]
        let away = MediaServer.bestCandidates(for: "/Volumes/M/Serie B/Episode 1.mkv", among: one)
        XCTAssertFalse(away.sameFolder)
        XCTAssertFalse(MediaServer.isSameFile(size: 10, theirs: 20, sameFolder: away.sameFolder, alone: true))
        XCTAssertTrue(MediaServer.isSameFile(size: 10, theirs: 10, sameFolder: false, alone: true))
        // In the folder of the same name: replaced since the server last looked, still ours.
        let same = MediaServer.bestCandidates(for: "/Volumes/M/Serie A/Episode 1.mkv", among: one)
        XCTAssertTrue(same.sameFolder)
        XCTAssertTrue(MediaServer.isSameFile(size: 10, theirs: 20, sameFolder: true, alone: true))
        // "Saison 1" in two series: both are looked at, the size tells.
        let two = [(id: "a", path: "/srv/A/Saison 1/01.mkv"), (id: "b", path: "/srv/B/Saison 1/01.mkv")]
        let tied = MediaServer.bestCandidates(for: "/Volumes/M/C/Saison 1/01.mkv", among: two)
        XCTAssertEqual(tied.ids, ["a", "b"])
        XCTAssertFalse(MediaServer.isSameFile(size: 10, theirs: 20, sameFolder: true, alone: false))
    }
}
