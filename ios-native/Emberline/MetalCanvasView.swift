import UIKit
import MetalKit

/// MTKView subclass that forwards each display-link tick to the engine.
/// MTKView calls draw(_:) on the main thread, so simulation and rendering stay
/// on one thread (no locks) and multi-touch works through the SwiftUI overlay above.
final class MetalCanvasView: MTKView {
    var onDraw: ((MetalCanvasView) -> Void)?

    override func draw(_ rect: CGRect) {
        onDraw?(self)
    }
}
