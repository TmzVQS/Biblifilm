import SwiftUI

struct SettingsView: View {
    @ObservedObject var settings = AppSettings.shared
    @ObservedObject var model: LibraryModel
    @Environment(\.dismiss) private var dismiss

    @State private var cacheInfo = ""
    @State private var restoreMessage: String?
    @State private var keyStatus: KeyStatus = .unknown
    @State private var isTestingKey = false
    @State private var space = ""

    private enum KeyStatus {
        case unknown, valid, invalid(String)
    }

    var body: some View {
        NavigationStack {
            Form {
                library
                Section {
                    NavigationLink {
                        ServerSettings(libraryPaths: settings.libraryPaths)
                            .navigationTitle("Serveur Jellyfin")
                    } label: {
                        LabeledContent {
                            Text(MediaServer.isSignedIn ? MediaServer.user : "Non connecté").foregroundStyle(.secondary)
                        } label: {
                            Label("Serveur Jellyfin", systemImage: "server.rack")
                        }
                    }
                    NavigationLink {
                        ConnectSheet(model: model, embedded: true)
                            .navigationTitle("NAS ou ordinateur")
                    } label: {
                        LabeledContent {
                            Text(SMBLibrary.shares.isEmpty ? "Aucun" : "\(SMBLibrary.shares.count) partage(s)")
                                .foregroundStyle(.secondary)
                        } label: {
                            Label("NAS ou ordinateur (partage)", systemImage: "network")
                        }
                    }
                } header: {
                    Text("Par le Wi-Fi")
                } footer: {
                    Text("Jellyfin envoie le film tel quel ou adapté au Wi-Fi (le plus fluide). Un partage de fichiers (SMB) se lit aussi directement, sans serveur.")
                }
                metadata
                history
                Section {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                }
            }
            .navigationTitle("Réglages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } }
            }
        }
        .task { await refreshCacheInfo(); space = Self.freeSpace() }
    }

    private var library: some View {
        Section {
            HStack {
                Label("Sur cet \(Appareil.nom)", systemImage: Appareil.symbole)
                Spacer()
                Text(space).foregroundStyle(.secondary).font(.callout)
            }
            ForEach(settings.libraryPaths, id: \.self) { path in
                HStack(spacing: 8) {
                    Image(systemName: model.missingFolders.contains(path) ? "externaldrive.badge.exclamationmark" : "folder")
                        .foregroundStyle(model.missingFolders.contains(path) ? .orange : .secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(URL(fileURLWithPath: path).lastPathComponent)
                        if model.missingFolders.contains(path) {
                            Text("Introuvable : disque débranché ?").font(.caption).foregroundStyle(.orange)
                        }
                    }
                    Spacer()
                    Button(role: .destructive) {
                        model.removeFolder(path)
                    } label: {
                        Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Retirer ce dossier (rien n'est supprimé)")
                }
            }
            Button {
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { model.chooseFolder() }
            } label: {
                Label("Ajouter un dossier (disque USB, Fichiers…)", systemImage: "folder.badge.plus")
            }
            Toggle("Inclure les fichiers audio", isOn: $settings.includeAudio)
            Toggle("Ignorer les fichiers de moins de 20 Mo", isOn: $settings.skipSmallFiles)
            Toggle("Détecter les nouveaux fichiers", isOn: $settings.watchFolder)
                .onChange(of: settings.watchFolder) { model.updateWatching() }
            Button("Analyser à nouveau") { model.rescan() }
        } header: {
            Text("Bibliothèque")
        } footer: {
            Text("Pour avoir un film sur l'\(Appareil.nom) : copie-le dans Fichiers › Sur mon \(Appareil.nom) › Biblifilm (ou glisse-le depuis le Finder du Mac, \(Appareil.nom) branché). Il apparaît tout seul.")
        }
    }

    private var metadata: some View {
        Section {
            SecureField("Clé API TMDB", text: $settings.tmdbAPIKey)
            HStack(spacing: 8) {
                Button("Tester la clé") { testKey() }
                    .disabled(!settings.hasTMDBKey || isTestingKey)
                if isTestingKey {
                    ProgressView()
                } else {
                    switch keyStatus {
                    case .unknown: EmptyView()
                    case .valid:
                        Label("Clé valide", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.caption)
                    case .invalid(let reason):
                        Label(reason, systemImage: "xmark.circle.fill").foregroundStyle(.orange).font(.caption)
                    }
                }
            }
            .onChange(of: settings.tmdbAPIKey) { keyStatus = .unknown }
            Picker("Langue", selection: $settings.preferredLanguage) {
                ForEach(AppSettings.availableLanguages, id: \.code) { lang in
                    Text(lang.label).tag(lang.code)
                }
            }
            Toggle("Rechercher automatiquement les infos", isOn: $settings.autoFetchMetadata)
            Button("Tout rechercher à nouveau") { model.fetchMetadata(force: true) }
                .disabled(model.items.isEmpty)
            Button("Vider le cache") {
                Task {
                    await MetadataService.shared.clearCache()
                    await ArtworkCache.shared.clear()
                    await refreshCacheInfo()
                }
            }
        } header: {
            Text("Jaquettes et infos")
        } footer: {
            Text((cacheInfo.isEmpty ? "" : cacheInfo + ". ")
                 + "La clé TMDB est gratuite sur themoviedb.org › Paramètres › API. Sans clé, Biblifilm utilise TVmaze et Wikidata, avec des résultats plus limités.")
        }
    }

    private var history: some View {
        Section("Historique de visionnage") {
            LabeledContent("Titres suivis") {
                Text("\(WatchStore.shared.records.count)").foregroundStyle(.secondary).monospacedDigit()
            }
            Button("Restaurer la sauvegarde précédente") {
                let n = WatchStore.shared.restoreFromBackup()
                Task { await WatchSync.shared.sync() }
                restoreMessage = n > 0 ? "\(n) entrées restaurées." : "Aucune sauvegarde utilisable."
            }
            if let restoreMessage {
                Text(restoreMessage).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func testKey() {
        isTestingKey = true
        Task {
            let problem = await TMDBProvider.validate(key: settings.tmdbAPIKey)
            isTestingKey = false
            keyStatus = problem.map { KeyStatus.invalid($0) } ?? .valid
            if problem == nil { model.fetchMetadata(force: true) }
        }
    }

    private func refreshCacheInfo() async {
        let count = await MetadataService.shared.cacheCount
        let bytes = await ArtworkCache.shared.diskSize()
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        cacheInfo = "\(count) fiches en cache · \(size) de jaquettes"
    }

    /// La place libre sur l'iPad, pour savoir combien de films il peut encore garder.
    static func freeSpace() -> String {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        guard let free = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage else { return "" }
        return ByteCountFormatter.string(fromByteCount: free, countStyle: .file) + " libres"
    }
}
