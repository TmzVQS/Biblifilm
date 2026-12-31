import Foundation

/// Deleting a film: what goes with its file, and how a server is asked to delete one of its own.
/// The same file in Biblifilm for Mac and for iPad.
enum FilmRemoval {

    static let subtitleExtensions: Set<String> = ["srt", "ass", "ssa", "vtt", "sub", "idx", "sup", "smi"]
    static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "webp", "svg", "gif"]
    /// What comes along with a film in its folder, and is of no use without it.
    private static let packaging: Set<String> = subtitleExtensions.union(imageExtensions)
        .union(["nfo", "txt", "sfv", "md5", "url"])
    /// The images a media server keeps next to a film: "Film-poster.jpg", or "poster.jpg" in its folder.
    static let imageKinds = "(folder|poster|backdrop[0-9]*|fanart[0-9]*|landscape|thumb|logo|clearlogo|banner|disc|clearart)"

    /// What to delete with `video`: its whole folder when it holds nothing but this film, else the file
    /// with its own subtitles, images and sheet. Never one of the library's folders, never a folder that
    /// holds another film or a file of another kind.
    static func targets(for video: URL, roots: [String]) -> [URL] {
        let folder = video.deletingLastPathComponent()
        if isInside(folder.path, of: roots), holdsOnly(video, in: folder) { return [folder] }
        return [video] + companions(of: video)
    }

    /// Strictly inside one of the library's folders, and not above another.
    private static func isInside(_ folder: String, of roots: [String]) -> Bool {
        let folder = plain(folder), roots = roots.map(plain)
        return roots.contains { folder.hasPrefix($0 + "/") }
            && !roots.contains { $0 == folder || $0.hasPrefix(folder + "/") }
    }

    private static func holdsOnly(_ video: URL, in folder: URL) -> Bool {
        // Unreadable, even in part: it may hold anything.
        var readable = true
        guard let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                       errorHandler: { _, _ in readable = false; return false }) else { return false }
        let wanted = plain(video.path)
        var found = false
        for case let url as URL in all {
            if plain(url.path) == wanted { found = true; continue }
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { continue }
            let name = url.lastPathComponent
            if name == ".DS_Store" || name.hasPrefix("._") || name == "Thumbs.db" { continue }
            guard packaging.contains(url.pathExtension.lowercased()) else { return false }
        }
        return found && readable
    }

    /// The files next to `video` that are its own: "Alien.fr.srt", "Alien-poster.jpg" and "Alien.nfo" go
    /// with "Alien.mkv"; "Alien.3.fr.srt" stays when there is an "Alien.3.mkv".
    static func companions(of video: URL) -> [URL] {
        let folder = video.deletingLastPathComponent()
        let siblings = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let mine = stem(video)
        let others = siblings.filter { FilenameParser.playableExtensions.contains($0.pathExtension.lowercased()) }
            .map(stem).filter { $0 != mine }
        // The same film in two formats: what is beside them serves the one that stays.
        let twin = siblings.contains {
            FilenameParser.playableExtensions.contains($0.pathExtension.lowercased())
                && stem($0) == mine && plain($0.path) != plain(video.path)
        }
        guard !twin else { return [] }
        return siblings.filter { file in
            let name = stem(file), ext = file.pathExtension.lowercased()
            if others.contains(where: { $0.count > mine.count && (name == $0 || name.hasPrefix($0 + ".") || name.hasPrefix($0 + "-")) }) {
                return false
            }
            if subtitleExtensions.contains(ext) { return name == mine || name.hasPrefix(mine + ".") }
            if ext == "nfo" { return name == mine }
            if imageExtensions.contains(ext) { return name == mine || imageOwner(name) == mine }
            return false
        }
    }

    /// "film" for "film-poster"; nil when the name is not that of a server's image.
    static func imageOwner(_ stem: String) -> String? {
        guard let range = stem.range(of: "-\(imageKinds)$", options: .regularExpression) else { return nil }
        return String(stem[..<range.lowerBound])
    }

    static func stem(_ url: URL) -> String {
        url.deletingPathExtension().lastPathComponent.precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func plain(_ path: String) -> String {
        let path = URL(fileURLWithPath: path).standardizedFileURL.path.precomposedStringWithCanonicalMapping
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    // MARK: On a server

    /// Whether deleting `path` on the server could take other films with it. Jellyfin deletes the whole
    /// folder of a film it finds alone there -- subfolders and the films in them included.
    static func wouldTakeOthers(_ path: String, all: [String], roots: [String]) -> Bool {
        let folder = plain((path as NSString).deletingLastPathComponent)
        guard !roots.map(plain).contains(folder) else { return false }
        return all.map(plain).contains { other in
            other.hasPrefix(folder + "/") && (other as NSString).deletingLastPathComponent != folder
        }
    }
}

extension MediaServer {
    /// Deletes a film from the server's disk, for good: Jellyfin has no trash. Refuses rather than
    /// guess: the film must be known for certain, alone in its item, and alone to be taken away.
    static func delete(_ url: URL, size: Int64) async throws {
        guard let base = baseURL(from: address), let token, let userId else {
            throw Failure(message: "Pas connecté au serveur.")
        }
        // Asked again rather than remembered: the disk may have changed since.
        let answer = try await json(base, "Users/\(userId)/Items?Recursive=true&IncludeItemTypes=Movie,Episode,Video"
                                    + "&Fields=Path,MediaSources,CanDelete&EnableImages=false", token: token)
        let items = (array(answer, "Items") ?? []).filter { string($0, "Path") != nil }
        func bytes(_ item: [String: Any]) -> Int64 {
            (value((array(item, "MediaSources") ?? []).first ?? [:], "Size") as? NSNumber)?.int64Value ?? 0
        }
        var matches = items.filter { string($0, "Path")!.precomposedStringWithCanonicalMapping == url.path.precomposedStringWithCanonicalMapping }
        if matches.isEmpty, size > 0 {
            matches = items.filter { nameKey(string($0, "Path")!) == nameKey(url.path) && bytes($0) == size }
        }
        guard let item = matches.first, let id = string(item, "Id"), let path = string(item, "Path") else {
            throw Failure(message: "Le serveur n'a pas ce film.")
        }
        guard matches.count == 1 else {
            throw Failure(message: "Le serveur a plusieurs fois ce fichier : supprimez celui qui est en trop depuis l'ordinateur où il est rangé.")
        }
        guard bool(item, "CanDelete") != false else {
            throw Failure(message: "Votre compte Jellyfin n'a pas le droit de supprimer. Un administrateur peut l'accorder dans Jellyfin : Tableau de bord → Utilisateurs → Autoriser la suppression de médias.")
        }
        guard (array(item, "MediaSources") ?? []).count <= 1 else {
            throw Failure(message: "Le serveur réunit plusieurs versions de ce film et les supprimerait toutes. Supprimez-le depuis l'ordinateur où il est rangé.")
        }
        // Only an administrator may read the libraries' folders; without them, the check is stricter.
        let folders = (try? await send(base, "Library/VirtualFolders", method: "GET", body: nil, token: token))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } ?? []
        guard !FilmRemoval.wouldTakeOthers(path, all: items.compactMap { string($0, "Path") },
                                           roots: folders.flatMap { value($0, "Locations") as? [String] ?? [] }) else {
            throw Failure(message: "Le dossier de ce film en contient d'autres, que le serveur supprimerait avec lui. Supprimez-le depuis l'ordinateur où il est rangé.")
        }
        do {
            try await send(base, "Items/\(id)", method: "DELETE", body: nil, token: token)
        } catch let failure as Failure where failure.message.contains("(404)") {
            // The answer to a first try was lost on the way: the film is gone.
        }
    }
}
