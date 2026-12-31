import SwiftUI

/// "Mon serveur maison", step by step: what it is for, an account, the folders, and it is done.
struct HomeServerSheet: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var server = HomeServer.shared
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSettings) private var openSettings

    @State private var user = NSFullUserName().split(separator: " ").first.map(String.init) ?? NSUserName()
    @State private var password = ""
    @State private var confirmation = ""
    @State private var excluded = Set<String>()
    @State private var others: [String] = []
    @State var finished = false

    private var chosen: [String] { settings.libraryPaths.filter { !excluded.contains($0) } }
    private var passwordProblem: String? {
        if password.isEmpty { return nil }
        if password.count < 6 { return "Au moins 6 caractères." }
        if !confirmation.isEmpty && confirmation != password { return "Les deux mots de passe sont différents." }
        return nil
    }
    private var canStart: Bool {
        !user.trimmingCharacters(in: .whitespaces).isEmpty && password.count >= 6 && password == confirmation && !server.busy
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "house.and.flag.fill").font(.system(size: 26)).foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(finished ? "Votre serveur est prêt" : "Créer mon serveur maison").font(.title2.weight(.bold))
                    Text("Vos films sur tous vos appareils, à la maison et dehors.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(20)
            Divider()
            if finished { done } else if server.busy { working } else { form }
            Divider()
            buttons.padding(16)
        }
        .frame(width: 540, height: finished ? 680 : 560)
        .interactiveDismissDisabled(server.busy)
        .task {
            await server.refresh()
            others = await MediaServer.guessAddresses(libraryPaths: settings.libraryPaths)
                .filter { address in MediaServer.baseURL(from: address)?.host.map { !HomeServer.isThisMac($0) } ?? false }
        }
    }

    // MARK: Before

    private var form: some View {
        Form {
            if let problem = server.problem {
                Section { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            }
            if let other = others.first {
                Section {
                    Label("Il y a déjà un serveur Jellyfin chez vous : \(other)", systemImage: "checkmark.seal")
                    Text("Un seul suffit pour toute la maison. Connectez-vous à celui-ci, sauf si vous en voulez vraiment un deuxième sur ce Mac.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Me connecter à ce serveur") { connect(to: other) }
                }
            }
            if server.state == .ready {
                Section {
                    Text("Jellyfin est déjà installé et réglé sur ce Mac. Il ne reste qu'à vous y connecter.")
                    Button("Me connecter") { connect(to: HomeServer.localAddress) }
                }
            } else {
                Section {
                    Text("Biblifilm installe Jellyfin, un serveur de films gratuit et libre, et le règle pour vous. Vos films restent où ils sont : ils ne sont ni déplacés, ni envoyés sur Internet.")
                        .fixedSize(horizontal: false, vertical: true)
                }
                Section("Votre compte") {
                    TextField("Nom", text: $user)
                    SecureField("Mot de passe", text: $password, prompt: Text("6 caractères ou plus"))
                    SecureField("Encore une fois", text: $confirmation, prompt: Text("le même"))
                    Text(passwordProblem ?? "À inventer, puis à noter : il sera demandé une fois sur chaque appareil.")
                        .font(.caption).foregroundStyle(passwordProblem == nil ? Color.secondary : .orange)
                }
                Section("Dossiers à partager") {
                    ForEach(settings.libraryPaths, id: \.self) { path in
                        Toggle(isOn: Binding(get: { !excluded.contains(path) },
                                             set: { if $0 { excluded.remove(path) } else { excluded.insert(path) } })) {
                            Text(path).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    Button("Ajouter un dossier…") { model.chooseFolder() }
                    Text(settings.libraryPaths.isEmpty ? "Choisissez le dossier où sont vos films et séries."
                         : "macOS demandera peut-être si « Jellyfin Server » peut lire ces dossiers : cliquez sur Autoriser.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: Meanwhile

    private var working: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(HomeServer.Step.allCases, id: \.self) { step in
                let current = server.step?.rawValue ?? 0
                HStack(spacing: 10) {
                    Group {
                        if step.rawValue < current { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                        else if step.rawValue == current { ProgressView().controlSize(.small) }
                        else { Image(systemName: "circle").foregroundStyle(.tertiary) }
                    }
                    .frame(width: 20)
                    Text(step.title).foregroundStyle(step.rawValue > current ? .secondary : .primary)
                    if step == .download, server.step == .download {
                        ProgressView(value: server.progress).frame(width: 150)
                        Text(server.progress.formatted(.percent.precision(.fractionLength(0))))
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
            Text("Quelques minutes, selon votre connexion. Si macOS demande une autorisation pour « Jellyfin Server », acceptez-la.")
                .font(.caption).foregroundStyle(.secondary).padding(.top, 8)
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: After

    private var done: some View {
        Form {
            Section {
                if let count = server.videoCount, count > 0 {
                    Label(count == 1 ? "1 vidéo trouvée" : "\(count) vidéos trouvées", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else if !chosen.isEmpty {
                    Label("Aucune vidéo trouvée pour l'instant", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("Si vos dossiers en contiennent, autorisez « Jellyfin Server » dans Réglages Système → Confidentialité et sécurité → Fichiers et dossiers, puis relancez le serveur depuis les réglages de Biblifilm.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Sur vos autres appareils") {
                Text("Installez Biblifilm (Mac, iPad, iPhone), ouvrez Réglages → Serveur, cliquez sur Rechercher, puis entrez :")
                LabeledContent("Adresse") { Text(server.addressForOthers ?? HomeServer.localAddress).textSelection(.enabled) }
                LabeledContent("Utilisateur") { Text(MediaServer.user).textSelection(.enabled) }
                LabeledContent("Mot de passe") { Text("celui que vous venez de choisir").foregroundStyle(.secondary) }
                Text("Pour cette première fois, l'appareil doit être sur le même réseau. Ce Mac doit rester allumé et ne pas se mettre en veille.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            RemoteAccessSection()
        }
        .formStyle(.grouped)
    }

    private var buttons: some View {
        HStack {
            if finished {
                Button("Ouvrir Jellyfin dans le navigateur") { HomeServer.openInBrowser(HomeServer.localAddress) }
                Spacer()
                Button("Terminé") { dismiss() }.keyboardShortcut(.defaultAction)
            } else {
                Button("J'ai déjà un serveur…") { connect(to: nil) }.disabled(server.busy)
                Spacer()
                Button("Annuler") { dismiss() }.keyboardShortcut(.cancelAction).disabled(server.busy)
                if server.state != .ready {
                    Button(server.problem == nil ? "Créer mon serveur" : "Réessayer") { create() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canStart)
                }
            }
        }
    }

    private func create() {
        Task {
            await server.setUp(user: user.trimmingCharacters(in: .whitespaces), password: password, folders: chosen)
            finished = server.problem == nil
            if finished { password = ""; confirmation = "" }
        }
    }

    private func connect(to address: String?) {
        if let address, !MediaServer.isSignedIn { UserDefaults.standard.set(address, forKey: MediaServer.addressKey) }
        UserDefaults.standard.set(SettingsView.Tab.server.rawValue, forKey: SettingsView.tabKey)
        dismiss()
        openSettings()
    }
}

extension HomeServer {
    static func openInBrowser(_ address: String) {
        guard let base = MediaServer.baseURL(from: address) else { return }
        NSWorkspace.shared.open(base.appendingPathComponent("web/", isDirectory: true))
    }
}

/// "Serveur de ce Mac", in the settings: create it, see how it is, start, stop, remove it.
struct HomeServerSection: View {
    let libraryPaths: [String]
    @ObservedObject var server = HomeServer.shared
    let create: () -> Void
    @State private var removing = false
    @State private var tidying = false

    var body: some View {
        Section("Serveur de ce Mac") {
            switch server.state {
            case .checking:
                ProgressView().controlSize(.small)
            case .absent, .needsSetup:
                Text(server.state == .absent
                     ? "Pas encore de serveur chez vous ? Biblifilm peut en installer un sur ce Mac et tout régler : vos films sur l'iPad, l'iPhone et vos autres Mac, sans connaissances particulières."
                     : "Jellyfin est installé sur ce Mac, mais pas encore réglé.")
                    .fixedSize(horizontal: false, vertical: true)
                Button(server.state == .absent ? "Créer mon serveur maison…" : "Régler mon serveur…", action: create)
            case .stopped:
                LabeledContent("Jellyfin") { Label("Arrêté", systemImage: "pause.circle").foregroundStyle(.orange) }
                Button("Démarrer") { Task { await server.start() } }
            case .ready:
                LabeledContent("Jellyfin") { Label("En marche", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                if let address = server.addressForOthers {
                    LabeledContent("Adresse pour vos autres appareils") { Text(address).textSelection(.enabled) }
                }
                if let folders = server.folders {
                    LabeledContent("Dossiers partagés") {
                        VStack(alignment: .trailing, spacing: 5) {
                            if folders.isEmpty { Text("Aucun").foregroundStyle(.secondary) }
                            ForEach(folders, id: \.self) { path in
                                HStack(spacing: 6) {
                                    Text(path).lineLimit(1).truncationMode(.middle)
                                    Button { Task { await server.removeFolder(path) } } label: {
                                        Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.borderless)
                                    .help("Ne plus partager ce dossier (rien n'est supprimé du disque)")
                                }
                            }
                        }
                    }
                    let missing = server.missing(from: libraryPaths)
                    if !missing.isEmpty {
                        Button(missing.count == 1 ? "Partager aussi « \(URL(fileURLWithPath: missing[0]).lastPathComponent) »"
                                                  : "Partager aussi les \(missing.count) autres dossiers de Biblifilm") {
                            Task { await server.addFolders(missing) }
                        }
                    }
                    tidySection
                } else {
                    Text("Connectez-vous à ce serveur ci-dessous pour gérer ses dossiers d'ici.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("Ouvrir Jellyfin dans le navigateur") { HomeServer.openInBrowser(HomeServer.localAddress) }
                if server.isManageable { Button("Arrêter") { Task { await server.stop() } } }
            }
            if server.isManageable, server.state == .ready || server.state == .stopped {
                Toggle("Démarrer avec ma session", isOn: Binding(get: { server.startsAtLogin }, set: { server.setStartsAtLogin($0) }))
            }
            if server.isManageable, server.state != .checking {
                Button("Supprimer Jellyfin de ce Mac…", role: .destructive) { removing = true }
            }
            if server.busy {
                HStack { ProgressView().controlSize(.small); Text(server.step?.title ?? "Un instant…").foregroundStyle(.secondary) }
            }
            if let problem = server.problem {
                Text(problem).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(server.busy)
        .task { await server.refresh(); await server.lookForClutter() }
        .onReceive(NotificationCenter.default.publisher(for: MediaServer.libraryChanged)) { _ in
            if !server.busy { Task { await server.refresh() } }
        }
        .confirmationDialog("Ranger les images et les fiches de Jellyfin ?", isPresented: $tidying) {
            Button("Ranger") { Task { await server.tidy() } }
            Button("Annuler", role: .cancel) { }
        } message: {
            Text("Jellyfin les gardera désormais avec ses propres données. Celles qui traînent à côté de vos films partent dans la corbeille, et il les retélécharge pour lui. Vos films, leurs sous-titres et les .nfo d'origine ne bougent pas.")
        }
        .confirmationDialog("Supprimer Jellyfin de ce Mac ?", isPresented: $removing) {
            Button("Supprimer l'app, garder les réglages") { Task { await server.remove(everything: false) } }
            Button("Tout supprimer, comptes et réglages compris", role: .destructive) { Task { await server.remove(everything: true) } }
            Button("Annuler", role: .cancel) { }
        } message: {
            Text("Vos films ne sont pas touchés, et Biblifilm garde votre historique. Vos autres appareils ne pourront plus lire les films de ce Mac ni se synchroniser par lui. Ce qui est supprimé va dans la corbeille.")
        }
    }

    /// Five files per film, among the films: put away in one click.
    @ViewBuilder private var tidySection: some View {
        if let done = server.tidied {
            ProgressView(value: done) { Text("Rangement…").font(.caption) }
        } else if let count = server.clutter {
            LabeledContent("Images et fiches de Jellyfin") {
                if count == 0 {
                    Label("Rangées", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Button("Ranger…") { tidying = true }
                }
            }
            if count > 0 {
                Text("\(count) fichiers (affiches, logos, .nfo) traînent à côté de vos films.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
