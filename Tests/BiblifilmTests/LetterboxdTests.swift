import WebKit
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

    // MARK: - The page itself (never the real site)

    @MainActor private func loaded(_ html: String) async throws -> LetterboxdPage {
        let page = LetterboxdPage(item("The.Matrix.1999.mkv"))
        page.webView.loadHTMLString(html, baseURL: nil)
        for _ in 0..<100 where page.webView.title != "ok" { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(page.webView.title, "ok")
        return page
    }

    @MainActor func testTheSiteGetsTheAnswerGivenToItsQuestion() async throws {
        let page = try await loaded("<title>ok</title>")
        for answer in [true, false] {
            page.webView.evaluateJavaScript("setTimeout(() => { document.title = 'got ' + confirm('Delete?') }, 0); 1", completionHandler: nil)
            for _ in 0..<100 where page.question == nil { try await Task.sleep(nanoseconds: 20_000_000) }
            XCTAssertEqual(page.question?.text, "Delete?")
            XCTAssertEqual(page.question?.canRefuse, true)
            page.reply(answer)
            page.reply(!answer)     // a second answer changes nothing
            for _ in 0..<100 where page.webView.title != "got \(answer)" { try await Task.sleep(nanoseconds: 20_000_000) }
            XCTAssertEqual(page.webView.title, "got \(answer)")
            XCTAssertNil(page.question)
        }
    }

    @MainActor func testAClosedPageGivesItsMemoryBack() async throws {
        weak var page: LetterboxdPage?
        weak var web: AnyObject?
        do {
            let opened = try await loaded("<title>ok</title>")
            page = opened; web = opened.webView
        }
        for _ in 0..<60 where page != nil || web != nil { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertNil(page)
        XCTAssertNil(web)
    }
}
