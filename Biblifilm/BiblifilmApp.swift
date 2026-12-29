import AVFoundation
import SwiftUI
import UIKit

@main
struct BiblifilmApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = LibraryModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .background(Theme.windowBackground)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
        .onChange(of: phase) { _, now in
            switch now {
            case .background:
                // Quitter l'appli au milieu d'un film : il se met en pause et l'endroit atteint est gardé.
                PlayerModel.shared.pauseForBackground()
                AppDelegate.saveWatchState()
                AppDelegate.sendHistory()
            case .active:
                // Ce qui a été regardé sur un autre appareil entre-temps.
                WatchSync.shared.syncIfStale()
            case .inactive:
                AppDelegate.saveWatchState()
            default:
                break
            }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        MediaServer.migrateQuality()
        MediaServer.warmUp()
        // Avant le premier lecteur : libvlc ne donne son journal qu'à qui écoute déjà.
        VLCDiagnostics.install()
        Self.activateAudio()
        #if DEBUG
        TestHarness.installIfRequested()
        #endif
        WatchSync.shared.start()
        return true
    }

    /// Le son des films passe même quand l'iPad est en mode silencieux.
    static func activateAudio() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    func applicationWillTerminate(_ application: UIApplication) {
        Self.saveWatchState()
        let sem = DispatchSemaphore(value: 0)
        let send = WatchSync.shared.flush()
        Task.detached {
            async let sent: Void = send()
            await MetadataService.shared.flush()
            await sent
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 2)
    }

    /// Envoie l'endroit atteint aux autres appareils avant qu'iOS n'endorme l'appli.
    @MainActor
    static func sendHistory() {
        let send = WatchSync.shared.flush()
        let app = UIApplication.shared
        var id = UIBackgroundTaskIdentifier.invalid
        let end = { @MainActor in
            guard id != .invalid else { return }
            app.endBackgroundTask(id)
            id = .invalid
        }
        id = app.beginBackgroundTask { MainActor.assumeIsolated { end() } }
        Task {
            await send()
            // Un envoi déjà parti a aussi le temps d'arriver.
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            end()
        }
    }

    /// Écrit tout de suite l'endroit atteint et l'historique.
    @MainActor
    static func saveWatchState() {
        PlayerModel.shared.persistNow()
        WatchStore.shared.saveNow()
        Task.detached { await MetadataService.shared.flush() }
    }
}
