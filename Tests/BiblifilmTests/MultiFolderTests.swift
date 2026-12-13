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
}
