import AVFoundation
import UIKit
import Combine
import Foundation
import MobileVLCKit

/// The in-app player: owns the VLC engine, exposes playback state to SwiftUI,
/// and keeps the watch history up to date.
@MainActor
final class PlayerModel: NSObject, ObservableObject {
    static let shared = PlayerModel()

    /// The item on screen. Non-nil means the player is showing.
    @Published private(set) var current: MediaItem?
    @Published private(set) var isPlaying = false {
        didSet { if isPlaying != oldValue { updateSleepAssertion() } }
    }
    @Published private(set) var isBuffering = false
    @Published private(set) var time: Double = 0        // seconds
    @Published private(set) var duration: Double = 0    // seconds
    @Published var volume: Int = 100 { didSet { applyVolume() } }
    @Published private(set) var failure: String?
    /// Where a jump was asked to land, until the engine gets there. The bar and the clock show it
    /// meanwhile, rather than the old position the engine still reports, and further jumps (← →
    /// pressed several times) add up from it instead of from a clock that has not caught up yet.
    @Published private(set) var seekTarget: Double?
    /// How far the film is loaded, in seconds, for a film read from the server as a file: the
    /// lighter part of the bar. Nil when unknown (a local file, an encoded stream).
    @Published private(set) var bufferedUntil: Double?

    /// Audio and subtitle tracks of the current file. VLC only knows them
    /// once it has parsed the stream, so these fill in shortly after play().
    @Published private(set) var audioTracks: [MediaTrack] = []
    @Published private(set) var subtitleTracks: [MediaTrack] = []
    @Published private(set) var currentAudioTrack: Int = -1
    @Published private(set) var currentSubtitleTrack: Int = -1

    /// Transient on-screen readout after a volume gesture.
    @Published private(set) var volumeHUD: Int?

    /// Transient on-screen readout after a track change.
    @Published private(set) var infoHUD: String?

    /// Remaining items, used to roll on to the next episode.
    private var queue: [MediaItem] = []

    /// One selectable audio or subtitle track. `id` is VLC's track id;
    /// -1 means "no subtitles".
    struct MediaTrack: Identifiable, Hashable {
        let id: Int
        let name: String
    }

    /// What to pick when a file's tracks show up. VLC renumbers tracks per
    /// file, so a choice is remembered by label ("Track 2 - [French]") and
    /// re-applied to the next episode.
    private enum TrackChoice: Equatable {
        case automatic       // leave VLC's own pick alone
        case off             // subtitles only
        case named(String)
    }

    private var stickyAudio: TrackChoice = .automatic
    private var stickySubtitle: TrackChoice = .automatic
    private var pendingAudio: TrackChoice = .automatic
    private var pendingSubtitle: TrackChoice = .automatic
    /// When the current file's track list first showed up. Remembered
    /// choices are re-applied for a few seconds from then on.
    private var tracksSeenAt: Date?
    private static let trackSettleTime: TimeInterval = 5

    /// Replaced on every load -- see `freshEngine()`.
    private(set) var player = VLCMediaPlayer()
    private var hudTask: Task<Void, Never>?
    private var infoTask: Task<Void, Never>?
    private var openWatchdog: Task<Void, Never>?
    private var stateTicker: Task<Void, Never>?
    private var lastPersist: Date = .distantPast
    private var lastPersistedPosition: Double = -1
    private var pendingResume: Double?

    /// Set while the current film comes from the media server (Jellyfin) rather than from its file:
    /// the server's tracks, the ones chosen, and the play session of the stream.
    private struct Served {
        let itemID: MediaItem.ID
        let stream: MediaServer.Stream
        var audio: Int?
        var subtitle: Int?
        var session = UUID().uuidString
        /// 0: the file itself, read by VLC as a local one would be, with its own tracks. Else the
        /// bitrate of an HLS stream encoded by the server, which carries only the tracks asked for.
        var bitrate: Int
        var direct: Bool { bitrate == MediaServer.directQuality }
    }
    private var served: Served?
    private var serverLookup: Task<Void, Never>?
    #if DEBUG
    /// End-to-end tests only: every file goes through the wait for the server, which then answers
    /// "unavailable" after this many seconds -- the time a real server takes over Wi-Fi.
    nonisolated(unsafe) static var e2eLookupDelay: Double = 0
    #endif
    /// Shown in the player while the film comes from the server.
    @Published private(set) var servedLabel: String?
    /// Where the seek-bar vignettes read the film: the file itself from the server when it has it
    /// -- the share may well not be mounted -- else the file on disk.
    @Published private(set) var previewURL: URL?
    /// True once real playback has been observed for the current file.
    /// Guards against a file that fails to open reporting "ended" instantly.
    private var hasPlayed = false
    /// Set when the viewer pauses on purpose, so a pause on the last frame
    /// is not read as the end of the episode. It is also what the pause button shows and what
    /// holds: a pause pressed while the film is still loading stays a pause once it has loaded.
    @Published private(set) var pausedByUser = false
    /// When the last jump was asked for: a clock standing still just after one is the network
    /// fetching the new spot, not a freeze.
    private var lastSeekAt: Date = .distantPast
    /// Bytes VLC has read since the last jump, and its counter at the last look.
    private var bytesSinceSeek: Double = 0
    private var lastReadBytes: Int32?
    /// The second the bytes above are counted from.
    private var bufferAnchor: Double = 0

    /// Stall detection. The engine clock as of the last tick, and when it
    /// last moved: a clock standing still while nobody asked for a pause is
    /// the only honest sign that playback has died.
    private var lastEngineTime: Int32 = -1
    private var lastProgressAt: Date = .distantPast
    private var lastStallCheck: Date = .distantPast
    /// Reloads tried for the current stall, and when the last one happened.
    private var recoveryAttempts = 0
    private var lastRecoveryAt: Date = .distantPast
    /// When we last stopped the engine ourselves, so our own `.stopped`
    /// notifications are not mistaken for the player dying under us.
    private var lastDeliberateStop: Date = .distantPast
    /// Running while we sit out a drive that has gone away.
    private var awaitingVolume: Task<Void, Never>?
    /// Waits for the displays to stop changing before rebuilding the picture.
    private var displaySettle: Task<Void, Never>?
    /// Set when the displays changed during a pause. Reloading then would
    /// mean playing and pausing again before VLC has shown a frame -- a black
    /// picture under a spinner -- so the rebuild waits for the next "play".
    private var rebuildOnResume = false

    /// How long the clock may stand still before it counts as a freeze. Long
    /// enough not to fire on a slow seek, short enough that nobody has
    /// reached for the mouse yet.
    private static let stallTimeout: TimeInterval = 6
    /// The same, just after a jump: over the network the new spot takes a moment to arrive, and
    /// reloading the film then would only start the wait over.
    private static let seekStallTimeout: TimeInterval = 20
    /// Reloads in quick succession before we stop trying and say so.
    private static let maxRecoveryAttempts = 3
    /// How long to wait for a drive that has dropped off. The one this was
    /// written for comes back in about five seconds; a minute and a half is
    /// generous enough to cover a bad one and short enough that a drive
    /// genuinely unplugged does not leave a spinner up all evening.
    private static let volumeWaitTimeout: TimeInterval = 90
    /// Quiet time required after the last display change before rebuilding.
    /// A screen renegotiating its link fires ten changes a second, sometimes
    /// for over a minute; rebuilding on each one would only make it worse.
    private static let displaySettleDelay: UInt64 = 2_000_000_000

    private override init() {
        super.init()
        player.delegate = self
        // Le volume reste à 100 : le son se règle avec les boutons de l'iPad. Ne pas le relire dans VLC
        // ici : sans sortie audio ouverte, il répond -100, qui redonné à chaque film coupait tout le son.
        watchAudioSession()
    }

    // MARK: - Session audio de l'iPad

    /// Un appel, une alarme ou Siri coupe le son : le film se met en pause au lieu de défiler muet.
    /// Des écouteurs retirés : pause aussi, plutôt que le son d'un coup sur le haut-parleur.
    private func watchAudioSession() {
        let center = NotificationCenter.default
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            let options = AVAudioSession.InterruptionOptions(
                rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            MainActor.assumeIsolated {
                if type == .began { self?.audioInterrupted() }
                else { self?.audioInterruptionEnded(shouldResume: options.contains(.shouldResume)) }
            }
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
            MainActor.assumeIsolated {
                guard let self, self.wantsToPlay else { return }
                self.togglePlay()
            }
        }
        center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                AppDelegate.activateAudio()
                self?.audioInterrupted()
            }
        }
    }

    /// Le film était en route quand le son a été coupé : il peut repartir seul si l'iPad le permet.
    private var resumesAfterInterruption = false

    private func audioInterrupted() {
        guard current != nil, failure == nil else { return }
        if wantsToPlay {
            togglePlay()
            resumesAfterInterruption = true
        }
        // VLC ne rouvre pas toujours sa sortie audio après une coupure (iPadOS n'annonce pas toujours
        // la fin) : le film continuerait sans son. La reprise recharge donc le film au même endroit.
        rebuildOnResume = true
    }

    private func audioInterruptionEnded(shouldResume: Bool) {
        let resumes = resumesAfterInterruption && shouldResume
        resumesAfterInterruption = false
        // Avec la permission de reprendre, VLC rouvre lui-même le son : rien à recharger.
        if shouldResume { rebuildOnResume = false }
        guard current != nil, pausedByUser, resumes,
              UIApplication.shared.applicationState == .active else { return }
        togglePlay()
    }

    /// `isPlaying` used to be driven only by state notifications (unreliable)
    /// and time ticks (which stop while paused). A stale `true` made the pause
    /// button call `pause()` again -- which does nothing -- so playback never
    /// resumed. Polling keeps the flag honest.
    private func startStateTicker() {
        stateTicker?.cancel()
        stateTicker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard let self, self.current != nil else { return }
                var live = self.player.isPlaying
                if live && self.pausedByUser && self.pendingResume == nil {
                    // A pause asked for while VLC was still opening or fetching is not always
                    // taken; VLC then starts playing on its own once it has its data. Hold it.
                    self.player.pause()
                    live = false
                }
                if live != self.isPlaying { self.isPlaying = live }
                if live && self.isBuffering && self.seekTarget == nil { self.isBuffering = false }
                self.settleSeek()
                self.updateBuffered()
                self.meterNetwork()
                self.refreshTracks()
                self.checkForEndOfFile()
                self.checkForStall()
                self.persistProgress()
            }
        }
    }

    var isPresenting: Bool { current != nil }

    var canPlayNext: Bool { !queue.isEmpty }

    // MARK: - Opening

    /// Show the player for `item`, queueing `rest` to follow it.
    func open(_ item: MediaItem, following rest: [MediaItem] = [], fromStart: Bool = false) {
        failure = nil
        queue = rest
        start(item, fromStart: fromStart)
    }

    private func start(_ item: MediaItem, fromStart: Bool) {
        persistProgress(force: true)

        // The previous file stops here, not when the next one loads. With a media server to ask
        // first, loading comes a few seconds later, and until then the old file kept playing
        // under the new episode's name: its clock and its length were taken for the new one's.
        // The new episode then played with the old one's length -- a bar full before the end,
        // "seen" too early -- and, at the end of a file, its last frame passed for the new
        // episode's end, which marked it seen and skipped it.
        lastDeliberateStop = .now
        freshEngine()
        hasPlayed = false
        pendingResume = nil

        current = item
        time = 0
        duration = 0
        lastPersistedPosition = -1
        recoveryAttempts = 0
        lastRecoveryAt = .distantPast
        startStateTicker()

        let resume = { @MainActor in fromStart ? nil : WatchStore.shared.resumePosition(for: item) }
        let catchesUp = !fromStart && WatchSync.shared.needsCatchUp
        endServed()
        var asksServer = MediaServer.shouldStream(item.url)
        #if DEBUG
        if Self.e2eLookupDelay > 0 { asksServer = true }
        #endif
        guard asksServer else {
            guard catchesUp else { load(item, resumingAt: resume()); return }
            isBuffering = true
            serverLookup = Task { [weak self] in
                await WatchSync.shared.catchUp()
                guard let self, !Task.isCancelled, self.current?.id == item.id else { return }
                self.load(item, resumingAt: resume())
            }
            return
        }
        // Ask the server for the stream first; if it cannot help, read the file as before.
        isBuffering = true
        serverLookup = Task { [weak self] in
            // Meanwhile, where another device may have left this film.
            async let caughtUp: Void = catchesUp ? WatchSync.shared.catchUp() : ()
            var problem: String?
            var stream: MediaServer.Stream?
            #if DEBUG
            if Self.e2eLookupDelay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(Self.e2eLookupDelay * 1_000_000_000))
                problem = "serveur simulé"
            }
            #endif
            if problem == nil {
                do { stream = try await MediaServer.stream(for: item.url, size: item.fileSize) } catch { problem = error.localizedDescription }
            }
            var bitrate = MediaServer.quality
            // La qualité choisie est un plafond : un fichier qui pèse déjà moins (un DVDRip à 1,3 Mb/s
            // pour « Moyenne 8 Mb/s ») se lit tel quel. Le réencoder demanderait plus au Wi-Fi, et au Mac.
            if let stream, bitrate != MediaServer.directQuality, let rate = Self.fileRate(stream),
               rate <= Double(bitrate) * 0.9 {
                bitrate = MediaServer.directQuality
            }
            if let stream, bitrate == MediaServer.directQuality, !(await MediaServer.canReadDirectly(stream)) {
                bitrate = MediaServer.fallbackQuality
            }
            // Le réseau a déjà manqué de débit pour un film de ce poids : le flux encodé d'emblée,
            // plutôt que trois blocages avant d'y passer.
            if let stream, bitrate == MediaServer.directQuality, let need = Self.fileRate(stream),
               let have = MediaServer.measuredThroughput, need > have * 0.85 {
                bitrate = MediaServer.encodedQuality(fitting: have)
            }
            await caughtUp
            guard let self, !Task.isCancelled, self.current?.id == item.id else { return }
            if let stream {
                self.served = self.serve(item, stream, bitrate: bitrate)
                self.updateServedLabel()
            } else {
                self.showInfoHUD("Lecture directe — " + (problem ?? "serveur indisponible"))
            }
            self.load(item, resumingAt: resume())
        }
    }

    /// The tracks to start with on the server: the remembered ones, else the language of the settings.
    private func serve(_ item: MediaItem, _ stream: MediaServer.Stream, bitrate: Int) -> Served {
        let audio = stream.audio.map { MediaTrack(id: $0.index, name: $0.name) }
        let subtitles = stream.subtitles.map { MediaTrack(id: $0.index, name: $0.name) }
        var wantedAudio = Self.savedAudio(for: item)
        if wantedAudio == nil, case .named(let name) = stickyAudio { wantedAudio = name }
        let audioPick = (wantedAudio ?? Self.preferredAudioLabel).flatMap { Self.bestMatch(for: $0, in: audio) }?.id
        var subtitlePick: Int?
        if case .named(let name) = Self.savedSubtitle(for: item) ?? stickySubtitle {
            subtitlePick = Self.bestMatch(for: name, in: subtitles)?.id
        }
        return Served(itemID: item.id, stream: stream, audio: audioPick ?? stream.defaultAudio,
                      subtitle: subtitlePick, bitrate: bitrate)
    }

    /// Le débit moyen du fichier lui-même (bits/s), quand le serveur en donne la taille et la durée.
    private static func fileRate(_ stream: MediaServer.Stream) -> Double? {
        guard let size = stream.size, size > 0, let runtime = stream.runtime, runtime > 0 else { return nil }
        return Double(size) * 8 / runtime
    }

    /// Ce que le flux en cours demande au réseau (bits/s).
    private var servedRate: Double? {
        guard let served else { return nil }
        return served.direct ? Self.fileRate(served.stream) : Double(served.bitrate) + 384_000
    }

    /// Octets reçus ces dernières secondes, pour savoir ce que le réseau donne vraiment.
    private var readSamples: [(at: Date, bytes: Double)] = []
    private var lastMeterBytes: Int32?

    private func meterNetwork() {
        guard served != nil, let media = player.media else { lastMeterBytes = nil; readSamples = []; return }
        let read = media.statistics.readBytes
        defer { lastMeterBytes = read }
        guard let last = lastMeterBytes else { return }
        let delta = UInt32(bitPattern: read) &- UInt32(bitPattern: last)
        guard delta < 1 << 30 else { return }
        let now = Date()
        readSamples.append((now, Double(delta)))
        readSamples.removeAll { now.timeIntervalSince($0.at) > 10 }
    }

    /// Le débit reçu sur les dix dernières secondes, s'il y en a au moins quatre de mesurées.
    private var recentThroughput: Double? {
        guard let first = readSamples.first, let last = readSamples.last else { return nil }
        let span = last.at.timeIntervalSince(first.at)
        guard span >= 4 else { return nil }
        return readSamples.dropFirst().reduce(0) { $0 + $1.bytes } * 8 / span
    }

    private func updateServedLabel() {
        guard let served else { servedLabel = nil; return }
        let quality = MediaServer.qualities.first { $0.bitrate == served.bitrate }?.label ?? ""
        servedLabel = "Par le serveur · " + quality
    }

    /// The file itself will not play, or keeps stalling: have the server encode it instead, at the
    /// same spot, with the tracks in use. Returns false when that is already what is playing.
    private func fallBackToEncoding(_ why: String, notice: String = "Réseau trop lent") -> Bool {
        guard var choice = served, let item = current, choice.itemID == item.id else { return false }
        // Le fichier : le flux encodé qui tient dans le débit mesuré. Un flux encodé qui bloque encore :
        // le cran en dessous, jusqu'au plus bas.
        let measured = recentThroughput ?? MediaServer.measuredThroughput
        let next: Int
        if choice.direct {
            next = MediaServer.encodedQuality(fitting: measured)
        } else if let lower = MediaServer.lowerQuality(than: choice.bitrate) {
            next = min(lower, MediaServer.encodedQuality(fitting: measured))
        } else { return false }
        // The tracks VLC was playing, as the server numbers them.
        let audioName = audioTracks.first { $0.id == currentAudioTrack }?.name
        let subtitleName = subtitleTracks.first { $0.id == currentSubtitleTrack }?.name
        let serverAudio = choice.stream.audio.map { MediaTrack(id: $0.index, name: $0.name) }
        let serverSubtitles = choice.stream.subtitles.map { MediaTrack(id: $0.index, name: $0.name) }
        if let audioName, let match = Self.bestMatch(for: audioName, in: serverAudio) { choice.audio = match.id }
        if currentSubtitleTrack < 0, !subtitleTracks.isEmpty {
            choice.subtitle = nil
        } else if let subtitleName, let match = Self.bestMatch(for: subtitleName, in: serverSubtitles) {
            choice.subtitle = match.id
        }
        choice.bitrate = next
        served = choice
        updateServedLabel()
        VLCDiagnostics.shared.dump(reason: "\(item.url.lastPathComponent) — \(why) — passage au flux encodé")
        let at = seekTarget ?? time
        persistProgress(force: true)
        failure = nil
        recoveryAttempts = 0
        load(item, resumingAt: at > 0 ? at : pendingResume, keepPause: pausedByUser)
        let label = MediaServer.qualities.first { $0.bitrate == next }?.label ?? "flux encodé"
        showInfoHUD(notice + " : lecture en qualité " + label.lowercased())
        return true
    }

    /// Lets the server stop encoding, and forgets the stream.
    private func endServed() {
        serverLookup?.cancel()
        serverLookup = nil
        if let served { MediaServer.stop(session: served.session) }
        served = nil
        servedLabel = nil
    }

    /// Picks the served film back up where it is, with new tracks: the server encodes them in.
    private func reloadServed() {
        guard let item = current else { return }
        let at = seekTarget ?? time
        persistProgress(force: true)
        load(item, resumingAt: at > 0 ? at : nil, keepPause: pausedByUser)
    }

    /// Hand a file to VLC and reset everything that belongs to one playback.
    /// Used both to open a film and to pick it back up after a freeze, which
    /// is the same work: the engine keeps nothing useful across a reload.
    private func load(_ item: MediaItem, resumingAt resume: Double?, keepPause: Bool = false) {
        awaitingVolume?.cancel()
        awaitingVolume = nil
        lastDeliberateStop = .now
        freshEngine()

        isBuffering = true
        hasPlayed = false
        // A reload the viewer did not ask for (another track, the encoded stream) keeps their pause.
        pausedByUser = keepPause
        rebuildOnResume = false
        seekTarget = nil
        lastSeekAt = .distantPast
        resetBuffered(at: resume ?? 0)
        lastEngineTime = -1
        lastProgressAt = .now
        audioTracks = []
        subtitleTracks = []
        currentAudioTrack = -1
        currentSubtitleTrack = -1
        silenceSaid = nil
        pendingAudio = Self.savedAudio(for: item).map { .named($0) } ?? stickyAudio
        if pendingAudio == .automatic, let preferred = Self.preferredAudioLabel {
            // Nothing chosen yet for this film or series: the language of the settings, rather than
            // whatever track VLC lists first (often English in a "MULTi" release).
            pendingAudio = .named(preferred)
        }
        pendingSubtitle = Self.savedSubtitle(for: item) ?? stickySubtitle
        tracksSeenAt = nil

        var source = item.url
        var subtitleFiles: [URL] = []
        if var served, served.itemID == item.id, served.direct {
            // The file itself: VLC lists its tracks and switches them in place, as for a local file.
            MediaServer.stop(session: served.session)
            served.session = UUID().uuidString
            self.served = served
            if let url = served.stream.directURL(session: served.session) { source = url }
            subtitleFiles = served.stream.externalSubtitles.compactMap {
                served.stream.subtitleURL(index: $0.index, format: $0.format)
            }
        } else if var served, served.itemID == item.id {
            // Every load is a new encode on the server; the previous one is let go.
            MediaServer.stop(session: served.session)
            served.session = UUID().uuidString
            self.served = served
            if let url = served.stream.url(audio: served.audio, subtitle: served.subtitle,
                                           bitrate: served.bitrate, session: served.session) {
                source = url
            }
            audioTracks = served.stream.audio.map { MediaTrack(id: $0.index, name: $0.name) }
            subtitleTracks = served.stream.subtitles.map { MediaTrack(id: $0.index, name: $0.name) }
            currentAudioTrack = served.audio ?? -1
            currentSubtitleTrack = served.subtitle ?? -1
            pendingAudio = .automatic
            pendingSubtitle = .automatic
        }
        let preview = served.flatMap { $0.itemID == item.id ? $0.stream.directURL(session: nil) : nil } ?? item.url
        if let served, served.itemID == item.id, let aspect = served.stream.aspect {
            ScrubPreview.knownAspects[preview] = aspect
        }
        if preview != previewURL { previewURL = preview }
        let media = VLCMedia(url: source)
        if served?.direct == true && source != item.url {
            // The file over HTTP. Playback starts once three seconds are in, so a jump is quick;
            // behind that, a read-ahead buffer keeps loading the film well beyond what is shown --
            // minutes of it -- so a slow moment on the Wi-Fi is absorbed long before it shows.
            media.addOption(":network-caching=\(Self.directCachingMs)")
            media.addOption(":stream-filter=prefetch")
            media.addOption(":prefetch-buffer-size=\(Self.prefetchKiB)")
            media.addOption(":prefetch-read-size=\(1 << 20)")
            media.addOption(":http-reconnect")
            if !subtitleFiles.isEmpty {
                // One option, the files separated by "#": a second option would replace the first.
                media.addOption(":input-slave=" + subtitleFiles.map(\.absoluteString).joined(separator: "#"))
            }
        } else if source != item.url || Self.isRemote(item.url) || item.url.scheme == "smb" {
            // VLC keeps about one second ahead for a file, which suits an internal disk. A film on a
            // NAS or another computer comes over Wi-Fi, where a moment's slowness then shows as a
            // stutter: keep ten seconds ahead instead, as streaming servers do.
            media.addOption(":file-caching=\(Self.remoteCachingMs)")
            media.addOption(":network-caching=\(Self.remoteCachingMs)")
        }
        // Un film d'un partage (SMB) : le nom et le mot de passe, donnés à part à VLC.
        if source.scheme == "smb" { SMBLibrary.options(for: source).forEach { media.addOption($0) } }
        player.media = media
        pendingResume = resume

        // The video surface only exists once `current` is set: SwiftUI builds
        // PlayerScreen in reaction to it, so on every fresh open there is
        // nothing to render into yet -- `drawable` is weak, and the previous
        // film's view is long gone. Starting VLC now would be a race between
        // SwiftUI creating the view and VLC opening its video output, and a
        // file that starts fast wins it: VLC finds no NSView, gives up on the
        // picture for good ("No drawable-nsobject nor vout_window_t found")
        // and plays the sound over a black screen. Software-decoded AV1 is
        // quick enough off the mark to lose the race every time, while a
        // hardware-decoded H.264 usually reaches its first frame late enough
        // to survive it. So wait for the view instead of betting on it.
        if drawable != nil {
            beginPlayback()
        } else {
            playsWhenDrawableArrives = true
        }

        armOpenWatchdog(for: item)
    }

    /// Some files never reach .playing and never report .error either --
    /// they just sit there. Don't leave a spinner up forever.
    ///
    /// A pause in the first seconds is not such a file: `hasPlayed` only
    /// flips after three seconds of film, so pausing at 0:00 used to put the
    /// error up fifteen seconds later. The watchdog stands down while the
    /// viewer holds the pause and starts over when they press play.
    private func armOpenWatchdog(for item: MediaItem) {
        openWatchdog?.cancel()
        openWatchdog = Task { [weak self] in
            var read: Int32 = 0
            // Fifteen seconds; up to three times that while a film from the server is arriving, only
            // slowly. The encoded stream, often heavier than the file, would not come any faster.
            for round in 1...3 {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard !Task.isCancelled, let self, !self.hasPlayed,
                      !self.pausedByUser,
                      self.current?.id == item.id else { return }
                let now = self.player.media?.statistics.readBytes ?? 0
                guard round < 3, self.served?.direct == true, now != read else { break }
                read = now
            }
            guard let self else { return }
            self.unlessServerGone(item, resumingAt: self.pendingResume, reason: "le fichier ne démarre pas") {
                if self.fallBackToEncoding("le fichier ne démarre pas") { return }
                self.isBuffering = false
                self.isPlaying = false
                self.failure = "Ce fichier n'a pas pu être lu."
            }
        }
    }

    /// Retire the current VLC player and start from a new one.
    ///
    /// A stopped player does not let go of its video output: the next file
    /// played through it picks the same one back up ("saving a free vout",
    /// "reusing provided vout"), still bound to the view and the display it
    /// was made for. So an output broken once -- opened while the screen was
    /// renegotiating its HDMI link -- stayed broken for every later film, and
    /// only a restart of the app brought the picture back. A new player costs
    /// next to nothing and always builds its output from scratch.
    private func freshEngine() {
        let old = player
        old.delegate = nil
        old.stop()
        old.drawable = nil
        player = VLCMediaPlayer()
        player.delegate = self
        Self.retire(old)
    }

    /// Détruire un lecteur attend la fin de ses fils, et VLC peut y rester bloqué quand iPadOS lui a
    /// coupé le son (appel, Siri). Sur le fil principal, toute l'appli se figeait. L'ancien lecteur est
    /// donc gardé le temps que VLC l'arrête, puis lâché à l'écart.
    private static func retire(_ old: VLCMediaPlayer) {
        let held = Unmanaged.passRetained(old)
        retirement.asyncAfter(deadline: .now() + 3) { held.release() }
    }
    private static let retirement = DispatchQueue(label: "biblifilm.lecteurs", qos: .utility, attributes: .concurrent)

    /// The view VLC renders into, handed over by the SwiftUI layer.
    weak var drawable: UIView? {
        didSet {
            guard drawable != nil else { return }
            player.drawable = drawable
            if playsWhenDrawableArrives { beginPlayback() }
        }
    }

    /// Set when `start` had no view to render into; the surface hands
    /// playback its cue as soon as SwiftUI has built it.
    private var playsWhenDrawableArrives = false

    /// Hand the file to VLC, with the render target already in place.
    private func beginPlayback() {
        playsWhenDrawableArrives = false
        player.drawable = drawable
        player.play()
        applyVolume()
        applyFill(screen: .zero)
    }

    // MARK: - Remplir l'écran

    /// Pincer pour remplir l'écran : l'image est recadrée au format de l'écran (plus de bandes noires),
    /// pincer à nouveau pour la voir en entier. Le choix est gardé d'un film à l'autre.
    @Published private(set) var fillsScreen = UserDefaults.standard.bool(forKey: "fillsScreen")
    private var screenAspect: CGSize = .zero
    /// Le recadrage demandé à VLC, pour les essais.
    private(set) var cropDescription: String?

    func setFill(_ on: Bool, screen: CGSize) {
        fillsScreen = on
        UserDefaults.standard.set(on, forKey: "fillsScreen")
        applyFill(screen: screen)
    }

    func applyFill(screen: CGSize) {
        if screen.width > 0, screen.height > 0 { screenAspect = screen }
        guard fillsScreen, screenAspect.width > 0 else {
            player.videoCropGeometry = nil
            cropDescription = nil
            return
        }
        let w = Int(screenAspect.width.rounded()), h = Int(screenAspect.height.rounded())
        // VLC recopie la valeur aussitôt : pas besoin d'une copie à libérer.
        "\(w):\(h)".withCString { player.videoCropGeometry = UnsafeMutablePointer(mutating: $0) }
        cropDescription = "\(w):\(h)"
    }

    // MARK: - Transport

    /// Whether the button should read "pause": the film plays, or is loading to play. While it
    /// loads -- after a jump, on a slow network -- VLC says it is not playing, and the button used
    /// to offer "play"; pressing it then did not pause, and the film carried on once loaded.
    var wantsToPlay: Bool {
        guard current != nil, failure == nil, !pausedByUser else { return false }
        return player.isPlaying || isBuffering || seekTarget != nil
    }

    func togglePlay() {
        resumesAfterInterruption = false
        // Decided by what the viewer sees and wants, not only by VLC's state: a film loading after
        // a jump is not "playing" for VLC, yet it is what the viewer means to pause.
        if wantsToPlay {
            player.pause()
            isPlaying = false
            pausedByUser = true
            // A paused film can sit for hours; the periodic save skips a still
            // clock, so record the exact spot now rather than two seconds back.
            persistProgress(force: true)
        } else if rebuildOnResume {
            pausedByUser = false
            rebuildVideoOutput()
        } else {
            player.play()
            isPlaying = true
            pausedByUser = false
            if !hasPlayed, let current { armOpenWatchdog(for: current) }
        }
    }

    func seek(toFraction fraction: Double) {
        guard duration > 0 else { return }
        seek(to: duration * max(0, min(1, fraction)))
    }

    /// Jump to a second of the film. The clock and the bar go there at once; the spinner shows
    /// until the engine has the picture.
    func seek(to seconds: Double) {
        guard duration > 0, current != nil else { return }
        let target = max(0, min(duration - 1, seconds))
        if pendingResume != nil {
            // Not under way yet: this becomes the spot to start from.
            pendingResume = target
        } else {
            player.time = VLCTime(int: Int32(target * 1000))
        }
        seekTarget = target
        time = target
        lastSeekAt = .now
        lastProgressAt = .now
        resetBuffered(at: target)
        if !pausedByUser { isBuffering = true }
    }

    /// ← → and the ±10 buttons. Counted from where the last jump is going, so three quick presses
    /// make thirty seconds even before the first has landed.
    func skip(_ seconds: Int) {
        seek(to: (seekTarget ?? time) + Double(seconds))
    }

    /// The engine has reached the spot asked for -- or has given up getting exactly there.
    private func settleSeek() {
        guard let target = seekTarget else { return }
        let engine = Double(player.time.intValue) / 1000.0
        // VLC lands on the keyframe before the spot asked for, a few seconds early at most.
        let landed = engine > 0 && abs(engine - target) < Self.seekTolerance
        if landed || Date().timeIntervalSince(lastSeekAt) > Self.seekStallTimeout {
            seekTarget = nil
            if landed, engine != time { time = engine }
            if player.isPlaying || pausedByUser { isBuffering = false }
        }
    }

    private static let seekTolerance: Double = 6

    // MARK: - Chargé en avance

    private func resetBuffered(at second: Double) {
        bufferAnchor = second
        bytesSinceSeek = 0
        lastReadBytes = nil
        lastMeterBytes = nil
        readSamples = []
        if served?.direct != true { bufferedUntil = nil }
    }

    /// How far the film is loaded. VLC does not say it in seconds, but it counts the bytes it has
    /// read: those read since the last jump, at the film's bytes per second, from where it landed.
    private func updateBuffered() {
        guard let served, served.direct, let size = served.stream.size, size > 0 else {
            if bufferedUntil != nil { bufferedUntil = nil }
            return
        }
        let length = duration > 0 ? duration : (served.stream.runtime ?? 0)
        guard length > 0, let media = player.media else { return }
        let read = media.statistics.readBytes
        if let last = lastReadBytes {
            // An Int32 counter: past 2 GB it wraps around, which the unsigned difference absorbs.
            let delta = UInt32(bitPattern: read) &- UInt32(bitPattern: last)
            if delta < 1 << 30 { bytesSinceSeek += Double(delta) }
        }
        lastReadBytes = read
        let perSecond = Double(size) / length
        let loaded = min(length, bufferAnchor + bytesSinceSeek / perSecond)
        let shown = max(loaded, seekTarget ?? time)
        if abs((bufferedUntil ?? -10) - shown) >= 0.5 { bufferedUntil = shown }
    }

    /// Two-finger trackpad gesture: raise or lower the volume.
    func nudgeVolume(by delta: Int) {
        volume = max(0, min(150, volume + delta))
        showVolumeHUD()
    }

    private func applyVolume() {
        player.audio?.volume = Int32(volume)
    }

    private func showVolumeHUD() {
        volumeHUD = volume
        hudTask?.cancel()
        hudTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            self?.volumeHUD = nil
        }
    }

    func playNext() {
        guard !queue.isEmpty else { return }
        let next = queue.removeFirst()
        // Begun earlier, here or on another device, and not seen yet: it goes on from there.
        let begun = WatchStore.shared.resumePosition(for: next) != nil && !WatchStore.shared.isWatched(next)
        start(next, fromStart: !begun)
        // The controls are usually hidden when an episode rolls over, so say
        // out loud what just started.
        let label = [next.playerSubtitle, next.playerTitle]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        showInfoHUD(label.isEmpty ? "Épisode suivant" : "À suivre · " + label)
    }

    /// The "next episode" button. The episode left behind keeps the spot it
    /// was at: seen once into its credits (`WatchRecord.completionThreshold`,
    /// applied as the switch records the position), otherwise there to be
    /// resumed. It used to count as seen wherever it was left, which filled
    /// its bar and lost the spot of an episode skipped half way.
    func skipToNext() {
        guard current != nil, !queue.isEmpty else { return }
        playNext()
    }

    /// Leave the player and go back to the library.
    func close() {
        openWatchdog?.cancel()
        stateTicker?.cancel()
        awaitingVolume?.cancel()
        awaitingVolume = nil
        displaySettle?.cancel()
        displaySettle = nil
        rebuildOnResume = false
        hudTask?.cancel()
        infoTask?.cancel()
        persistProgress(force: true)
        endServed()
        playsWhenDrawableArrives = false
        lastDeliberateStop = .now
        player.stop()
        player.media = nil
        current = nil
        lastEngineTime = -1
        lastProgressAt = .distantPast
        recoveryAttempts = 0
        lastRecoveryAt = .distantPast
        isPlaying = false
        allowSleep()
        isBuffering = false
        seekTarget = nil
        bufferedUntil = nil
        previewURL = nil
        pausedByUser = false
        time = 0
        duration = 0
        queue = []
        audioTracks = []
        subtitleTracks = []
        currentAudioTrack = -1
        currentSubtitleTrack = -1
        volumeHUD = nil
        infoHUD = nil
    }

    // MARK: - Veille

    /// Held while a film is actually playing. It does two things.
    ///
    /// The display never dims and the screen never locks mid-episode -- what
    /// VLC itself does with its "NoDisplaySleep" power assertion.
    ///
    /// And macOS is told this is work the user is waiting on. Without that, an
    /// app whose window sits behind another one -- Safari opened over the
    /// film, say -- is fair game for App Nap and timer coalescing: its timers
    /// and threads get batched up and slowed down to save energy, and a video
    /// player feels that as stutter and drift until it is brought back to the
    /// front. Released on pause and on exit -- a paused player should not keep
    /// the Mac awake all night.
    /// iPad : l'écran ne s'éteint pas pendant un film ; en pause, il s'éteint comme d'habitude.
    private func updateSleepAssertion() {
        if current != nil && isPlaying { preventSleep() } else { allowSleep() }
    }

    private func preventSleep() {
        if !UIApplication.shared.isIdleTimerDisabled { UIApplication.shared.isIdleTimerDisabled = true }
    }

    private func allowSleep() {
        if UIApplication.shared.isIdleTimerDisabled { UIApplication.shared.isIdleTimerDisabled = false }
    }

    /// L'appli passe en arrière-plan (bouton principal, autre appli) : le film se met en pause à
    /// l'endroit atteint, qui est enregistré. Il reprend d'un toucher au retour.
    func pauseForBackground() {
        guard current != nil else { return }
        if wantsToPlay { togglePlay() }
        persistProgress(force: true)
    }

    // MARK: - Tracks

    /// Poll VLC for the track lists. They appear a moment after playback
    /// starts, and a second subtitle file can show up later still, so this
    /// runs on the state ticker rather than once at open time.
    private func refreshTracks() {
        // An encoded stream carries only the tracks asked for; the menus list the server's. The file
        // itself has them all, so VLC lists them as for a local file.
        guard served?.direct != false else { return }
        let audio = tracks(player.audioTrackIndexes, player.audioTrackNames)
        let subs = tracks(player.videoSubTitlesIndexes, player.videoSubTitlesNames)
        if audio != audioTracks { audioTracks = audio }
        if subs != subtitleTracks { subtitleTracks = subs }

        let live = Int(player.currentAudioTrackIndex)
        if live != currentAudioTrack { currentAudioTrack = live }
        let liveSub = Int(player.currentVideoSubTitleIndex)
        if liveSub != currentSubtitleTrack { currentSubtitleTrack = liveSub }

        applyPendingChoices()
    }

    /// VLC hands back parallel arrays of ids and labels, with a fake
    /// "Disable" entry at id -1 that we present ourselves.
    private func tracks(_ indexes: [Any]?, _ names: [Any]?) -> [MediaTrack] {
        guard let indexes, let names, indexes.count == names.count else { return [] }
        return zip(indexes, names).compactMap { index, name in
            guard let id = (index as? NSNumber)?.intValue, id >= 0,
                  let label = name as? String else { return nil }
            return MediaTrack(id: id, name: label)
        }
    }

    /// Re-apply the choice carried over from the previous episode, once the
    /// matching track exists. Kept up until playback is properly under way,
    /// because VLC may enable its own default track a moment after the list
    /// appears; a manual pick clears it, so this never fights the user.
    private func applyPendingChoices() {
        // Timed from when the tracks appear, not by playback position: a
        // film resumed at 45 minutes is past any position threshold on its
        // very first tick, long before VLC has listed a single track.
        guard !audioTracks.isEmpty || !subtitleTracks.isEmpty else { return }
        let seen = tracksSeenAt ?? .now
        tracksSeenAt = seen
        guard !(isPlaying && Date().timeIntervalSince(seen) > Self.trackSettleTime)
        else { return }

        let silent = silentAudioTracks
        let audible = audioTracks.filter { !silent.contains($0.id) }
        if case .named(let name) = pendingAudio,
           let match = Self.bestMatch(for: name, in: audible),
           match.id != currentAudioTrack {
            apply(audio: match.id)
        } else if silent.contains(currentAudioTrack)
                    || (currentAudioTrack < 0 && !silent.isEmpty && isPlaying && time > 0.5) {
            // Faute de décodeur, VLC garde la piste sans rien jouer, ou la lâche (-1).
            leaveSilentTrack(audible: audible)
        }

        switch pendingSubtitle {
        case .off where currentSubtitleTrack >= 0:
            apply(subtitle: -1)
        case .named(let name):
            if let match = Self.bestMatch(for: name, in: subtitleTracks),
               match.id != currentSubtitleTrack {
                apply(subtitle: match.id)
            }
        default:
            break
        }
    }

    /// Les pistes que ce moteur ne sait pas décoder : MobileVLCKit est livré sans Dolby TrueHD (ni MLP).
    /// VLC les liste et les « joue » sans rien signaler, et le film est muet.
    private var silentAudioTracks: Set<Int> {
        guard let all = player.media?.tracksInformation as? [[String: Any]] else { return [] }
        return Set(all.compactMap { track in
            guard track[VLCMediaTracksInformationType] as? String == VLCMediaTracksInformationTypeAudio,
                  let id = (track[VLCMediaTracksInformationId] as? NSNumber)?.intValue,
                  let codec = (track[VLCMediaTracksInformationCodec] as? NSNumber)?.uint32Value,
                  Self.undecodable.contains(codec) else { return nil }
            return id
        })
    }
    private static let undecodable: Set<UInt32> = Set(["trhd", "mlp "].map { name in
        name.utf8.enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) }
    })
    /// Le film dont l'absence de son lisible a déjà été dite.
    private var silenceSaid: MediaItem.ID?

    /// La piste en cours est muette : la même langue dans un autre format, sinon le son réencodé par le
    /// serveur, sinon une autre langue, et si le film n'a rien de lisible, on le dit.
    private func leaveSilentTrack(audible: [MediaTrack]) {
        let silent = audioTracks.first { $0.id == currentAudioTrack } ?? audioTracks.first
        if let label = silent?.name, let same = Self.bestMatch(for: label, in: audible) { apply(audio: same.id); return }
        if fallBackToEncoding("piste Dolby TrueHD", notice: "Son Dolby TrueHD converti") { return }
        if let other = audible.first { apply(audio: other.id); return }
        guard silenceSaid != current?.id else { return }
        silenceSaid = current?.id
        showInfoHUD(Self.silentNotice, seconds: 6)
    }
    private static let silentNotice = "Son Dolby TrueHD : illisible sur l'\(Appareil.nom)"

    private func apply(audio id: Int) {
        player.currentAudioTrackIndex = Int32(id)
        currentAudioTrack = id
    }

    private func apply(subtitle id: Int) {
        player.currentVideoSubTitleIndex = Int32(id)
        currentSubtitleTrack = id
    }

    /// Pick an audio track; the choice sticks for the rest of the queue.
    func selectAudioTrack(_ id: Int) {
        if var choice = served, !choice.direct {
            guard id != choice.audio else { return }
            choice.audio = id
            served = choice
            currentAudioTrack = id
            let name = audioTracks.first { $0.id == id }?.name
            stickyAudio = name.map { .named($0) } ?? .automatic
            if let name, let current { Self.saveAudio(name, for: current) }
            reloadServed()
            showInfoHUD("Audio · " + (name.map(Self.displayName) ?? "Piste \(id)"))
            return
        }
        let isSilent = silentAudioTracks.contains(id)
        if isSilent, served == nil { showInfoHUD(Self.silentNotice, seconds: 4); return }
        apply(audio: id)
        let name = audioTracks.first { $0.id == id }?.name
        stickyAudio = name.map { .named($0) } ?? .automatic
        pendingAudio = .automatic
        if let name, let current { Self.saveAudio(name, for: current) }
        if isSilent, fallBackToEncoding("piste Dolby TrueHD choisie", notice: "Son Dolby TrueHD converti") { return }
        showInfoHUD("Audio · " + (name.map(Self.displayName) ?? "Piste \(id)"))
    }

    /// Pick a subtitle track, or -1 for none; the choice sticks for the queue.
    func selectSubtitleTrack(_ id: Int) {
        if var choice = served, !choice.direct {
            let wanted: Int? = id < 0 ? nil : id
            guard wanted != choice.subtitle else { return }
            choice.subtitle = wanted
            served = choice
            currentSubtitleTrack = id
            let name = subtitleTracks.first { $0.id == id }?.name
            stickySubtitle = id < 0 ? .off : (name.map { .named($0) } ?? .automatic)
            if let current { Self.saveSubtitle(stickySubtitle, for: current) }
            reloadServed()
            showInfoHUD("Sous-titres · " + (id < 0 ? "Aucun" : name.map(Self.displayName) ?? "Piste \(id)"))
            return
        }
        apply(subtitle: id)
        if id < 0 {
            stickySubtitle = .off
            showInfoHUD("Sous-titres · Aucun")
        } else {
            let name = subtitleTracks.first { $0.id == id }?.name
            stickySubtitle = name.map { .named($0) } ?? .automatic
            showInfoHUD("Sous-titres · " + (name.map(Self.displayName) ?? "Piste \(id)"))
        }
        pendingSubtitle = .automatic
        if let current { Self.saveSubtitle(stickySubtitle, for: current) }
    }

    /// The track to re-select for a remembered label. Another file of the
    /// same show rarely spells it the same way ("Français VFF AC3" here,
    /// "Track 1 - [French]" there), so fall back to the same language --
    /// the same dub (VFF, VFQ) first if the file says which is which, and
    /// for subtitles forced or full as before -- forced French subtitles on
    /// an English track are not the same thing as full French subtitles.
    private static func bestMatch(for label: String, in tracks: [MediaTrack]) -> MediaTrack? {
        if let exact = tracks.first(where: { $0.name == label }) { return exact }
        guard let wanted = TrackLanguage(label: label) else { return nil }
        let candidates = tracks.compactMap { track -> (MediaTrack, Int)? in
            guard let language = TrackLanguage(label: track.name),
                  language.code == wanted.code else { return nil }
            let score = (language.forced == wanted.forced ? 2 : 0)
                      + (wanted.variant != nil && language.variant == wanted.variant ? 1 : 0)
            return (track, score)
        }
        // max(by:) keeps the last of equals; walk in order to keep the first.
        return candidates.reduce(nil as (MediaTrack, Int)?) { best, next in
            guard let best else { return next }
            return next.1 > best.1 ? next : best
        }?.0
    }

    /// A label naming the language picked in the settings ("fr-FR" → French, the France dub first),
    /// matched against the file's tracks like a remembered choice. Nil when the file has no such track
    /// matters little: then nothing matches and VLC's own pick stays.
    nonisolated static var preferredAudioLabel: String? {
        let setting = UserDefaults.standard.string(forKey: "preferredLanguage") ?? "fr-FR"
        let code = String(setting.prefix(2)).lowercased()
        guard code.count == 2 else { return nil }
        return code == "fr" && setting.uppercased().hasSuffix("FR") ? "VFF [fr]" : "[\(code)]"
    }

    static let remoteCachingMs = 10_000
    /// For the file read from the server: what must be in before playback starts or resumes after
    /// a jump, and how much the read-ahead behind it may hold (64 MB: two and a half minutes of a
    /// 3.5 Mb/s film, a quarter of a minute of a 4K remux). More would keep the Wi-Fi full for longer
    /// after every jump, and the seek-bar vignettes, which read the film too, would wait behind it.
    static let directCachingMs = 3_000
    static let prefetchKiB = 64 * 1024

    /// The file lives on a network share (NAS, another computer), not on a disk of this Mac.
    nonisolated static func isRemote(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal == false
    }

    // MARK: Remembered audio

    /// The audio track last picked for each film or series, kept across
    /// launches. Keyed by the parsed show, so every episode of a series
    /// shares one choice and it holds before any metadata has loaded.
    private static let audioDefaultsKey = "audioTrackByTitle"

    private static func savedAudio(for item: MediaItem) -> String? {
        let saved = UserDefaults.standard.dictionary(forKey: audioDefaultsKey)
        return saved?[item.parsed.showKey] as? String
    }

    private static func saveAudio(_ label: String, for item: MediaItem) {
        var saved = UserDefaults.standard.dictionary(forKey: audioDefaultsKey) ?? [:]
        saved[item.parsed.showKey] = label
        UserDefaults.standard.set(saved, forKey: audioDefaultsKey)
    }

    /// The subtitle choice for each film or series, stored the same way.
    /// "Aucun" is remembered too, so a series watched without subtitles
    /// does not get VLC's default track back on the next launch.
    private static let subtitleDefaultsKey = "subtitleTrackByTitle"
    private static let subtitlesOff = "\u{0}off"

    private static func savedSubtitle(for item: MediaItem) -> TrackChoice? {
        let saved = UserDefaults.standard.dictionary(forKey: subtitleDefaultsKey)
        guard let label = saved?[item.parsed.showKey] as? String else { return nil }
        return label == subtitlesOff ? .off : .named(label)
    }

    private static func saveSubtitle(_ choice: TrackChoice, for item: MediaItem) {
        var saved = UserDefaults.standard.dictionary(forKey: subtitleDefaultsKey) ?? [:]
        switch choice {
        case .off:               saved[item.parsed.showKey] = subtitlesOff
        case .named(let label):  saved[item.parsed.showKey] = label
        case .automatic:         return
        }
        UserDefaults.standard.set(saved, forKey: subtitleDefaultsKey)
    }

    /// Keyboard shortcut "b", as in VLC.
    func cycleAudioTrack() {
        guard audioTracks.count > 1 else { return }
        let index = audioTracks.firstIndex { $0.id == currentAudioTrack } ?? -1
        selectAudioTrack(audioTracks[(index + 1) % audioTracks.count].id)
    }

    /// Keyboard shortcut "v", as in VLC. Cycles through "none" as well.
    func cycleSubtitleTrack() {
        guard !subtitleTracks.isEmpty else { return }
        let ids = subtitleTracks.map(\.id) + [-1]
        let index = ids.firstIndex(of: currentSubtitleTrack) ?? ids.count - 1
        selectSubtitleTrack(ids[(index + 1) % ids.count])
    }

    /// VLC labels tracks "Français VFi AC3 5.1 @ 448Kbps - [French]", or just
    /// "Track 2 - [French]" when the file names nothing. Keep the descriptive
    /// half: the label itself, or the language when the label is only a number.
    static func displayName(_ raw: String) -> String {
        guard let open = raw.lastIndex(of: "["), let close = raw.lastIndex(of: "]"),
              open < close else { return raw }
        let language = raw[raw.index(after: open)..<close]
            .trimmingCharacters(in: .whitespaces)
        var head = String(raw[raw.startIndex..<open])
            .trimmingCharacters(in: .whitespaces)
        if head.hasSuffix("-") { head.removeLast() }
        head = head.trimmingCharacters(in: .whitespaces)

        let generic = head.isEmpty
            || head.range(of: "^(Track|Piste)\\s*\\d+$",
                          options: [.regularExpression, .caseInsensitive]) != nil
        if generic { return language.isEmpty ? raw : language }
        return head
    }

    private func showInfoHUD(_ text: String, seconds: Double = 1.6) {
        infoHUD = text
        infoTask?.cancel()
        infoTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.infoHUD = nil
        }
    }

    // MARK: - Progress

    /// Write the exact position now. Called when the app is quitting, so a
    /// ⌘Q mid-episode does not lose up to two seconds of viewing -- enough,
    /// at the start of a file, to lose the viewing altogether.
    func persistNow() { persistProgress(force: true) }

    /// The open film went further on another device while it waited here, paused: go there too,
    /// or resuming would take the other devices back.
    func historyChanged(_ records: [String: WatchRecord]) {
        guard let current, !wantsToPlay, pendingResume == nil, duration > 0,
              let record = records[current.id], record.isResumable,
              abs(record.position - time) > 1 else { return }
        seek(to: record.position)
        lastPersistedPosition = record.position
    }

    private func persistProgress(force: Bool = false) {
        guard let current, duration > 0 else { return }
        // Read the engine rather than the cached `time`: time notifications
        // can go quiet, and a position that stops advancing is a viewing lost.
        let engine = Double(player.time.intValue) / 1000.0
        // Mid-jump the engine still reports the spot being left: the one asked for is the viewing.
        let position = seekTarget ?? (engine > 0 ? engine : time)
        guard position > 0 else { return }
        if !force {
            if Date().timeIntervalSince(lastPersist) < 2 { return }
            // Nothing moved (paused, or stalled): don't rewrite the history
            // file every two seconds for the same position.
            if abs(position - lastPersistedPosition) < 0.5 { return }
        } else if abs(position - lastPersistedPosition) < 0.5 {
            // Paused since the last save. Quitting, or the Mac going to sleep, is not a viewing:
            // dating it from now would win over what was watched meanwhile on another device.
            WatchStore.shared.settle(path: current.id)
            return
        }
        lastPersist = .now
        lastPersistedPosition = position
        WatchStore.shared.update(path: current.id, position: position, duration: duration,
                                routine: !force)
    }

    fileprivate func handleTimeChanged() {
        // Every assignment to a published property redraws the player screen,
        // even when the value is the same, and this runs four times a second
        // for the whole film. So only what actually changed is written.
        let now = Double(player.time.intValue) / 1000.0
        // Until a jump has landed, the engine may still report the old spot: keep showing the new one.
        settleSeek()
        if seekTarget == nil, now != time { time = now }

        // State notifications can be missed (the transition to .playing may
        // land before the delegate is attached), which would leave the spinner
        // up and the pause button showing "play". Time ticks are reliable, so
        // trust them for liveness.
        let live = player.isPlaying
        if live != isPlaying { isPlaying = live }
        if live && isBuffering && seekTarget == nil { isBuffering = false }
        // Le film avance malgré tout : ne pas laisser l'erreur par-dessus l'image.
        if live && failure != nil && awaitingVolume == nil { failure = nil }
        if duration > 0 && time > 3 {
            hasPlayed = true
            openWatchdog?.cancel()
        }
        // The engine's own length wins over whatever was known before: a length that no longer
        // matches the file must not survive a whole episode.
        let length = player.media?.length.intValue ?? 0
        if length > 0 {
            let engineDuration = Double(length) / 1000.0
            if abs(engineDuration - duration) > 0.5 { duration = engineDuration }
        }
        // Seeking is only possible once VLC knows the stream; do it on the
        // first tick rather than immediately after play().
        if let resume = pendingResume, duration > 0, player.isSeekable {
            pendingResume = nil
            player.time = VLCTime(int: Int32(resume * 1000))
            // Shown at once, as a jump would be, rather than the first seconds of the film.
            seekTarget = resume
            time = resume
            lastSeekAt = .now
            resetBuffered(at: resume)
        }
        persistProgress()
    }

    fileprivate func handleStateChanged() {
        switch player.state {
        case .playing:
            isPlaying = true
            if seekTarget == nil { isBuffering = false }
            refreshTracks()
        case .paused:
            isPlaying = false
        case .buffering, .opening:
            if !pausedByUser { isBuffering = true }
        case .ended:
            isPlaying = false
            // Une connexion coupée en plein film finit le flux aussi : ce n'est pas la fin du film, qui
            // ne doit être ni marqué vu ni suivi de l'épisode d'après.
            if hasPlayed, duration > 0, time < duration - Self.endOfFileSlack - 5 {
                restartPlayback(reason: "flux interrompu à \(Int(time)) s")
            } else {
                finishCurrent()
            }
        case .stopped:
            // libvlc tearing the input down by itself, part way through a
            // film. This used to fall through to `default` and be ignored
            // outright, which is precisely how a frozen picture could sit
            // there for good. Our own stops -- closing the player, reloading
            // after a freeze -- come through here too, hence the guards.
            isPlaying = false
            if current != nil, hasPlayed, !pausedByUser, failure == nil,
               awaitingVolume == nil,
               Date().timeIntervalSince(lastDeliberateStop) > 2 {
                restartPlayback(reason: "VLC a arrêté la lecture")
            }
        case .error:
            isPlaying = false
            isBuffering = false
            // An error on a film already running is a hiccup worth reloading
            // through; one on a file that never started is a file we cannot
            // play, and saying so is more use than trying again.
            if current != nil, hasPlayed {
                restartPlayback(reason: "erreur VLC en cours de lecture")
            } else if let item = current, awaitingVolume == nil {
                unlessServerGone(item, resumingAt: pendingResume, reason: "erreur à l'ouverture du fichier") {
                    if !self.fallBackToEncoding("erreur à l'ouverture du fichier") { self.failure = "Lecture impossible." }
                }
            }
        default:
            break
        }
    }

    /// How close to the duration counts as the end. VLCKit stops a few
    /// hundred milliseconds short; two seconds is comfortably past that and
    /// still inside the credits.
    private static let endOfFileSlack: Double = 2.0

    /// VLCKit 3.7 does not report `.ended` for our files: on the last frame
    /// the player simply parks on `paused`, a fraction of a second short of
    /// the duration. Waiting for that state meant an episode never finished,
    /// so the next one never started. The clock is the reliable signal.
    private func checkForEndOfFile() {
        guard current != nil, hasPlayed, !pausedByUser,
              duration > 0, !player.isPlaying,
              time >= duration - Self.endOfFileSlack else { return }
        finishCurrent()
    }

    // MARK: - Gels

    /// The freeze this guards against: part way through a film, libvlc tears
    /// its input down and closes the file. Nothing is reported that the app
    /// used to act on -- not `.ended`, not `.error` -- so the picture simply
    /// stopped on its last frame and stayed there until the app was
    /// restarted. VLCKit says the same handful of things whether playback is
    /// alive or dead, so the clock is what we watch: when it stands still
    /// while nobody asked for a pause, playback is gone.
    private func checkForStall() {
        // A Mac waking up finds a clock that has not moved since it went to sleep.
        let slept = Date().timeIntervalSince(lastStallCheck) > 3
        lastStallCheck = .now
        guard current != nil, hasPlayed, !pausedByUser, failure == nil,
              awaitingVolume == nil, !slept else {
            // The still clock of a pause is no freeze. Counted from before it, the first look after
            // "play" -- the engine not yet moving again -- took any pause of more than six seconds
            // for one, and reloaded the film three seconds back.
            lastProgressAt = .now
            return
        }
        // The last seconds of a file legitimately stop the clock. That is
        // checkForEndOfFile's business, not this one.
        if duration > 0 && time >= duration - Self.endOfFileSlack { return }

        let engine = player.time.intValue
        if engine != lastEngineTime {
            lastEngineTime = engine
            lastProgressAt = .now
            return
        }
        let justJumped = seekTarget != nil || Date().timeIntervalSince(lastSeekAt) < Self.seekStallTimeout
        let timeout = justJumped ? Self.seekStallTimeout : Self.stallTimeout
        guard Date().timeIntervalSince(lastProgressAt) >= timeout else { return }
        restartPlayback(reason: "horloge figée à \(Int(time))s")
    }

    /// Reload the file where it stopped and carry on. This is what restarting
    /// the app used to achieve, minus the restart: the queue, the volume and
    /// the chosen audio and subtitle tracks all come back with it.
    private func restartPlayback(reason: String) {
        guard let item = current, awaitingVolume == nil else { return }

        // Nothing to recover at the very end of a file -- roll on instead.
        if duration > 0 && time >= duration - Self.endOfFileSlack {
            finishCurrent()
            return
        }

        // Usually this is not VLC's doing at all: an external drive drops off
        // the USB bus, takes the file with it and comes back a few seconds
        // later. Waiting is the whole of the fix -- reloading against a path
        // that is not there would burn the retry budget in twenty seconds and
        // put an error up for a disk already on its way back.
        if served == nil && item.url.isFileURL && !FileManager.default.fileExists(atPath: item.url.path) {
            waitForFile(item, resumingAt: max(0, time - 3), reason: reason)
            return
        }

        unlessServerGone(item, resumingAt: max(0, (seekTarget ?? time) - 3), reason: reason) {
            self.reloadAfterStall(item, reason: reason)
        }
    }

    private func reloadAfterStall(_ item: MediaItem, reason: String) {
        // A film that has run cleanly for a minute and then trips again gets
        // a fresh budget; three failures in quick succession is a file we
        // cannot read, not a hiccup.
        if Date().timeIntervalSince(lastRecoveryAt) > 60 { recoveryAttempts = 0 }

        VLCDiagnostics.shared.dump(
            reason: "\(item.url.lastPathComponent) — \(reason) — reprise "
                  + "\(recoveryAttempts + 1)/\(Self.maxRecoveryAttempts)")

        // Un blocage par le serveur avec le réseau à fond : ce qu'il a donné est sa capacité. S'il ne suffit
        // pas au flux, recharger le même ne servirait à rien : un cran plus léger tout de suite.
        // (Presque rien reçu, c'est une coupure, pas une capacité : ne pas la retenir pour les films suivants.)
        if served != nil, let have = recentThroughput, have > 300_000 {
            MediaServer.rememberThroughput(have)
            if let need = servedRate, have < need * 0.9, fallBackToEncoding(reason + String(format: ", %.1f Mb/s reçus", have / 1e6)) { return }
        }
        // The file itself keeps stalling: the server's encoded stream is lighter and steadier.
        if recoveryAttempts >= Self.maxRecoveryAttempts - 1, fallBackToEncoding(reason) { return }
        guard recoveryAttempts < Self.maxRecoveryAttempts else {
            isPlaying = false
            isBuffering = false
            failure = "La lecture s'est arrêtée et n'a pas pu repartir."
            return
        }
        recoveryAttempts += 1
        lastRecoveryAt = .now

        // Land a moment before the freeze rather than on it: VLC seeks to the
        // nearest keyframe, and coming in just ahead of whatever stopped it
        // is what lets the demuxer read through that spot.
        let resumeAt = max(0, (seekTarget ?? time) - 3)
        persistProgress(force: true)

        load(item, resumingAt: resumeAt)
        showInfoHUD("Reprise de la lecture…")
    }

    // MARK: - Écrans

    /// A display came, went or changed mode. Wait for things to settle, then
    /// have VLC build its video output again.
    fileprivate func displaysChanged() {
        guard current != nil else { return }
        displaySettle?.cancel()
        displaySettle = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.displaySettleDelay)
            guard !Task.isCancelled else { return }
            self?.rebuildVideoOutput()
        }
    }

    /// VLC sets its OpenGL output up once, against the display of the moment,
    /// and never revisits it. When that display goes away under it the sound
    /// carries on and the picture stays black for good. So the film is
    /// reloaded through a fresh player (`load` always starts one), which
    /// builds a new output in the same view, at the second it had reached.
    private func rebuildVideoOutput() {
        displaySettle = nil
        guard let item = current, failure == nil, awaitingVolume == nil else { return }

        if pausedByUser {
            rebuildOnResume = true
            return
        }

        let resumeAt = pendingResume ?? (time > 0 ? time : nil)
        persistProgress(force: true)

        load(item, resumingAt: resumeAt)
    }

    /// Un film du serveur qui s'arrête : si le serveur ne répond plus (Wi-Fi coupé, Mac redémarré), ni le
    /// fichier ni la qualité n'y sont pour rien. On l'attend, et le film reprend au même endroit, tel quel.
    private func unlessServerGone(_ item: MediaItem, resumingAt resume: Double?, reason: String,
                                  otherwise: @escaping @MainActor () -> Void) {
        guard served != nil else { otherwise(); return }
        guard awaitingVolume == nil else { return }
        awaitingVolume = Task { [weak self] in
            var up = await MediaServer.isReachable()
            guard !Task.isCancelled, let self, self.current?.id == item.id else { return }
            if up { self.awaitingVolume = nil; otherwise(); return }

            VLCDiagnostics.shared.dump(reason: "\(item.url.lastPathComponent) — \(reason) — serveur injoignable, attente")
            self.persistProgress(force: true)
            self.openWatchdog?.cancel()
            self.lastDeliberateStop = .now
            self.player.stop()
            self.isPlaying = false
            self.isBuffering = true
            let deadline = Date().addingTimeInterval(Self.serverWaitTimeout)
            while !up, Date() < deadline {
                self.showInfoHUD("Serveur injoignable — reprise dès son retour…", seconds: 8)
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                up = await MediaServer.isReachable()
                guard !Task.isCancelled, self.current?.id == item.id else { return }
            }
            self.awaitingVolume = nil
            guard up else {
                self.isBuffering = false
                self.failure = "Le serveur ne répond plus. Vérifie le réseau (dehors, active Tailscale) et que le serveur est allumé."
                return
            }
            self.recoveryAttempts = 0
            self.load(item, resumingAt: self.seekTarget ?? resume, keepPause: self.pausedByUser)
            self.showInfoHUD("Reprise de la lecture…")
        }
    }
    private static let serverWaitTimeout: TimeInterval = 300

    /// Sit out a drive that has gone away, and pick the film back up the
    /// moment it returns -- at the second it left, not at the start.
    private func waitForFile(_ item: MediaItem, resumingAt resume: Double,
                             reason: String) {
        lastDeliberateStop = .now
        player.stop()
        isPlaying = false
        isBuffering = true
        persistProgress(force: true)
        VLCDiagnostics.shared.dump(
            reason: "\(item.url.lastPathComponent) — \(reason) — fichier "
                  + "introuvable, attente du disque")
        showInfoHUD("Disque déconnecté — reprise dès son retour…")

        awaitingVolume = Task { [weak self] in
            let deadline = Date().addingTimeInterval(Self.volumeWaitTimeout)
            while Date() < deadline {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self, self.current?.id == item.id
                else { return }
                guard FileManager.default.fileExists(atPath: item.url.path)
                else { continue }
                self.awaitingVolume = nil
                // The drive coming back is a clean slate: what follows is a
                // fresh playback, not another go at a failing one.
                self.recoveryAttempts = 0
                self.load(item, resumingAt: resume)
                self.showInfoHUD("Reprise de la lecture…")
                return
            }
            guard let self, self.current?.id == item.id else { return }
            self.awaitingVolume = nil
            self.isBuffering = false
            self.failure = "Le disque contenant ce film s'est déconnecté."
        }
    }

    /// At the end of a file: mark it seen and roll on, Netflix-style.
    ///
    /// A file that fails to open also reports "ended", instantly and with no
    /// duration. Without this guard the queue burns through a whole season,
    /// marking every episode as watched without playing a frame.
    private func finishCurrent() {
        guard hasPlayed else {
            isPlaying = false
            isBuffering = false
            failure = "Ce fichier n'a pas pu être lu."
            return
        }

        if let current, duration > 0, time >= duration * WatchRecord.completionThreshold {
            WatchStore.shared.setWatched(true, for: current)
        }
        if queue.isEmpty { close() } else { playNext() }
    }
}

extension PlayerModel: VLCMediaPlayerDelegate {
    nonisolated func mediaPlayerTimeChanged(_ aNotification: Notification) {
        Task { @MainActor in self.handleTimeChanged() }
    }

    nonisolated func mediaPlayerStateChanged(_ aNotification: Notification) {
        Task { @MainActor in self.handleStateChanged() }
    }
}

/// Formats seconds as 1:02:03 / 4:05.
func formatTimecode(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let total = Int(seconds)
    let h = total / 3600, m = (total % 3600) / 60, s = total % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s)
                 : String(format: "%d:%02d", m, s)
}
