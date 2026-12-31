import SwiftUI

/// The main content area: poster grid, or a guidance state when there's nothing to show.
struct LibraryGridView: View {
    @ObservedObject var model: LibraryModel
    /// Redrawn when the history changes: here, or on another device.
    @ObservedObject private var history = WatchStore.shared
    @ObservedObject private var settings = AppSettings.shared
    @State private var bannerDismissed = false

    private let columns = [GridItem(.adaptive(minimum: 148, maximum: 210), spacing: 16)]

    var body: some View {
        Group {
            if !model.hasLibrary {
                EmptyStateView(
                    symbol: "folder.badge.questionmark",
                    title: "Aucun dossier sélectionné",
                    message: "Choisissez les dossiers qui contiennent vos films et séries : sur ce Mac, sur un disque, ou sur un NAS ou un autre ordinateur (⌘K). Biblifilm les analysera et retrouvera les titres et les jaquettes.",
                    actionTitle: "Choisir un dossier…") { model.chooseFolder() }
                .overlay(alignment: .bottom) {
                    VStack(spacing: 10) {
                        Button("Se connecter à un NAS ou un PC…") { model.showingConnect = true }
                        Button("Créer mon serveur maison, pour voir mes films partout…") { model.showingHomeServer = true }
                    }
                        .buttonStyle(.link)
                        .padding(.bottom, 40)
                }
            } else if model.isScanning && model.items.isEmpty {
                VStack(spacing: 14) {
                    ProgressView().controlSize(.large)
                    Text(model.scanProgress.isEmpty ? "Analyse…" : model.scanProgress)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let season = model.openedSeason {
                SeasonDetailView(model: model, group: season)
            } else if model.visibleEntries.isEmpty {
                EmptyStateView(
                    symbol: model.searchText.isEmpty ? "film.stack" : "magnifyingglass",
                    title: model.searchText.isEmpty ? "Rien à afficher ici" : "Aucun résultat",
                    message: model.searchText.isEmpty
                        ? "Aucun média ne correspond à cette catégorie."
                        : "Aucun média ne correspond à « \(model.searchText) ».",
                    actionTitle: nil, action: nil)
            } else {
                grid
            }
        }
        .background(Theme.contentBackground)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                missingBanner
                keyBanner
            }
        }
    }

    /// A library folder could not be read: a NAS not connected, a disk unplugged. Its films come back
    /// on their own when it reappears; nothing is forgotten meanwhile.
    @ViewBuilder
    private var missingBanner: some View {
        if !model.missingFolders.isEmpty, model.openedSeason == nil {
            HStack(spacing: 11) {
                Image(systemName: "externaldrive.badge.exclamationmark")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.missingFolders.count == 1
                         ? "Dossier indisponible : \(URL(fileURLWithPath: model.missingFolders[0]).lastPathComponent)"
                         : "\(model.missingFolders.count) dossiers indisponibles")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("Le NAS ou le disque n'est pas connecté. Ses films reviendront dès qu'il le sera.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Réessayer") { model.reconnect() }
                    .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(.bar)
        }
    }

    /// Films can't be identified at all without a TMDB key, so say so plainly
    /// rather than leaving a wall of "non identifiés".
    @ViewBuilder
    private var keyBanner: some View {
        let unmatched = model.counts[.unmatched] ?? 0
        if !settings.hasTMDBKey, unmatched > 0, !bannerDismissed,
           model.hasLibrary, model.openedSeason == nil {
            HStack(spacing: 11) {
                Image(systemName: "key.horizontal.fill")
                    .foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(unmatched) fichiers non identifiés")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("Sans clé TMDB, les films ne peuvent pas être identifiés — seules les séries le sont.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                SettingsLink {
                    Text("Ajouter une clé…")
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .controlSize(.small)
                Button {
                    bannerDismissed = true
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(.ultraThinMaterial)
            .overlay(alignment: .bottom) { Divider().opacity(0.6) }
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                ForEach(model.visibleEntries) { entry in
                    EntryCard(
                        entry: entry,
                        isSelected: isSelected(entry),
                        onPrimary: { activate(entry) },
                        onPlay: { model.play(entry) })
                    .onTapGesture(count: 2) { activate(entry) }
                    .onTapGesture { select(entry) }
                    .contextMenu { contextMenu(for: entry) }
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 18)
        }
        // A click that misses a poster clears the selection, which closes
        // the info panel. Card taps are handled first and never reach here.
        .contentShape(Rectangle())
        .onTapGesture { model.clearSelection() }
    }

    private func isSelected(_ entry: LibraryEntry) -> Bool {
        if case .single(let item) = entry { return model.selectedItemID == item.id }
        return false
    }

    /// A season opens its episode list; a film just plays.
    private func activate(_ entry: LibraryEntry) {
        switch entry {
        case .single(let item):  model.play(item)
        case .season(let group): model.open(group)
        }
    }

    private func select(_ entry: LibraryEntry) {
        switch entry {
        case .single(let item):  model.select(item.id)
        case .season(let group): model.open(group)
        }
    }

    @ViewBuilder
    private func contextMenu(for entry: LibraryEntry) -> some View {
        switch entry {
        case .single(let item):
            contextMenu(for: item)
        case .season(let group):
            Button("Voir les épisodes") { model.open(group) }
            Button("Lire la saison dans VLC") { model.play(entry) }
            Divider()
            Button("Marquer la saison comme vue") {
                WatchStore.shared.setWatched(true, for: group.episodes)
            }
            Button("Marquer comme non vue") {
                WatchStore.shared.setWatched(false, for: group.episodes)
            }
            if group.isCollection {
                Divider()
                Button("Renommer ou regrouper la saga…") { model.sagaEditing = SagaEditing(saga: group) }
                Button("Changer l'image…") { model.posterEditing = group }
            }
            Divider()
            Button("Rechercher les infos à nouveau") {
                for episode in group.episodes { model.refetch(episode) }
            }
            if !group.isCollection {
                Divider()
                Button("Supprimer la saison…", role: .destructive) {
                    model.askToRemove(group.episodes, title: "\(group.seriesTitle), \(group.subtitle)")
                }
            }
        }
    }

    @ViewBuilder
    private func contextMenu(for item: MediaItem) -> some View {
        Button("Lire dans VLC") { model.play(item) }
        if WatchStore.shared.resumePosition(for: item) != nil {
            Button("Lire depuis le début") { model.play(item, fromStart: true) }
            Button("Retirer de « Reprendre »") { WatchStore.shared.forgetPosition(of: item) }
        }
        Button(WatchStore.shared.isWatched(item) ? "Marquer comme non vu" : "Marquer comme vu") {
            WatchStore.shared.setWatched(!WatchStore.shared.isWatched(item), for: item)
        }
        if item.kind == .movie {
            Divider()
            Button("Ranger dans une saga…") { model.sagaEditing = SagaEditing(film: item) }
        }
        Divider()
        Button("Ouvrir dans VLC") { model.openExternally(item) }
        Button("Afficher dans le Finder") { model.reveal(item) }
        Divider()
        Button("Rechercher les infos à nouveau") { model.refetch(item) }
        Button("Copier le chemin") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(item.url.path, forType: .string)
        }
        Divider()
        Button("Supprimer…", role: .destructive) { model.askToRemove([item], title: item.playerTitle) }
    }
}

struct EmptyStateView: View {
    let symbol: String
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 13) {
            Image(systemName: symbol)
                .font(.system(size: 46, weight: .thin))
                .foregroundStyle(.tertiary)
            Text(title).font(.title3.weight(.semibold))
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .controlSize(.large)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
