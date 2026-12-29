#if DEBUG
import AppKit
import Foundation

/// Remote control for the end-to-end tests (Tests/E2E/run.sh). Debug builds
/// only: the release app never listens for any of this.
///
/// `BIBLIFILM_E2E_PLAY` lists the files to open on launch, separated by "|":
/// the first plays, the rest queue behind it, as a season would. Commands
/// then arrive as distributed notifications, so the script can act like a
/// viewer -- skip, leave, quit -- without needing accessibility rights.
@MainActor
enum E2EHarness {
    static let commandNotification = Notification.Name("com.biblifilm.e2e.command")

    private static var observer: NSObjectProtocol?

    static func installIfRequested() {
        let env = ProcessInfo.processInfo.environment
        guard let list = env["BIBLIFILM_E2E_PLAY"], !list.isEmpty else { return }

        observer = DistributedNotificationCenter.default().addObserver(
            forName: commandNotification, object: nil, queue: .main) { note in
            let command = note.object as? String ?? ""
            MainActor.assumeIsolated { perform(command) }
        }

        let items = list.split(separator: "|").map { path -> MediaItem in
            let url = URL(fileURLWithPath: String(path))
            return MediaItem(url: url,
                             parsed: FilenameParser.parse(url: url),
                             fileSize: 0, modified: .now)
        }
        guard let first = items.first else { return }
        // BIBLIFILM_E2E_SERVER="adresse|utilisateur|mot de passe": play through that media server,
        // as a film on a NAS would be.
        let server = env["BIBLIFILM_E2E_SERVER"]?.components(separatedBy: "|")
        // BIBLIFILM_E2E_SERVER_TOKEN="adresse|id utilisateur|jeton": the same, with a session already open.
        if let session = env["BIBLIFILM_E2E_SERVER_TOKEN"]?.components(separatedBy: "|"), session.count == 3 {
            MediaServer.streamEverything = true
            MediaServer.e2eToken = session[2]
            UserDefaults.standard.set(true, forKey: MediaServer.enabledKey)
            UserDefaults.standard.set(session[0], forKey: MediaServer.addressKey)
            UserDefaults.standard.set(session[1], forKey: MediaServer.userIdKey)
        }
        // Every scenario starts with no remembered tracks: a choice made by the one before (the
        // tests share their settings) would otherwise decide the next one's language.
        for key in ["audioTrackByTitle", "subtitleTrackByTitle"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        // The tests play samples over and over: their history stays out of the account they borrow,
        // unless the scenario is about sharing it (BIBLIFILM_E2E_SYNC).
        UserDefaults.standard.set(env["BIBLIFILM_E2E_SYNC"] != nil, forKey: WatchSync.enabledKey)
        MediaServer.breakDirect = env["BIBLIFILM_E2E_BREAK_DIRECT"] != nil
        // BIBLIFILM_E2E_QUALITY=bitrate: the server's quality (0, the default, is the file itself).
        if let quality = env["BIBLIFILM_E2E_QUALITY"].flatMap(Int.init) {
            UserDefaults.standard.set(true, forKey: "serverQualityDirect")
            UserDefaults.standard.set(quality, forKey: MediaServer.qualityKey)
        } else {
            UserDefaults.standard.removeObject(forKey: MediaServer.qualityKey)
        }
        // BIBLIFILM_E2E_LOOKUP_DELAY=seconds: a server that is slow to answer, then unavailable.
        if let delay = env["BIBLIFILM_E2E_LOOKUP_DELAY"].flatMap(Double.init) {
            PlayerModel.e2eLookupDelay = delay
        }
        Task { @MainActor in
            if let server, server.count == 3 {
                MediaServer.streamEverything = true
                UserDefaults.standard.set(true, forKey: MediaServer.enabledKey)
                _ = try? await MediaServer.signIn(address: server[0], user: server[1], password: server[2])
            }
            // Let SwiftUI put the window up first, as a click would.
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if env["BIBLIFILM_E2E_SYNC"] != nil {
                WatchSync.shared.libraryChanged(paths: items.map(\.id))
            }
            PlayerModel.shared.open(first, following: Array(items.dropFirst()))
        }
        writeState()
    }

    private static func perform(_ command: String) {
        let player = PlayerModel.shared
        let parts = command.split(separator: " ")
        switch parts.first {
        case "next":        player.skipToNext()
        case "close":       player.close()
        case "sync": Task { await WatchSync.shared.sync() }
        case "pause":       if player.isPlaying { player.togglePlay() }
        case "toggle":      player.togglePlay()
        case "skip":        if parts.count > 1, let s = Int(parts[1]) { player.skip(s) }
        case "seek":        if parts.count > 1, let s = Double(parts[1]), player.duration > 0 {
                                player.seek(toFraction: s / player.duration)
                            }
        case "preview":     if parts.count > 1, let f = Double(parts[1]) {
                                ScrubPreview.active?.request(fraction: f)
                            }
        case "audio":       if parts.count > 1, let id = Int(parts[1]) { player.selectAudioTrack(id) }
        case "quality":     if parts.count > 1, let q = Int(parts[1]) {
                                UserDefaults.standard.set(q, forKey: MediaServer.qualityKey)
                            }
        case "terminate":   NSApp.terminate(nil)
        case "cmdq":        pressCommandQ()
        case "fullscreen":  PlayerModel.shared.drawable?.window?.toggleFullScreen(nil)
        case "closeWindow": NSApp.windows.first { $0.isVisible && $0.canBecomeMain }?.performClose(nil)
        default:            break
        }
    }

    /// A real ⌘Q keystroke, delivered through the event queue so it takes
    /// the same road as one typed on the keyboard: past the player's key
    /// monitor and into the main menu's key equivalents.
    private static func pressCommandQ() {
        let window = NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window?.windowNumber ?? 0, context: nil,
                characters: "q", charactersIgnoringModifiers: "q",
                isARepeat: false, keyCode: 12) else { continue }
            NSApp.postEvent(event, atStart: false)
        }
    }

    /// A fingerprint of the vignette's current still, once it is the one asked
    /// for: its size and a checksum of its pixels.
    private static func previewDigest() -> String? {
        guard let preview = ScrubPreview.active, !preview.isStale,
              let image = preview.image?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let data = image.dataProvider?.data as Data? else { return nil }
        var sum: UInt64 = 1469598103934665603
        for byte in data { sum = (sum ^ UInt64(byte)) &* 1099511628211 }
        return "\(image.width)x\(image.height)-\(String(sum, radix: 16))"
    }

    /// Windows of ours the window server has on screen but that lie on no
    /// display at all -- what the stills' hidden window used to be, and what
    /// Mission Control then left stuck on the desktop.
    private static func strayWindowCount() -> Int {
        let pid = ProcessInfo.processInfo.processIdentifier
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
            as? [[String: Any]] ?? []
        // Window-server bounds are measured from the top of the main display.
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        let displays = NSScreen.screens.map {
            CGRect(x: $0.frame.minX, y: mainHeight - $0.frame.maxY,
                   width: $0.frame.width, height: $0.frame.height)
        }
        return list.filter { info in
            guard (info[kCGWindowOwnerPID as String] as? Int32) == pid,
                  let dict = info[kCGWindowBounds as String] as! CFDictionary?,
                  let bounds = CGRect(dictionaryRepresentation: dict) else { return false }
            return !displays.contains { $0.intersects(bounds) }
        }.count
    }

    /// The player as the script sees it, refreshed every half second.
    private static func writeState() {
        Task { @MainActor in
            while true {
                let player = PlayerModel.shared
                let state: [String: Any] = [
                    "current": player.current?.id ?? "",
                    "time": player.time,
                    "duration": player.duration,
                    "isPlaying": player.isPlaying,
                    "canPlayNext": player.canPlayNext,
                    "preview": previewDigest() ?? "",
                    "strayWindows": strayWindowCount(),
                    "served": player.servedLabel ?? "",
                    "audioTracks": player.audioTracks.map { "\($0.id)=\($0.name)" },
                    "currentAudio": player.currentAudioTrack,
                    "subtitleTracks": player.subtitleTracks.map { "\($0.id)=\($0.name)" },
                    "bufferedUntil": player.bufferedUntil ?? -1,
                    "seekTarget": player.seekTarget ?? -1,
                    "pausedByUser": player.pausedByUser,
                    "wantsToPlay": player.wantsToPlay,
                    "isBuffering": player.isBuffering,
                    "failure": player.failure ?? "",
                    "media": player.player.media?.url?.absoluteString.components(separatedBy: "?").first ?? "",
                ]
                let url = AppSettings.supportDirectory.appendingPathComponent("e2e-state.json")
                if let data = try? JSONSerialization.data(withJSONObject: state) {
                    try? data.write(to: url, options: .atomic)
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }
}
#endif
