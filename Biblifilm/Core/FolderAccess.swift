import Foundation

/// Les dossiers choisis dans Fichiers (disque USB, autre appli) ne sont lisibles qu'avec l'autorisation
/// donnée au moment du choix. Elle est gardée sous forme de signet et rouverte à chaque lancement.
@MainActor
final class FolderAccess {
    static let shared = FolderAccess()
    private var open: [String: URL] = [:]

    /// Garde l'accès à un dossier qui vient d'être choisi.
    func keep(_ url: URL, in settings: AppSettings) -> Bool {
        let scoped = url.startAccessingSecurityScopedResource()
        guard let data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else {
            if scoped { url.stopAccessingSecurityScopedResource() }
            return false
        }
        let path = url.standardizedFileURL.path
        settings.folderBookmarks[path] = data
        if scoped { open[path] = url }
        return true
    }

    func forget(_ path: String, in settings: AppSettings) {
        open.removeValue(forKey: path)?.stopAccessingSecurityScopedResource()
        settings.folderBookmarks[path] = nil
    }

    /// Rouvre les dossiers pas encore ouverts. Un signet périmé (disque rebranché ailleurs) est
    /// renouvelé, et le dossier suit s'il a changé de chemin.
    func openAll(_ settings: AppSettings, retry: Bool = false) {
        for (path, data) in settings.folderBookmarks where open[path] == nil || retry {
            if retry, let url = open[path], LibraryModel.isAvailable(url.path) { continue }
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil,
                                     bookmarkDataIsStale: &stale) else { continue }
            guard url.startAccessingSecurityScopedResource() || LibraryModel.isAvailable(url.path) else { continue }
            let now = url.standardizedFileURL.path
            open[path]?.stopAccessingSecurityScopedResource()
            open[path] = nil
            open[now] = url
            if stale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                settings.folderBookmarks[now] = fresh
            }
            if now != path {
                settings.folderBookmarks[path] = nil
                settings.folderBookmarks[now] = settings.folderBookmarks[now] ?? data
                settings.libraryPaths = settings.libraryPaths.map { $0 == path ? now : $0 }
            }
        }
    }
}

/// Prévient quand le contenu du dossier de l'iPad change (un film copié depuis le Mac ou Fichiers).
final class DocumentsWatcher {
    private var sources: [DispatchSourceFileSystemObject] = []

    func start(_ folder: URL, onChange: @escaping @MainActor () -> Void) {
        stop()
        // Le dossier lui-même et ses sous-dossiers directs (« Films », « Séries »…).
        var folders = [folder]
        if let subs = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                                  options: [.skipsHiddenFiles]) {
            folders += subs.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }.prefix(32)
        }
        for f in folders {
            let fd = open(f.path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete],
                                                                   queue: .main)
            source.setEventHandler { MainActor.assumeIsolated { onChange() } }
            source.setCancelHandler { close(fd) }
            source.resume()
            sources.append(source)
        }
    }

    func stop() {
        sources.forEach { $0.cancel() }
        sources = []
    }
}
