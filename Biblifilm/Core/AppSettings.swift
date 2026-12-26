import Foundation
import Combine

/// User preferences, persisted in UserDefaults.
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    @Published var tmdbAPIKey: String {
        didSet { defaults.set(tmdbAPIKey, forKey: Keys.tmdbKey) }
    }
    /// Every folder the library is made of: local folders, other disks, NAS shares.
    @Published var libraryPaths: [String] {
        didSet { defaults.set(libraryPaths, forKey: Keys.libraryPaths) }
    }
    /// For a folder on a network share (a NAS): the share's address, to mount it again when it is missing.
    @Published var remountURLs: [String: String] {
        didSet { defaults.set(remountURLs, forKey: Keys.remountURLs) }
    }
    /// iPad : l'autorisation durable d'un dossier choisi dans Fichiers (disque USB, autre emplacement),
    /// sous forme de signet, par chemin.
    @Published var folderBookmarks: [String: Data] {
        didSet { defaults.set(folderBookmarks, forKey: Keys.folderBookmarks) }
    }
    @Published var preferredLanguage: String {
        didSet { defaults.set(preferredLanguage, forKey: Keys.language) }
    }
    @Published var includeAudio: Bool {
        didSet { defaults.set(includeAudio, forKey: Keys.includeAudio) }
    }
    @Published var skipSmallFiles: Bool {
        didSet { defaults.set(skipSmallFiles, forKey: Keys.skipSmall) }
    }
    @Published var autoFetchMetadata: Bool {
        didSet { defaults.set(autoFetchMetadata, forKey: Keys.autoFetch) }
    }
    @Published var watchFolder: Bool {
        didSet { defaults.set(watchFolder, forKey: Keys.watchFolder) }
    }

    private let defaults = UserDefaults.standard

    private enum Keys {
        static let tmdbKey = "tmdbAPIKey"
        static let libraryPath = "libraryPath"      // before 1.4.0: a single folder
        static let libraryPaths = "libraryPaths"
        static let remountURLs = "remountURLs"
        static let folderBookmarks = "folderBookmarks"
        static let language = "preferredLanguage"
        static let includeAudio = "includeAudio"
        static let skipSmall = "skipSmallFiles"
        static let autoFetch = "autoFetchMetadata"
        static let watchFolder = "watchFolder"
    }

    private init() {
        defaults.register(defaults: [
            Keys.language: "fr-FR",
            Keys.includeAudio: true,
            Keys.skipSmall: true,
            Keys.autoFetch: true,
            Keys.watchFolder: true
        ])
        tmdbAPIKey = defaults.string(forKey: Keys.tmdbKey) ?? ""
        if let paths = defaults.stringArray(forKey: Keys.libraryPaths) {
            libraryPaths = paths
        } else {
            libraryPaths = defaults.string(forKey: Keys.libraryPath).map { [$0] } ?? []
        }
        remountURLs = defaults.dictionary(forKey: Keys.remountURLs) as? [String: String] ?? [:]
        folderBookmarks = defaults.dictionary(forKey: Keys.folderBookmarks) as? [String: Data] ?? [:]
        preferredLanguage = defaults.string(forKey: Keys.language) ?? "fr-FR"
        includeAudio = defaults.bool(forKey: Keys.includeAudio)
        skipSmallFiles = defaults.bool(forKey: Keys.skipSmall)
        autoFetchMetadata = defaults.bool(forKey: Keys.autoFetch)
        watchFolder = defaults.bool(forKey: Keys.watchFolder)
    }

    var hasTMDBKey: Bool { !tmdbAPIKey.trimmingCharacters(in: .whitespaces).isEmpty }

    static let availableLanguages: [(code: String, label: String)] = [
        ("fr-FR", "Français"),
        ("en-US", "English"),
        ("es-ES", "Español"),
        ("de-DE", "Deutsch"),
        ("it-IT", "Italiano"),
        ("pt-BR", "Português"),
        ("ja-JP", "日本語")
    ]

    /// Application-support directory, created on demand. The end-to-end
    /// tests point it elsewhere, so they never touch the real watch history.
    nonisolated static var supportDirectory: URL {
        let base: URL
        if let override = ProcessInfo.processInfo.environment["BIBLIFILM_SUPPORT_DIR"],
           !override.isEmpty {
            base = URL(fileURLWithPath: override, isDirectory: true)
        } else {
            base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
                .appendingPathComponent("Biblifilm", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }
}
