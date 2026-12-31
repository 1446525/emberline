import UIKit
import MetalKit

/// MTKView subclass that forwards each display-link tick to the engine.
/// MTKView calls draw(_:) on the main thread, so simulation and rendering stay
/// on one thread (no locks) and multi-touch works through the SwiftUI overlay above.
///
/// The drawable is capped at 1080p (the layer stretches it to the screen); the renderer draws
/// internally at 720p and upscales into the drawable (see NeuralRenderingEngine).
final class MetalCanvasView: MTKView {
    /// Maximum output resolution: 1080p (1080 lines on the short side in landscape).
    static let maxOutputLines = 1080

    var onDraw: ((MetalCanvasView) -> Void)?

    override func draw(_ rect: CGRect) {
        onDraw?(self)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateCappedDrawableSize()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateCappedDrawableSize()
    }

    /// Sizes the drawable to the view's native pixel size, capped at 1080p while keeping the
    /// view's aspect ratio. Requires `autoResizeDrawable = false`.
    func updateCappedDrawableSize() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let nativeScale = window?.screen.nativeScale ?? UIScreen.main.nativeScale
        let nativeWidth = bounds.width * nativeScale
        let nativeHeight = bounds.height * nativeScale
        let factor = min(1, CGFloat(Self.maxOutputLines) / min(nativeWidth, nativeHeight))
        let size = CGSize(width: Self.roundedEven(nativeWidth * factor), height: Self.roundedEven(nativeHeight * factor))
        if drawableSize != size { drawableSize = size }
    }

    private static func roundedEven(_ value: CGFloat) -> CGFloat {
        let v = max(2, Int((value / 2).rounded()) * 2)
        return CGFloat(v)
    }
}
