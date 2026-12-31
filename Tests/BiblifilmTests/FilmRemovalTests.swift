import XCTest
@testable import Biblifilm

final class FilmRemovalTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("removal-\(UUID().uuidString)/Films", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

    @discardableResult
    private func file(_ path: String, _ text: String = "x") throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
    private func targets(_ video: URL) -> [String] {
        let base = root.resolvingSymlinksInPath().path
        return FilmRemoval.targets(for: video, roots: [root.path])
            .map { $0.resolvingSymlinksInPath().path.replacingOccurrences(of: base, with: "") }.sorted()
    }
    private var left: [String] {
        (FileManager.default.enumerator(atPath: root.path)?.allObjects as? [String] ?? []).sorted()
    }
    private let sheet = "\u{FEFF}<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<movie>\n  <plot />\n  <lockdata>false</lockdata>\n</movie>"

    func testALooseFilmGoesWithItsOwnFilesOnly() throws {
        let alien = try file("Alien.mkv")
        for name in ["Alien.fr.srt", "Alien.nfo", "Alien-poster.jpg", "Alien-backdrop2.jpg",
                     "Alien.3.mkv", "Alien.3.fr.srt", "Alien.3-poster.jpg", "Aliens.mkv", "Aliens.srt", "Alien-2.srt", "Alien notes.txt", "Alien-vacances.jpg"] { try file(name) }
        XCTAssertEqual(targets(alien), ["/Alien-backdrop2.jpg", "/Alien-poster.jpg", "/Alien.fr.srt", "/Alien.mkv", "/Alien.nfo"])
    }

    func testAFilmAloneInItsFolderTakesIt() throws {
        let film = try file("Platoon.1986/Platoon.mkv")
        for name in ["folder.jpg", "movie.nfo", "Platoon.nfo", ".DS_Store", "Covers/front.jpg"] { try file("Platoon.1986/" + name) }
        XCTAssertEqual(targets(film), ["/Platoon.1986"])
        // Anything else in there, and the folder stays.
        try file("Platoon.1986/budget.xlsx")
        XCTAssertEqual(targets(film), ["/Platoon.1986/Platoon.mkv", "/Platoon.1986/Platoon.nfo"])
    }

    func testAFolderHoldingOtherFilmsStays() throws {
        let one = try file("Saga/Alien.mkv")
        try file("Saga/Suite/Aliens.mkv")
        XCTAssertEqual(targets(one), ["/Saga/Alien.mkv"])
    }

    func testTheLibraryFolderIsNeverATarget() throws {
        let only = try file("Seul.mkv")
        XCTAssertEqual(targets(only), ["/Seul.mkv"])
        // Nor a folder above another of the library's, nor one outside of it.
        let film = try file("A/Film.mkv")
        XCTAssertEqual(FilmRemoval.targets(for: film, roots: [root.path, root.path + "/A/Encore"]).count, 1)
        XCTAssertEqual(FilmRemoval.targets(for: film, roots: ["/ailleurs"]).map(\.lastPathComponent), ["Film.mkv"])
        XCTAssertEqual(FilmRemoval.targets(for: film, roots: []).map(\.lastPathComponent), ["Film.mkv"])
    }

    func testTheSameFilmInTwoFormatsKeepsItsFiles() throws {
        let film = try file("Film.avi")
        try file("Film.mkv"); try file("Film.srt")
        XCTAssertEqual(targets(film), ["/Film.avi"])
    }

    func testASeasonDeletedEpisodeByEpisodeTakesItsFolder() throws {
        let episodes = try ["Série S01/E1.mkv", "Série S01/E2.mkv"].map { try file($0) }
        try file("Série S01/E1.nfo"); try file("Série S01/note.nfo"); try file("Autre.mkv")
        for episode in episodes { try LibraryModel.removeFiles(of: episode, roots: [root.path], toTrash: false) }
        XCTAssertEqual(left, ["Autre.mkv"])
    }

    /// Jellyfin deletes the whole folder of a film it finds alone there, films of the subfolders included.
    func testRefusesWhatTheServerWouldTakeAlong() {
        let all = ["/m/Films/Seul.mkv", "/m/Films/Saga/Alien.mkv", "/m/Films/Saga/Suite/Aliens.mkv", "/m/Films/Matrix/1.mkv", "/m/Films/Matrix/2.mkv"]
        func refused(_ path: String, _ roots: [String]) -> Bool { FilmRemoval.wouldTakeOthers(path, all: all, roots: roots) }
        XCTAssertTrue(refused("/m/Films/Saga/Alien.mkv", ["/m/Films"]))
        XCTAssertFalse(refused("/m/Films/Saga/Suite/Aliens.mkv", ["/m/Films"]))
        XCTAssertFalse(refused("/m/Films/Matrix/1.mkv", ["/m/Films"]))
        XCTAssertFalse(refused("/m/Films/Seul.mkv", ["/m/Films/"]))
        XCTAssertTrue(refused("/m/Films/Seul.mkv", []), "folders unknown: no guessing")
    }

    func testFindsOnlyWhatTheServerWrote() throws {
        for name in ["Film (1989).mkv", "Film (1989)-poster.jpg", "Film (1989)-logo.png", "Film (1989).fr.srt", "Autre.mkv", "Autre-poster.jpg", "vacances.jpg",
                     "Platoon/Platoon.mkv", "Platoon/folder.jpg", "Platoon/backdrop.jpg", "Platoon/photo.jpg"] { try file(name) }
        try file("Film (1989).nfo", sheet); try file("Platoon/movie.nfo", sheet)
        try file("Platoon/Platoon.nfo", "░▒▓ TEAM ▓▒░"); try file("Autre.nfo", "<?xml version=\"1.0\"?><movie><title>Kodi</title></movie>")
        try file("Orphelin.nfo", sheet); try file("Orphelin-poster.jpg")
        let groups = ServerClutter.find(in: [root.path, root.path + "/Platoon"])
        XCTAssertEqual(groups.flatMap(\.files).map(\.lastPathComponent).sorted(),
                       ["Film (1989)-logo.png", "Film (1989)-poster.jpg", "Film (1989).nfo", "Orphelin-poster.jpg", "Orphelin.nfo", "backdrop.jpg", "folder.jpg", "movie.nfo"])
        let film = try XCTUnwrap(groups.first { $0.owner.hasSuffix("film (1989)") }), whole = try XCTUnwrap(groups.first { $0.isFolder })
        XCTAssertTrue(ServerClutter.describes(film, path: root.path + "/Film (1989).mkv"))
        XCTAssertFalse(ServerClutter.describes(film, path: root.path + "/Autre.mkv"))
        XCTAssertTrue(ServerClutter.describes(whole, path: root.path + "/Platoon/Platoon.mkv"))
    }

    /// Reads a real folder, writes nothing: BIBLIFILM_CLUTTER="dossier".
    func testCountsInARealFolder() throws {
        guard let path = ProcessInfo.processInfo.environment["BIBLIFILM_CLUTTER"] else { throw XCTSkip("non demandé") }
        let start = Date()
        let files = Set(ServerClutter.find(in: [path]).flatMap(\.files).map(\.path))
        print("CLUTTER", files.count, "en", Date().timeIntervalSince(start), "s")
        let rest = (FileManager.default.enumerator(atPath: path)?.allObjects as? [String] ?? [])
            .filter { ["nfo", "jpg", "png", "svg"].contains(($0 as NSString).pathExtension.lowercased()) && !files.contains(path + "/" + $0) }
        print("RESTE", rest.count); rest.prefix(60).forEach { print("RESTE", $0) }
    }

    /// With a real Jellyfin, a throwaway one: BIBLIFILM_REMOVAL_SERVER="adresse|utilisateur|mot de passe|dossier de films|dossier corbeille".
    @MainActor
    func testWithARealServer() async throws {
        guard let spec = ProcessInfo.processInfo.environment["BIBLIFILM_REMOVAL_SERVER"]?.components(separatedBy: "|") else { throw XCTSkip("non demandé") }
        let films = spec[3], trash = URL(fileURLWithPath: spec[4], isDirectory: true)
        MediaServer.isE2E = true
        let defaults = UserDefaults.standard
        let saved = [MediaServer.enabledKey, MediaServer.addressKey, MediaServer.userKey, MediaServer.userIdKey].map { ($0, defaults.object(forKey: $0)) }
        let base = HomeServer.base
        defer {
            MediaServer.e2eToken = nil; MediaServer.isE2E = false; HomeServer.base = base
            for (key, value) in saved { defaults.set(value, forKey: key) }
        }
        HomeServer.base = URL(string: spec[0])!
        try await MediaServer.signIn(address: spec[0], user: spec[1], password: spec[2])
        defaults.set(true, forKey: MediaServer.enabledKey)
        var places = HomeServer.Places()
        places.discard = { for url in $0 { try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(UUID().uuidString + url.lastPathComponent)) } }
        let server = HomeServer(places: places)
        await server.refresh()
        XCTAssertEqual(server.state, .ready)
        await server.lookForClutter()
        print("AVANT", server.clutter ?? -1)
        XCTAssertGreaterThan(server.clutter ?? 0, 0)
        await server.tidy()
        XCTAssertNil(server.problem)
        XCTAssertEqual(server.clutter, 0)

        let listed = try await MediaServer.watchEntries().map(\.path)
        func size(_ path: String) -> Int64 { ((try? FileManager.default.attributesOfItem(atPath: path)[.size]) as? NSNumber)?.int64Value ?? 0 }
        let alien = try XCTUnwrap(listed.first { $0.hasSuffix("/Alien (1979).mkv") })
        do {
            try await MediaServer.delete(URL(fileURLWithPath: alien), size: size(alien))
            XCTFail("would take Aliens along")
        } catch { print("REFUS", error.localizedDescription) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: alien))
        // Known here under another path, as from another Mac.
        let vice = try XCTUnwrap(listed.first { $0.contains("Vice") })
        do {
            try await MediaServer.delete(URL(fileURLWithPath: "/Volumes/NAS/" + (vice as NSString).lastPathComponent), size: 1)
            XCTFail("another file of the same name")
        } catch { print("REFUS", error.localizedDescription) }
        try await MediaServer.delete(URL(fileURLWithPath: "/Volumes/NAS/" + (vice as NSString).lastPathComponent), size: size(vice))
        XCTAssertFalse(FileManager.default.fileExists(atPath: vice))
        XCTAssertTrue(FileManager.default.fileExists(atPath: films + "/Mes notes.txt"))
    }
}
