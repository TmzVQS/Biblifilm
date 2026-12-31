import XCTest
@testable import Biblifilm

final class MultiFolderTests: XCTestCase {
    func testScansEveryFolderOnceAndReportsMissingOnes() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("biblifilm-multi-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        let films = temp.appendingPathComponent("Films"), series = temp.appendingPathComponent("NAS/Séries/Monster (2004)")
        for dir in [films, series] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        try Data().write(to: films.appendingPathComponent("Blade.Runner.2049.2017.1080p.mkv"))
        try Data().write(to: series.appendingPathComponent("Monster.2004.S01E01.MULTi.WEB.H264-FW.mkv"))

        let options = LibraryScanner.Options(includeAudio: true, skipSmallFiles: false)
        let missing = temp.appendingPathComponent("Débranché").path
        // The same file reached through two folders is listed once.
        let (items, absent) = LibraryModel.scanAll([films.path, temp.appendingPathComponent("NAS").path, missing, films.path],
                                                   options: options)
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(absent, [missing])
        let monster = try XCTUnwrap(items.first { $0.url.lastPathComponent.hasPrefix("Monster") })
        XCTAssertEqual(monster.parsed.kind, .episode)
        XCTAssertEqual(monster.parsed.year, 2004)
        XCTAssertNil(LibraryModel.remountURL(for: films), "a local folder needs no remounting")
    }

    func testSagaTitles() {
        XCTAssertEqual(SeasonGroup.sagaTitle("Freddy Krueger - Saga"), "Freddy Krueger")
        XCTAssertEqual(SeasonGroup.sagaTitle("Freddy Krueger\u{00A0}- Saga"), "Freddy Krueger")
        XCTAssertEqual(SeasonGroup.sagaTitle("Vendredi 13 – Collection"), "Vendredi 13")
        XCTAssertEqual(SeasonGroup.sagaTitle("Star Wars Collection"), "Star Wars")
        XCTAssertEqual(SeasonGroup.sagaTitle("Saga"), "Saga")
    }

    func testFilmsOfASagaShareOneTileOnlyFromTwo() {
        func film(_ name: String, _ year: Int, saga: String?) -> MediaItem {
            var item = MediaItem(url: URL(fileURLWithPath: "/f/\(name).mkv"),
                                 parsed: FilenameParser.parse(url: URL(fileURLWithPath: "/f/\(name).mkv")),
                                 fileSize: 0, modified: .now)
            item.metadata = MediaMetadata(seriesTitle: name, year: year, collectionName: saga)
            return item
        }
        let entries = LibraryEntry.build(from: [film("Vendredi 13 chapitre 2", 1981, saga: "Vendredi 13 - Saga"),
                                                film("Vendredi 13", 1980, saga: "Vendredi 13 - Saga"),
                                                film("Alien", 1979, saga: "Alien - Saga"),
                                                film("Heat", 1995, saga: nil)])
        let sagas = entries.compactMap { e -> SeasonGroup? in if case .season(let g) = e { return g }; return nil }
        XCTAssertEqual(sagas.map(\.seriesTitle), ["Vendredi 13"], "a lone film of a saga stays a film")
        XCTAssertEqual(sagas.first?.episodes.map { $0.metadata?.year }, [1980, 1981])
        XCTAssertEqual(entries.count, 3)
        XCTAssertEqual(LibraryEntry.build(from: [film("A", 1980, saga: "S"), film("B", 1981, saga: "S")], collections: false).count, 2)
    }

    func testAWholeSagaMovesIntoAnotherAndBack() throws {
        UserDefaults.standard.removeObject(forKey: SagaOverrides.key)
        defer { UserDefaults.standard.removeObject(forKey: SagaOverrides.key) }
        func film(_ title: String, _ year: Int, saga: String) -> MediaItem {
            let url = URL(fileURLWithPath: "/m/\(title) (\(year)).mkv")
            var item = MediaItem(url: url, parsed: FilenameParser.parse(url: url), fileSize: 1, modified: .now)
            item.metadata = MediaMetadata(seriesTitle: title, year: year, collectionName: saga)
            return item
        }
        func sagas(_ items: [MediaItem]) -> [SeasonGroup] {
            LibraryEntry.build(from: items).compactMap { if case .season(let g) = $0 { return g }; return nil }
        }
        let items = [film("Creed", 2015, saga: "Creed - Saga"), film("Creed II", 2018, saga: "Creed - Saga"),
                     film("Rocky", 1976, saga: "Rocky - Saga"), film("Rocky II", 1979, saga: "Rocky - Saga")]
        let creed = try XCTUnwrap(sagas(items).first { $0.seriesTitle == "Creed" })
        let editing = SagaEditing(saga: creed)
        XCTAssertEqual(editing.films.count, 2)

        for f in editing.films { SagaOverrides.set("Rocky", for: f) }
        XCTAssertEqual(sagas(items).map(\.seriesTitle), ["Rocky"])
        XCTAssertEqual(sagas(items).first?.episodes.map(\.displayTitle), ["Rocky", "Rocky II", "Creed", "Creed II"])

        for f in editing.films { SagaOverrides.set(nil, for: f) }
        XCTAssertEqual(Set(sagas(items).map(\.seriesTitle)), ["Creed", "Rocky"])
    }

    @MainActor func testASagaImageChosenByHand() async throws {
        UserDefaults.standard.removeObject(forKey: SagaPosters.key)
        defer { UserDefaults.standard.removeObject(forKey: SagaPosters.key) }
        func film(_ title: String, _ year: Int) -> MediaItem {
            let url = URL(fileURLWithPath: "/m/\(title) (\(year)).mkv")
            var item = MediaItem(url: url, parsed: FilenameParser.parse(url: url), fileSize: 1, modified: .now)
            item.metadata = MediaMetadata(seriesTitle: title, year: year, posterURL: "https://x/\(year)",
                                          collectionName: "Rocky - Saga", collectionPosterURL: "https://x/saga")
            return item
        }
        let items = [film("Rocky", 1976), film("Rocky II", 1979)]
        func saga() -> SeasonGroup? {
            for case .season(let g) in LibraryEntry.build(from: items) { return g }
            return nil
        }
        XCTAssertEqual(saga()?.posterURL, "https://x/saga")
        XCTAssertEqual(saga()?.knownPosters, ["https://x/saga", "https://x/1976", "https://x/1979"])

        let before = SagaOverrides.revision
        SagaPosters.set("https://x/1976", for: "Rocky")
        XCTAssertEqual(saga()?.posterURL, "https://x/1976")
        XCTAssertGreaterThan(SagaOverrides.revision, before, "the lists are worked out again")
        SagaPosters.rename("Rocky", to: "Balboa")
        XCTAssertEqual(SagaPosters.all, ["Balboa": "https://x/1976"])
        SagaPosters.set(nil, for: "Balboa")
        XCTAssertEqual(saga()?.posterURL, "https://x/saga")

        // From a file: copied, shown, and the copy removed with the choice; the original stays.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gif")
        try XCTUnwrap(Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7")).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let own = try XCTUnwrap(SagaPosters.importImage(file))
        let copy = try XCTUnwrap(SagaPosters.localFile(own))
        SagaPosters.set(own, for: "Rocky")
        let shown = await ArtworkCache.shared.image(for: own)
        XCTAssertNotNil(shown)
        SagaPosters.set(nil, for: "Rocky")
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertNil(SagaPosters.importImage(URL(fileURLWithPath: "/etc/hosts")))
    }

    func testRemakeJoinsItsSagaAndHandChoicesWin() {
        UserDefaults.standard.removeObject(forKey: SagaOverrides.key)
        defer { UserDefaults.standard.removeObject(forKey: SagaOverrides.key) }
        func film(_ file: String, _ title: String, _ year: Int, saga: String?) -> MediaItem {
            let url = URL(fileURLWithPath: "/f/\(file).mkv")
            var item = MediaItem(url: url, parsed: FilenameParser.parse(url: url), fileSize: 0, modified: .now)
            item.metadata = MediaMetadata(seriesTitle: title, year: year, collectionName: saga)
            return item
        }
        let first = film("Vendredi.13.1980", "Vendredi 13", 1980, saga: "Vendredi 13 - Saga")
        let seventh = film("Vendredi.13.Un.Nouveau.Defi.1988", "Vendredi 13, chapitre 7 : Un nouveau défi", 1988, saga: "Vendredi 13 - Saga")
        let remake = film("Friday.the.13th.2009", "Vendredi 13", 2009, saga: nil)
        let other = film("Vendredis.de.Paris.2010", "Vendredis de Paris", 2010, saga: nil)
        func sagas(_ items: [MediaItem]) -> [String: [Int]] {
            var out: [String: [Int]] = [:]
            for case .season(let g) in LibraryEntry.build(from: items) where g.isCollection {
                out[g.seriesTitle] = g.episodes.compactMap { $0.metadata?.year }
            }
            return out
        }
        XCTAssertEqual(sagas([first, seventh, remake, other]), ["Vendredi 13": [1980, 1988, 2009]],
                       "the remake joins, a film merely starting with the same letters does not")
        SagaOverrides.set("", for: remake)
        XCTAssertEqual(sagas([first, seventh, remake]), ["Vendredi 13": [1980, 1988]])
        SagaOverrides.set("Mes slashers", for: remake)
        SagaOverrides.set("Mes slashers", for: other)
        XCTAssertEqual(sagas([first, seventh, remake, other]), ["Vendredi 13": [1980, 1988], "Mes slashers": [2009, 2010]])
        SagaOverrides.set(nil, for: remake)
        XCTAssertFalse(SagaOverrides.hasOverride(remake))
    }

    @MainActor
    func testFrenchIsPreferredWhenNothingIsRemembered() throws {
        let label = try XCTUnwrap(PlayerModel.preferredAudioLabel)
        let wanted = try XCTUnwrap(TrackLanguage(label: label))
        XCTAssertEqual(wanted.code, String((UserDefaults.standard.string(forKey: "preferredLanguage") ?? "fr-FR").prefix(2)))
        XCTAssertEqual(TrackLanguage(label: "Français VFF AC3 5.1 - [French]")?.code, "fr")
    }
}
