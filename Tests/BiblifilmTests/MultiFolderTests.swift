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
}
