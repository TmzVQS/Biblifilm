import SwiftUI

/// Every episode of one season of one series, shown in the grid as a single tile.
struct SeasonGroup: Identifiable, Hashable {
    let seriesTitle: String
    let season: Int?
    /// Set when this tile holds films/OAVs/bonus rather than numbered episodes.
    var special: SpecialKind?
    var episodes: [MediaItem]
    /// A film saga (TMDB collection): `seriesTitle` is the saga, `episodes` its films in release order.
    var isCollection = false
    /// The saga's image chosen by hand, if any.
    var chosenPoster: String?

    var id: String {
        if isCollection { return "c|\(seriesTitle)" }
        if let special { return "\(seriesTitle)|x\(special.bucketLabel)" }
        return "\(seriesTitle)|s\(season.map(String.init) ?? "?")"
    }

    /// The first episode that actually resolved artwork wins.
    var posterURL: String? {
        if let chosenPoster { return chosenPoster }
        if isCollection, let poster = episodes.compactMap({ $0.metadata?.collectionPosterURL }).first { return poster }
        return episodes.compactMap { $0.metadata?.posterURL }.first
    }

    /// Every image already known for this saga: the one shown, its films' posters, TMDB's for the saga.
    var knownPosters: [String] {
        var seen = Set<String>()
        return ([posterURL] + episodes.map { $0.metadata?.posterURL } + episodes.map { $0.metadata?.collectionPosterURL })
            .compactMap { $0 }.filter { seen.insert($0).inserted }
    }

    var year: Int? { episodes.compactMap { $0.metadata?.year }.first }
    var genres: [String] { episodes.compactMap { $0.metadata?.genres }.first(where: { !$0.isEmpty }) ?? [] }
    var overview: String? {
        episodes.compactMap { $0.metadata?.overview }.first { !($0.isEmpty) }
    }

    var isIdentified: Bool { episodes.contains { $0.metadata?.matched == true } }
    var totalSize: Int64 { episodes.reduce(0) { $0 + $1.fileSize } }
    var latestModified: Date { episodes.map(\.modified).max() ?? .distantPast }

    var seasonLabel: String {
        if isCollection { return "Saga" }
        if let special { return special.bucketLabel }
        guard let season else { return "Épisodes" }
        return "Saison \(season)"
    }

    var subtitle: String {
        let n = episodes.count
        if isCollection { return "Saga · \(n) films" }
        if special != nil {
            return "\(seasonLabel) · \(n) titre\(n > 1 ? "s" : "")"
        }
        return "\(seasonLabel) · \(n) épisode\(n > 1 ? "s" : "")"
    }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file)
    }

    /// A saga's films in release order, then by title.
    static func sortFilms(_ items: [MediaItem]) -> [MediaItem] {
        items.sorted { lhs, rhs in
            let l = lhs.metadata?.year ?? lhs.parsed.year ?? Int.max
            let r = rhs.metadata?.year ?? rhs.parsed.year ?? Int.max
            return l != r ? l < r : lhs.displayTitle.localizedStandardCompare(rhs.displayTitle) == .orderedAscending
        }
    }

    /// "Freddy - Saga" → "Freddy" ; "Vendredi 13 - Collection" → "Vendredi 13".
    static func sagaTitle(_ name: String) -> String {
        // TMDB writes "Freddy Krueger - Saga", sometimes with a no-break space or another dash.
        let trimmed = name.replacingOccurrences(of: #"[\s\u00A0]*(?:[-–—:][\s\u00A0]*)?(?:Saga|Collection|La saga|La collection)$"#,
                                                with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? name : trimmed
    }

    /// Episodes in playback order; specials by their own numbering.
    static func sortEpisodes(_ items: [MediaItem]) -> [MediaItem] {
        items.sorted { lhs, rhs in
            let l = (lhs.parsed.special != nil ? lhs.parsed.specialNumber : lhs.episodeNumber) ?? Int.max
            let r = (rhs.parsed.special != nil ? rhs.parsed.specialNumber : rhs.episodeNumber) ?? Int.max
            return (l, lhs.filename) < (r, rhs.filename)
        }
    }
}

/// One tile in the grid: a standalone file, or a whole season.
enum LibraryEntry: Identifiable, Hashable {
    case single(MediaItem)
    case season(SeasonGroup)

    var id: String {
        switch self {
        case .single(let item):  return "f:" + item.id
        case .season(let group): return "s:" + group.id
        }
    }

    /// Sorting and display both key off the series/film title, never the episode title.
    var sortTitle: String {
        switch self {
        case .single(let item):  return item.groupingTitle
        case .season(let group): return group.seriesTitle
        }
    }

    /// Ordering within one series: seasons first, then films, then bonus.
    var seasonNumber: Int {
        switch self {
        case .single:
            return 0
        case .season(let group):
            switch group.special {
            case .none:              return group.season ?? 9_000
            case .film, .oav, .special: return 10_000
            case .extra:             return 10_001
            }
        }
    }

    var displayTitle: String { sortTitle }

    var displaySubtitle: String {
        switch self {
        case .single(let item):  return item.displaySubtitle
        case .season(let group): return group.subtitle
        }
    }

    var posterURL: String? {
        switch self {
        case .single(let item):  return item.metadata?.posterURL
        case .season(let group): return group.posterURL
        }
    }

    var kind: MediaKind {
        switch self {
        case .single(let item): return item.kind
        case .season(let group): return group.isCollection ? .movie : .episode
        }
    }

    var latestModified: Date {
        switch self {
        case .single(let item):  return item.modified
        case .season(let group): return group.latestModified
        }
    }

    var totalSize: Int64 {
        switch self {
        case .single(let item):  return item.fileSize
        case .season(let group): return group.totalSize
        }
    }

    var episodeCount: Int {
        switch self {
        case .single:            return 1
        case .season(let group): return group.episodes.count
        }
    }

    var isIdentified: Bool {
        switch self {
        case .single(let item):  return item.metadata?.matched == true
        case .season(let group): return group.isIdentified
        }
    }

    /// Everything playable in this tile, in order.
    var playableURLs: [URL] {
        switch self {
        case .single(let item):  return [item.url]
        case .season(let group): return group.episodes.map(\.url)
        }
    }

    /// Groups episodes by series + season, and films by saga when at least two of a saga are there;
    /// everything else stays standalone.
    static func build(from items: [MediaItem], collections: Bool = true) -> [LibraryEntry] {
        var singles: [LibraryEntry] = []
        var buckets: [String: SeasonGroup] = [:]
        var order: [String] = []

        var sagas: [String: [MediaItem]] = [:]
        var sagaOrder: [String] = []
        func add(_ item: MediaItem, to name: String) {
            if sagas[name] == nil { sagaOrder.append(name) }
            sagas[name, default: []].append(item)
        }
        let overrides = collections ? SagaOverrides.all : [:]
        var loose: [MediaItem] = []
        for item in items where collections && item.kind == .movie {
            // A choice made by hand wins: a saga, or "" for none.
            if let chosen = overrides[item.parsed.showKey] {
                if !chosen.isEmpty { add(item, to: chosen) }
                continue
            }
            if let name = item.metadata?.collectionName, item.metadata?.matched == true {
                add(item, to: SeasonGroup.sagaTitle(name))
            } else {
                loose.append(item)
            }
        }
        // A film TMDB puts in no saga, but whose title starts with one that is here ("Vendredi 13",
        // the 2009 remake), joins it.
        let known = sagaOrder.map { (name: $0, folded: SagaOverrides.fold($0)) }
        for item in loose where !known.isEmpty {
            let title = SagaOverrides.fold(item.metadata?.matched == true ? item.metadata?.seriesTitle ?? item.parsed.title
                                                                         : item.parsed.title)
            if let saga = known.first(where: { title.hasPrefix($0.folded)
                && (title == $0.folded || " :,".contains(title[title.index(title.startIndex, offsetBy: $0.folded.count)])) }) {
                add(item, to: saga.name)
            }
        }
        let grouped = Set(sagas.filter { $0.value.count >= 2 }.values.flatMap { $0.map(\.id) })

        for item in items {
            if grouped.contains(item.id) { continue }
            guard item.kind == .episode else {
                singles.append(.single(item))
                continue
            }
            // Films, OAVs and bonus material get their own tile rather than
            // being mixed into the season's episode list.
            let key: String
            if let special = item.parsed.special {
                key = "\(item.groupingTitle)|x\(special.bucketLabel)"
            } else {
                key = "\(item.groupingTitle)|s\(item.seasonNumber.map(String.init) ?? "?")"
            }
            if buckets[key] == nil {
                buckets[key] = SeasonGroup(
                    seriesTitle: item.groupingTitle,
                    season: item.parsed.special == nil ? item.seasonNumber : nil,
                    special: item.parsed.special,
                    episodes: [])
                order.append(key)
            }
            buckets[key]?.episodes.append(item)
        }

        var result = singles
        let posters = collections ? SagaPosters.all : [:]
        for name in sagaOrder {
            guard let films = sagas[name], films.count >= 2 else { continue }
            result.append(.season(SeasonGroup(seriesTitle: name, season: nil, special: nil,
                                              episodes: SeasonGroup.sortFilms(films), isCollection: true,
                                              chosenPoster: posters[name])))
        }
        for key in order {
            guard var group = buckets[key] else { continue }
            group.episodes = SeasonGroup.sortEpisodes(group.episodes)
            result.append(.season(group))
        }
        return result
    }
}

/// What the "Ranger dans une saga" window is about: one film, or every film of a saga.
struct SagaEditing: Identifiable {
    let films: [MediaItem]
    let title: String
    /// The saga being moved or renamed; nil for a single film.
    let saga: String?

    init(film: MediaItem) { films = [film]; title = film.displayTitle; saga = nil }
    init(saga group: SeasonGroup) {
        films = group.episodes
        title = "\(group.seriesTitle) · \(group.episodes.count) films"
        saga = group.seriesTitle
    }

    var id: String { saga.map { "s:" + $0 } ?? "f:" + (films.first?.id ?? "") }
}

/// Sagas chosen by hand, by film (its parsed title and year), kept across launches and rescans:
/// a saga name, or "" for "in no saga".
enum SagaOverrides {
    static let key = "sagaOverrides"
    /// Goes up at every change, for whoever keeps a list worked out from these.
    nonisolated(unsafe) private(set) static var revision = 0

    static var all: [String: String] {
        UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
    }

    /// `saga` nil goes back to the automatic choice.
    static func set(_ saga: String?, for item: MediaItem) {
        var map = all
        map[item.parsed.showKey] = saga?.trimmingCharacters(in: .whitespaces)
        UserDefaults.standard.set(map, forKey: key)
        revision += 1
    }

    /// Something else about the sagas changed (an image): lists worked out from them are out of date.
    static func touch() { revision += 1 }

    static func hasOverride(_ item: MediaItem) -> Bool { all[item.parsed.showKey] != nil }

    /// Case, accents and apostrophes do not matter when comparing titles.
    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "fr_FR"))
            .replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .whitespaces)
    }
}

/// Saga images chosen by hand, by saga name: a web address, or a file copied into the app's own folder.
enum SagaPosters {
    static let key = "sagaPosters"
    /// Marks an image of the app's folder. Only its name is kept: on iPad that folder moves.
    private static let localPrefix = "biblifilm-image:"
    private static var directory: URL {
        AppSettings.supportDirectory.appendingPathComponent("Posters", isDirectory: true)
    }

    static var all: [String: String] {
        UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
    }

    /// Nil goes back to the automatic image.
    static func set(_ url: String?, for saga: String) {
        var map = all
        let old = map[saga]
        map[saga] = url
        UserDefaults.standard.set(map, forKey: key)
        // The app's own copy goes once no saga shows it any more; the user's file is never touched.
        if let old, !map.values.contains(old), let file = localFile(old) { try? FileManager.default.removeItem(at: file) }
        SagaOverrides.touch()
    }

    /// A renamed saga keeps its image.
    static func rename(_ old: String, to new: String) {
        guard old != new, let url = all[old], all[new] == nil else { return }
        set(url, for: new)
        set(nil, for: old)
    }

    static func localFile(_ url: String) -> URL? {
        guard url.hasPrefix(localPrefix) else { return nil }
        return directory.appendingPathComponent(URL(fileURLWithPath: String(url.dropFirst(localPrefix.count))).lastPathComponent)
    }

    /// Copies an image into the app's folder. Nil when it is not one.
    static func importImage(_ file: URL) -> String? {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: file), NSImage(data: data) != nil else { return nil }
        let name = UUID().uuidString + ".img"
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appendingPathComponent(name), options: .atomic)
        } catch { return nil }
        return localPrefix + name
    }
}
