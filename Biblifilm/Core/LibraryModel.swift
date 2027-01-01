import UIKit
import Combine
import Foundation
import SwiftUI

/// Which sidebar entry is selected.
enum LibrarySection: Hashable {
    case all
    case continueWatching
    case movies
    case shows
    case audio
    case recent
    case unmatched
    case series(String)

    var title: String {
        switch self {
        case .all:       return "Tout"
        case .continueWatching: return "Reprendre"
        case .movies:    return "Films"
        case .shows:     return "Séries"
        case .audio:     return "Audio"
        case .recent:    return "Ajouts récents"
        case .unmatched: return "Non identifiés"
        case .series(let s): return s
        }
    }

    var symbol: String {
        switch self {
        case .all:       return "square.grid.2x2"
        case .continueWatching: return "play.circle"
        case .movies:    return "film"
        case .shows:     return "tv"
        case .audio:     return "music.note"
        case .recent:    return "clock"
        case .unmatched: return "questionmark.circle"
        case .series:    return "rectangle.stack"
        }
    }

    /// A string form for UserDefaults, so the app reopens on the same tab.
    var storageKey: String {
        switch self {
        case .all:       return "all"
        case .continueWatching: return "continueWatching"
        case .movies:    return "movies"
        case .shows:     return "shows"
        case .audio:     return "audio"
        case .recent:    return "recent"
        case .unmatched: return "unmatched"
        case .series(let s): return "series:" + s
        }
    }

    init?(storageKey key: String) {
        switch key {
        case "all":       self = .all
        case "continueWatching": self = .continueWatching
        case "movies":    self = .movies
        case "shows":     self = .shows
        case "audio":     self = .audio
        case "recent":    self = .recent
        case "unmatched": self = .unmatched
        default:
            guard key.hasPrefix("series:") else { return nil }
            self = .series(String(key.dropFirst("series:".count)))
        }
    }
}

enum SortOrder: String, CaseIterable, Identifiable {
    case title = "Titre"
    case dateAdded = "Date d'ajout"
    case size = "Taille"
    case kind = "Type"
    var id: String { rawValue }
}

/// Owns the scanned library, drives metadata lookups, and exposes filtered views.
@MainActor
final class LibraryModel: ObservableObject {

    @Published private(set) var items: [MediaItem] = [] { didSet { itemsRevision += 1 } }
    private var itemsRevision = 0
    @Published var selection: LibrarySection = LibraryModel.savedSelection {
        didSet {
            guard selection != oldValue else { return }
            openedSeasonID = nil
            UserDefaults.standard.set(selection.storageKey, forKey: Self.selectionKey)
        }
    }

    private static let selectionKey = "lastSelection"
    private static var savedSelection: LibrarySection {
        UserDefaults.standard.string(forKey: selectionKey)
            .flatMap(LibrarySection.init(storageKey:)) ?? .all
    }
    @Published var selectedItemID: String?
    /// The film open on Letterboxd, with its page.
    @Published var rating: LetterboxdPage?
    /// Right-hand info panel. Closing it only hides it for the current
    /// selection — picking another poster brings it straight back.
    @Published var inspectorVisible = true
    /// Set while the user has drilled into one season's episode list.
    @Published var openedSeasonID: String?
    @Published var searchText: String = "" {
        didSet { if searchText != oldValue { openedSeasonID = nil } }
    }
    @Published var sortOrder: SortOrder = .title

    @Published private(set) var isScanning = false
    @Published private(set) var scanProgress: String = ""
    @Published private(set) var isFetchingMetadata = false
    @Published private(set) var metadataProgress: Double = 0
    @Published var errorMessage: String?

    private var scanTask: Task<Void, Never>?
    private var metadataTask: Task<Void, Never>?
    private let settings = AppSettings.shared

    private let watcher = DocumentsWatcher()
    private var pendingRefresh: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()
    private var lastKnownKey: String

    /// Le modèle de l'appli (pour les essais automatiques).
    nonisolated(unsafe) static weak var current: LibraryModel?

    init() {
        lastKnownKey = AppSettings.shared.tmdbAPIKey.trimmingCharacters(in: .whitespaces)

        // Pasting an API key should immediately retry everything that failed
        // without one -- otherwise the recorded misses would hide the fix.
        // Debounced so it fires once the key is fully typed, not per keystroke.
        AppSettings.shared.$tmdbAPIKey
            .debounce(for: .seconds(2), scheduler: RunLoop.main)
            .sink { [weak self] newKey in
                guard let self else { return }
                let key = newKey.trimmingCharacters(in: .whitespaces)
                guard key != self.lastKnownKey, key.count >= 20 else { return }
                self.lastKnownKey = key
                self.retryUnmatched()
            }
            .store(in: &cancellables)
        Self.current = self

        serverObserver = NotificationCenter.default.addObserver(
            forName: MediaServer.libraryChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rescan() }
        }
    }

    /// Le dossier de l'iPad est toujours là : il y a toujours une bibliothèque, même vide.
    var hasLibrary: Bool { true }

    /// Ce qui est parcouru : le dossier « Sur mon iPad › Biblifilm », puis les dossiers choisis
    /// (disque USB, autre emplacement de Fichiers).
    var scanPaths: [String] {
        FolderAccess.shared.openAll(settings)
        return [ContainerPath.documents.path] + settings.libraryPaths
    }

    #if DEBUG
    /// Unit tests only: a library without a disk.
    func replaceItems(_ new: [MediaItem]) { items = new }
    #endif

    /// The films listed last time by the server: kept while it cannot be reached, as the films of a
    /// share that dropped are.
    private(set) var serverItemIDs = Set<String>()
    private var serverObserver: NSObjectProtocol?

    /// The server's films as library items. Nil when it could not be asked.
    nonisolated static func serverItems(options: LibraryScanner.Options) async -> [MediaItem]? {
        guard MediaServer.showsLibrary, let (files, roots) = try? await MediaServer.libraryFiles() else { return nil }
        let rootSet = Set(roots.map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 })
        return files.compactMap { file in
            // Saying it is a file spares a look at the disk for each one -- over a mounted share,
            // a round trip to the NAS per film.
            let url = URL(fileURLWithPath: file.path, isDirectory: false)
            let ext = url.pathExtension.lowercased()
            let isVideo = FilenameParser.videoExtensions.contains(ext)
            guard isVideo || (FilenameParser.audioExtensions.contains(ext) && options.includeAudio) else { return nil }
            if options.skipSmallFiles && isVideo && file.size > 0 && file.size < 20 * 1024 * 1024 { return nil }
            let folder = url.deletingLastPathComponent()
            let hint = rootSet.contains(folder.path) ? nil : folder.lastPathComponent
            return MediaItem(url: url, parsed: FilenameParser.parse(url: url, folderHint: hint),
                             fileSize: file.size, modified: file.added)
        }
    }

    /// Les films des partages (SMB) de la dernière lecture réussie, gardés si le serveur ne répond pas.
    private var smbItemIDs = Set<String>()

    /// Ajoute les films des partages : nil (partage injoignable) garde ceux de la dernière fois.
    private func mergeSMB(_ smb: [MediaItem]?, into found: [MediaItem]) -> [MediaItem] {
        let local = Set(found.filter { $0.url.isFileURL && !serverItemIDs.contains($0.id) }.map { $0.filename.lowercased() })
        let smb = (smb ?? items.filter { smbItemIDs.contains($0.id) }).filter { !local.contains($0.filename.lowercased()) }
        guard !SMBLibrary.shares.isEmpty else { smbItemIDs = []; return found }
        smbItemIDs = Set(smb.map(\.id))
        var seen = Set(found.map(\.id))
        var merged = found
        for item in smb where seen.insert(item.id).inserted { merged.append(item) }
        return merged
    }

    private var smbTask: Task<Void, Never>?
    /// Vrai pendant la lecture des partages (SMB), qui se fait après celle des dossiers.
    @Published private(set) var isReadingShares = false

    /// Lit les partages (SMB) en tâche de fond et met leurs films dans la bibliothèque à l'arrivée,
    /// avec les infos déjà trouvées. Un partage injoignable garde les films de la dernière fois.
    private func refreshSMB(_ options: LibraryScanner.Options) {
        smbTask?.cancel()
        guard !SMBLibrary.shares.isEmpty else {
            if !smbItemIDs.isEmpty { items.removeAll { smbItemIDs.contains($0.id) }; smbItemIDs = [] }
            isReadingShares = false
            return
        }
        isReadingShares = true
        smbTask = Task { [weak self] in
            // Une lecture annulée laisse la place à la suivante, qui remet l'indicateur à faux.
            defer { if !Task.isCancelled { self?.isReadingShares = false } }
            guard let read = await SMBLibrary.items(options: options), !Task.isCancelled, let self else { return }
            let previous = Dictionary(self.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            // Un film déjà sur l'iPad se lit depuis l'iPad : sa copie du partage n'est pas ajoutée.
            let local = Set(self.items.filter { $0.url.isFileURL && !self.serverItemIDs.contains($0.id) }
                .map { $0.filename.lowercased() })
            let smb = read.filter { !local.contains($0.filename.lowercased()) }
            let names = Set(smb.map { $0.filename.lowercased() })
            var merged = self.items.filter {
                !self.smbItemIDs.contains($0.id)
                    && !(self.serverItemIDs.contains($0.id) && names.contains($0.filename.lowercased()))
            }
            var seen = Set(merged.map(\.id))
            var added = 0
            for var item in smb where seen.insert(item.id).inserted {
                if let old = previous[item.id] {
                    item.metadata = old.metadata
                    item.lookupFailed = old.lookupFailed
                } else { added += 1 }
                merged.append(item)
            }
            let ids = Set(smb.map(\.id))
            guard added > 0 || ids != self.smbItemIDs || merged.count != self.items.count else { return }
            self.smbItemIDs = ids
            merged.sort { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
            self.items = merged
            await self.applyCachedMetadata()
            if self.settings.autoFetchMetadata { self.fetchMetadata() }
        }
    }

    /// The same film in a folder and on the server, where its path is often another (a NAS mounted
    /// here, seen from inside there): same name, same size. The name alone is not enough, every
    /// series may have its "Episode 1.mkv".
    nonisolated static func isSameFile(_ a: MediaItem, _ b: MediaItem) -> Bool {
        guard a.filename.lowercased() == b.filename.lowercased() else { return false }
        if a.fileSize > 0, b.fileSize > 0 { return a.fileSize == b.fileSize }
        return a.url.deletingLastPathComponent().lastPathComponent.lowercased()
            == b.url.deletingLastPathComponent().lastPathComponent.lowercased()
    }

    /// Adds the server's films to those of the folders: a file found both ways is kept once.
    private func merge(server: [MediaItem]?, into found: [MediaItem]) -> [MediaItem] {
        let server = withoutRemoved(server ?? items.filter { serverItemIDs.contains($0.id) })
        guard MediaServer.showsLibrary else { serverItemIDs = []; return found }
        serverItemIDs = Set(server.map(\.id))
        var seen = Set(found.map(\.id))
        // Le même film sur l'iPad ou dans un partage (SMB) et sur le serveur : gardé une fois, la copie
        // de l'iPad d'abord (rien ne passe par le réseau), puis le partage, puis le serveur.
        let have = Dictionary(grouping: found) { $0.filename.lowercased() }
        var merged = found
        for item in server where seen.insert(item.id).inserted {
            if have[item.filename.lowercased()]?.contains(where: { Self.isSameFile($0, item) }) == true { continue }
            merged.append(item)
        }
        merged.sort { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
        return merged
    }

    var libraryName: String { "Bibliothèque" }

    /// Le sélecteur de dossiers de Fichiers.
    @Published var showingFolderPicker = false
    /// Les réglages.
    @Published var showingSettings = false

    /// Library folders that could not be read at the last scan: a NAS not connected, a disk unplugged.
    @Published private(set) var missingFolders: [String] = []
    /// The "Se connecter à un NAS ou un PC" window.
    @Published var showingConnect = false
    @Published private(set) var connecting: String?
    @Published var connectError: String?
    /// The film, or the whole saga, whose place is being chosen by hand.
    @Published var sagaEditing: SagaEditing?
    /// The saga whose image is being chosen by hand.
    @Published var posterEditing: SeasonGroup?

    /// Every saga in the library, for the "Ranger dans une saga" window.
    var sagaNames: [String] {
        var names = Set(items.compactMap { $0.metadata?.collectionName }.map(SeasonGroup.sagaTitle))
        names.formUnion(SagaOverrides.all.values.filter { !$0.isEmpty })
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Puts a film in a saga ("" for none, nil for the automatic choice).
    func setSaga(_ saga: String?, for item: MediaItem) { setSaga(saga, for: [item]) }

    /// Gives a saga another image (nil for the automatic one).
    func setPoster(_ url: String?, for group: SeasonGroup) {
        SagaPosters.set(url, for: group.seriesTitle)
        objectWillChange.send()
    }

    /// TMDB's images for a saga.
    func sagaPosters(for group: SeasonGroup) async -> [String] {
        await MetadataService.shared.sagaPosters(of: group.episodes.compactMap(\.metadata), settings: metadataSnapshot())
    }

    /// The same for several films at once: a whole saga moved into another, or renamed.
    func setSaga(_ saga: String?, for films: [MediaItem]) {
        for film in films { SagaOverrides.set(saga, for: film) }
        objectWillChange.send()
    }
    private var networkTimer: Timer?
    private var mountObservers: [NSObjectProtocol] = []

    // MARK: - Derived collections

    /// What the lists below are worked out from. The views read them several times per redraw (the
    /// sidebar asks for the counts once per row), and grouping a large library takes a while: each is
    /// computed once, and again only when what it depends on has changed.
    private struct Stamp: Equatable {
        var items = 0, sagas = 0, history = 0
        var selection: LibrarySection?
        var search = ""
        var sort: SortOrder?
    }
    private var remembered: [String: (stamp: Stamp, value: Any)] = [:]

    private var libraryStamp: Stamp { Stamp(items: itemsRevision, sagas: SagaOverrides.revision) }
    private var historyStamp: Stamp {
        var stamp = libraryStamp
        stamp.history = WatchStore.shared.revision
        return stamp
    }
    private var viewStamp: Stamp {
        // Only "Reprendre" depends on the history.
        var stamp = selection == .continueWatching ? historyStamp : libraryStamp
        stamp.selection = selection
        stamp.search = searchText
        stamp.sort = sortOrder
        return stamp
    }

    private func remember<T>(_ name: String, _ stamp: Stamp, _ compute: () -> T) -> T {
        if let known = remembered[name], known.stamp == stamp, let value = known.value as? T { return value }
        let value = compute()
        remembered[name] = (stamp, value)
        return value
    }

    /// The whole library as tiles, with and without sagas.
    private var allEntries: [LibraryEntry] {
        remember("entries", libraryStamp) { LibraryEntry.build(from: items) }
    }
    private var entriesWithoutSagas: [LibraryEntry] {
        remember("plain", libraryStamp) { LibraryEntry.build(from: items, collections: false) }
    }

    private func matches(_ item: MediaItem, _ query: String) -> Bool {
        query.isEmpty
            || item.displayTitle.localizedCaseInsensitiveContains(query)
            || item.groupingTitle.localizedCaseInsensitiveContains(query)
            || item.filename.localizedCaseInsensitiveContains(query)
    }

    /// Distinct series names, for the sidebar.
    var seriesNames: [String] { remember("series", libraryStamp) { computeSeriesNames() } }

    private func computeSeriesNames() -> [String] {
        let names = Set(items.filter { $0.kind == .episode }.map(\.groupingTitle))
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var counts: [LibrarySection: Int] { remember("counts", historyStamp) { computeCounts() } }

    private func computeCounts() -> [LibrarySection: Int] {
        [
            .all: items.count,
            .movies: items.filter { $0.kind == .movie }.count,
            .shows: items.filter { $0.kind == .episode }.count,
            .audio: items.filter { $0.kind == .audio }.count,
            .unmatched: items.filter { $0.metadata?.matched != true }.count,
            .continueWatching: continueWatchingEntries.count
        ]
    }

    /// Items for the current section, search text and sort order.
    var visibleItems: [MediaItem] {
        var result: [MediaItem]
        let query = searchText.trimmingCharacters(in: .whitespaces)
        switch selection {
        case .all:       result = items
        case .movies:    result = items.filter { $0.kind == .movie }
        case .shows:     result = items.filter { $0.kind == .episode }
        case .audio:     result = items.filter { $0.kind == .audio }
        case .unmatched: result = items.filter { $0.metadata?.matched != true }
        case .recent:
            result = items.sorted { $0.modified > $1.modified }
            return result.prefix(60).filter { matches($0, query) }
        case .continueWatching:
            return continueWatchingTargets
        case .series(let name):
            result = items.filter { $0.kind == .episode && $0.groupingTitle == name && matches($0, query) }
            return result.sorted { lhs, rhs in
                let l = (lhs.metadata?.season ?? lhs.parsed.season ?? 0,
                         lhs.metadata?.episode ?? lhs.parsed.episode ?? lhs.parsed.absoluteEpisode ?? 0)
                let r = (rhs.metadata?.season ?? rhs.parsed.season ?? 0,
                         rhs.metadata?.episode ?? rhs.parsed.episode ?? rhs.parsed.absoluteEpisode ?? 0)
                return l < r
            }
        }

        if !query.isEmpty { result = result.filter { matches($0, query) } }

        switch sortOrder {
        case .title:
            result.sort { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
        case .dateAdded:
            result.sort { $0.modified > $1.modified }
        case .size:
            result.sort { $0.fileSize > $1.fileSize }
        case .kind:
            result.sort {
                $0.kind.rawValue == $1.kind.rawValue
                    ? $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending
                    : $0.kind.rawValue < $1.kind.rawValue
            }
        }
        return result
    }

    /// The "Reprendre" tiles, most recently watched first.
    ///
    /// A film qualifies while it is mid-play. A season qualifies from the
    /// moment it is started until its last episode is watched -- so finishing
    /// an episode of a series advances the tile to the next one instead of
    /// clearing the series away. The tile carries the whole season, not just
    /// the episodes in progress, so its progress bar, "3/26 vus" and episode
    /// badge describe the season the viewer is actually working through.
    var continueWatchingEntries: [LibraryEntry] {
        remember("continue", historyStamp) { computeContinueWatching() }
    }

    private func computeContinueWatching() -> [LibraryEntry] {
        let store = WatchStore.shared
        var dated: [(entry: LibraryEntry, lastPlayed: Date)] = []

        // Films of a saga are resumed one by one, as before: a saga is not a series to work through.
        for entry in entriesWithoutSagas {
            switch entry {
            case .single(let item):
                guard store.resumePosition(for: item) != nil,
                      let record = store.record(for: item.id) else { continue }
                dated.append((entry, record.lastPlayed))
            case .season(let group):
                guard store.isSeasonInProgress(group),
                      let last = store.lastPlayed(in: group) else { continue }
                dated.append((entry, last))
            }
        }

        dated.sort { $0.lastPlayed > $1.lastPlayed }
        return dated.map(\.entry)
    }

    /// What each "Reprendre" tile would play next, in the same order.
    var continueWatchingTargets: [MediaItem] {
        continueWatchingEntries.compactMap { entry in
            switch entry {
            case .single(let item):  return item
            case .season(let group): return WatchStore.shared.nextEpisode(in: group)
            }
        }
    }

    /// The grid's tiles: one per film, one per season.
    var visibleEntries: [LibraryEntry] { remember("visible", viewStamp) { computeVisibleEntries() } }

    private func computeVisibleEntries() -> [LibraryEntry] {
        // "Reprendre" keeps whole seasons and its own recency order.
        if selection == .continueWatching {
            let query = searchText.trimmingCharacters(in: .whitespaces)
            guard !query.isEmpty else { return continueWatchingEntries }
            return continueWatchingEntries.filter {
                $0.displayTitle.localizedCaseInsensitiveContains(query)
            }
        }
        var entries = LibraryEntry.build(from: visibleItems)
        // "Ajouts récents" says its own order: the newest first, whatever the sort of the other tabs.
        if selection == .recent { return entries.sorted { $0.latestModified > $1.latestModified } }

        switch sortOrder {
        case .title:
            // Sort on the series/film title, then chronologically by season --
            // never on the individual episode title.
            entries.sort {
                let c = $0.sortTitle.localizedStandardCompare($1.sortTitle)
                return c == .orderedSame ? $0.seasonNumber < $1.seasonNumber : c == .orderedAscending
            }
        case .dateAdded:
            entries.sort { $0.latestModified > $1.latestModified }
        case .size:
            entries.sort { $0.totalSize > $1.totalSize }
        case .kind:
            entries.sort {
                if $0.kind.rawValue != $1.kind.rawValue { return $0.kind.rawValue < $1.kind.rawValue }
                let c = $0.sortTitle.localizedStandardCompare($1.sortTitle)
                return c == .orderedSame ? $0.seasonNumber < $1.seasonNumber : c == .orderedAscending
            }
        }
        return entries
    }

    /// The season currently drilled into, if any.
    var openedSeason: SeasonGroup? {
        guard let id = openedSeasonID else { return nil }
        for case .season(let group) in allEntries where group.id == id {
            return group
        }
        return nil
    }

    func open(_ group: SeasonGroup) {
        openedSeasonID = group.id
        // Sur iPad la page de saison a la place pour elle : la fiche d'un épisode ne s'ouvre que quand
        // on en touche un.
        selectedItemID = nil
    }

    /// Selecting anything reopens the info panel; deselecting closes it.
    func select(_ id: String?) {
        rating = nil    // shown from the film's own panel: never over another film's
        selectedItemID = id
        if id != nil { inspectorVisible = true }
    }

    func clearSelection() {
        selectedItemID = nil
    }

    func closeSeason() {
        openedSeasonID = nil
        selectedItemID = nil
    }

    var selectedItem: MediaItem? {
        guard let id = selectedItemID else { return nil }
        return items.first { $0.id == id }
    }

    // MARK: - Folder choice

    /// Ajoute des dossiers : le sélecteur de Fichiers s'ouvre (disque USB, iCloud, autre appli).
    func chooseFolder() { showingFolderPicker = true }

    /// Les dossiers choisis dans Fichiers : l'autorisation est gardée (signet) pour les lancements suivants.
    func addPickedFolders(_ urls: [URL]) {
        var picked: [URL] = []
        for url in urls {
            guard FolderAccess.shared.keep(url, in: settings) else {
                errorMessage = "Biblifilm n'a pas pu garder l'accès à « \(url.lastPathComponent) »."
                continue
            }
            picked.append(url)
        }
        addFolders(picked)
    }

    func addFolders(_ urls: [URL]) {
        var paths = settings.libraryPaths
        let documents = ContainerPath.documents.standardizedFileURL.path
        for url in urls {
            let path = url.standardizedFileURL.path
            // Le dossier de l'iPad est déjà parcouru ; un dossier déjà couvert par un autre serait lu deux fois.
            if path == documents || path.hasPrefix(documents + "/") { continue }
            if paths.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { continue }
            paths.removeAll { $0.hasPrefix(path + "/") }
            paths.append(path)
        }
        guard paths != settings.libraryPaths else { return }
        settings.libraryPaths = paths
        rescan()
    }

    func removeFolder(_ path: String) {
        settings.libraryPaths.removeAll { $0 == path }
        settings.remountURLs[path] = nil
        FolderAccess.shared.forget(path, in: settings)
        rescan()
    }

    nonisolated static func isAvailable(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    /// Un disque rebranché : son dossier est rouvert par son signet.
    private func remountMissing(_ paths: [String], askUser: Bool = false) async {
        FolderAccess.shared.openAll(settings, retry: true)
    }

    /// Scans every available folder; the same file reached twice is kept once.
    nonisolated static func scanAll(_ paths: [String], options: LibraryScanner.Options,
                                    progress: (@Sendable (Int) -> Void)? = nil) -> (items: [MediaItem], missing: [String]) {
        var items: [MediaItem] = []
        var seen = Set<String>()
        var missing: [String] = []
        for path in paths {
            if Task.isCancelled { break }
            guard isAvailable(path) else { missing.append(path); continue }
            let done = items.count
            let found = LibraryScanner.scan(root: URL(fileURLWithPath: path), options: options,
                                            progress: progress.map { p in { @Sendable n in p(done + n) } })
            for item in found where seen.insert(item.id).inserted { items.append(item) }
        }
        items.sort { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
        return (items, missing)
    }

    /// The scan, off the main actor, that stops when the task waiting for it is cancelled: a rescan
    /// asked for while a NAS is being read does not leave two readings running.
    nonisolated static func scanInBackground(_ paths: [String], options: LibraryScanner.Options, priority: TaskPriority,
                                             progress: (@Sendable (Int) -> Void)? = nil) async -> (items: [MediaItem], missing: [String]) {
        let scan = Task.detached(priority: priority) { scanAll(paths, options: options, progress: progress) }
        return await withTaskCancellationHandler { await scan.value } onCancel: { scan.cancel() }
    }

    // MARK: - Scanning

    /// The tab remembered from last time may have no row any more: a series
    /// that left the folder, or a "Reprendre" with nothing left to resume.
    private func dropStaleSelection() {
        switch selection {
        case .series(let name) where !seriesNames.contains(name):
            selection = .all
        case .continueWatching where continueWatchingEntries.isEmpty,
             .unmatched where counts[.unmatched] == 0,
             .audio where !settings.includeAudio:
            selection = .all
        default:
            break
        }
    }

    func rescanIfNeeded() {
        if items.isEmpty, hasLibrary { rescan() }
    }

    func rescan() {
        let paths = scanPaths
        scanTask?.cancel()
        metadataTask?.cancel()
        isFetchingMetadata = false
        // A refresh under way still has the old folders in mind: it must not put their films back.
        refreshTask?.cancel()
        refreshTask = nil
        refreshAgain = false
        guard !paths.isEmpty || MediaServer.showsLibrary else {
            // A scan cut short above no longer ends by itself.
            isScanning = false
            scanProgress = ""
            pendingRefresh?.cancel()
            retryTask?.cancel()
            networkTimer?.invalidate()
            networkTimer = nil
            items = []
            serverItemIDs = []
            missingFolders = []
            watcher.stop()
            return
        }
        let options = LibraryScanner.Options(
            includeAudio: settings.includeAudio,
            skipSmallFiles: settings.skipSmallFiles)

        isScanning = true
        scanProgress = "Analyse…"
        selectedItemID = nil

        scanTask = Task { [weak self] in
            guard let self else { return }

            // Built here so the detached scan captures only a Sendable closure,
            // never the model itself.
            let report: @Sendable (Int) -> Void = { [weak self] count in
                Task { @MainActor in
                    self?.scanProgress = "\(count) fichiers trouvés…"
                }
            }

            await self.remountMissing(paths)
            let paths = self.scanPaths
            async let fromServer = Self.serverItems(options: options)
            let (found, missing) = await Self.scanInBackground(paths, options: options, priority: .userInitiated,
                                                               progress: report)
            let server = await fromServer
            // Les partages (SMB) sont lus à part, après : un partage lent ne retient pas la bibliothèque.
            let smb: [MediaItem]? = nil

            guard !Task.isCancelled else { return }

            // What is already known goes on before anything shows: no flash of raw file names, and the
            // series remembered as the last tab is found under its real title.
            let merged = await self.withCachedMetadata(
                self.merge(server: server,
                           into: self.mergeSMB(smb, into: found + self.kept(from: missing, besides: found))))
            guard !Task.isCancelled else { return }
            self.items = merged
            self.missingFolders = missing
            self.retryWhileMissing()
            self.isScanning = false
            WatchSync.shared.libraryChanged(paths: self.items.map(\.id))
            self.scanProgress = ""
            self.dropStaleSelection()

            if self.settings.autoFetchMetadata { self.fetchMetadata() }
            self.startWatching()
            self.refreshSMB(options)
            await self.fillCollections()
        }
    }

    // MARK: - Watching for new files

    /// Un film copié dans le dossier de l'iPad apparaît tout seul ; les dossiers choisis et le serveur
    /// sont relus toutes les cinq minutes, et à chaque retour dans l'appli.
    private func startWatching() {
        watcher.stop()
        networkTimer?.invalidate()
        networkTimer = nil
        installMountObservers()
        guard settings.watchFolder else { return }
        watcher.start(ContainerPath.documents) { [weak self] in
            self?.scheduleRefresh()
        }
        if MediaServer.showsLibrary || !settings.libraryPaths.isEmpty {
            networkTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refreshIncrementally() }
            }
        }
    }

    /// The films of a folder that is out of reach for now stay in the library -- a NAS share that drops
    /// for a minute should not empty the shelves. Playing one waits for the share to come back.
    private func kept(from missing: [String], besides found: [MediaItem]) -> [MediaItem] {
        guard !missing.isEmpty else { return [] }
        let present = Set(found.map(\.id))
        return items.filter { item in
            !present.contains(item.id) && missing.contains { item.url.path.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }
        }
    }

    /// While a network folder is missing, try again every 30 seconds rather than every five minutes.
    private func retryWhileMissing() {
        retryTask?.cancel()
        guard !missingFolders.isEmpty else { return }
        retryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            guard !Task.isCancelled else { return }
            self?.refreshIncrementally()
        }
    }
    private var retryTask: Task<Void, Never>?

    private func installMountObservers() {
        guard mountObservers.isEmpty else { return }
        // De retour dans l'appli : un film copié entre-temps, un disque branché, le Wi-Fi revenu.
        mountObservers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refreshIncrementally() }
        })
    }

    /// Le « Réessayer » du bandeau des dossiers manquants.
    func reconnect() {
        let paths = scanPaths
        Task {
            await remountMissing(paths, askUser: true)
            rescan()
        }
    }

    func updateWatching() {
        // Stops the watch and the timer first; starts them again only if the setting is on.
        startWatching()
    }

    /// Coalesce a burst of filesystem events into one refresh.
    private func scheduleRefresh() {
        pendingRefresh?.cancel()
        pendingRefresh = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            self?.refreshIncrementally()
        }
    }

    /// Re-walk the folder and merge, keeping metadata already resolved so the
    /// view doesn't flicker and nothing is looked up twice.
    func refreshIncrementally() {
        let paths = scanPaths
        guard !isScanning else { return }
        // One at a time: a disk or a server can take longer to read than the time between two requests.
        guard refreshTask == nil else { refreshAgain = true; return }
        let options = LibraryScanner.Options(
            includeAudio: settings.includeAudio,
            skipSmallFiles: settings.skipSmallFiles)

        refreshTask = Task { [weak self] in
            guard let self else { return }
            // Cancelled, the place is already someone else's.
            defer {
                if !Task.isCancelled {
                    self.refreshTask = nil
                    if self.refreshAgain { self.refreshAgain = false; self.scheduleRefresh() }
                }
            }
            // A share that dropped (the Mac asleep, the Wi-Fi gone a moment) is mounted again quietly.
            await self.remountMissing(paths)
            let paths = self.scanPaths
            async let fromServer = Self.serverItems(options: options)
            var (found, missing) = await Self.scanInBackground(paths, options: options, priority: .utility)
            let server = await fromServer
            // Les partages (SMB) sont lus à part, après : un partage lent ne retient pas la bibliothèque.
            let smb: [MediaItem]? = nil
            guard !Task.isCancelled else { return }
            if missing != self.missingFolders { self.missingFolders = missing }
            found = self.merge(server: server,
                               into: self.mergeSMB(smb, into: found + self.kept(from: missing, besides: found)))
            self.retryWhileMissing()

            let previous = Dictionary(self.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            var merged: [MediaItem] = []
            var added = 0
            var changed = false
            for var item in found {
                if let old = previous[item.id] {
                    // A file still being copied when first seen, or replaced since.
                    if old.fileSize != item.fileSize { changed = true }
                    item.metadata = old.metadata
                    item.lookupFailed = old.lookupFailed
                } else {
                    added += 1
                }
                merged.append(item)
            }

            self.refreshSMB(options)
            // Nothing actually changed: leave the view alone.
            guard added > 0 || changed || merged.count != self.items.count else { return }

            self.items = merged
            WatchSync.shared.libraryChanged(paths: merged.map(\.id))
            await self.applyCachedMetadata()
            if self.settings.autoFetchMetadata { self.fetchMetadata() }
        }
    }

    private var refreshTask: Task<Void, Never>?
    private var refreshAgain = false

    /// Re-run only the lookups that previously found nothing.
    func retryUnmatched() {
        guard !items.isEmpty else { return }
        Task { [weak self] in
            guard let self else { return }
            await MetadataService.shared.forgetUnmatched()
            for index in self.items.indices where self.items[index].metadata?.matched != true {
                self.items[index].metadata = nil
                self.items[index].lookupFailed = false
            }
            self.fetchMetadata()
        }
    }

    /// Films cached before 1.4.1 learn their saga once, in the background.
    private func fillCollections() async {
        let snapshot = MetadataSettings(tmdbKey: settings.hasTMDBKey ? settings.tmdbAPIKey : nil,
                                        language: settings.preferredLanguage)
        if await MetadataService.shared.fillCollections(settings: snapshot) {
            await applyCachedMetadata()
        }
    }

    /// Les infos déjà en cache, posées par identifiant : la liste peut changer pendant la recherche
    /// (un partage qui arrive), et une position ne désigne alors plus le même film.
    private func applyCachedMetadata() async {
        // By id: the list may have changed meanwhile, and must not go back to what it was.
        let known = Dictionary(await withCachedMetadata(items).map { ($0.id, $0.metadata) }, uniquingKeysWith: { a, _ in a })
        var updated = items
        for index in updated.indices {
            if let hit = known[updated[index].id] ?? nil { updated[index].metadata = hit }
        }
        if updated != items { items = updated }
    }

    private func withCachedMetadata(_ list: [MediaItem]) async -> [MediaItem] {
        let hits = await MetadataService.shared.cached(list.map(\.parsed), language: settings.preferredLanguage)
        var list = list
        for (index, hit) in hits.enumerated() where hit != nil { list[index].metadata = hit }
        return list
    }

    /// Files the answer for one film, wherever it is in the list by now.
    private func setMetadata(_ meta: MediaMetadata?, failed: Bool, for id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].metadata = meta
        items[index].lookupFailed = failed
    }

    // MARK: - Metadata

    /// Fetch metadata for every item still missing it, a few at a time.
    func fetchMetadata(force: Bool = false) {
        metadataTask?.cancel()

        let language = settings.preferredLanguage
        let snapshot = MetadataSettings(
            tmdbKey: settings.hasTMDBKey ? settings.tmdbAPIKey : nil,
            language: language)

        // By id, not by place in the list: films come and go while the answers arrive.
        let targets = items.filter { force || $0.metadata == nil }.map { ($0.id, $0.parsed) }

        guard !targets.isEmpty else { isFetchingMetadata = false; return }

        isFetchingMetadata = true
        metadataProgress = 0

        metadataTask = Task { [weak self] in
            guard let self else { return }
            if force { await MetadataService.shared.clearCache() }

            let total = Double(targets.count)
            var done = 0.0

            // Small concurrency window: fast, but polite to the APIs.
            await withTaskGroup(of: (String, MediaMetadata?).self) { group in
                var iterator = targets.makeIterator()
                let maxConcurrent = 4

                func addNext(_ group: inout TaskGroup<(String, MediaMetadata?)>) {
                    guard let (id, parsed) = iterator.next() else { return }
                    group.addTask {
                        let meta = try? await MetadataService.shared.metadata(
                            for: parsed, settings: snapshot)
                        return (id, meta)
                    }
                }

                for _ in 0..<maxConcurrent { addNext(&group) }

                while let (id, meta) = await group.next() {
                    if Task.isCancelled { break }
                    self.setMetadata(meta ?? MediaMetadata(matched: false), failed: meta == nil, for: id)
                    done += 1
                    self.metadataProgress = done / total

                    // Save as we go: a large library takes minutes, and quitting
                    // midway should not throw away what was already resolved.
                    if Int(done) % 25 == 0 { await MetadataService.shared.flush() }

                    addNext(&group)
                }
            }

            await MetadataService.shared.flush()
            // Replaced by a newer search: the progress shown is that one's.
            guard !Task.isCancelled else { return }
            self.isFetchingMetadata = false
            self.metadataProgress = 0
        }
    }

    private func metadataSnapshot() -> MetadataSettings {
        MetadataSettings(
            tmdbKey: settings.hasTMDBKey ? settings.tmdbAPIKey : nil,
            language: settings.preferredLanguage)
    }

    /// What to search with: the file's own parsed name, unless the user typed a
    /// correction. A typed title goes through the same tidy-up a filename gets,
    /// or "Pusher II (2004)" reaches TMDB with its parentheses and matches
    /// nothing at all.
    private func searchName(for item: MediaItem, overrideTitle: String?) -> ParsedName {
        var parsed = item.parsed
        guard let overrideTitle,
              !overrideTitle.trimmingCharacters(in: .whitespaces).isEmpty else { return parsed }
        let cleaned = FilenameParser.normalizeUserTitle(overrideTitle)
        parsed.title = cleaned.title
        if let year = cleaned.year { parsed.year = year }
        return parsed
    }

    /// Re-run the lookup for one item, e.g. after the user corrects the title.
    func refetch(_ item: MediaItem, overrideTitle: String? = nil) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        let query = searchName(for: item, overrideTitle: overrideTitle)
        let snapshot = metadataSnapshot()
        let original = item.parsed
        let before = items[index].metadata

        items[index].metadata = nil
        items[index].lookupFailed = false

        Task { [weak self] in
            // Start from a clean slate, otherwise the cached (possibly wrong)
            // answer comes straight back.
            await MetadataService.shared.forget(original, language: snapshot.language)
            await MetadataService.shared.forget(query, language: snapshot.language)
            let meta: MediaMetadata?
            do { meta = try await MetadataService.shared.metadata(for: query, settings: snapshot) } catch {
                // Nobody answered: what was known stays, rather than being lost to a network failure.
                if let before { await MetadataService.shared.store(before, for: original, language: snapshot.language) }
                self?.setMetadata(before ?? MediaMetadata(matched: false), failed: before == nil, for: item.id)
                self?.errorMessage = "La recherche n'a pas abouti : \(error.localizedDescription)"
                return
            }
            // File the answer under the item's own key, not the typed title's,
            // so it is still there after a relaunch.
            await MetadataService.shared.store(meta ?? MediaMetadata(matched: false),
                                               for: original, language: snapshot.language)
            self?.setMetadata(meta ?? MediaMetadata(matched: false), failed: meta == nil, for: item.id)
            await MetadataService.shared.flush()
        }
    }

    /// The matches to offer in the correction sheet, best guess first.
    func candidates(for item: MediaItem, overrideTitle: String?) async -> [MatchCandidate] {
        let query = searchName(for: item, overrideTitle: overrideTitle)
        let snapshot = metadataSnapshot()
        return (try? await MetadataService.shared.candidates(for: query, settings: snapshot)) ?? []
    }

    /// Pin the match the user chose. Ranking is out of the picture from here:
    /// the choice is written straight into the cache under the item's own key.
    ///
    /// A chosen series carries over to every episode of the same show -- picking
    /// the right title once per file would be a chore on a 60-episode season.
    func apply(_ candidate: MatchCandidate, to item: MediaItem, overrideTitle: String? = nil) {
        let query = searchName(for: item, overrideTitle: overrideTitle)
        let snapshot = metadataSnapshot()
        let siblings = item.kind == .episode
            ? items.filter { $0.id != item.id && $0.parsed.showKey == item.parsed.showKey }
            : []

        Task { [weak self] in
            for target in [item] + siblings {
                if Task.isCancelled { return }
                // Each episode keeps its own numbering; only the title we search
                // under comes from the correction.
                var ask = target.parsed
                ask.title = query.title
                if let year = query.year { ask.year = year }

                guard let meta = try? await MetadataService.shared.metadata(
                        for: candidate, parsed: ask, settings: snapshot), meta.matched else { continue }
                await MetadataService.shared.store(meta, for: target.parsed,
                                                   language: snapshot.language)
                guard let self,
                      let index = self.items.firstIndex(where: { $0.id == target.id }) else { return }
                self.items[index].metadata = meta
                self.items[index].lookupFailed = false
            }
            await MetadataService.shared.flush()
        }
    }

    // MARK: - Playback

    /// Play in the app's own player. Episodes queue the rest of their season
    /// so playback rolls on without going back to the library.
    func play(_ item: MediaItem, fromStart: Bool = false) {
        PlayerModel.shared.open(item, following: followers(of: item), fromStart: fromStart)
    }

    // MARK: - Fichiers de l'iPad

    /// Le film demandé à supprimer (une confirmation est affichée d'abord).
    @Published var deleting: MediaItem?

    /// Le fichier est dans le dossier de l'iPad (pas sur un disque ni sur le serveur) : il peut être
    /// supprimé pour faire de la place.
    func isOnIPad(_ item: MediaItem) -> Bool {
        let documents = ContainerPath.documents.standardizedFileURL.path + "/"
        return item.url.standardizedFileURL.path.hasPrefix(documents)
    }

    /// Le film n'est que sur le serveur : c'est de son disque qu'il serait supprimé.
    func isOnServer(_ item: MediaItem) -> Bool {
        serverItemIDs.contains(item.id) && item.url.isFileURL && !isOnIPad(item)
            && MediaServer.isEnabled && MediaServer.isSignedIn && !FileManager.default.fileExists(atPath: item.url.path)
    }

    /// Vrai pendant qu'un film est supprimé du serveur.
    @Published private(set) var isDeletingFromServer = false

    /// Efface le film du disque du serveur, pour de bon : Jellyfin n'a pas de corbeille.
    func deleteFromServer(_ item: MediaItem) {
        guard isOnServer(item), !isDeletingFromServer else { return }
        if PlayerModel.shared.current?.id == item.id { PlayerModel.shared.close() }
        isDeletingFromServer = true
        Task {
            defer { isDeletingFromServer = false }
            do {
                try await MediaServer.delete(item.url, size: item.fileSize)
                removed.append((item, .now))
                items.removeAll { $0.id == item.id }
                if selectedItemID == item.id { selectedItemID = nil }
                dropStaleSelection()
            } catch {
                errorMessage = "« \(item.displayTitle) » n'a pas été supprimé. \(error.localizedDescription)"
            }
        }
    }

    /// Les films supprimés du serveur à l'instant : une lecture de la bibliothèque commencée avant peut
    /// encore les contenir. Ils sont tenus à l'écart dix minutes.
    private var removed: [(item: MediaItem, date: Date)] = []

    private func withoutRemoved(_ list: [MediaItem]) -> [MediaItem] {
        removed.removeAll { Date().timeIntervalSince($0.date) > 600 }
        guard !removed.isEmpty else { return list }
        return list.filter { item in !removed.contains { $0.item.id == item.id } }
    }

    /// Supprime le fichier de l'iPad (et ses sous-titres posés à côté). Jamais un fichier d'un disque
    /// ou du serveur.
    /// « Alien.srt », « Alien.fr.srt », « Alien.forced.fr.srt » vont avec « Alien.mkv » ; « Aliens.srt »
    /// est celui d'un autre film.
    nonisolated static func isSubtitle(_ name: String, of film: String) -> Bool {
        name.compare(film, options: [.caseInsensitive]) == .orderedSame
            || name.lowercased().hasPrefix(film.lowercased() + ".")
    }

    func deleteFromIPad(_ item: MediaItem) {
        guard isOnIPad(item) else { return }
        if PlayerModel.shared.current?.id == item.id { PlayerModel.shared.close() }
        let fm = FileManager.default
        let base = item.url.deletingPathExtension().lastPathComponent
        let folder = item.url.deletingLastPathComponent()
        do {
            try fm.removeItem(at: item.url)
            let siblings = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for s in siblings where ["srt", "ass", "ssa", "vtt", "sub", "idx"].contains(s.pathExtension.lowercased())
                && Self.isSubtitle(s.deletingPathExtension().lastPathComponent, of: base) {
                try? fm.removeItem(at: s)
            }
            items.removeAll { $0.id == item.id }
            if selectedItemID == item.id { selectedItemID = nil }
        } catch {
            errorMessage = "Suppression impossible : \(error.localizedDescription)"
        }
    }

    /// The episodes that come after `item` in its own season.
    private func followers(of item: MediaItem) -> [MediaItem] {
        guard item.kind == .episode else { return [] }
        for case .season(let group) in allEntries
        where group.episodes.contains(where: { $0.id == item.id }) {
            guard let index = group.episodes.firstIndex(where: { $0.id == item.id }) else { break }
            return Array(group.episodes[(index + 1)...])
        }
        return []
    }

    /// Play one tile. A season starts at the next unwatched episode.
    ///
    /// The queue comes from `play(_:)`, i.e. from the whole season, never from
    /// the tile: under "Reprendre" a tile holds only the episodes in progress,
    /// so queueing its contents meant an episode resumed there had nothing to
    /// roll on to.
    func play(_ entry: LibraryEntry) {
        switch entry {
        case .single(let item):
            play(item)
        case .season(let group):
            guard let start = WatchStore.shared.nextEpisode(in: group) ?? group.episodes.first
            else { return }
            play(start)
        }
    }

    func playAllVisible() {
        let items = visibleEntries.flatMap { entry -> [MediaItem] in
            switch entry {
            case .single(let item):  return [item]
            case .season(let group): return group.episodes
            }
        }
        guard let first = items.first else { return }
        PlayerModel.shared.open(first, following: Array(items.dropFirst()))
    }
}
