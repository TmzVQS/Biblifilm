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
        Task.detached { await MetadataService.shared.flush(); sem.signal() }
        _ = sem.wait(timeout: .now() + 2)
    }

    /// Écrit tout de suite l'endroit atteint et l'historique.
    @MainActor
    static func saveWatchState() {
        PlayerModel.shared.persistNow()
        WatchStore.shared.saveNow()
        Task.detached { await MetadataService.shared.flush() }
    }
}
