import Foundation
import Testing
@testable import Biblifilm

@Suite("Propre à l'iPad")
struct IPadTests {

    @Test("Chemins d'une installation précédente ramenés au dossier actuel")
    func containerMigration() {
        let old = "/private/var/mobile/Containers/Data/Application/0A1B2C3D-4E5F-6789-ABCD-EF0123456789/Documents/Films/Alien.mkv"
        #expect(ContainerPath.current(old) == ContainerPath.home + "/Documents/Films/Alien.mkv")
        let sim = "/Users/x/Library/Developer/CoreSimulator/Devices/D/data/Containers/Data/Application/0A1B2C3D-4E5F-6789-ABCD-EF0123456789/Documents/a.mkv"
        #expect(ContainerPath.current(sim) == ContainerPath.home + "/Documents/a.mkv")
        // Ce qui n'est pas dans un dossier d'app ne bouge pas : clé USB, dossier choisi ailleurs.
        #expect(ContainerPath.current("/private/var/mobile/Library/LiveFiles/com.apple.filesystems.userfsd/USB/Films/a.mkv")
                == "/private/var/mobile/Library/LiveFiles/com.apple.filesystems.userfsd/USB/Films/a.mkv")
        #expect(ContainerPath.current("smb://nas/Films/a.mkv") == "smb://nas/Films/a.mkv")
    }

    @Test("Extraits et bandes-annonces reconnus à un mot entier", arguments: [
        ("Alien-sample.mkv", true), ("Alien (1979) Trailer.mp4", true), ("Bande-annonce Dune.mkv", true),
        ("Extrait.mkv", true), ("Samples of Life (2020).mkv", false), ("Extraits de vie.mkv", false),
        ("Le Grand Essai (2019).mkv", false),
    ])
    func extras(name: String, extra: Bool) {
        #expect((name.range(of: SMBLibrary.extraPattern, options: .regularExpression) != nil) == extra)
    }

    @Test("Le nom et le mot de passe d'un partage vont à VLC, jamais dans l'adresse")
    func smbCredentials() throws {
        let saved = UserDefaults.standard.data(forKey: "smbShares")
        defer { UserDefaults.standard.set(saved, forKey: "smbShares") }
        let share = SMBLibrary.Share(host: "essai-nas.local:4455", path: "Medias/Films d'été", user: "essai")
        SMBLibrary.shares = []
        SMBLibrary.add(share, password: "p@ss é")
        defer { SMBLibrary.remove(share) }
        let url = try #require(share.url)
        #expect(url.user == nil && url.password == nil)
        #expect(url.absoluteString == "smb://essai-nas.local:4455/Medias/Films%20d'%C3%A9t%C3%A9")
        let file = try #require(URL(string: "smb://essai-nas.local:4455/Medias/a.mkv"))
        #expect(SMBLibrary.options(for: file) == [":smb-user=essai", ":smb-pwd=p@ss é"])
        #expect(SMBLibrary.options(for: URL(string: "smb://autre/a.mkv")!).isEmpty)
        #expect(SMBLibrary.options(for: URL(fileURLWithPath: "/a.mkv")).isEmpty)
        // Un sous-dossier d'un dossier déjà ajouté n'est pas lu une seconde fois.
        SMBLibrary.add(SMBLibrary.Share(host: share.host, path: "Medias/Films d'été/Saga", user: "essai"), password: "p@ss é")
        #expect(SMBLibrary.shares.count == 1)
        SMBLibrary.remove(share)
        #expect(SMBLibrary.password(host: share.host, user: "essai") == nil, "le mot de passe part avec le dernier partage")
    }
}

@Suite("Qualité selon le débit du Wi-Fi")
struct ThroughputTests {
    @Test("Le flux encodé choisi tient dans le débit mesuré, avec de la marge", arguments: [
        (nil as Double?, 20_000_000), (60e6, 20_000_000), (13e6, 8_000_000), (9e6, 4_000_000), (2e6, 4_000_000),
    ])
    func fitting(throughput: Double?, expected: Int) {
        #expect(MediaServer.encodedQuality(fitting: throughput) == expected)
    }

    @Test("Un flux encodé qui bloque descend d'un cran, jusqu'au plus bas")
    func stepping() {
        #expect(MediaServer.lowerQuality(than: 20_000_000) == 8_000_000)
        #expect(MediaServer.lowerQuality(than: 8_000_000) == 4_000_000)
        #expect(MediaServer.lowerQuality(than: 4_000_000) == nil)
    }

    @Test("Le débit retenu s'oublie au bout d'une heure")
    func memory() {
        let d = UserDefaults.standard
        let saved = (d.object(forKey: "serverThroughput"), d.object(forKey: "serverThroughputDate"))
        defer { d.set(saved.0, forKey: "serverThroughput"); d.set(saved.1, forKey: "serverThroughputDate") }
        MediaServer.rememberThroughput(9e6)
        #expect(MediaServer.measuredThroughput == 9e6)
        d.set(Date().addingTimeInterval(-3700), forKey: "serverThroughputDate")
        #expect(MediaServer.measuredThroughput == nil)
    }
}

@Suite("Suppression d'un film de l'iPad")
struct DeletionTests {
    @Test("Seuls les sous-titres du film partent avec lui", arguments: [
        ("Alien", true), ("alien.fr", true), ("Alien.forced.fr", true), ("Aliens", false), ("Alien 2", false), ("Alien-fr", false),
    ])
    func subtitles(name: String, belongs: Bool) {
        #expect(LibraryModel.isSubtitle(name, of: "Alien") == belongs)
    }

    /// Jellyfin supprime tout le dossier d'un film qu'il y trouve seul, films des sous-dossiers compris.
    @Test("Refuse ce que le serveur emporterait avec le film")
    func serverFolders() {
        let all = ["/m/Films/Seul.mkv", "/m/Films/Saga/Alien.mkv", "/m/Films/Saga/Suite/Aliens.mkv", "/m/Films/Matrix/1.mkv", "/m/Films/Matrix/2.mkv"]
        func refused(_ path: String, _ roots: [String]) -> Bool { FilmRemoval.wouldTakeOthers(path, all: all, roots: roots) }
        #expect(refused("/m/Films/Saga/Alien.mkv", ["/m/Films"]))
        #expect(!refused("/m/Films/Saga/Suite/Aliens.mkv", ["/m/Films"]))
        #expect(!refused("/m/Films/Matrix/1.mkv", ["/m/Films"]))
        #expect(!refused("/m/Films/Seul.mkv", ["/m/Films/"]))
        #expect(refused("/m/Films/Seul.mkv", []))
    }

    /// Avec un Jellyfin jetable : TEST_RUNNER_BIBLIFILM_REMOVAL="adresse|utilisateur|mot de passe|nom du fichier".
    @Test("Supprime du serveur, sur un serveur jetable", .enabled(if: ProcessInfo.processInfo.environment["BIBLIFILM_REMOVAL"] != nil))
    @MainActor func realServer() async throws {
        let spec = ProcessInfo.processInfo.environment["BIBLIFILM_REMOVAL"]!.components(separatedBy: "|")
        try await MediaServer.signIn(address: spec[0], user: spec[1], password: spec[2])
        UserDefaults.standard.set(true, forKey: MediaServer.enabledKey)
        defer { MediaServer.signOut() }
        let listed = try #require(await LibraryModel.serverItems(options: .init(includeAudio: true, skipSmallFiles: false)))
        let film = try #require(listed.first { $0.filename == spec[3] })
        try await MediaServer.delete(film.url, size: film.fileSize)
        let after = try #require(await LibraryModel.serverItems(options: .init(includeAudio: true, skipSmallFiles: false)))
        #expect(after.count == listed.count - 1)
        #expect(!after.contains { $0.filename == spec[3] })
    }
}
