import SwiftUI

/// Lecture plein écran, façon Netflix : l'image remplit l'écran, les commandes s'effacent seules.
/// Toucher : afficher ou masquer les commandes. Double toucher à gauche ou à droite : -10 s / +10 s.
/// Pincer : remplir l'écran ou voir l'image en entier. Avec un clavier : espace, ← →, B, V, Échap.
struct PlayerScreen: View {
    @ObservedObject var player: PlayerModel
    @ObservedObject var model: LibraryModel

    @State private var controlsVisible = true
    @State private var idleWatcher: Task<Void, Never>?
    @State private var lastActivity = Date()
    @State private var scrubbing = false
    @State private var scrubFraction: Double = 0
    @State private var menuOpen = false
    @State private var skipFlash: (forward: Bool, id: UUID)?
    @State private var screenSize: CGSize = .zero
    @StateObject private var preview = ScrubPreview()
    @FocusState private var focused: Bool

    private var item: MediaItem? { player.current }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()

                VideoSurface(player: player)
                    .ignoresSafeArea()

                gestureLayer(size: geo.size)

                if player.isBuffering && !player.pausedByUser && player.failure == nil {
                    ProgressView().controlSize(.large).tint(.white)
                        .allowsHitTesting(false)
                }

                if let flash = skipFlash { skipHUD(forward: flash.forward).id(flash.id) }

                if let failure = player.failure { errorOverlay(failure) }

                if let info = player.infoHUD { infoHUD(info) }

                if controlsVisible && player.failure == nil {
                    VStack(spacing: 0) {
                        topBar
                        Spacer()
                        centerControls
                        Spacer()
                        bottomBar
                    }
                    .transition(.opacity)
                }
            }
            // L'image couvre tout l'écran, barre d'état et coins compris : c'est cette taille-là que
            // « remplir » doit viser, pas celle de la zone sûre des commandes.
            .onAppear { screenChanged(Self.fullSize(geo)) }
            .onChange(of: Self.fullSize(geo)) { _, size in screenChanged(size) }
        }
        .background(Color.black)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .animation(.easeOut(duration: 0.2), value: controlsVisible)
        .animation(.easeOut(duration: 0.15), value: player.infoHUD)
        .focusable()
        .focused($focused)
        .onKeyPress(phases: .down, action: handleKey)
        .onAppear {
            focused = true
            showControls()
            startIdleWatcher()
            preview.configure(url: player.previewURL, duration: player.duration)
        }
        .onChange(of: player.previewURL) { _, url in
            preview.configure(url: url, duration: player.duration)
        }
        .onChange(of: player.duration) { _, length in
            preview.configure(url: player.previewURL, duration: length)
        }
        .onDisappear {
            idleWatcher?.cancel()
            preview.reset()
        }
    }

    private static func fullSize(_ geo: GeometryProxy) -> CGSize {
        let i = geo.safeAreaInsets
        return CGSize(width: geo.size.width + i.leading + i.trailing, height: geo.size.height + i.top + i.bottom)
    }

    private func screenChanged(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        screenSize = size
        player.applyFill(screen: size)
    }

    // MARK: Gestes

    /// Sous les commandes : toucher pour les afficher ou les masquer, double toucher sur un côté pour
    /// sauter de 10 secondes, pincer pour remplir l'écran.
    private func gestureLayer(size: CGSize) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .ignoresSafeArea()
            .gesture(
                SpatialTapGesture(count: 2).onEnded { tap in
                    let x = tap.location.x / max(size.width, 1)
                    if x < 0.4 { skip(-10) } else if x > 0.6 { skip(10) } else {
                        player.setFill(!player.fillsScreen, screen: screenSize)
                    }
                }
                .exclusively(before: SpatialTapGesture(count: 1).onEnded { _ in
                    if controlsVisible { controlsVisible = false } else { showControls() }
                })
            )
            .simultaneousGesture(
                MagnifyGesture().onEnded { value in
                    let wantsFill = value.magnification > 1
                    if wantsFill != player.fillsScreen { player.setFill(wantsFill, screen: screenSize) }
                }
            )
    }

    private func skip(_ seconds: Int) {
        player.skip(seconds)
        skipFlash = (seconds > 0, UUID())
        let id = skipFlash?.id
        Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            if skipFlash?.id == id { skipFlash = nil }
        }
    }

    // MARK: Clavier

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        switch press.key {
        case .space: player.togglePlay(); showControls()
        case .leftArrow: skip(-10); showControls()
        case .rightArrow: skip(10); showControls()
        case .escape: player.close()
        default:
            switch press.characters.lowercased() {
            case "b": player.cycleAudioTrack()
            case "v": player.cycleSubtitleTrack()
            case "f": player.setFill(!player.fillsScreen, screen: screenSize)
            default: return .ignored
            }
        }
        return .handled
    }

    // MARK: Barres

    private var topBar: some View {
        HStack(alignment: .top, spacing: 14) {
            Button {
                player.close()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(.black.opacity(0.45)))
            }
            .accessibilityLabel("Retour à la bibliothèque")

            VStack(alignment: .leading, spacing: 2) {
                Text(item?.playerTitle ?? "")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                if let sub = item?.playerSubtitle, !sub.isEmpty {
                    Text(sub)
                        .font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.72))
                }
            }
            .padding(.top, 2)
            Spacer()
            if let served = player.servedLabel {
                Label(served, systemImage: "server.rack")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Capsule().fill(.black.opacity(0.45)))
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 30)
        .background(
            LinearGradient(colors: [.black.opacity(0.65), .clear], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .top))
    }

    /// Les grosses commandes au centre, faciles à toucher.
    private var centerControls: some View {
        HStack(spacing: 64) {
            roundButton("gobackward.10", size: 30) { skip(-10) }
            roundButton(player.wantsToPlay ? "pause.fill" : "play.fill", size: 44) { player.togglePlay() }
            roundButton("goforward.10", size: 30) { skip(10) }
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 12) {
            scrubber

            HStack(spacing: 22) {
                if player.canPlayNext {
                    barButton("forward.end.fill", label: "Épisode suivant") { player.skipToNext() }
                }
                Spacer()
                if player.audioTracks.count > 1 {
                    trackMenu(audio: true)
                }
                if !player.subtitleTracks.isEmpty {
                    trackMenu(audio: false)
                }
                barButton(player.fillsScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                          label: player.fillsScreen ? "Voir l'image en entier" : "Remplir l'écran") {
                    player.setFill(!player.fillsScreen, screen: screenSize)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 18)
        .padding(.top, 34)
        .background(
            LinearGradient(colors: [.clear, .black.opacity(0.72)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .bottom))
    }

    private var scrubber: some View {
        VStack(spacing: 6) {
            GeometryReader { geo in
                let fraction = scrubbing
                    ? scrubFraction
                    : (player.duration > 0 ? (player.seekTarget ?? player.time) / player.duration : 0)
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22)).frame(height: 5)
                    if let loaded = player.bufferedUntil, player.duration > 0 {
                        Capsule().fill(.white.opacity(0.45))
                            .frame(width: max(0, geo.size.width * min(1, loaded / player.duration)), height: 5)
                    }
                    Capsule().fill(Theme.accent)
                        .frame(width: max(0, geo.size.width * fraction), height: 5)
                    Circle()
                        .fill(.white)
                        .frame(width: scrubbing ? 22 : 16, height: scrubbing ? 22 : 16)
                        .offset(x: max(0, geo.size.width * fraction - (scrubbing ? 11 : 8)))
                }
                .frame(height: 30)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            scrubbing = true
                            scrubFraction = min(max(value.location.x / geo.size.width, 0), 1)
                            preview.request(fraction: scrubFraction)
                            showControls()
                        }
                        .onEnded { _ in
                            player.seek(toFraction: scrubFraction)
                            scrubbing = false
                            showControls()
                        })
                .overlay(alignment: .bottomLeading) {
                    if scrubbing, player.duration > 0 {
                        vignette(at: scrubFraction, barWidth: geo.size.width)
                    }
                }
            }
            .frame(height: 30)

            HStack {
                Text(formatTimecode(scrubbing ? scrubFraction * player.duration : (player.seekTarget ?? player.time)))
                Spacer()
                Text("-" + formatTimecode(max(player.duration - (scrubbing ? scrubFraction * player.duration : player.time), 0)))
            }
            .font(.system(size: 13).monospacedDigit())
            .foregroundStyle(.white.opacity(0.85))
        }
    }

    /// L'image à l'endroit où le doigt glisse, au-dessus de la barre.
    private func vignette(at fraction: Double, barWidth: CGFloat) -> some View {
        let width: CGFloat = 220
        let height = width * 9 / 16
        let x = min(max(fraction * barWidth - width / 2, 0), max(0, barWidth - width))

        return VStack(spacing: 6) {
            ZStack {
                Color.black
                if let still = preview.image {
                    Image(uiImage: still)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .opacity(preview.isStale ? 0.45 : 1)
                } else {
                    Image(systemName: "film")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(.white.opacity(0.35))
                }
                if preview.isStale || preview.image == nil {
                    ProgressView().tint(.white)
                }
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(.white.opacity(0.28), lineWidth: 1))
            .shadow(color: .black.opacity(0.5), radius: 8, y: 3)

            Text(formatTimecode(fraction * player.duration))
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(.black.opacity(0.7)))
        }
        .offset(x: x, y: -34)
        .allowsHitTesting(false)
    }

    /// Le menu des pistes audio ou des sous-titres.
    private func trackMenu(audio: Bool) -> some View {
        Menu {
            if audio {
                ForEach(player.audioTracks) { track in
                    Button {
                        player.selectAudioTrack(track.id)
                    } label: {
                        if track.id == player.currentAudioTrack {
                            Label(PlayerModel.displayName(track.name), systemImage: "checkmark")
                        } else {
                            Text(PlayerModel.displayName(track.name))
                        }
                    }
                }
            } else {
                Button {
                    player.selectSubtitleTrack(-1)
                } label: {
                    if player.currentSubtitleTrack < 0 { Label("Aucun", systemImage: "checkmark") } else { Text("Aucun") }
                }
                ForEach(player.subtitleTracks) { track in
                    Button {
                        player.selectSubtitleTrack(track.id)
                    } label: {
                        if track.id == player.currentSubtitleTrack {
                            Label(PlayerModel.displayName(track.name), systemImage: "checkmark")
                        } else {
                            Text(PlayerModel.displayName(track.name))
                        }
                    }
                }
            }
        } label: {
            Image(systemName: audio ? "waveform"
                  : (player.currentSubtitleTrack >= 0 ? "captions.bubble.fill" : "captions.bubble"))
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 48, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(audio ? "Piste audio" : "Sous-titres")
        .simultaneousGesture(TapGesture().onEnded { menuOpen = true; showControls() })
    }

    private func roundButton(_ symbol: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: { action(); showControls() }) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: size * 2, height: size * 2)
                .background(Circle().fill(.black.opacity(0.35)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }

    private func barButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: { action(); showControls() }) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 48, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: Affichages

    private func skipHUD(forward: Bool) -> some View {
        HStack {
            if forward { Spacer() }
            Label(forward ? "+10 s" : "-10 s", systemImage: forward ? "goforward.10" : "gobackward.10")
                .labelStyle(.iconOnly)
                .font(.system(size: 34, weight: .medium))
                .foregroundStyle(.white)
                .padding(26)
                .background(Circle().fill(.black.opacity(0.45)))
                .padding(.horizontal, 90)
            if !forward { Spacer() }
        }
        .transition(.opacity)
        .allowsHitTesting(false)
    }

    private func infoHUD(_ text: String) -> some View {
        VStack {
            Spacer()
            Text(text)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(Capsule().fill(.black.opacity(0.62)))
                .padding(.bottom, 150)
        }
        .transition(.opacity)
        .allowsHitTesting(false)
    }

    private func errorOverlay(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 34)).foregroundStyle(.orange)
            Text(message).foregroundStyle(.white).multilineTextAlignment(.center)
            Button("Retour à la bibliothèque") { player.close() }
                .buttonStyle(.borderedProminent).tint(Theme.accent)
        }
        .padding(30)
        .frame(maxWidth: 460)
        .background(RoundedRectangle(cornerRadius: 16).fill(.black.opacity(0.85)))
    }

    // MARK: Effacement automatique

    private static let idleDelay: TimeInterval = 4

    private func showControls() {
        controlsVisible = true
        lastActivity = .now
    }

    private func startIdleWatcher() {
        idleWatcher?.cancel()
        idleWatcher = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled else { return }
                guard player.isPlaying, !scrubbing,
                      Date().timeIntervalSince(lastActivity) >= Self.idleDelay else { continue }
                if menuOpen { menuOpen = false; lastActivity = .now; continue }
                if controlsVisible { controlsVisible = false }
            }
        }
    }
}
