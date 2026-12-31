import SwiftUI

struct RootView: View {
    @ObservedObject var model: LibraryModel
    /// Not observed: the player publishes its clock four times a second, and
    /// this view holds the whole library, toolbar and search field included.
    /// Re-evaluating all of that on every tick of a film nobody is browsing
    /// is wasted work, so only whether the player is showing is followed.
    private let player = PlayerModel.shared
    @State private var playerShowing = PlayerModel.shared.isPresenting

    var body: some View {
        ZStack {
            library
            // Playback takes over the whole window, like Netflix.
            if playerShowing {
                PlayerScreen(player: player, model: model)
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        .animation(.easeOut(duration: 0.22), value: playerShowing)
        .onReceive(player.$current.map { $0 != nil }.removeDuplicates()) { showing in
            if showing != playerShowing { playerShowing = showing }
        }
    }

    private var library: some View {
        NavigationSplitView {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 190, ideal: 215, max: 300)
        } detail: {
            LibraryGridView(model: model)
                .frame(maxWidth: .infinity)
                // La fiche : colonne à droite quand la fenêtre est assez large, feuille sinon (tiers
                // d'écran, petite fenêtre). Elle ne rogne plus la grille ni la page de saison.
                .inspector(isPresented: Binding(
                    get: { model.inspectorVisible && model.selectedItem != nil },
                    set: { shown in if !shown { model.inspectorVisible = false } })) {
                    if let item = model.selectedItem {
                        DetailView(model: model, item: item)
                            .inspectorColumnWidth(min: 280, ideal: 320, max: 380)
                            .presentationDetents([.medium, .large])
                    }
                }
            .navigationTitle(model.openedSeason?.seriesTitle ?? model.selection.title)
            .navigationBarTitleDisplayMode(.inline)
            .modifier(Subtitle(text: subtitle))
            .toolbar { toolbarContent }
        }
        // En portrait, la liste des catégories glisse par-dessus au lieu de rétrécir la bibliothèque.
        .navigationSplitViewStyle(.prominentDetail)
        .searchable(text: $model.searchText, placement: .toolbar, prompt: "Rechercher")
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .sheet(isPresented: $model.showingConnect) { ConnectSheet(model: model) }
        .sheet(isPresented: $model.showingSettings) { SettingsView(model: model) }
        .sheet(item: $model.sagaEditing) { SagaSheet(model: model, editing: $0) }
        .sheet(item: $model.posterEditing) { PosterSheet(model: model, group: $0) }
        .fileImporter(isPresented: $model.showingFolderPicker, allowedContentTypes: [.folder],
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { model.addPickedFolders(urls) }
        }
        .confirmationDialog(
            "Supprimer « \(model.deleting?.playerTitle ?? "") » \(deletingFromServer ? "du serveur" : "de l'\(Appareil.nom)") ?",
            isPresented: Binding(get: { model.deleting != nil }, set: { if !$0 { model.deleting = nil } }),
            titleVisibility: .visible
        ) {
            Button(deletingFromServer ? "Supprimer définitivement" : "Supprimer le fichier", role: .destructive) {
                if let item = model.deleting {
                    if model.isOnServer(item) { model.deleteFromServer(item) } else { model.deleteFromIPad(item) }
                }
                model.deleting = nil
            }
            Button("Annuler", role: .cancel) { model.deleting = nil }
        } message: {
            Text(deletingFromServer
                 ? "Le fichier est effacé pour de bon du disque du serveur, avec ses images et ses sous-titres : il n'y a pas de corbeille, et le film disparaît de tous vos appareils."
                 : "Le fichier est effacé de l'\(Appareil.nom) pour faire de la place. L'historique de visionnage est gardé.")
        }
        .onAppear {
            if CommandLine.arguments.contains("--connect") { model.showingConnect = true }
            if CommandLine.arguments.contains("--reglages") { model.showingSettings = true }
        }
        .alert("Erreur", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } })
        ) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .task { model.rescanIfNeeded() }
    }

    private var deletingFromServer: Bool { model.deleting.map(model.isOnServer) ?? false }

    private var subtitle: String {
        if model.isDeletingFromServer { return "Suppression…" }
        if model.isScanning { return model.scanProgress }
        if model.isFetchingMetadata {
            return "Recherche des infos… \(Int(model.metadataProgress * 100)) %"
        }
        if let season = model.openedSeason { return season.subtitle }
        if model.isReadingShares { return "Lecture des dossiers réseau…" }
        let n = model.visibleEntries.count
        return n == 0 ? "" : "\(n) élément\(n > 1 ? "s" : "")"
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if model.openedSeason != nil {
            ToolbarItem(placement: .navigation) {
                Button {
                    model.closeSeason()
                } label: {
                    Label("Retour", systemImage: "chevron.left")
                }
                .keyboardShortcut("[", modifiers: .command)
            }
        }

        ToolbarItem(placement: .navigation) {
            Button {
                model.playAllVisible()
            } label: {
                Label("Tout lire", systemImage: "play.circle")
            }
            .disabled(model.visibleEntries.isEmpty)
        }

        ToolbarItem {
            if model.isFetchingMetadata {
                ProgressView(value: model.metadataProgress)
                    .progressViewStyle(.circular)
                    .controlSize(.small)
            }
        }

        ToolbarItem {
            Menu {
                Picker("Trier par", selection: $model.sortOrder) {
                    ForEach(SortOrder.allCases) { Text($0.rawValue).tag($0) }
                }
                Divider()
                Button { model.chooseFolder() } label: { Label("Ajouter un dossier…", systemImage: "folder.badge.plus") }
                Button { model.showingConnect = true } label: { Label("NAS ou ordinateur…", systemImage: "network") }
                Divider()
                Button("Analyser à nouveau") { model.rescan() }
                    .disabled(!model.hasLibrary)
                Button("Rechercher les infos manquantes") { model.fetchMetadata() }
                    .disabled(model.items.isEmpty)
            } label: {
                Label("Options", systemImage: "ellipsis.circle")
            }
        }

        ToolbarItem {
            Button {
                model.showingSettings = true
            } label: {
                Label("Réglages", systemImage: "gearshape")
            }
        }

        ToolbarItem {
            Button {
                model.inspectorVisible.toggle()
            } label: {
                Label("Informations", systemImage: "sidebar.right")
            }
            // Sans film choisi, il n'y a pas de fiche à montrer.
            .disabled(model.selectedItem == nil)
        }
    }
}

/// Le sous-titre de la barre (nombre de films, analyse en cours) : `navigationSubtitle` n'existe
/// qu'à partir d'iPadOS 26.
private struct Subtitle: ViewModifier {
    let text: String
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.navigationSubtitle(text)
        } else {
            content
        }
    }
}
