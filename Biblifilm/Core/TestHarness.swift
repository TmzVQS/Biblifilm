#if DEBUG
import AVFoundation
import Foundation
import UIKit
import SwiftUI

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
        if args.contains("-bfCaptures") {
            Task { @MainActor in await captures() }
            return
        }
        if args.contains("-bfRecherche") {
            Task { @MainActor in
                let t0 = Date()
                let found = await MediaServer.guessAddresses(libraryPaths: [])
                log(String(format: "recherche en %.1f s : %@", Date().timeIntervalSince(t0), found.joined(separator: ", ")))
                log("fin")
            }
            return
        }
        // Un dossier « choisi » hors de l'appli, comme par Fichiers : un film d'essai y est copié.
        if let s = value(after: "-bfDossier", count: 1) {
            let fm = FileManager.default
            let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Dossier choisi")
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let source = ContainerPath.documents.appendingPathComponent("Films").appendingPathComponent(s[0])
            let copy = folder.appendingPathComponent("Choisi " + s[0])
            if !fm.fileExists(atPath: copy.path) { try? fm.copyItem(at: source, to: copy) }
            Task { @MainActor in
                guard let m = await waitForLibrary() else { return }
                m.addPickedFolders([folder])
                log("dossier ajouté : \(AppSettings.shared.libraryPaths.count) dossier(s), accès gardés=\(AppSettings.shared.folderBookmarks.count)")
            }
        }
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
        // Ne retire que les fichiers d'essai et leur historique : rien d'autre (réglages, serveur, films).
        if args.contains("-bfRetireEssai") {
            let films = ContainerPath.documents.appendingPathComponent("Films")
            for name in ["Le Grand Essai (2019).mkv", "Essai 4K HDR (2021).mkv", "Copie.mkv", "Copie.srt", "Copie.fr.srt", "Copies.srt"] {
                try? FileManager.default.removeItem(at: films.appendingPathComponent(name))
            }
            if (try? FileManager.default.contentsOfDirectory(atPath: films.path))?.isEmpty == true {
                try? FileManager.default.removeItem(at: films)
            }
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Dossier choisi"))
            for name in ["Le Grand Essai", "Essai 4K HDR", "Serie Essai", "Copie.mkv"] { WatchStore.shared.forgetFiles(named: name) }
            for key in ["serverThroughput", "serverThroughputDate"] { UserDefaults.standard.removeObject(forKey: key) }
            WatchStore.shared.saveNow()
            log("essais retirés")
            log("fin")
            return
        }
        // Après des essais sur le vrai iPad : plus de serveur d'essai, plus de films d'essai.
        if args.contains("-bfNettoie") {
            MediaServer.signOut()
            for key in [MediaServer.enabledKey, MediaServer.addressKey, MediaServer.userKey, MediaServer.qualityKey,
                        "serverThroughput", "serverThroughputDate", "smbShares", "fillsScreen"] {
                UserDefaults.standard.removeObject(forKey: key)
            }
            let docs = ContainerPath.documents
            for name in ["Films/Le Grand Essai (2019).mkv", "Films/Essai 4K HDR (2021).mkv"] {
                let url = docs.appendingPathComponent(name)
                try? FileManager.default.removeItem(at: url)
            }
            let films = docs.appendingPathComponent("Films")
            if (try? FileManager.default.contentsOfDirectory(atPath: films.path))?.isEmpty == true {
                try? FileManager.default.removeItem(at: films)
            }
            for name in ["Le Grand Essai", "Essai 4K HDR", "Serie Essai"] { WatchStore.shared.forgetFiles(named: name) }
            WatchStore.shared.saveNow()
            log("nettoyé : \((try? FileManager.default.contentsOfDirectory(atPath: docs.path)) ?? [])")
            log("fin")
            return
        }
        if let s = value(after: "-bfDebit", count: 1), let url = URL(string: s[0]) {
            Task {
                for round in 1...3 {
                    let t0 = Date()
                    do {
                        let (data, _) = try await URLSession.shared.data(from: url)
                        let dt = Date().timeIntervalSince(t0)
                        log(String(format: "débit %d : %.1f Mo en %.1f s = %.0f Mb/s", round, Double(data.count) / 1e6, dt, Double(data.count) * 8 / 1e6 / dt))
                    } catch { log(String(format: "débit %d ERREUR après %.1f s : %@", round, Date().timeIntervalSince(t0), error.localizedDescription)) }
                }
                log("fin")
            }
            return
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
        case "reprise": await resumeShared(item, model: m)
        case "pauselongue": await longPause(item, model: m)
        case "enchaine": await reopening(item, model: m)
        case "coupure": await interruption(item, model: m)
        case "fond": await background(item, model: m)
        case "rotation": await rotation(item, model: m)
        case "supprime": await deletion(item, model: m)
        default: log("essai inconnu")
        }
        log("fin")
    }

    @MainActor private static func state(_ p: PlayerModel) -> String {
        String(format: "t=%.1f dur=%.1f lecture=%@ attente=%@ audio=%d/%d st=%d/%d son[%@] %@%@", p.time, p.duration,
               p.isPlaying ? "oui" : "non", p.isBuffering ? "oui" : "non",
               p.currentAudioTrack, p.audioTracks.count, p.currentSubtitleTrack, p.subtitleTracks.count, sound(p),
               (p.servedLabel ?? "") + (p.infoHUD.map { " « \($0) »" } ?? ""), p.failure.map { " ÉCHEC " + $0 } ?? "")
    }

    /// Le son tel que VLC le joue vraiment : volume voulu, volume du moteur, tampons joués et perdus,
    /// session audio de l'iPad. Une piste choisie ne prouve pas qu'on entende quelque chose.
    @MainActor private static func sound(_ p: PlayerModel) -> String {
        let session = AVAudioSession.sharedInstance()
        let stats = p.player.media?.statistics
        return "voulu=\(p.volume) moteur=\(p.player.audio.map { Int($0.volume) } ?? -99) muet=\(p.player.audio?.isMuted == true ? "OUI" : "non")"
            + " joués=\(stats?.playedAudioBuffers ?? -1) perdus=\(stats?.lostAudioBuffers ?? -1)"
            + " \(session.category.rawValue) sortie=\(session.currentRoute.outputs.map(\.portType.rawValue).joined(separator: "+")) iPad=\(Int(session.outputVolume * 100))%"
    }

    @MainActor private static func waitUntil(_ seconds: Double, _ condition: () -> Bool) async -> Double? {
        let t0 = Date()
        while Date().timeIntervalSince(t0) < seconds {
            if condition() { return Date().timeIntervalSince(t0) }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return nil
    }

    /// L'endroit laissé par un autre appareil est repris ; puis celui atteint ici est envoyé.
    @MainActor private static func resumeShared(_ item: MediaItem, model: LibraryModel) async {
        let p = PlayerModel.shared
        // Lancé aussitôt la bibliothèque là, comme par quelqu'un de pressé.
        model.play(item)
        guard await waitUntil(30, { p.isPlaying && p.time > 5 }) != nil else { log("ne démarre pas : \(state(p))"); return }
        log(String(format: "repris à %.1f s", p.time))
        p.seek(to: 1500)
        _ = await waitUntil(30, { p.isPlaying && p.time > 1503 })
        p.close()
        log(String(format: "laissé à %.1f s", WatchStore.shared.record(for: item.id)?.position ?? -1.0))
        try? await Task.sleep(nanoseconds: 2_500_000_000)
        log("problème : \(WatchSync.shared.problem ?? "aucun")")
    }

    /// Pendant la lecture, l'écran passe en portrait puis en paysage : l'image doit suivre (recadrage à
    /// la taille de l'écran quand « remplir » est mis) et la lecture continuer.
    @MainActor private static func rotation(_ item: MediaItem, model: LibraryModel) async {
        let p = PlayerModel.shared
        model.play(item, fromStart: true)
        guard await waitUntil(30, { p.isPlaying && p.time > 0.5 }) != nil else { log("ne démarre pas"); return }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        p.setFill(true, screen: .zero)
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { log("pas de scène"); return }
        let steps: [(String, UIInterfaceOrientationMask)] = [("portrait", .portrait), ("paysage", .landscapeRight), ("libre", .all)]
        for (name, mask) in steps {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { log("\(name) refusé : \($0.localizedDescription)") }
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            let b = scene.keyWindow?.bounds.size ?? .zero
            log(String(format: "%@ : fenêtre %.0fx%.0f recadrage %@ ; %@", name, b.width, b.height, p.cropDescription ?? "aucun", state(p)))
        }
        p.setFill(false, screen: .zero)
        log("remplir coupé : recadrage \(p.cropDescription ?? "aucun")")
        p.close()
    }

    /// Une copie du film (avec ses sous-titres, plus celui d'un film voisin au nom proche) est supprimée
    /// depuis l'appli : la copie et ses sous-titres partent, le voisin et le film d'origine restent.
    @MainActor private static func deletion(_ item: MediaItem, model: LibraryModel) async {
        let fm = FileManager.default
        let folder = item.url.deletingLastPathComponent()
        let copy = folder.appendingPathComponent("Copie.mkv")
        let own = [folder.appendingPathComponent("Copie.srt"), folder.appendingPathComponent("Copie.fr.srt")]
        let neighbour = folder.appendingPathComponent("Copies.srt")
        try? fm.removeItem(at: copy)
        do { try fm.copyItem(at: item.url, to: copy) } catch { log("copie impossible : \(error.localizedDescription)"); return }
        for url in own + [neighbour] { try? Data("1\n00:00:01,000 --> 00:00:02,000\nessai\n".utf8).write(to: url) }
        model.rescan()
        let seen = await waitUntil(30, { !model.isScanning && model.items.contains { $0.url.lastPathComponent == "Copie.mkv" } })
        guard seen != nil, let target = model.items.first(where: { $0.url.lastPathComponent == "Copie.mkv" }) else {
            log("copie pas vue"); return
        }
        log("copie vue, sur l'iPad=\(model.isOnIPad(target) ? "oui" : "non")")
        model.deleteFromIPad(target)
        let gone = !fm.fileExists(atPath: copy.path)
        let subsGone = own.allSatisfy { !fm.fileExists(atPath: $0.path) }
        let neighbourKept = fm.fileExists(atPath: neighbour.path)
        let originalKept = fm.fileExists(atPath: item.url.path)
        let listed = model.items.contains { $0.id == target.id }
        log("après suppression : copie \(gone ? "partie" : "RESTÉE"), ses sous-titres \(subsGone ? "partis" : "RESTÉS"), voisin \(neighbourKept ? "gardé" : "EFFACÉ"), original \(originalKept ? "gardé" : "EFFACÉ"), liste \(listed ? "PAS À JOUR" : "à jour")")
        try? fm.removeItem(at: neighbour)
    }

    /// Les tailles de fenêtre d'iPadOS : plein écran dans les deux sens, Split View (moitié, deux tiers,
    /// tiers) et une petite fenêtre de Stage Manager. Chaque écran y est photographié, dans une fenêtre
    /// à part de cette taille, avec la classe de taille qu'iPadOS lui donnerait.
    static let captureSizes: [(String, CGSize)] = [
        ("portrait", CGSize(width: 820, height: 1180)), ("paysage", CGSize(width: 1180, height: 820)),
        ("moitie", CGSize(width: 590, height: 820)), ("deux-tiers", CGSize(width: 780, height: 820)),
        ("tiers", CGSize(width: 375, height: 820)), ("portrait-tiers", CGSize(width: 320, height: 1180)),
        ("fenetre", CGSize(width: 700, height: 520)),
        ("telephone", CGSize(width: 402, height: 874)),
    ]

    @MainActor private static func captures() async {
        guard let m = await waitForLibrary(), let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else {
            log("pas de bibliothèque"); log("fin"); return
        }
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("captures")
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let only = value(after: "-bfEcrans", count: 1)?.first.map { Set($0.split(separator: ",").map(String.init)) }
        let season = LibraryEntry.build(from: m.items).compactMap { entry -> SeasonGroup? in
            if case .season(let g) = entry { return g } else { return nil }
        }.first
        let film = m.items.first { $0.parsed.kind != .episode }
        let screens: [(String, @MainActor () -> Void)] = [
            ("grille", { m.closeSeason(); m.clearSelection(); m.showingSettings = false }),
            ("fiche", { m.closeSeason(); m.select(film?.id); m.showingSettings = false }),
            ("saison", { if let season { m.open(season) }; m.showingSettings = false }),
            ("saison-episode", { if let season { m.open(season); m.select(season.episodes.first?.id) }; m.showingSettings = false }),
            ("reglages", { m.closeSeason(); m.clearSelection(); m.showingSettings = true }),
        ]
        for (screen, prepare) in screens where only == nil || only!.contains(screen) {
            for (name, size) in captureSizes {
                prepare()
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(origin: .zero, size: size)
                let host = UIHostingController(rootView: RootView(model: m))
                host.traitOverrides.horizontalSizeClass = size.width < 500 ? UIUserInterfaceSizeClass.compact : .regular
                host.traitOverrides.verticalSizeClass = size.height < 500 ? UIUserInterfaceSizeClass.compact : .regular
                window.rootViewController = host
                window.isHidden = false
                try? await Task.sleep(nanoseconds: 1_800_000_000)
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                let file = folder.appendingPathComponent("\(screen)-\(name).png")
                try? image.pngData()?.write(to: file)
                window.isHidden = true
                window.rootViewController = nil
                m.showingSettings = false
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
            log("captures \(screen) faites")
        }
        log("dossier \(folder.path)")
        log("fin")
    }

    /// Temps processeur de l'appli (tous fils), en secondes.
    private static func cpuSeconds() -> Double {
        var u = rusage(); getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
    }

    /// Mémoire comptée par iOS pour l'appli (celle qui la fait fermer si elle grossit trop).
    private static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return r == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    /// Lit un film pendant 20 s en écrivant l'état chaque seconde : l'essai met l'appli en arrière-plan
    /// puis la rouvre depuis l'extérieur, et vérifie qu'elle s'est mise en pause, position gardée.
    @MainActor private static func background(_ item: MediaItem, model: LibraryModel) async {
        let p = PlayerModel.shared
        log("lecture : \(item.filename)")
        model.play(item, fromStart: true)
        guard await waitUntil(30, { p.isPlaying && p.time > 0.5 }) != nil else { log("ne démarre pas"); return }
        log("PRET")
        var cpu = cpuSeconds()
        let seconds = value(after: "-bfDuree", count: 1).flatMap { Int($0[0]) } ?? 20
        for _ in 0..<seconds {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            let now = cpuSeconds()
            let media = p.player.media
            log(String(format: "processeur %.0f %% mémoire %.0f Mo images affichées=%d perdues=%d", (now - cpu) * 100, footprintMB(),
                       media.map { Int($0.statistics.displayedPictures) } ?? -1, media.map { Int($0.statistics.lostPictures) } ?? -1))
            cpu = now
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

    /// Une pause plus longue que la patience du serveur (il abandonne la conversion au bout d'une
    /// minute sans demande), puis des sauts loin devant et en arrière : le film doit repartir seul.
    @MainActor private static func longPause(_ item: MediaItem, model: LibraryModel) async {
        let p = PlayerModel.shared
        model.play(item, fromStart: true)
        guard await waitUntil(40, { p.isPlaying && p.time > 15 }) != nil else { log("ne démarre pas : \(state(p))"); p.close(); return }
        p.togglePlay()
        log("pause à \(Int(p.time)) s")
        let seconds = value(after: "-bfDuree", count: 1).flatMap { Double($0[0]) } ?? 100
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
        func follow(_ label: String, from start: Double) async {
            let t = await waitUntil(60, { p.isPlaying && p.seekTarget == nil && p.time > start + 45 })
            log("\(label) : \(t.map { String(format: "45 s de film en %.0f s", $0) } ?? "BLOQUÉ") ; \(state(p))")
        }
        if args.contains("-bfSautEnPause") {
            // La barre glissée pendant la pause, avec sa vignette, puis lecture.
            let preview = ScrubPreview()
            preview.configure(url: p.previewURL, duration: p.duration)
            preview.request(fraction: 109 / p.duration)
            _ = await waitUntil(10, { preview.image != nil && !preview.isStale })
            p.seek(to: 109)
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
        let at = p.time
        p.togglePlay()
        await follow("reprise après \(Int(seconds)) s", from: at)
        for fraction in [0.6, 0.1] {
            p.seek(toFraction: fraction)
            await follow("saut à \(Int(fraction * 100)) %", from: p.duration * fraction)
        }
        p.close()
    }

    /// Ouvre, met en pause et rouvre plusieurs fois, avec et sans fermer : l'appli ne doit jamais se figer
    /// en jetant l'ancien lecteur, et chaque film doit avoir le son.
    @MainActor private static func reopening(_ item: MediaItem, model: LibraryModel) async {
        let p = PlayerModel.shared
        for round in 1...10 {
            model.play(item, fromStart: true)
            guard await waitUntil(15, { p.isPlaying && p.time > 1 }) != nil else { log("tour \(round) ne démarre pas : \(state(p))"); p.close(); return }
            log("tour \(round) : \(sound(p))")
            if round % 3 != 0 { p.togglePlay() }
            try? await Task.sleep(nanoseconds: round % 2 == 0 ? 100_000_000 : 1_200_000_000)
            if round % 4 == 0 { p.close() }
        }
        p.close()
    }

    /// Le son coupé par l'iPad (appel, alarme, Siri), avec ou sans permission de reprendre, puis des
    /// écouteurs retirés. Après chaque reprise, le son doit être là et le film au même endroit.
    @MainActor private static func interruption(_ item: MediaItem, model: LibraryModel) async {
        let p = PlayerModel.shared
        model.play(item, fromStart: true)
        guard await waitUntil(30, { p.isPlaying && p.time > 3.5 }) != nil else { log("ne démarre pas : \(state(p))"); p.close(); return }
        func post(_ name: Notification.Name, _ info: [AnyHashable: Any]) {
            NotificationCenter.default.post(name: name, object: AVAudioSession.sharedInstance(), userInfo: info)
        }
        let type = AVAudioSessionInterruptionTypeKey, option = AVAudioSessionInterruptionOptionKey
        for allowed in [true, false] {
            let before = p.time
            post(AVAudioSession.interruptionNotification, [type: AVAudioSession.InterruptionType.began.rawValue])
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            log("coupure : \(p.pausedByUser ? "en pause" : "PAS EN PAUSE")")
            post(AVAudioSession.interruptionNotification, [type: AVAudioSession.InterruptionType.ended.rawValue,
                 option: allowed ? AVAudioSession.InterruptionOptions.shouldResume.rawValue : 0])
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if !allowed {
                log("sans permission : \(p.pausedByUser ? "reste en pause" : "REPART SEUL")")
                p.togglePlay()
            }
            let back = await waitUntil(15, { p.isPlaying && p.seekTarget == nil && p.time > before + 0.5 })
            log("\(back == nil ? "reprise RATÉE" : "reprise") depuis \(Int(before)) s : \(state(p))")
        }
        post(AVAudioSession.routeChangeNotification,
             [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue])
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        log("écouteurs retirés : \(p.pausedByUser ? "en pause" : "PAS EN PAUSE")")
        p.close()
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
        for fraction in [0.2, 0.8, 0.21] {
            preview.request(fraction: fraction)
            let t = await waitUntil(20, { preview.image != nil && !preview.isStale })
            log(t.map { String(format: "vignette à %.0f %% en %.2f s", fraction * 100, $0) } ?? "vignette à \(fraction) ABSENTE")
        }
        // Barre lâchée : le lecteur caché doit se fermer et ne plus rien coûter.
        for label in ["juste après", "8 s après"] {
            if label == "8 s après" { try? await Task.sleep(nanoseconds: 8_000_000_000) }
            let c0 = cpuSeconds()
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            log(String(format: "%@ : processeur %.0f %% mémoire %.0f Mo", label, (cpuSeconds() - c0) * 50, footprintMB()))
        }
        p.close()
    }
}
#endif
