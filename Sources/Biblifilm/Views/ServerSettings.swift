import SwiftUI

/// "Serveur": play the films of a NAS through its Jellyfin server, at a bitrate the Wi-Fi can carry.
struct ServerSettings: View {
    let libraryPaths: [String]

    @AppStorage(MediaServer.enabledKey) private var enabled = false
    @AppStorage(MediaServer.qualityKey) private var quality = 8_000_000
    @State private var address = MediaServer.address
    @State private var user = MediaServer.user
    @State private var password = ""
    @State private var signedIn = MediaServer.isSignedIn
    @State private var working = false
    @State private var message: String?
    @State private var found: [String] = []

    var body: some View {
        Form {
            Section {
                Toggle("Lire les films réseau par le serveur", isOn: $enabled)
                    .disabled(!signedIn)
                Text("Pour un film rangé sur un NAS ou un autre ordinateur, le serveur Jellyfin de cette machine l'envoie à un débit que le Wi-Fi supporte, comme le fait Jellyfin, au lieu de lire tout le fichier à travers le réseau. Biblifilm garde sa bibliothèque, ses jaquettes et son historique ; si le serveur ne répond pas, le film est lu directement.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Picker("Qualité", selection: $quality) {
                    ForEach(MediaServer.qualities, id: \.bitrate) { Text($0.label).tag($0.bitrate) }
                }
                .disabled(!signedIn)
                Text("« Qualité d'origine » n'allège rien, et convient à un bon Wi-Fi. En cas de saccades, choisissez Moyenne ; Faible pour une connexion lente ou à distance.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Serveur Jellyfin") {
                if signedIn {
                    LabeledContent("Connecté") {
                        Text("\(MediaServer.user) · \(MediaServer.address)").foregroundStyle(.secondary)
                    }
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
        .task { if !signedIn && address.isEmpty { await search() } }
    }

    private func search() async {
        working = true
        found = await MediaServer.guessAddresses(libraryPaths: libraryPaths)
        working = false
        if let first = found.first { address = first; message = nil }
        else { message = "Aucun serveur trouvé tout seul : tapez son adresse (nom du Mac, ex. mac-mini.local)." }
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
