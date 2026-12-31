import SwiftUI
import XCTest
@testable import Biblifilm

/// Tailscale posé d'un clic sur le Mac.
final class TailscaleMacTests: XCTestCase {
    func testAddresses() {
        for ip in ["100.64.0.1", "100.127.9.9"] { XCTAssertTrue(TailscaleMac.isOurs(ip), ip) }
        for ip in ["100.63.0.1", "100.128.0.1", "10.2.0.2", "192.168.1.20", ""] { XCTAssertFalse(TailscaleMac.isOurs(ip), ip) }
    }

    /// Télécharge 32 Mo : seulement avec ESSAI_TAILSCALE="dossier vide". Rien n'est mis dans Applications.
    func testRealDownload() async throws {
        guard let d = ProcessInfo.processInfo.environment["ESSAI_TAILSCALE"] else { throw XCTSkip("non demandé") }
        let folder = URL(filePath: d, directoryHint: .isDirectory), app = folder.appending(path: "Tailscale.app")
        try await TailscaleMac.fetch(into: folder)
        try TailscaleMac.verify(app)
        // Déjà là : on n'y touche pas
        do { try await TailscaleMac.fetch(into: folder); XCTFail("aurait dû refuser") } catch { XCTAssertTrue(error.localizedDescription.contains("déjà"), error.localizedDescription) }
        // Un seul fichier changé : refusé
        try Data("x".utf8).write(to: app.appending(path: "Contents/Resources/intrus.txt"))
        XCTAssertThrowsError(try TailscaleMac.verify(app))
        XCTAssertThrowsError(try TailscaleMac.verify(URL(filePath: "/System/Applications/Calculator.app")))
    }

    @MainActor func testPictures() throws {
        guard let d = ProcessInfo.processInfo.environment["ESSAI_IMAGES"] else { throw XCTSkip("non demandé") }
        let l: [(TailscaleMac.State, TailscaleMac.Work?, String?)] = [(.missing, nil, nil), (.missing, .download(0.4), nil), (.off, nil, nil), (.ready("100.101.102.103"), nil, nil), (.missing, nil, "Le téléchargement de Tailscale a échoué.")]
        for (i, x) in l.enumerated() {
            TailscaleMac.shared.pretend(x.0, x.1, error: x.2)
            let v = NSHostingView(rootView: Form { Section("Tailscale") { TailscaleMacRows() } }.formStyle(.grouped).frame(width: 520, height: 230))
            v.frame = NSRect(x: 0, y: 0, width: 520, height: 230)
            let w = NSWindow(contentRect: v.frame, styleMask: [.titled], backing: .buffered, defer: false); w.contentView = v
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            let r = try XCTUnwrap(v.bitmapImageRepForCachingDisplay(in: v.bounds)); v.cacheDisplay(in: v.bounds, to: r)
            try r.representation(using: .png, properties: [:])!.write(to: URL(filePath: d).appending(path: "b\(i).png"))
        }
    }
}
