import UIKit
import SwiftUI
import MetalKit

/// Owns the Metal view and the SwiftUI overlay (title, HUD, touch controls).
final class GameViewController: UIViewController {
    private var canvas: MetalCanvasView?
    private var engine: GameEngine?
    private var overlayHost: UIHostingController<GameOverlayView>?

    override func viewDidLoad() {
        super.viewDidLoad()
        NSLog("EMBERLINE native: viewDidLoad")
        view.backgroundColor = UIColor(red: 0.043, green: 0.055, blue: 0.078, alpha: 1.0)

        guard let device = MTLCreateSystemDefaultDevice() else {
            showFatal("EMBERLINE needs a Metal-capable device.")
            return
        }

        let canvas = MetalCanvasView(frame: view.bounds, device: device)
        canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        // The drawable is capped at 1080p (MetalCanvasView sizes it in layoutSubviews).
        canvas.autoResizeDrawable = false
        // The renderer draws into its own HDR MSAA targets; the drawable only receives
        // the final composite, so the view needs a single sample and no depth buffer.
        canvas.colorPixelFormat = .bgra8Unorm_srgb
        canvas.depthStencilPixelFormat = .invalid
        canvas.sampleCount = 1
        canvas.preferredFramesPerSecond = 120
        canvas.isPaused = false
        canvas.enableSetNeedsDisplay = false
        canvas.isMultipleTouchEnabled = true
        // The renderer composites into its own LDR texture and copies the result into the
        // drawable (and the frame-generation hook samples that texture), so the drawable must
        // allow copying rather than being render-target only.
        canvas.framebufferOnly = false
        // Opaque output: the composite pass writes alpha 1.0 and the full drawable is copied
        // over every frame, so the layer never composites against a clear/window colour.
        canvas.isOpaque = true
        canvas.layer.isOpaque = true
        canvas.clearColor = MTLClearColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 1.0)

        let engine = GameEngine(device: device, colorPixelFormat: canvas.colorPixelFormat, sampleCount: 4)
        canvas.onDraw = { [weak engine] view in
            engine?.draw(view: view)
        }
        view.addSubview(canvas)
        canvas.updateCappedDrawableSize()
        self.canvas = canvas
        self.engine = engine

        let host = UIHostingController(rootView: GameOverlayView(hud: engine.hud, engine: engine))
        host.view.backgroundColor = .clear
        host.view.isOpaque = false
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        self.overlayHost = host
        NSLog("EMBERLINE native: overlay attached")
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        setNeedsStatusBarAppearanceUpdate()
    }

    private func showFatal(_ message: String) {
        let label = UILabel()
        label.text = message
        label.textColor = .white
        label.numberOfLines = 0
        label.textAlignment = .center
        label.font = .systemFont(ofSize: 18, weight: .semibold)
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 32),
            label.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -32),
        ])
    }

    // MARK: - Presentation

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { [.bottom, .left, .right] }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeLeft }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .fade }
}
