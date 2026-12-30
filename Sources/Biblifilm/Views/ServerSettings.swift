import SwiftUI

/// "Serveur": play the films of a NAS through its Jellyfin server, at a bitrate the Wi-Fi can carry.
struct ServerSettings: View {
    let libraryPaths: [String]
    @ObservedObject var model: LibraryModel
    @State private var creating = false

    @AppStorage(MediaServer.enabledKey) private var enabled = false
    @AppStorage(MediaServer.qualityKey) private var quality = MediaServer.directQuality
    @AppStorage(MediaServer.libraryKey) private var showsLibrary = true
    @AppStorage(WatchSync.enabledKey) private var syncs = true
    @ObservedObject private var sync = WatchSync.shared
    @State private var address = MediaServer.address
    @State private var lastAddress = MediaServer.address
    @State private var user = MediaServer.user
    @State private var password = ""
    @State private var signedIn = MediaServer.isSignedIn
    @State private var working = false
    @State private var message: String?
    @State private var found: [String] = []

    var body: some View {
        Form {
            HomeServerSection(libraryPaths: libraryPaths) { creating = true }

            Section {
                Toggle("Lire les films réseau par le serveur", isOn: $enabled)
                    .disabled(!signedIn)
                    .onChange(of: enabled) { _, _ in
                        NotificationCenter.default.post(name: MediaServer.libraryChanged, object: nil)
                    }
                Toggle("Afficher les films du serveur dans la bibliothèque", isOn: $showsLibrary)
                    .disabled(!signedIn || !enabled)
                    .onChange(of: showsLibrary) { _, _ in
                        NotificationCenter.default.post(name: MediaServer.libraryChanged, object: nil)
                    }
                Text("Les films des médiathèques Jellyfin apparaissent avec ceux de vos dossiers, sans avoir à monter le partage du NAS dans le Finder.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Pour un film rangé sur un NAS ou un autre ordinateur, Biblifilm le demande au serveur Jellyfin de la machine qui le garde : le film arrive même quand le partage réseau n'est pas monté. Biblifilm garde sa bibliothèque, ses jaquettes et son historique ; si le serveur ne répond pas, le film est lu directement.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Picker("Qualité", selection: $quality) {
                    ForEach(MediaServer.qualities, id: \.bitrate) { Text($0.label).tag($0.bitrate) }
                }
                .disabled(!signedIn)
                Text("« Fichier d'origine » envoie le film tel quel : rien n'est réencodé, les sauts sont rapides, toutes les pistes et sous-titres sont là. S'il ne démarre pas ou bloque, Biblifilm passe seul à un flux réencodé. Les autres qualités sont un plafond, pour une connexion lente ou à distance : un film plus lourd est réencodé par le serveur, un film plus léger (un DVDRip, par exemple) est envoyé tel quel, ce qui demande moins au réseau.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Entre vos appareils") {
                Toggle("Synchroniser « Reprendre » et les épisodes vus", isOn: $syncs)
                    .disabled(!signedIn)
                    .onChange(of: syncs) { _, _ in WatchSync.shared.accountChanged() }
                Text("Chaque Biblifilm connecté à ce compte Jellyfin reprend les films et les séries là où un autre les a laissés. Seuls les films présents sur le serveur sont concernés.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if signedIn && syncs {
                    HStack {
                        if let problem = sync.problem {
                            Text(problem).font(.caption).foregroundStyle(.orange)
                        } else if let date = sync.lastSync {
                            Text("Synchronisé à \(date.formatted(date: .omitted, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Synchroniser") { Task { await WatchSync.shared.sync() } }
                    }
                }
            }

            if signedIn { RemoteAccessSection() }

            Section("Connexion au serveur Jellyfin") {
                if signedIn {
                    LabeledContent("Connecté") {
                        Text("\(MediaServer.user) · \(MediaServer.address)").foregroundStyle(.secondary)
                    }
                    Button("Ouvrir Jellyfin dans le navigateur") { HomeServer.openInBrowser(MediaServer.address) }
                    Button("Se déconnecter") {
                        MediaServer.signOut()
                        signedIn = false
                        enabled = false
                    }
                } else {
                    HStack {
                        TextField("Adresse", text: $address, prompt: Text("mac-mini.local"))
                        Button("Rechercher") { Task { await search() } }
                    }
                    if found.count > 1 {
                        Picker("Trouvés", selection: $address) {
                            ForEach(found, id: \.self) { Text($0).tag($0) }
                        }
                    }
                    TextField("Utilisateur", text: $user)
                    SecureField("Mot de passe", text: $password)
                    HStack {
                        Button("Se connecter") { Task { await signIn() } }
                            .keyboardShortcut(.defaultAction)
                            .disabled(working || address.isEmpty || user.isEmpty)
                        if working { ProgressView().controlSize(.small) }
                    }
                    Text("Les films doivent aussi être dans une bibliothèque de ce Jellyfin (Tableau de bord → Médiathèques).")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let message {
                    Text(message).font(.caption).foregroundStyle(signedIn ? .green : .orange)
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $creating) { HomeServerSheet(model: model) }
        .onReceive(NotificationCenter.default.publisher(for: MediaServer.libraryChanged)) { _ in
            signedIn = MediaServer.isSignedIn
            if signedIn { address = MediaServer.address; user = MediaServer.user }
        }
        // Chosen in the "serveur maison" window while this one was already open.
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            if !signedIn, MediaServer.address != lastAddress { lastAddress = MediaServer.address; address = lastAddress }
        }
        .task { if !signedIn && address.isEmpty { await search() } }
    }

    private func search() async {
        working = true
        message = "Recherche…"
        found = await MediaServer.guessAddresses(libraryPaths: libraryPaths)
        working = false
        if let first = found.first {
            address = first
            message = found.count == 1 ? "Serveur trouvé." : "\(found.count) serveurs trouvés : choisissez le vôtre."
        } else {
            message = "Aucun serveur trouvé. Vérifiez que Jellyfin est lancé et que Biblifilm est autorisé dans Réglages Système → Confidentialité et sécurité → Réseau local, ou tapez l'adresse du serveur."
        }
    }

    private func signIn() async {
        working = true
        defer { working = false }
        do {
            let name = try await MediaServer.signIn(address: address, user: user, password: password)
            password = ""
            signedIn = true
            enabled = true
            message = "Connecté à \(name)."
        } catch {
            message = error.localizedDescription
        }
    }
}
