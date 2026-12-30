import SwiftUI

/// "Hors de la maison": the server's second address, through Tailscale. On the Mac that has the films,
/// what is left to do, followed live; elsewhere, the address received. Same file on Mac and iPad/iPhone.
struct RemoteAccessSection: View {
    @AppStorage(ServerRoute.remoteKey) private var remote = ""
    @State private var here = ServerRoute.serverIsHere
    @State private var mine = ServerRoute.tailscaleAddress()
    @State private var shared = false
    @State private var testing = false
    @State private var result: (ok: Bool, text: String)?

    private static let site = URL(string: "https://tailscale.com/download")!

    var body: some View {
        Section("Hors de la maison") {
            if here { host } else { guest }
        }
        .task { await follow() }
    }

    // MARK: The Mac that has the films

    @ViewBuilder private var host: some View {
        if let mine {
            Label(shared ? "Prêt : vos appareils recevront l'adresse tout seuls" : "Tailscale est activé, un instant…",
                  systemImage: shared ? "checkmark.circle.fill" : "hourglass")
                .foregroundStyle(shared ? Color.green : .secondary)
            LabeledContent("Adresse Tailscale de ce Mac") { Text(mine).foregroundStyle(.secondary).textSelection(.enabled) }
            caption("Installez aussi Tailscale sur l'iPad, l'iPhone ou l'autre Mac, avec le même compte. Ouvrez-y Biblifilm une fois à la maison ; dehors, il suffira d'activer Tailscale.")
        } else {
            Text("Vos films peuvent aussi vous suivre dehors, avec Tailscale : un tunnel privé et gratuit entre vos appareils. Rien n'est ouvert sur Internet.")
                .fixedSize(horizontal: false, vertical: true)
            #if os(macOS)
            if let app = Self.tailscaleApp {
                Label("Tailscale est installé, mais pas activé", systemImage: "pause.circle").foregroundStyle(.orange)
                Button("Ouvrir Tailscale") { NSWorkspace.shared.open(app) }
            } else {
                Link("Installer Tailscale sur ce Mac", destination: Self.site)
            }
            #endif
            caption("Connectez-vous à Tailscale : Biblifilm le verra tout seul et fera les réglages.")
        }
    }

    #if os(macOS)
    /// From its site or from the App Store.
    private static var tailscaleApp: URL? {
        ["io.tailscale.ipn.macsys", "io.tailscale.ipn.macos"].lazy
            .compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first
    }
    #endif

    // MARK: The others

    @ViewBuilder private var guest: some View {
        if remote.isEmpty {
            caption("Pour voir vos films dehors : installez Tailscale (gratuit) sur cet appareil et sur le Mac qui a les films, avec le même compte. L'adresse arrivera ici toute seule.")
            Link("Installer Tailscale", destination: Self.site)
        }
        TextField("Adresse Tailscale", text: $remote, prompt: Text("reçue du Mac qui a les films"))
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            .keyboardType(.URL)
            #endif
            .onChange(of: remote) { _, _ in result = nil }
        HStack {
            Button("Tester") { Task { await test() } }.disabled(testing)
            if testing { ProgressView().controlSize(.small) }
            if let result { Text(result.text).font(.caption).foregroundStyle(result.ok ? .green : .orange) }
        }
        caption("À la maison, Biblifilm passe par votre réseau ; dehors, par Tailscale, s'il est activé sur cet appareil. Le changement est automatique.")
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    /// While the section is shown: Tailscale installed, turned on or off, and the address passed on.
    private func follow() async {
        while !Task.isCancelled {
            here = ServerRoute.serverIsHere
            mine = ServerRoute.tailscaleAddress()
            if mine == nil { shared = false }
            if !shared {
                let done = await ServerRoute.exchange(force: true)
                shared = done && here && mine != nil
            }
            try? await Task.sleep(nanoseconds: here ? 3_000_000_000 : 30_000_000_000)
        }
    }

    private func test() async {
        testing = true
        defer { testing = false }
        await ServerRoute.exchange(force: true)
        guard let id = UserDefaults.standard.string(forKey: ServerRoute.serverIdKey) else {
            result = (false, "Connectez-vous une première fois à la maison.")
            return
        }
        guard let url = MediaServer.baseURL(from: remote) else {
            result = (false, "Pas encore d'adresse : ouvrez Biblifilm sur le Mac qui a les films, avec Tailscale activé.")
            return
        }
        let ok = await ServerRoute.answers(url, id: id, timeout: 6)
        result = ok ? (true, "Le serveur répond par Tailscale.")
                    : (false, "Pas de réponse : vérifiez que Tailscale est activé ici et sur le Mac.")
    }
}
