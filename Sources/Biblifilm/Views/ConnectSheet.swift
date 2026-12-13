import SwiftUI

/// "Se connecter à un NAS ou un PC": the computers that share files on the network, or an address.
struct ConnectSheet: View {
    @ObservedObject var model: LibraryModel
    @StateObject private var browser = ShareBrowser()
    @State private var address = ""
    @State private var resolving: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "externaldrive.connected.to.line.below.fill")
                    .font(.system(size: 26)).foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Se connecter à un NAS ou un PC").font(.title3.bold())
                    Text("Pour regarder les films rangés sur un autre appareil de la maison.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }

            Text("Sur ce réseau").font(.headline)
            Group {
                if browser.computers.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Recherche des appareils…").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 90)
                } else {
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(browser.computers) { computer in
                                Button { pick(computer) } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: icon(for: computer.name))
                                            .font(.title3).frame(width: 28)
                                        Text(computer.name).font(.body.weight(.medium))
                                        Spacer()
                                        if resolving == computer.name {
                                            ProgressView().controlSize(.small)
                                        } else {
                                            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                                        }
                                    }
                                    .padding(.horizontal, 12).padding(.vertical, 9)
                                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxHeight: 220)
                }
            }

            Text("Ou par son nom ou son adresse").font(.headline)
            HStack {
                TextField("mac-mini.local, 192.168.1.20, PC-SALON…", text: $address)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(connectTyped)
                Button("Se connecter", action: connectTyped)
                    .disabled(NetworkShare.serverURL(from: address) == nil || model.connecting != nil)
            }
            Text("macOS demandera ensuite le nom d'utilisateur et le mot de passe de l'autre appareil (cochez « Mémoriser ce mot de passe »), puis le dossier partagé à ouvrir. Biblifilm s'y reconnectera tout seul les fois suivantes.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let error = model.connectError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if let host = model.connecting {
                    ProgressView().controlSize(.small)
                    Text("Connexion à \(host)…").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Annuler") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 480)
        .onAppear { model.connectError = nil; browser.start() }
        .onDisappear { browser.stop() }
    }

    private func pick(_ computer: ShareBrowser.Computer) {
        resolving = computer.name
        model.connectError = nil
        Task {
            let url = await browser.url(of: computer)
            resolving = nil
            if let url { model.connect(to: url) }
            else { model.connectError = "« \(computer.name) » ne répond pas. Essayez avec son adresse ci-dessous." }
        }
    }

    private func connectTyped() {
        guard let url = NetworkShare.serverURL(from: address) else { return }
        model.connectError = nil
        model.connect(to: url)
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
