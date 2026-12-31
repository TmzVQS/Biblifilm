import Foundation

/// A source of online metadata.
protocol MetadataProvider: Sendable {
    var name: String { get }
    func lookup(_ parsed: ParsedName, language: String) async throws -> MediaMetadata?
}

enum MetadataError: LocalizedError {
    case badResponse(Int)
    case noKey

    var errorDescription: String? {
        switch self {
        case .badResponse(let c): return "Réponse du service : HTTP \(c)"
        case .noKey: return "Clé API TMDB manquante"
        }
    }
}

/// Shared JSON fetch used by every provider.
enum HTTP {
    static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 20
        c.waitsForConnectivity = false
        // As long as the service says its answer holds, not for ever: "Rechercher à nouveau" must be
        // able to see a page corrected since.
        c.requestCachePolicy = .useProtocolCachePolicy
        return URLSession(configuration: c)
    }()

    static func json<T: Decodable>(_ type: T.Type, from url: URL,
                                   headers: [String: String] = [:]) async throws -> T {
        var req = URLRequest(url: url)
        req.setValue("Biblifilm/1.0", forHTTPHeaderField: "User-Agent")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }

        var attempt = 0
        while true {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) else {
                return try JSONDecoder().decode(type, from: data)
            }
            // Asked too fast (TVmaze allows twenty questions every ten seconds): wait and ask again,
            // or the end of a large library would pass for unknown.
            guard http.statusCode == 429, attempt < 4 else { throw MetadataError.badResponse(http.statusCode) }
            attempt += 1
            let wait = http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? 3
            try await Task.sleep(nanoseconds: UInt64(min(max(wait, 0.1), 15) * 1_000_000_000))
        }
    }

    /// Nil when the service answers that it has no such page (an episode it does not list); any other
    /// failure is thrown, so that half an answer is not kept for a whole one.
    static func ifExists<T>(_ fetch: () async throws -> T) async throws -> T? {
        do { return try await fetch() } catch MetadataError.badResponse(404) { return nil }
    }

    static func encode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? s
    }
}

/// Coordinates providers and caches results on disk so a rescan is instant.
actor MetadataService {
    static let shared = MetadataService()

    private var cache: [String: MediaMetadata] = [:]
    private var inFlight: [String: Task<(MediaMetadata?, Error?), Never>] = [:]
    private let cacheURL: URL
    private var dirty = false

    private let providers: @Sendable (MetadataSettings) -> [MetadataProvider]

    static func online(_ settings: MetadataSettings) -> [MetadataProvider] {
        var providers: [MetadataProvider] = []
        if let key = settings.tmdbKey, !key.isEmpty { providers.append(TMDBProvider(apiKey: key)) }
        providers.append(TVmazeProvider())
        return providers
    }

    /// The parameters are for the tests; the app always uses the shared service.
    init(cacheURL: URL = AppSettings.supportDirectory.appendingPathComponent("metadata-cache.json"),
         providers: @escaping @Sendable (MetadataSettings) -> [MetadataProvider] = MetadataService.online) {
        self.cacheURL = cacheURL
        self.providers = providers
        if let data = try? Data(contentsOf: cacheURL),
           let decoded = try? JSONDecoder().decode([String: MediaMetadata].self, from: data) {
            cache = decoded
        }
    }

    /// Cache key includes the episode so each episode keeps its own title.
    private func key(_ p: ParsedName, language: String) -> String {
        var k = "\(p.showKey)|\(language)"
        if let s = p.season, let e = p.episode { k += "|s\(s)e\(e)" }
        else if let a = p.absoluteEpisode { k += "|a\(a)" }
        return k
    }

    func cached(_ p: ParsedName, language: String) -> MediaMetadata? {
        cache[key(p, language: language)]
    }

    /// The same for a whole library, in one go.
    func cached(_ list: [ParsedName], language: String) -> [MediaMetadata?] {
        list.map { cache[key($0, language: language)] }
    }

    /// Look up metadata, coalescing duplicate concurrent requests. Nil is an answer -- nobody knows
    /// this film -- and is remembered; it throws when a service could not be asked (no network, a
    /// failure on its side), and nothing is remembered then, so that the next launch asks again.
    func metadata(for parsed: ParsedName, settings: MetadataSettings) async throws -> MediaMetadata? {
        let k = key(parsed, language: settings.language)
        if let hit = cache[k] { return hit }
        if let running = inFlight[k] {
            let (found, failure) = await running.value
            if found == nil, let failure { throw failure }
            return found
        }

        let sources = providers(settings)
        let task = Task<(MediaMetadata?, Error?), Never> {
            var failure: Error?
            for provider in sources {
                do {
                    if let found = try await provider.lookup(parsed, language: settings.language) {
                        return (found, failure)
                    }
                } catch {
                    failure = error   // try the next provider
                }
            }
            return (nil, failure)
        }
        inFlight[k] = task

        defer { inFlight[k] = nil }
        let (result, failure) = await task.value
        if let failure {
            // The second choice's answer, for want of the first: shown, but asked again next time.
            guard let result else { throw failure }
            return result
        }

        // Record misses too, so we don't hammer the network on every launch.
        let toStore = result ?? MediaMetadata(matched: false)
        cache[k] = toStore
        dirty = true
        return result
    }

    func flush() {
        guard dirty else { return }
        if let data = try? JSONEncoder().encode(cache) {
            try? data.write(to: cacheURL, options: .atomic)
            dirty = false
        }
    }

    /// Pin a result to an item's own key.
    ///
    /// A correction is filed under the file we corrected, never under the title
    /// the user typed: keying it by the typed title left the original key --
    /// and its wrong answer -- sitting in the cache, so the fix was forgotten
    /// on the next launch.
    func store(_ meta: MediaMetadata, for p: ParsedName, language: String) {
        cache[key(p, language: language)] = meta
        dirty = true
        flush()
    }

    /// The possible matches for the correction sheet. Only TMDB knows enough
    /// alternative titles to be worth offering a choice from, so an empty list
    /// here means "no key", not "nothing matches".
    func candidates(for parsed: ParsedName,
                    settings: MetadataSettings) async throws -> [MatchCandidate] {
        guard let key = settings.tmdbKey, !key.isEmpty else { return [] }
        return try await TMDBProvider(apiKey: key).candidates(parsed, language: settings.language)
    }

    /// Resolve one candidate the user picked. Deliberately skips the cache:
    /// the whole point is to overrule what is in it.
    func metadata(for candidate: MatchCandidate, parsed: ParsedName,
                  settings: MetadataSettings) async throws -> MediaMetadata? {
        guard let key = settings.tmdbKey, !key.isEmpty else { return nil }
        return try await TMDBProvider(apiKey: key)
            .metadata(for: candidate, parsed: parsed, language: settings.language)
    }

    /// Forget one entry so the next lookup goes back to the network. Without
    /// this, "rechercher les infos à nouveau" simply handed back the cached
    /// answer -- including a wrong match, which then stuck for good.
    func forget(_ p: ParsedName, language: String) {
        if cache.removeValue(forKey: key(p, language: language)) != nil {
            dirty = true
            flush()
        }
    }

    /// Drop only the recorded misses, so a newly-added API key can retry them
    /// without discarding everything already resolved.
    func forgetUnmatched() {
        let before = cache.count
        cache = cache.filter { $0.value.matched }
        if cache.count != before { dirty = true; flush() }
    }

    func clearCache() {
        cache.removeAll()
        dirty = true
        flush()
    }

    var cacheCount: Int { cache.count }

    /// Every image TMDB has for the sagas these films belong to.
    func sagaPosters(of films: [MediaMetadata], settings: MetadataSettings) async -> [String] {
        guard let key = settings.tmdbKey, !key.isEmpty else { return [] }
        // One film per saga is enough to find it.
        var ids: [String: Int] = [:]
        for film in films {
            if let saga = film.collectionName, let id = film.tmdbID, ids[saga] == nil { ids[saga] = id }
        }
        var found: [String] = []
        for (_, id) in ids.sorted(by: { $0.key < $1.key }) {
            found += (try? await TMDBProvider(apiKey: key).sagaPosters(ofMovie: id, language: settings.language)) ?? []
        }
        return found
    }

    /// Films identified before sagas were read: asks TMDB for their saga, keeping everything else
    /// (manual corrections included). Returns true when something changed.
    func fillCollections(settings: MetadataSettings) async -> Bool {
        guard let key = settings.tmdbKey, !key.isEmpty else { return false }
        let provider = TMDBProvider(apiKey: key)
        let pending = cache.filter { _, m in
            m.matched && m.source == provider.name && m.season == nil && m.episode == nil && m.collectionChecked == nil
        }
        var changed = false
        for (k, meta) in pending {
            if Task.isCancelled { break }
            guard let found = await provider.collection(of: meta, language: settings.language) else { continue }
            var updated = meta
            updated.collectionName = found.name
            updated.collectionPosterURL = found.poster
            updated.tmdbID = updated.tmdbID ?? found.id
            updated.collectionChecked = true
            cache[k] = updated
            dirty = true
            changed = true
        }
        if changed { flush() }
        return changed
    }
}

/// Immutable snapshot of settings, safe to pass into the actor.
struct MetadataSettings: Sendable {
    var tmdbKey: String?
    var language: String
}
