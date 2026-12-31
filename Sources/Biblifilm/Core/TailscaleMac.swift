import AppKit
import Observation
import Security
import SwiftUI

/// Tailscale on this Mac: already there or not, installed in one click, then followed until it is on.
/// macOS and Tailscale keep two steps for the person: allowing the VPN, and signing in.
@MainActor @Observable
final class TailscaleMac {
    static let shared = TailscaleMac()

    enum State: Equatable { case missing, off, ready(String) }
    enum Work: Equatable { case download(Double), install }
    private(set) var state = State.missing
    private(set) var work: Work?
    private(set) var error: String?

    nonisolated static let site = URL(string: "https://tailscale.com/download/mac")!
    nonisolated private static let package = URL(string: "https://pkgs.tailscale.com/stable/Tailscale-latest-macos.zip")!
    nonisolated private static let team = "W5364U7YZB", bundle = "io.tailscale.ipn.macsys"

    private init() { refresh() }

    /// From its site or from the App Store.
    var app: URL? {
        ["io.tailscale.ipn.macsys", "io.tailscale.ipn.macos"].lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first
    }

    #if DEBUG
    @ObservationIgnored private var frozen = false
    func pretend(_ s: State, _ w: Work? = nil, error e: String? = nil) { frozen = true; state = s; work = w; error = e }
    #endif

    func refresh() {
        #if DEBUG
        if frozen { return }
        #endif
        let new: State = Self.address().map(State.ready) ?? (app == nil ? .missing : .off)
        if new != state { state = new }
    }

    /// While the page is open: installed, turned on or off elsewhere, it shows by itself.
    func follow() async {
        while !Task.isCancelled { refresh(); try? await Task.sleep(for: .seconds(2)) }
    }

    func open() { if let app { NSWorkspace.shared.open(app) } }

    func install() {
        guard work == nil else { return }
        error = nil; work = .download(0)
        Task {
            defer { work = nil; refresh() }
            do {
                // Never over a Tailscale that is already there.
                guard app == nil else { open(); return }
                try await Self.fetch(into: URL(filePath: "/Applications", directoryHint: .isDirectory), progress: { p in Task { @MainActor in if case .download = self.work { self.work = .download(p) } } }, copying: { Task { @MainActor in self.work = .install } })
                NSWorkspace.shared.open(URL(filePath: "/Applications/Tailscale.app"))
            } catch { self.error = error.localizedDescription }
        }
    }

    struct Problem: LocalizedError { let errorDescription: String?; init(_ t: String) { errorDescription = t } }

    nonisolated static func fetch(into folder: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }, copying: @Sendable () -> Void = {}) async throws {
        let files = FileManager.default, target = folder.appending(path: "Tailscale.app")
        guard files.isWritableFile(atPath: folder.path) else { throw Problem("Votre compte sur ce Mac ne peut pas ajouter d'application. Ouvrez Biblifilm depuis un compte administrateur.") }
        let work = files.temporaryDirectory.appending(path: "tailscale-\(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: work) }
        let zip = work.appending(path: "Tailscale.zip")
        do {
            let (got, answer) = try await URLSession.shared.download(from: package, delegate: Watcher(progress))
            guard (answer as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            try files.moveItem(at: got, to: zip)
        } catch { throw Problem("Le téléchargement de Tailscale a échoué. Vérifiez la connexion à Internet, puis réessayez.") }
        copying()
        let out = work.appending(path: "app", directoryHint: .isDirectory)
        try await unzip(zip, to: out)
        let app = out.appending(path: "Tailscale.app")
        try await Task.detached { try verify(app) }.value
        guard !files.fileExists(atPath: target.path) else { throw Problem("Tailscale est déjà dans Applications.") }
        try files.moveItem(at: app, to: target)
    }

    nonisolated private static func unzip(_ zip: URL, to folder: URL) async throws {
        let p = Process()
        p.executableURL = URL(filePath: "/usr/bin/ditto"); p.arguments = ["-xk", zip.path, folder.path]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        let code: Int32 = try await withCheckedThrowingContinuation { c in
            p.terminationHandler = { c.resume(returning: $0.terminationStatus) }
            do { try p.run() } catch { p.terminationHandler = nil; c.resume(throwing: error) }
        }
        guard code == 0 else { throw Problem("Le fichier de Tailscale est abîmé. Réessayez.") }
    }

    /// Whole, unmodified, and signed by Tailscale.
    nonisolated static func verify(_ app: URL) throws {
        var code: SecStaticCode?, rule: SecRequirement?
        let text = "anchor apple generic and identifier \"\(bundle)\" and certificate leaf[subject.OU] = \"\(team)\""
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code, SecRequirementCreateWithString(text as CFString, [], &rule) == errSecSuccess,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode), rule) == errSecSuccess
        else { throw Problem("Le fichier téléchargé n'est pas signé par Tailscale : rien n'a été installé.") }
    }

    /// This Mac's address in Tailscale: a tunnel in 100.64.0.0/10.
    nonisolated static func address() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        for i in sequence(first: first, next: { $0.pointee.ifa_next }) where String(cString: i.pointee.ifa_name).hasPrefix("utun") {
            guard let a = i.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET), i.pointee.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            let ip = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { String(cString: inet_ntoa($0.pointee.sin_addr)) }
            if isOurs(ip) { return ip }
        }
        return nil
    }
    nonisolated static func isOurs(_ ip: String) -> Bool {
        let p = ip.split(separator: ".").compactMap { UInt8($0) }
        return p.count == 4 && p[0] == 100 && (64...127).contains(p[1])
    }

    private final class Watcher: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private var seen: NSKeyValueObservation?
        private let report: @Sendable (Double) -> Void
        init(_ r: @escaping @Sendable (Double) -> Void) { report = r }
        func urlSession(_ s: URLSession, didCreateTask t: URLSessionTask) { seen = t.progress.observe(\.fractionCompleted) { [report] p, _ in report(p.fractionCompleted) } }
    }
}

/// Where Tailscale stands on this Mac, and the button that is missing.
struct TailscaleMacRows: View {
    @State private var mac = TailscaleMac.shared

    var body: some View {
        Group {
            switch (mac.work, mac.state) {
            case (.download(let p)?, _): ProgressView(value: p) { Text("Téléchargement de Tailscale…") }
            case (.install?, _): HStack(spacing: 12) { ProgressView().controlSize(.small); Text("Vérification et installation…") }
            case (nil, .ready(let ip)):
                Label("Tailscale est prêt sur ce Mac", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                LabeledContent("Adresse de ce Mac") { Text(ip).foregroundStyle(.secondary).textSelection(.enabled) }
            case (nil, .off):
                Label("Tailscale est installé, mais pas encore actif", systemImage: "pause.circle").foregroundStyle(.orange)
                Text("1. Suivez la fenêtre de Tailscale et acceptez ce que macOS demande (extension, puis VPN).\n2. Connectez-vous, avec le même compte sur tous vos appareils.\nBiblifilm le verra tout seul.").font(.callout).fixedSize(horizontal: false, vertical: true)
                HStack { Button("Ouvrir Tailscale") { mac.open() }; ProgressView().controlSize(.small); Text("En attente…").foregroundStyle(.secondary) }
            case (nil, .missing):
                Button("Installer Tailscale sur ce Mac") { mac.install() }
                Text("Gratuit, 32 Mo, pris sur le site officiel et vérifié avant d'être installé.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let e = mac.error {
                Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                Link("L'installer moi-même", destination: TailscaleMac.site)
            }
        }
        .task { await mac.follow() }
    }
}
