import SwiftUI
import UIKit

/// Le code vient de Biblifilm pour Mac : ses images (NSImage) sont ici des UIImage.
typealias NSImage = UIImage

extension UIImage {
    /// Comme NSImage(cgImage:size:) : la taille donnée est ignorée, l'image garde ses pixels.
    convenience init(cgImage: CGImage, size: CGSize) { self.init(cgImage: cgImage) }
}

extension Image {
    /// Comme Image(nsImage:) sur Mac.
    init(nsImage: UIImage) { self.init(uiImage: nsImage) }
}

/// iOS peut changer le dossier de l'appli (…/Containers/Data/Application/<identifiant>/) lors d'une
/// réinstallation, ce que fait Mac Wi-Fi Signer tous les quelques jours. Les chemins enregistrés
/// (historique, dossiers) sont ramenés au dossier actuel pour ne rien perdre.
/// L'appareil, tel que les textes de l'appli le nomment.
enum Appareil {
    static let estIPhone: Bool = {
        var info = utsname()
        uname(&info)
        let machine = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let model = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? machine
        return model.hasPrefix("iPhone")
    }()
    static let nom = estIPhone ? "iPhone" : "iPad"
    static let symbole = estIPhone ? "iphone" : "ipad"
}

enum ContainerPath {
    static let home = NSHomeDirectory()
    private static let pattern = try! NSRegularExpression(
        // L'iPad (/var/mobile/Containers/…) comme le simulateur (…/CoreSimulator/Devices/…/Containers/…).
        pattern: "^.*?/Containers/Data/Application/[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}(?=/|$)")

    static func current(_ path: String) -> String {
        let range = NSRange(path.startIndex..., in: path)
        guard let m = pattern.firstMatch(in: path, range: range), let r = Range(m.range, in: path) else { return path }
        return home + path[r.upperBound...]
    }

    /// Le dossier « Sur mon iPad › Biblifilm » de l'app Fichiers : toujours dans la bibliothèque.
    static var documents: URL {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
