import SwiftUI

/// "Hors de la maison": the server's second address, through Tailscale. Same file on Mac and iPad/iPhone.
struct RemoteAccessSection: View {
    @AppStorage(ServerRoute.remoteKey) private var remote = ""
    @State private var here = ServerRoute.serverIsHere
    @State private var mine = ServerRoute.tailscaleAddress()
    @State private var testing = false
    @State private var result: (ok: Bool, text: String)?

    var body: some View {
        Section("Hors de la maison") {
            if here {
                if let mine {
                    LabeledContent("Adresse Tailscale de ce Mac") { Text(mine).foregroundStyle(.secondary).textSelection(.enabled) }
                    caption("Les Biblifilm connectés à ce compte reçoivent cette adresse tout seuls. Dehors, il suffit d'y activer Tailscale.")
                } else {
                    caption("Pour regarder vos films dehors, installez Tailscale (gratuit) sur ce Mac et sur vos appareils, avec le même compte. Biblifilm s'occupe du reste.")
                    Link("Installer Tailscale", destination: URL(string: "https://tailscale.com/download")!)
                }
            } else {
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
        }
        .task { await ServerRoute.exchange(force: true) }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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
