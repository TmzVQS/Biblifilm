import XCTest
@testable import Biblifilm

final class ServerRouteTests: XCTestCase {
    func testTailscaleAddresses() {
        XCTAssertTrue(ServerRoute.isTailscale("100.64.0.1"))
        XCTAssertTrue(ServerRoute.isTailscale("100.127.255.1"))
        for other in ["100.63.0.1", "100.128.0.1", "192.168.1.20", "10.2.0.2", ""] { XCTAssertFalse(ServerRoute.isTailscale(other), other) }
    }

    /// BIBLIFILM_JELLYFIN_ROUTE="adresse maison|id utilisateur|jeton|autre adresse du même serveur|adresse d'un autre serveur"
    /// -- a server made for the test: it writes to the account's preferences.
    @MainActor
    func testHomeThenAway() async throws {
        guard let spec = ProcessInfo.processInfo.environment["BIBLIFILM_JELLYFIN_ROUTE"] else { throw XCTSkip("pas de serveur") }
        let parts = spec.components(separatedBy: "|")
        let (home, away, stranger) = (parts[0], parts[3], parts[4])
        let defaults = UserDefaults.standard
        let saved = [MediaServer.addressKey, MediaServer.userIdKey].map { ($0, defaults.object(forKey: $0)) }
        defer {
            MediaServer.e2eToken = nil
            #if os(macOS)
            ServerRoute.pretendsHere = nil
            #endif
            ServerRoute.forget()
            for (key, value) in saved { defaults.set(value, forKey: key) }
        }
        ServerRoute.forget()
        MediaServer.e2eToken = parts[2]
        defaults.set(home, forKey: MediaServer.addressKey)
        defaults.set(parts[1], forKey: MediaServer.userIdKey)

        #if os(macOS)
        // The Mac with the films leaves its address in the account...
        ServerRoute.pretendsHere = true
        await ServerRoute.exchange(force: true)
        XCTAssertNil(defaults.string(forKey: ServerRoute.remoteKey))
        XCTAssertFalse(ServerRoute.hasRemote)
        ServerRoute.pretendsHere = false
        #endif
        // ...and another device picks it up.
        await ServerRoute.exchange(force: true)
        XCTAssertEqual(defaults.string(forKey: ServerRoute.remoteKey), away)
        let settledAtHome = await ServerRoute.settle(force: true)
        XCTAssertTrue(settledAtHome)
        XCTAssertFalse(ServerRoute.usesRemote, "the home address first")
        let films = try await MediaServer.watchEntries()
        XCTAssertFalse(films.isEmpty)

        // Away: nothing at the home address, then another server at that same address.
        for address in ["http://127.0.0.1:1", stranger] {
            defaults.set(address, forKey: MediaServer.addressKey)
            _ = await ServerRoute.settle(force: true)
            XCTAssertTrue(ServerRoute.usesRemote, address)
            let same = try await MediaServer.watchEntries()
            XCTAssertEqual(same.count, films.count)
            let stream = try await MediaServer.stream(for: URL(fileURLWithPath: "/Volumes/Nulle part/" + (films[0].path as NSString).lastPathComponent))
            XCTAssertTrue(stream.directURL(session: nil)?.absoluteString.hasPrefix(away) == true)
            let plays = await MediaServer.canReadDirectly(stream)
            XCTAssertTrue(plays)
        }

        // Neither answers: said in a way that helps.
        defaults.set("http://127.0.0.1:1", forKey: MediaServer.addressKey)
        defaults.set("http://127.0.0.1:2", forKey: ServerRoute.remoteKey)
        _ = await ServerRoute.settle(force: true)
        do {
            _ = try await MediaServer.watchEntries()
            XCTFail("no server")
        } catch { XCTAssertTrue(error.localizedDescription.contains("Tailscale"), error.localizedDescription) }

        // Home again.
        defaults.set(home, forKey: MediaServer.addressKey)
        defaults.set(away, forKey: ServerRoute.remoteKey)
        let again = try await MediaServer.watchEntries()
        XCTAssertEqual(again.count, films.count)
        XCTAssertFalse(ServerRoute.usesRemote)
    }
}
