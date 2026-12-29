import XCTest
@testable import Biblifilm

final class HomeServerTests: XCTestCase {
    func testPicksTheImageInTheListing() {
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "amd64"
        #endif
        let page = #"<a href="jellyfin_12.4-\#(arch).tar.xz">x</a><a href="jellyfin_12.4-\#(arch).dmg">y</a>"#
        XCTAssertEqual(HomeServer.imageName(in: page), "jellyfin_12.4-\(arch).dmg")
        XCTAssertNil(HomeServer.imageName(in: "<html>maintenance</html>"))
    }

    /// Any other app, however well signed, is not Jellyfin.
    func testRefusesAnAppThatIsNotJellyfin() {
        XCTAssertThrowsError(try HomeServer.verify(URL(fileURLWithPath: "/System/Applications/Calculator.app")))
    }

    func testTheSameFileInAFolderAndOnTheServer() {
        func item(_ path: String, _ size: Int64) -> MediaItem {
            let url = URL(fileURLWithPath: path)
            return MediaItem(url: url, parsed: FilenameParser.parse(url: url), fileSize: size, modified: .now)
        }
        XCTAssertTrue(LibraryModel.isSameFile(item("/Volumes/Films/A/Film.mkv", 10), item("/srv/medias/a/film.mkv", 10)))
        XCTAssertFalse(LibraryModel.isSameFile(item("/Volumes/A/Episode 1.mkv", 10), item("/srv/B/Episode 1.mkv", 11)))
        XCTAssertFalse(LibraryModel.isSameFile(item("/Volumes/A/Episode 1.mkv", 10), item("/srv/B/Episode 1.mkv", 0)))
        XCTAssertTrue(LibraryModel.isSameFile(item("/Volumes/A/Episode 1.mkv", 10), item("/srv/A/Episode 1.mkv", 0)))
    }

    /// The whole life of a home server, with the real Jellyfin, in a folder of its own:
    /// BIBLIFILM_HOMESERVER="dossier de travail vide|dossier de films|nombre de vidéos". Downloads 165 MB
    /// and needs port 8096 free. Jellyfin only runs from /Applications: it is put there, and taken away
    /// at the end; its data stays in the work folder.
    @MainActor
    func testFromNothingToAServerAndBack() async throws {
        guard let spec = ProcessInfo.processInfo.environment["BIBLIFILM_HOMESERVER"]?.components(separatedBy: "|") else { throw XCTSkip("non demandé") }
        let work = URL(fileURLWithPath: spec[0], isDirectory: true), films = spec[1], expected = Int(spec[2])!
        try XCTSkipIf(FileManager.default.fileExists(atPath: "/Applications/Jellyfin.app"), "un vrai Jellyfin est installé")
        let home = work.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        // The session stays in memory: the Keychain holds the real one.
        MediaServer.isE2E = true
        let defaults = UserDefaults.standard
        let saved = [MediaServer.enabledKey, MediaServer.addressKey, MediaServer.userKey, MediaServer.userIdKey].map { ($0, defaults.object(forKey: $0)) }
        defer {
            MediaServer.e2eToken = nil
            MediaServer.isE2E = false
            for (key, value) in saved { defaults.set(value, forKey: key) }
        }
        var places = HomeServer.Places()
        places.launchAgents = work.appendingPathComponent("LaunchAgents", isDirectory: true)
        places.data = [home.appendingPathComponent("Library/Application Support/jellyfin", isDirectory: true)]
        places.environment = ["HOME": home.path, "CFFIXED_USER_HOME": home.path]
        places.looksEverywhere = false
        places.discard = { for url in $0 { try FileManager.default.removeItem(at: url) } }
        let server = HomeServer(places: places)

        await server.refresh()
        XCTAssertEqual(server.state, .absent)
        let start = Date()
        await server.setUp(user: "Élodie", password: "secret é&1", folders: [films])
        print("SETUP", Date().timeIntervalSince(start), "s;", server.videoCount ?? -1, "vidéos;", server.problem ?? "aucun problème")
        XCTAssertNil(server.problem)
        XCTAssertEqual(server.state, .ready)
        XCTAssertTrue(server.isConnectedHere && server.startsAtLogin && MediaServer.showsLibrary)
        XCTAssertEqual(server.videoCount, expected)
        XCTAssertEqual(server.folders, [films])
        let listed = await LibraryModel.serverItems(options: .init(includeAudio: true, skipSmallFiles: false))
        XCTAssertEqual(listed?.count, expected)

        // A viewing is kept on a server set up this way.
        let entry = try await MediaServer.watchEntries().first!
        try await MediaServer.saveWatchState(.init(position: 435, lastPlayed: Date(timeIntervalSince1970: 1_790_000_000)), itemId: entry.id)
        let kept = try await MediaServer.watchEntries().first { $0.id == entry.id }
        XCTAssertEqual(kept?.state.position ?? 0, 435, accuracy: 0.01)

        // Another folder, then without it.
        let more = work.appendingPathComponent("Encore, des films & séries", isDirectory: true)
        try FileManager.default.createDirectory(at: more, withIntermediateDirectories: true)
        XCTAssertEqual(server.missing(from: [films, films + "/Divers", more.path]), [more.path])
        await server.addFolders([more.path])
        XCTAssertNil(server.problem)
        XCTAssertEqual(Set(server.folders ?? []), [films, more.path])
        await server.removeFolder(more.path)
        XCTAssertNil(server.problem)
        XCTAssertEqual(server.folders, [films])

        // Setting up again must not touch the account that is there.
        await server.setUp(user: "autre", password: "autre-mot", folders: [])
        XCTAssertNotNil(server.problem)

        await server.stop()
        XCTAssertNil(server.problem)
        XCTAssertEqual(server.state, .stopped)
        await server.start()
        XCTAssertNil(server.problem)
        XCTAssertEqual(server.state, .ready)

        await server.remove(everything: true)
        XCTAssertNil(server.problem)
        XCTAssertEqual(server.state, .absent)
        XCTAssertFalse(MediaServer.isSignedIn || server.startsAtLogin)
        XCTAssertFalse(FileManager.default.fileExists(atPath: places.data[0].path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: films), "the films are not touched")
    }
}
