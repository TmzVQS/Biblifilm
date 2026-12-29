import Combine
import Foundation

/// Where the viewer got to in one file.
struct WatchRecord: Codable, Hashable {
    var position: Double = 0        // seconds
    var duration: Double = 0        // seconds
    var watched: Bool = false
    var lastPlayed: Date = .now

    /// 0...1. Meaningless until we know the duration.
    var progress: Double {
        guard duration > 0 else { return 0 }
        return min(max(position / duration, 0), 1)
    }

    /// Past this point the episode counts as seen — the rest is credits.
    static let completionThreshold = 0.92

    /// Below this, "reprendre" would just mean "recommencer": the offer is
    /// noise and the seek is pointless. It used to be 30 seconds, which was
    /// long enough to lose a real viewing — an episode watched for a quarter
    /// of a minute appeared nowhere and restarted from zero.
    static let minimumResumeSeconds: Double = 5

    /// Don't offer to resume a few seconds in, or once effectively finished.
    ///
    /// Being seen does not rule it out: a film watched before, started again
    /// and left half way has a spot worth going back to. It used to, and the
    /// rewatch then restarted from zero every time while the spot sat in the
    /// file unused. Marking an item seen puts its position at the end, so a
    /// plain "seen" still offers nothing.
    var isResumable: Bool {
        position > Self.minimumResumeSeconds
            && progress < Self.completionThreshold
    }

    /// Seen, or begun. An episode put back to unseen keeps its record -- its date tells the other
    /// devices of the change -- but it is no longer a viewing.
    var isStarted: Bool { watched || position > 0 }

    var formattedPosition: String {
        let total = Int(position)
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s)
                     : String(format: "%d:%02d", m, s)
    }
}

/// Watched state and resume positions, persisted across launches.
@MainActor
final class WatchStore: ObservableObject {
    static let shared = WatchStore()

    /// Not `@Published`: every change goes through `changed(_:)`, so that the
    /// position a playing film reports every two seconds can be kept without
    /// redrawing the library each time. See `update`.
    private(set) var records: [String: WatchRecord] = [:] {
        willSet { if publishes { objectWillChange.send() } }
        didSet { revision += 1 }
    }
    /// Goes up at every change, quiet ones included, for whoever keeps a list worked out from these.
    private(set) var revision = 0
    private var publishes = true
    private var lastQuietPublish: Date = .distantPast

    private let fileURL: URL
    private var saveTask: Task<Void, Never>?

    /// Told of every change made on this device (path, whether it is a routine save of a playing
    /// film), so that it can be sent to the other ones. Not of what came from them: see `apply`.
    var onChange: ((String, Bool) -> Void)?

    /// `fileURL` is for the tests; the app always uses the shared store.
    init(fileURL: URL = AppSettings.supportDirectory.appendingPathComponent("watch-state.json")) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([String: WatchRecord].self, from: data) {
            // Dossier de l'appli déplacé par iOS : les chemins suivent
            var moved = false
            var fixed: [String: WatchRecord] = [:]
            for (path, record) in decoded {
                let now = ContainerPath.current(path)
                if now != path { moved = true }
                if let other = fixed[now], other.lastPlayed > record.lastPlayed { continue }
                fixed[now] = record
            }
            records = fixed
            if moved { DispatchQueue.main.async { WatchStore.shared.saveNow() } }
        }
    }

    func record(for path: String) -> WatchRecord? { records[path] }

    func progress(for item: MediaItem) -> Double { records[item.id]?.progress ?? 0 }
    func isWatched(_ item: MediaItem) -> Bool { records[item.id]?.watched ?? false }
    func resumePosition(for item: MediaItem) -> Double? {
        guard let r = records[item.id], r.isResumable else { return nil }
        return r.position
    }

    /// Called repeatedly while VLC plays. `routine` marks the periodic save of
    /// a film that is simply playing on, as opposed to a pause, a quit or the
    /// player closing, which views must reflect at once.
    func update(path: String, position: Double, duration: Double, routine: Bool = false) {
        var r = records[path] ?? WatchRecord()
        r.position = position
        if duration > 0 { r.duration = duration }
        r.lastPlayed = .now
        if r.progress >= WatchRecord.completionThreshold { r.watched = true }

        // This runs every two seconds for the whole film, so that a crash or a
        // force quit loses next to nothing. But every tile of the library
        // observes this store, and the library stays mounted under the player:
        // announcing each of those writes redrew every tile, every two seconds,
        // behind a film nobody was browsing. The record is still updated -- and
        // saved -- every time; views only hear about routine saves every 15
        // seconds, or at once when something they show flips (resumable,
        // watched, new).
        let before = records[path]
        let visible = before == nil
            || before?.watched != r.watched
            || before?.isResumable != r.isResumable
        let quiet = routine && !visible && Date().timeIntervalSince(lastQuietPublish) < 15
        if !quiet { lastQuietPublish = .now }
        publishes = !quiet
        records[path] = r
        publishes = true
        scheduleSave()
        onChange?(path, routine)
    }

    /// The film stopped where the last routine save left it: nothing to write, but views and the
    /// other devices, told of those saves only now and then, must hear of it at once.
    func settle(path: String) {
        guard records[path] != nil else { return }
        objectWillChange.send()
        onChange?(path, false)
    }

    /// Records that come from another device.
    func apply(_ incoming: [String: WatchRecord]) {
        records.merge(incoming) { _, new in new }
        scheduleSave()
    }

    func setWatched(_ watched: Bool, for item: MediaItem) {
        // Unseen already: a record would only say that nothing happened.
        if !watched, records[item.id]?.isStarted != true { return }
        var r = records[item.id] ?? WatchRecord()
        r.watched = watched
        r.lastPlayed = .now
        // Marking unwatched clears the resume point; marking seen moves it to
        // the end, so a half-way spot does not survive as something to resume.
        r.position = watched ? r.duration : 0
        records[item.id] = r
        scheduleSave()
        onChange?(item.id, false)
    }

    /// Out of "Reprendre", as if the last viewing had not been started: a film opened by mistake goes
    /// back to unseen, one seen before stays seen.
    func forgetPosition(of item: MediaItem) { setWatched(isWatched(item), for: item) }

    func setWatched(_ watched: Bool, for items: [MediaItem]) {
        for item in items { setWatched(watched, for: item) }
    }

    #if DEBUG
    /// Essais : oublie les fiches des fichiers dont le nom contient ce texte.
    func forgetFiles(named text: String) {
        records = records.filter { !(($0.key as NSString).lastPathComponent.hasPrefix(text)) }
        scheduleSave()
    }
    #endif

    func clearProgress(for item: MediaItem) {
        records.removeValue(forKey: item.id)
        scheduleSave()
    }

    // MARK: Season-level rollup

    func watchedCount(in group: SeasonGroup) -> Int {
        group.episodes.reduce(0) { $0 + (isWatched($1) ? 1 : 0) }
    }

    /// How far through the season, counting a part-watched episode as partial.
    func progress(in group: SeasonGroup) -> Double {
        guard !group.episodes.isEmpty else { return 0 }
        let total = group.episodes.reduce(0.0) { sum, ep in
            sum + (isWatched(ep) ? 1.0 : progress(for: ep))
        }
        return total / Double(group.episodes.count)
    }

    /// The episode to offer when resuming a season: where the viewer left
    /// off -- the episode played last if it is part-way through, else the
    /// next unseen one from there. Nil once the season is finished.
    ///
    /// It used to be the *first* part-watched episode of the season. One
    /// episode left at the credits (skipped to the next, say) then stuck at
    /// the front: after watching three more and quitting half way through a
    /// fourth, "Reprendre" went back to the credits of the old one, which
    /// looked exactly like the position had not been saved.
    func nextEpisode(in group: SeasonGroup) -> MediaItem? {
        let episodes = group.episodes
        let touched = episodes.indices.compactMap { index in
            records[episodes[index].id].flatMap { $0.isStarted ? (index, $0.lastPlayed) : nil }
        }
        if let last = touched.max(by: { $0.1 < $1.1 })?.0 {
            if resumePosition(for: episodes[last]) != nil { return episodes[last] }
            if let next = episodes[last...].first(where: { !isWatched($0) }) { return next }
        }
        return episodes.first { !isWatched($0) }
    }

    /// When the viewer last watched any episode of the season, nil if never.
    /// Doubles as "has this season been started?" -- which marking it unseen undoes: the date of
    /// that click used to bring the season to the front of "Reprendre" instead.
    func lastPlayed(in group: SeasonGroup) -> Date? {
        group.episodes.compactMap { records[$0.id] }.filter(\.isStarted).map(\.lastPlayed).max()
    }

    /// A season begun but not finished. It belongs under "Reprendre" even when
    /// no single file is mid-play: finishing episode 3 of 26 leaves the series
    /// to continue, not a series to forget.
    func isSeasonInProgress(_ group: SeasonGroup) -> Bool {
        lastPlayed(in: group) != nil && nextEpisode(in: group) != nil
    }

    // MARK: Persistence

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func saveNow() {
        guard let data = try? JSONEncoder().encode(records) else { return }

        // Keep the previous file as a backup before overwriting, once a day. Watch history
        // is hand-curated and irreplaceable; a rollback beats a rebuild. Replaced at every
        // save, the backup was two seconds old by the time a mistake was noticed.
        // Never let an empty state overwrite a populated backup.
        let backup = fileURL.deletingLastPathComponent()
            .appendingPathComponent("watch-state.backup.json")
        let taken = (try? backup.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let due = taken.map { Date().timeIntervalSince($0) > 86_400 } ?? true
        if due, !records.isEmpty, let previous = try? Data(contentsOf: fileURL), !previous.isEmpty {
            try? previous.write(to: backup, options: .atomic)
        }
        try? data.write(to: fileURL, options: .atomic)
    }

    /// Restore the previous save. Returns the number of entries recovered.
    @discardableResult
    func restoreFromBackup() -> Int {
        let backup = fileURL.deletingLastPathComponent()
            .appendingPathComponent("watch-state.backup.json")
        guard let data = try? Data(contentsOf: backup),
              let decoded = try? JSONDecoder().decode([String: WatchRecord].self, from: data)
        else { return 0 }
        records = decoded
        saveNow()
        return decoded.count
    }
}
