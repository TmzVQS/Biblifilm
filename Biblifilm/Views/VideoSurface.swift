import SwiftUI
import UIKit

/// La vue où VLC dessine l'image. Les gestes (toucher, double toucher, pincement) sont gérés par
/// SwiftUI au-dessus : cette vue ne fait que porter l'image.
final class VLCDrawView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// Le pont entre la vue de VLC et SwiftUI.
struct VideoSurface: UIViewRepresentable {
    @ObservedObject var player: PlayerModel

    func makeUIView(context: Context) -> VLCDrawView {
        let view = VLCDrawView()
        player.drawable = view
        return view
    }

    func updateUIView(_ view: VLCDrawView, context: Context) {
        if player.drawable !== view { player.drawable = view }
    }
}
