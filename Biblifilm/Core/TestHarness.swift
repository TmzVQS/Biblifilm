#if DEBUG
import Foundation
import UIKit

/// Essais automatiques, dans la version de développement seulement. Lancés par des arguments :
///   -bfServeur <adresse> <utilisateur> <mot de passe>   connexion à un Jellyfin d'essai
///   -bfSMB <hôte> <chemin> <utilisateur> <mot de passe>  ajout d'un partage d'essai
///   -bfTest liste | joue:<texte> | serie:<texte> | apercu:<texte>
/// Chaque constat est écrit sur une ligne « BFTEST … » ; « BFTEST fin » termine.
enum TestHarness {
    private static var args: [String] { ProcessInfo.processInfo.arguments }

    private static func value(after flag: String, count: Int) -> [String]? {
        guard let i = args.firstIndex(of: flag), i + count < args.count else { return nil }
        return Array(args[(i + 1)...(i + count)])
    }

    static func log(_ text: String) { print("BFTEST " + text); fflush(stdout) }

    @MainActor static func installIfRequested() {
        if args.contains("-bfPetits") { AppSettings.shared.skipSmallFiles = false }
        if args.contains("-bfSansServeur") { UserDefaults.standard.set(false, forKey: MediaServer.enabledKey) }
        // Le simulateur voit les fichiers du Mac : on force le passage par le serveur, comme sur l'iPad.
        if args.contains("-bfReseau") { MediaServer.streamEverything = true }
        if args.contains("-bfCasseDirect") { MediaServer.breakDirect = true }
        if let s = value(after: "-bfServeur", count: 3) {
            Task {
                do {
                    let name = try await MediaServer.signIn(address: s[0], user: s[1], password: s[2])
                    UserDefaults.standard.set(true, forKey: MediaServer.enabledKey)
                    if let q = value(after: "-bfQualite", count: 1).flatMap({ Int($0[0]) }) {
                        UserDefaults.standard.set(q, forKey: MediaServer.qualityKey)
                    }
                    NotificationCenter.default.post(name: MediaServer.libraryChanged, object: nil)
                    log("serveur connecté : \(name)")
                } catch { log("serveur ERREUR \(error.localizedDescription)") }
            }
        }
        if let s = value(after: "-bfSMB", count: 4) {
            SMBLibrary.add(.init(host: s[0], path: s[1], user: s[2]), password: s[3])
            log("partage ajouté : \(s[0])/\(s[1])")
        }
        if let s = value(after: "-bfListeSMB", count: 3), let url = URL(string: s[0]) {
            Task {
                do {
                    let t0 = Date()
                    let entries = try await SMBLibrary.list(url, user: s[1], password: s[2])
                    log(String(format: "SMB liste en %.1f s", Date().timeIntervalSince(t0)))
                    log("SMB \(entries.count) entrées : " + entries.map { ($0.isFolder ? "[d] " : "") + $0.name }.joined(separator: ", "))
                } catch { log("SMB ERREUR \(error.localizedDescription)") }
                log("fin")
            }
            return
        }
        guard let test = value(after: "-bfTest", count: 1)?.first else { return }
        Task { await run(test) }
    }

    @MainActor private static var model: LibraryModel? {
        // Le modèle de l'appli : le seul LibraryModel vivant, retrouvé par la notification qu'il écoute.
        LibraryModel.current
    }

    @MainActor private static func waitForLibrary(minimum: Int = 1) async -> LibraryModel? {
        for _ in 0..<240 {
            if let m = model, !m.isScanning, !m.isReadingShares, m.items.count >= minimum { return m }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return model
    }

    @MainActor private static func run(_ test: String) async {
        let start = Date()
        guard let m = await waitForLibrary() else { log("bibliothèque introuvable"); log("fin"); return }
        log(String(format: "bibliothèque : %d éléments en %.1f s", m.items.count, Date().timeIntervalSince(start)))
        if test == "liste" {
            for s in SMBLibrary.shares {
                log("partage \(s.id) utilisateur=\(s.user) mot de passe \(SMBLibrary.password(host: s.host, user: s.user) == nil ? "ABSENT" : "présent")")
            }
            for item in m.items {
                let source = m.serverItemIDs.contains(item.id) ? "serveur" : item.url.scheme == "smb" ? "smb" : "ipad"
                log("· \(item.filename) [\(item.kind.rawValue)] \(source)")
            }
            log("fin"); return
        }
        let parts = test.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2,
              let item = m.items.first(where: { $0.filename.localizedCaseInsensitiveContains(parts[1].replacingOccurrences(of: "smb/", with: "").replacingOccurrences(of: "serveur/", with: ""))
                  && (!parts[1].hasPrefix("smb/") || $0.url.scheme == "smb")
                  && (!parts[1].hasPrefix("serveur/") || m.serverItemIDs.contains($0.id)) }) else {
            log("titre introuvable : \(test)"); log("fin"); return
        }
        switch parts[0] {
        case "joue": await play(item, model: m)
        case "serie": await series(item, model: m)
        case "apercu": await preview(item)
        case "fond": await background(item, model: m)
        default: log("essai inconnu")
        }
        log("fin")
    }

    @MainActor private static func state(_ p: PlayerModel) -> String {
        String(format: "t=%.1f dur=%.1f lecture=%@ attente=%@ audio=%d/%d st=%d/%d %@%@", p.time, p.duration,
               p.isPlaying ? "oui" : "non", p.isBuffering ? "oui" : "non",
               p.currentAudioTrack, p.audioTracks.count, p.currentSubtitleTrack, p.subtitleTracks.count,
               p.servedLabel ?? "", p.failure.map { " ÉCHEC " + $0 } ?? "")
    }

    @MainActor private static func waitUntil(_ seconds: Double, _ condition: () -> Bool) async -> Double? {
        let t0 = Date()
        while Date().timeIntervalSince(t0) < seconds {
            if condition() { return Date().timeIntervalSince(t0) }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return nil
    }

    /// Lit un film pendant 20 s en écrivant l'état chaque seconde : l'essai met l'appli en arrière-plan
    /// puis la rouvre depuis l'extérieur, et vérifie qu'elle s'est mise en pause, position gardée.
    @MainActor private static func background(_ item: MediaItem, model: LibraryModel) async {
        let p = PlayerModel.shared
        log("lecture : \(item.filename)")
        model.play(item, fromStart: true)
        guard await waitUntil(30, { p.isPlaying && p.time > 0.5 }) != nil else { log("ne démarre pas"); return }
        log("PRET")
        for _ in 0..<20 {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            let phase = UIApplication.shared.applicationState == .active ? "devant" : "derrière"
            log("\(phase) \(state(p)) gardé=\(String(format: "%.1f", WatchStore.shared.record(for: item.url.path)?.position ?? -1))")
        }
        p.close()
    }

    /// Ouvre un film et vérifie : le son et l'image partent, saut, pause, reprise, pistes, fermeture.
    @MainActor private static func play(_ item: MediaItem, model: LibraryModel) async {
        let p = PlayerModel.shared
        WatchStore.shared.setWatched(false, for: item)
        log("lecture : \(item.filename)")
        model.play(item, fromStart: true)
        guard let started = await waitUntil(30, { p.isPlaying && p.time > 0.5 }) else {
            log("ne démarre pas : \(state(p))"); p.close(); return
        }
        log(String(format: "démarré en %.1f s : %@", started, state(p)))
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        log("après 3 s : \(state(p))")

        // Saut au milieu
        let target = p.duration / 2
        p.seek(to: target)
        if let landed = await waitUntil(20, { p.seekTarget == nil && abs(p.time - target) < 8 && p.isPlaying }) {
            log(String(format: "saut au milieu en %.1f s : %@", landed, state(p)))
        } else { log("saut au milieu RATÉ : \(state(p))") }

        // Pause : l'horloge ne bouge plus
        p.togglePlay()
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        let paused = p.time
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        log(String(format: "pause : %@ (horloge %@)", state(p), abs(p.time - paused) < 0.3 ? "arrêtée" : "BOUGE"))
        p.togglePlay()
        if await waitUntil(10, { p.isPlaying && p.time > paused + 1 }) != nil { log("reprise : \(state(p))") }
        else { log("reprise RATÉE : \(state(p))") }

        // Pistes : les sous-titres puis la deuxième piste audio
        if let sub = p.subtitleTracks.first {
            p.selectSubtitleTrack(sub.id)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            log("sous-titres « \(sub.name) » : \(p.currentSubtitleTrack == sub.id ? "pris" : "PAS PRIS")")
        }
        if p.audioTracks.count > 1 {
            let other = p.audioTracks[1]
            p.selectAudioTrack(other.id)
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            log("audio « \(other.name) » : \(p.currentAudioTrack == other.id ? "pris" : "PAS PRIS") ; \(state(p))")
        }
        // Remplir l'écran puis revenir
        p.setFill(true, screen: CGSize(width: 1180, height: 820))
        p.setFill(false, screen: CGSize(width: 1180, height: 820))

        // Fin du film : l'avant-dernière seconde, puis il doit se fermer et être marqué vu
        p.seek(to: p.duration - 4)
        let closed = await waitUntil(40, { p.current == nil })
        log(closed != nil ? "fin du film : fermé, vu=\(WatchStore.shared.isWatched(item) ? "oui" : "NON")"
                          : "fin du film RATÉE : \(state(p))")
        if p.current != nil { p.close() }
    }

    /// Une série : l'épisode suivant démarre seul à la fin du précédent.
    @MainActor private static func series(_ item: MediaItem, model: LibraryModel) async {
        let p = PlayerModel.shared
        model.play(item, fromStart: true)
        guard await waitUntil(30, { p.isPlaying && p.time > 0.5 }) != nil else { log("ne démarre pas : \(state(p))"); p.close(); return }
        log("épisode 1 : \(p.current?.filename ?? "") suivant=\(p.canPlayNext ? "oui" : "non")")
        p.seek(to: p.duration - 3)
        let next = await waitUntil(40, { p.current != nil && p.current?.id != item.id && p.isPlaying && p.time > 0.5 })
        log(next != nil ? "épisode suivant parti seul : \(p.current?.filename ?? "")" : "épisode suivant RATÉ : \(state(p))")
        p.close()
    }

    /// La vignette de la barre de lecture.
    @MainActor private static func preview(_ item: MediaItem) async {
        let p = PlayerModel.shared
        PlayerModel.shared.open(item, fromStart: true)
        guard await waitUntil(30, { p.isPlaying && p.duration > 0 }) != nil else { log("ne démarre pas"); p.close(); return }
        let preview = ScrubPreview()
        preview.configure(url: p.previewURL, duration: p.duration)
        preview.request(fraction: 0.5)
        let got = await waitUntil(20, { preview.image != nil && !preview.isStale })
        log(got.map { String(format: "vignette en %.1f s (%.0fx%.0f)", $0, preview.image?.size.width ?? 0, preview.image?.size.height ?? 0) }
            ?? "vignette ABSENTE")
        p.close()
    }
}
#endif
