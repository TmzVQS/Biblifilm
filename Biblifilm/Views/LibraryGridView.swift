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
                    message: "Choisissez les dossiers qui contiennent vos films et séries.",
                    actionTitle: "Choisir un dossier…") { model.chooseFolder() }
            } else if (model.isScanning || model.isReadingShares) && model.items.isEmpty {
                VStack(spacing: 14) {
                    ProgressView().controlSize(.large)
                    Text(model.isScanning ? (model.scanProgress.isEmpty ? "Analyse…" : model.scanProgress)
                                          : "Lecture des dossiers réseau…")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let season = model.openedSeason {
                SeasonDetailView(model: model, group: season)
            } else if model.items.isEmpty && model.searchText.isEmpty {
                WelcomeView(model: model)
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
            // Côte à côte s'il y a la place ; dans une fenêtre étroite, le bouton passe sous le texte.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 11) {
                    bannerText(unmatched).frame(minWidth: 260, idealWidth: 260, maxWidth: .infinity, alignment: .leading)
                    Spacer(minLength: 8)
                    bannerButtons
                }
                VStack(alignment: .leading, spacing: 8) {
                    bannerText(unmatched)
                    HStack { Spacer(); bannerButtons }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(.ultraThinMaterial)
            .overlay(alignment: .bottom) { Divider().opacity(0.6) }
        }
    }

    private func bannerText(_ unmatched: Int) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: "key.horizontal.fill")
                .foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text("\(unmatched) fichiers non identifiés")
                    .font(.system(size: 12.5, weight: .semibold))
                Text("Sans clé TMDB, les films ne peuvent pas être identifiés — seules les séries le sont.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var bannerButtons: some View {
            HStack(spacing: 11) {
                Button {
                    model.showingSettings = true
                } label: {
                    Text("Ajouter une clé…")
                        .lineLimit(1)
                        .fixedSize()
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
            Button("Lire la saison") { model.play(entry) }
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
        }
    }

    @ViewBuilder
    private func contextMenu(for item: MediaItem) -> some View {
        Button("Lire") { model.play(item) }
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
        Button("Rechercher les infos à nouveau") { model.refetch(item) }
        if model.isOnIPad(item) {
            Divider()
            Button("Supprimer de l'\(Appareil.nom)…", role: .destructive) { model.deleting = item }
        } else if model.isOnServer(item) {
            Divider()
            Button("Supprimer du serveur…", role: .destructive) { model.deleting = item }
        }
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

/// Bibliothèque vide : les trois façons d'avoir des films sur l'iPad.
struct WelcomeView: View {
    @ObservedObject var model: LibraryModel

    var body: some View {
        ScrollView {
            VStack(spacing: 26) {
                Image(systemName: "film.stack")
                    .font(.system(size: 54, weight: .light))
                    .foregroundStyle(Theme.accent)
                Text("Bienvenue dans Biblifilm").font(.largeTitle.bold())
                Text("Regarde tes films par le Wi-Fi, ou copiés sur l'\(Appareil.nom).")
                    .foregroundStyle(.secondary)
                VStack(spacing: 14) {
                    card("server.rack", "Le serveur Jellyfin de la maison",
                         "Tous les films du NAS, envoyés en qualité d'origine ou adaptés au Wi-Fi.",
                         "Se connecter au serveur") { model.showingSettings = true }
                    card("network", "Un NAS ou un ordinateur",
                         "Un dossier partagé (SMB), lu directement par le Wi-Fi.",
                         "Choisir l'appareil") { model.showingConnect = true }
                    card(Appareil.symbole, "Sur cet \(Appareil.nom)",
                         "Copie un film dans Fichiers › Sur mon \(Appareil.nom) › Biblifilm, ou depuis le Finder du Mac (\(Appareil.nom) branché). Il apparaît tout seul, même sans Wi-Fi.",
                         "Ajouter un dossier ou un disque") { model.chooseFolder() }
                }
                .frame(maxWidth: 560)
            }
            .padding(40)
            .frame(maxWidth: .infinity)
        }
    }

    private func card(_ symbol: String, _ title: String, _ text: String, _ action: String,
                      perform: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: symbol).font(.title2).foregroundStyle(Theme.accent).frame(width: 34)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button(action, action: perform).buttonStyle(.bordered).padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.06)))
    }
}
