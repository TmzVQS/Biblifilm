import SwiftUI

/// « NAS ou ordinateur » : les appareils qui partagent des fichiers sur le Wi-Fi (ou une adresse), leur
/// identifiant, puis le dossier de films à ajouter. Les films sont ensuite lus directement par VLC.
struct ConnectSheet: View {
    @ObservedObject var model: LibraryModel
    /// Dans les réglages (pas de bouton « Fermer » : on revient en arrière).
    var embedded = false

    @StateObject private var browser = SMBLibrary.Browser()
    @Environment(\.dismiss) private var dismiss
    @State private var shares = SMBLibrary.shares
    @State private var address = ""
    @State private var user = ""
    @State private var password = ""
    @State private var host: String?
    @State private var resolving: String?
    @State private var working = false
    @State private var error: String?
    /// Le dossier affiché dans le serveur (vide : la liste des partages).
    @State private var path: [String] = []
    @State private var entries: [SMBLibrary.Entry] = []

    var body: some View {
        if embedded {
            content
        } else {
            NavigationStack {
                content
                    .navigationTitle("NAS ou ordinateur")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fermer") { dismiss() } } }
            }
        }
    }

    private var content: some View {
        Form {
            if !shares.isEmpty && host == nil {
                Section("Dans la bibliothèque") {
                    ForEach(shares) { share in
                        HStack {
                            Label(share.label, systemImage: "folder.badge.gearshape")
                            Spacer()
                            Button(role: .destructive) {
                                SMBLibrary.remove(share)
                                shares = SMBLibrary.shares
                            } label: {
                                Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Retirer")
                        }
                    }
                }
            }
            if let host {
                browse(host)
            } else {
                pickComputer
                credentials
            }
            if let error {
                Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            }
        }
        .onAppear { browser.start() }
        .onDisappear { browser.stop() }
    }

    // MARK: Choisir l'appareil

    private var pickComputer: some View {
        Section {
            if browser.computers.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Recherche des appareils…").foregroundStyle(.secondary)
                }
            }
            ForEach(browser.computers) { computer in
                Button {
                    pick(computer)
                } label: {
                    HStack {
                        Label(computer.name, systemImage: icon(for: computer.name))
                        Spacer()
                        if resolving == computer.name { ProgressView() }
                        else if address == computer.name { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                    }
                }
            }
            TextField("Ou son adresse : mac-mini.local, 192.168.1.20…", text: $address)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
        } header: {
            Text("Sur ce Wi-Fi")
        } footer: {
            Text("Sur un Mac : Réglages Système › Général › Partage › Partage de fichiers, avec le dossier des films dans la liste.")
        }
    }

    private var credentials: some View {
        Section {
            TextField("Nom d'utilisateur (vide : invité)", text: $user)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textContentType(.username)
            SecureField("Mot de passe", text: $password)
                .textContentType(.password)
            Button {
                Task { await connect() }
            } label: {
                HStack {
                    Text("Se connecter")
                    if working { Spacer(); ProgressView() }
                }
            }
            .disabled(working || resolving != nil || typedHost == nil)
        } header: {
            Text("Identifiant de l'appareil")
        } footer: {
            Text("Celui de la session de l'ordinateur ou du NAS. Le mot de passe est gardé dans le trousseau de l'\(Appareil.nom).")
        }
    }

    // MARK: Parcourir

    @ViewBuilder
    private func browse(_ host: String) -> some View {
        Section {
            if !path.isEmpty {
                Button {
                    path.removeLast()
                    Task { await load() }
                } label: {
                    Label("Remonter", systemImage: "chevron.left")
                }
            }
            if working {
                HStack { ProgressView(); Text("Lecture…").foregroundStyle(.secondary) }
            } else if entries.filter(\.isFolder).isEmpty {
                Text(path.isEmpty ? "Aucun partage visible." : "Aucun sous-dossier.").foregroundStyle(.secondary)
            }
            ForEach(entries.filter(\.isFolder), id: \.self) { entry in
                Button {
                    path.append(entry.name)
                    Task { await load() }
                } label: {
                    HStack {
                        Label(entry.name, systemImage: path.isEmpty ? "externaldrive.connected.to.line.below" : "folder")
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    }
                }
                .foregroundStyle(.primary)
            }
        } header: {
            Text(([host] + path).joined(separator: " › "))
        } footer: {
            if !path.isEmpty {
                let films = entries.filter { !$0.isFolder && FilenameParser.videoExtensions.contains($0.url.pathExtension.lowercased()) }.count
                Text(films > 0 ? "\(films) vidéo\(films > 1 ? "s" : "") dans ce dossier (les sous-dossiers sont lus aussi)."
                               : "Les sous-dossiers sont lus aussi.")
            }
        }
        Section {
            if !path.isEmpty {
                Button {
                    add(host)
                } label: {
                    Label("Ajouter « \(path.last ?? "") » à la bibliothèque", systemImage: "plus.circle.fill")
                        .font(.body.weight(.semibold))
                }
            }
            Button("Changer d'appareil") {
                self.host = nil
                path = []
                entries = []
            }
        }
    }

    // MARK: Actions

    private var typedHost: String? {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "smb://", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !text.isEmpty, !text.contains(" ") || browser.computers.contains(where: { $0.name == text }) else { return nil }
        return text
    }

    private func pick(_ computer: SMBLibrary.Browser.Computer) {
        address = computer.name
        error = nil
    }

    private func connect() async {
        guard let typed = typedHost else { return }
        error = nil
        var target = typed
        if let computer = browser.computers.first(where: { $0.name == typed }) {
            resolving = computer.name
            target = await browser.host(of: computer) ?? ""
            resolving = nil
            guard !target.isEmpty else {
                error = "« \(computer.name) » ne répond pas. Essayez avec son adresse."
                return
            }
        }
        host = target
        path = []
        await load()
        if error != nil { host = nil }
    }

    private func load() async {
        guard let host, let url = URL(string: "smb://\(host)/" + path.map {
            $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? $0
        }.joined(separator: "/") + (path.isEmpty ? "" : "/")) else { return }
        working = true
        defer { working = false }
        do {
            entries = try await SMBLibrary.list(url, user: user, password: password)
            error = nil
        } catch {
            entries = []
            self.error = error.localizedDescription
        }
    }

    private func add(_ host: String) {
        let share = SMBLibrary.Share(host: host, path: path.joined(separator: "/"), user: user)
        SMBLibrary.add(share, password: password)
        shares = SMBLibrary.shares
        self.host = nil
        path = []
        entries = []
        model.rescan()
        if !embedded { dismiss() }
    }

    private func icon(for name: String) -> String {
        let n = name.lowercased()
        if n.contains("mini") { return "macmini.fill" }
        if n.contains("macbook") { return "laptopcomputer" }
        if n.contains("imac") { return "desktopcomputer" }
        if n.contains("nas") || n.contains("synology") || n.contains("qnap") || n.contains("terramaster") { return "externaldrive.fill" }
        return "pc"
    }
}
