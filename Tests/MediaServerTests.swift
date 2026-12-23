import XCTest
import MobileVLCKit
@testable import Biblifilm

final class MediaServerTests: XCTestCase {
    func testAddressesAndCasing() {
        XCTAssertEqual(MediaServer.baseURL(from: "mac-mini.local")?.absoluteString, "http://mac-mini.local:8096")
        XCTAssertEqual(MediaServer.baseURL(from: " http://192.168.1.20:8096/ ")?.absoluteString, "http://192.168.1.20:8096")
        XCTAssertEqual(MediaServer.baseURL(from: "https://films.exemple.fr")?.absoluteString, "https://films.exemple.fr")
        XCTAssertNil(MediaServer.baseURL(from: "  "))
        XCTAssertEqual(MediaServer.string(["accessToken": "a"], "AccessToken"), "a")
        XCTAssertEqual(MediaServer.string(["AccessToken": "b"], "AccessToken"), "b")
    }

    /// The same file, mounted on the Air and stored on the Mac mini.
    func testTheSameFileIsFoundFromAnotherMac() {
        let candidates = [
            (id: "remake", path: "/Volumes/Save Disk MSI/Medias/Films/Autres/Vendredi 13.mkv"),
            (id: "good", path: "/Volumes/Save Disk MSI/Medias/Films/Vendredi 13/Vendredi 13.mkv"),
        ]
        XCTAssertEqual(MediaServer.bestCandidate(for: "/Volumes/Medias/Films/Vendredi 13/Vendredi 13.mkv",
                                                 among: candidates), "good")
    }

    /// Against a real Jellyfin, when one is given: BIBLIFILM_JELLYFIN="adresse|utilisateur|mot de passe|chemin d'un film".
    @MainActor
    func testStreamsThroughARealServer() async throws {
        guard let spec = ProcessInfo.processInfo.environment["BIBLIFILM_JELLYFIN"] else { throw XCTSkip("pas de serveur") }
        let parts = spec.components(separatedBy: "|")
        defer { MediaServer.signOut() }
        do {
            try await MediaServer.signIn(address: parts[0], user: parts[1], password: "mauvais")
            XCTFail("a wrong password must be refused")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Nom d'utilisateur ou mot de passe incorrect.")
        }
        try await MediaServer.signIn(address: parts[0], user: parts[1], password: parts[2])
        XCTAssertTrue(MediaServer.isSignedIn)

        // Seen from another Mac: same file name and folder, another mount point.
        let film = URL(fileURLWithPath: parts[3])
        let elsewhere = URL(fileURLWithPath: "/Volumes/Medias/Films")
            .appendingPathComponent(film.deletingLastPathComponent().lastPathComponent)
            .appendingPathComponent(film.lastPathComponent)
        let stream = try await MediaServer.stream(for: elsewhere)
        print("SERVER audio", stream.audio, "subs", stream.subtitles)
        XCTAssertEqual(stream.audio.count, 2)
        let french = try XCTUnwrap(stream.audio.first { TrackLanguage(label: $0.name)?.code == "fr" })

        for (bitrate, subtitle) in [(4_000_000, stream.subtitles.first?.index), (120_000_000, nil)] {
            let session = UUID().uuidString
            let url = try XCTUnwrap(stream.url(audio: french.index, subtitle: subtitle, bitrate: bitrate, session: session))
            let player = VLCMediaPlayer()
            let media = VLCMedia(url: url)
            media.addOption(":network-caching=10000")
            media.addOption(":no-video")   // no window in a test; the stream is read all the same
            player.media = media
            player.play()
            let t0 = Date()
            while player.time.intValue < 2000 && Date().timeIntervalSince(t0) < 60 {
                try await Task.sleep(nanoseconds: 200_000_000)
            }
            print("SERVER", bitrate, "started after", Date().timeIntervalSince(t0), "length", player.media?.length.intValue ?? 0,
                  "audio", player.audioTrackNames ?? [])
            XCTAssertGreaterThan(player.time.intValue, 2000, "the stream plays")
            XCTAssertGreaterThan(player.media?.length.intValue ?? 0, 110_000, "the whole film is listed, so it can be sought")
            player.time = VLCTime(int: 90_000)
            let t1 = Date()
            while player.time.intValue < 91_000 && Date().timeIntervalSince(t1) < 60 {
                try await Task.sleep(nanoseconds: 200_000_000)
            }
            print("SERVER seek to 90s landed at", player.time.intValue, "after", Date().timeIntervalSince(t1))
            XCTAssertGreaterThan(player.time.intValue, 90_000, "seeking far ahead works")
            player.stop()
            MediaServer.stop(session: session)
        }
    }

    /// The server's films as library items, against a real Jellyfin:
    /// BIBLIFILM_JELLYFIN_TOKEN="adresse|id utilisateur|jeton".
    @MainActor
    func testServerFilmsFillTheLibrary() async throws {
        guard let spec = ProcessInfo.processInfo.environment["BIBLIFILM_JELLYFIN_TOKEN"] else { throw XCTSkip("pas de serveur") }
        let parts = spec.components(separatedBy: "|")
        let defaults = UserDefaults.standard
        let saved = [MediaServer.enabledKey, MediaServer.addressKey, MediaServer.userIdKey, MediaServer.libraryKey]
            .map { ($0, defaults.object(forKey: $0)) }
        defer {
            MediaServer.e2eToken = nil
            for (key, value) in saved { defaults.set(value, forKey: key) }
        }
        MediaServer.e2eToken = parts[2]
        defaults.set(true, forKey: MediaServer.enabledKey)
        defaults.set(parts[0], forKey: MediaServer.addressKey)
        defaults.set(parts[1], forKey: MediaServer.userIdKey)
        defaults.removeObject(forKey: MediaServer.libraryKey)
        XCTAssertTrue(MediaServer.showsLibrary)

        let start = Date()
        // BIBLIFILM_JELLYFIN_MIN : le nombre de films attendu (10 par défaut, pour une vraie bibliothèque) ;
        // les petits fichiers sont gardés, ceux d'un serveur d'essai étant de courts extraits.
        let minimum = Int(ProcessInfo.processInfo.environment["BIBLIFILM_JELLYFIN_MIN"] ?? "") ?? 11
        let listed = await LibraryModel.serverItems(options: .init(skipSmallFiles: minimum > 10))
        XCTAssertLessThan(Date().timeIntervalSince(start), 10, "listed in seconds, not file by file over the share")
        let items = try XCTUnwrap(listed)
        print("SERVER LIBRARY", items.count, "items;", items.prefix(3).map { "\($0.parsed.title) \($0.modified)" })
        XCTAssertGreaterThanOrEqual(items.count, minimum)
        XCTAssertTrue(items.allSatisfy { $0.fileSize > 0 && $0.modified > Date(timeIntervalSince1970: 0) })
        let episodes = items.filter { $0.parsed.kind == .episode }
        XCTAssertFalse(episodes.isEmpty, "series episodes recognised")
        // And a film of it plays through the server even with the share not there.
        let unmounted = URL(fileURLWithPath: "/Volumes/Nulle part/" + items[0].url.lastPathComponent)
        XCTAssertTrue(MediaServer.shouldStream(unmounted))

        defaults.set(false, forKey: MediaServer.libraryKey)
        let hidden = await LibraryModel.serverItems(options: .init())
        XCTAssertNil(hidden)
    }
}
