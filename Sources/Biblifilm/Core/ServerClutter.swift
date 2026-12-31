import AppKit
import Foundation

/// The images and sheets (.nfo) Jellyfin leaves next to the films, five files for each: found here, so
/// that they can go to the Trash once Jellyfin has been told to keep them with its own data.
enum ServerClutter {

    struct Group: Sendable {
        /// The film they go with, or the folder when they describe it as a whole.
        let owner: String
        let isFolder: Bool
        var files: [URL]
    }

    static func find(in roots: [String]) -> [Group] {
        var groups: [Group] = []
        var seen = Set<String>()
        for root in roots {
            var folders = [URL(fileURLWithPath: root, isDirectory: true)]
            while let folder = folders.popLast() {
                guard !Task.isCancelled, seen.insert(folder.standardizedFileURL.path).inserted,
                      let content = try? FileManager.default.contentsOfDirectory(
                        at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                        options: [.skipsHiddenFiles]) else { continue }
                var files: [URL] = []
                for url in content {
                    let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    if values?.isSymbolicLink == true { continue }
                    // Built on the path given, which is the one the server knows: the listing may go by another.
                    let here = folder.appendingPathComponent(url.lastPathComponent, isDirectory: values?.isDirectory == true)
                    if values?.isDirectory == true { folders.append(here) } else { files.append(here) }
                }
                groups += find(among: files, folder: folder)
            }
        }
        return groups
    }

    /// An image counts only beside a sheet written by Jellyfin: one put there by hand, or that came
    /// with the film, stays.
    private static func find(among files: [URL], folder: URL) -> [Group] {
        let sheets = files.filter { $0.pathExtension.lowercased() == "nfo" && isServerSheet($0) }
        guard !sheets.isEmpty else { return [] }
        let images = files.filter { FilmRemoval.imageExtensions.contains($0.pathExtension.lowercased()) }
        let owned = Dictionary(grouping: images) { FilmRemoval.imageOwner(FilmRemoval.stem($0)) ?? "" }
        return sheets.map { sheet in
            let name = FilmRemoval.stem(sheet)
            if ["movie", "tvshow", "season"].contains(name) {
                let whole = images.filter {
                    FilmRemoval.stem($0).range(of: "^\(FilmRemoval.imageKinds)$", options: .regularExpression) != nil
                }
                return Group(owner: folder.path, isFolder: true, files: [sheet] + whole)
            }
            return Group(owner: folder.path + "/" + name, isFolder: false, files: [sheet] + (owned[name] ?? []))
        }
    }

    /// Release notes are .nfo files too, and stay: Jellyfin's are XML, with a mark other programs do not write.
    static func isServerSheet(_ url: URL) -> Bool {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 2_000_000,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
        return text.prefix(200).contains("<?xml") && text.contains("<lockdata>")
            && text.range(of: "<(movie|episodedetails|tvshow|season|musicvideo)>", options: .regularExpression) != nil
    }

    /// Whether the item of the server at `path` is described by this group.
    static func describes(_ group: Group, path: String) -> Bool {
        let url = URL(fileURLWithPath: path, isDirectory: false)
        func same(_ a: String, _ b: String) -> Bool {
            a.precomposedStringWithCanonicalMapping.lowercased() == b.precomposedStringWithCanonicalMapping.lowercased()
        }
        let folder = url.deletingLastPathComponent().path
        if group.isFolder { return same(path, group.owner) || same(folder, group.owner) }
        return same(folder + "/" + FilmRemoval.stem(url), group.owner)
    }
}

extension HomeServer {
    /// Counts what `tidy` would put away, for the settings.
    func lookForClutter() async {
        guard state == .ready, let folders, !folders.isEmpty else { clutter = nil; return }
        let groups = await Task.detached(priority: .utility) { ServerClutter.find(in: folders) }.value
        clutter = groups.reduce(0) { $0 + $1.files.count }
    }

    /// Jellyfin keeps its images and sheets with its own data from now on; those already beside the
    /// films go to the Trash, and it fetches them again.
    func tidy() async {
        await run { [self] in
            tidied = 0
            defer { tidied = nil }
            try await keepSheetsOutOfFolders()
            let folders = try await serverFolders()
            let groups = await Task.detached(priority: .userInitiated) { ServerClutter.find(in: folders) }.value
            let total = groups.count
            guard total > 0 else { clutter = 0; return }
            let items = try await sheetItems()
            // A few at a time, each batch complete: stopped half way, no film is left without its images.
            for start in stride(from: 0, to: total, by: 25) {
                let batch = Array(groups[start..<min(start + 25, total)])
                let files = batch.flatMap(\.files).filter { FileManager.default.fileExists(atPath: $0.path) }
                if !files.isEmpty { try await discard(files) }
                for item in items where batch.contains(where: { ServerClutter.describes($0, path: item.path) }) {
                    try await MediaServer.send(Self.base, "Items/\(item.id)/Refresh?metadataRefreshMode=ValidationOnly&imageRefreshMode=FullRefresh",
                                               method: "POST", body: nil, token: MediaServer.token)
                }
                tidied = Double(start + batch.count) / Double(total)
            }
            await lookForClutter()
        }
    }

    private func sheetItems() async throws -> [(id: String, path: String)] {
        guard let userId = MediaServer.userId else { throw MediaServer.Failure(message: "Pas connecté au serveur.") }
        let answer = try await MediaServer.json(Self.base, "Users/\(userId)/Items?Recursive=true&IncludeItemTypes=Movie,Episode,Video,Series,Season,MusicVideo"
                                                + "&Fields=Path&EnableImages=false", token: MediaServer.token, timeout: 30)
        return (MediaServer.array(answer, "Items") ?? []).compactMap { item in
            guard let id = MediaServer.string(item, "Id"), let path = MediaServer.string(item, "Path") else { return nil }
            return (id, path)
        }
    }

    /// Everything else in the libraries' settings is sent back as it was.
    private func keepSheetsOutOfFolders() async throws {
        let data = try await MediaServer.send(Self.base, "Library/VirtualFolders", method: "GET", body: nil, token: MediaServer.token)
        for library in (try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? [] {
            guard MediaServer.string(library, "CollectionType") != "boxsets",
                  let id = MediaServer.string(library, "ItemId"),
                  var options = MediaServer.dict(library, "LibraryOptions") else { continue }
            let savers = MediaServer.value(options, "MetadataSavers") as? [String]
            if MediaServer.bool(options, "SaveLocalMetadata") == false, savers == [] { continue }
            options["SaveLocalMetadata"] = false
            options["MetadataSavers"] = [String]()
            try await MediaServer.send(Self.base, "Library/VirtualFolders/LibraryOptions", method: "POST",
                                       body: ["Id": id, "LibraryOptions": options], token: MediaServer.token)
        }
    }
}
