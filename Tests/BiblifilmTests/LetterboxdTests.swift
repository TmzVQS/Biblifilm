import XCTest
@testable import Biblifilm

final class LetterboxdTests: XCTestCase {
    private func item(_ name: String, _ meta: MediaMetadata? = nil) -> MediaItem {
        let url = URL(fileURLWithPath: "/tmp/\(name)")
        return MediaItem(url: url, parsed: FilenameParser.parse(url: url), fileSize: 0, modified: .now, metadata: meta)
    }

    func testAnIdentifiedFilmOpensItsOwnPage() {
        var meta = MediaMetadata(); meta.tmdbID = 603
        XCTAssertEqual(Letterboxd.page(for: item("The.Matrix.1999.mkv", meta)).absoluteString,
                       "https://letterboxd.com/tmdb/603/")
    }

    func testAnUnidentifiedFilmIsSearchedByTitle() {
        XCTAssertEqual(Letterboxd.page(for: item("The.Matrix.1999.mkv")).absoluteString,
                       "https://letterboxd.com/search/films/The%20Matrix/")
        var miss = MediaMetadata(matched: false); miss.tmdbID = 603
        XCTAssertNil(Letterboxd.tmdbID(of: item("The.Matrix.1999.mkv", miss)))
    }

    func testAwkwardTitlesStayInOnePieceOfTheAddress() {
        XCTAssertEqual(Letterboxd.search("Face/Off").absoluteString, "https://letterboxd.com/search/films/Face%20Off/")
        let odd = Letterboxd.search("Où est-il ? #1").absoluteString
        XCTAssertFalse(odd.contains("?") || odd.contains("#"), odd)
    }

    func testOnlyLetterboxdCountsAsLetterboxd() {
        XCTAssertTrue(Letterboxd.isOwn(URL(string: "https://letterboxd.com/film/alien/")!))
        XCTAssertTrue(Letterboxd.isOwn(URL(string: "https://www.letterboxd.com/")!))
        XCTAssertFalse(Letterboxd.isOwn(URL(string: "https://notletterboxd.com/")!))
        XCTAssertFalse(Letterboxd.isOwn(URL(string: "https://letterboxd.com.example.org/")!))
    }
}
