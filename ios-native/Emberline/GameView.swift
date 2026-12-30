import SwiftUI
import UIKit

/// Hosts the UIKit game controller (Metal view + SwiftUI overlay) inside the SwiftUI app.
struct GameView: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> GameViewController {
        GameViewController()
    }

    func updateUIViewController(_ uiViewController: GameViewController, context: Context) {}
}
