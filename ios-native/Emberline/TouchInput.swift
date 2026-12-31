import Foundation
import Combine
import EmberCore
import EmberGame

/// Shared input store. The SwiftUI touch controls and the game-controller poller write
/// into it on the main thread; the engine reads one `GameInput` per frame from `consume`.
final class InputState {
    // Touch values.
    var touchMove = SIMD2<Float>(0, 0)
    /// Accumulated look drag in screen points since the last frame.
    var touchLook = SIMD2<Float>(0, 0)

    // Gamepad values (written by ControllerInput).
    var padMove = SIMD2<Float>(0, 0)
    /// Right stick deflection, -1...1.
    var padLook = SIMD2<Float>(0, 0)
    private var padHeld: Set<PadButton> = []
    private var padEdges: [PadButton] = []
    private var padR2: Float = 0
    private var padL2: Float = 0
    private var padR2Down = false
    private var padL2Down = false

    // Touch buttons.
    private var held: Set<PadButton> = []
    private var pressedEdges: [PadButton] = []

    // MARK: Touch API

    func hold(_ b: PadButton) {
        if !held.contains(b) {
            held.insert(b)
            pressedEdges.append(b)
        }
    }

    func release(_ b: PadButton) {
        held.remove(b)
    }

    func releaseAllTouch() {
        for b in held { release(b) }
        touchMove = .zero
        touchLook = .zero
    }

    // MARK: Gamepad API

    func padButton(_ b: PadButton, down: Bool) {
        if down {
            if !padHeld.contains(b) {
                padHeld.insert(b)
                padEdges.append(b)
            }
        } else {
            padHeld.remove(b)
        }
    }

    func padTrigger(_ b: PadButton, value: Float) {
        let v = clamp(value, 0, 1)
        if b == .r2 {
            padR2 = v
            let down = v > 0.35
            if down && !padR2Down { padEdges.append(.r2); padHeld.insert(.r2) }
            if !down && padR2Down { padHeld.remove(.r2) }
            padR2Down = down
        } else {
            padL2 = v
            let down = v > 0.35
            if down && !padL2Down { padEdges.append(.l2); padHeld.insert(.l2) }
            if !down && padL2Down { padHeld.remove(.l2) }
            padL2Down = down
        }
    }

    /// No controller connected: clear the gamepad fields (touch input keeps working).
    func padIdle() {
        padMove = .zero
        padLook = .zero
        if padR2Down { padR2Down = false; padHeld.remove(.r2) }
        if padL2Down { padL2Down = false; padHeld.remove(.l2) }
        padHeld.removeAll()
        padR2 = 0
        padL2 = 0
    }

    // MARK: Frame input

    /// Builds the input for this frame and clears one-shot values (look delta, press edges).
    func consume(dt: Float, settings: ControlSettings) -> GameInput {
        var g = GameInput()
        let pm = padMove
        g.move = (pm.x * pm.x + pm.y * pm.y > 0.03) ? pm : touchMove
        // Stick look: convert deflection to look points (1 point = touchLookScale radians) so
        // GameSession applies the same sensitivity as the touch drag pad. Right stick right is
        // positive x and turns the view right. For look.y, positive looks down (the touch drag
        // direction); right stick up (positive y) looks up, so it maps to negative look.y.
        let pointsPerRadian = 1.0 / max(settings.touchLookScale, 0.0001)
        let stickX = padLook.x * settings.stickLookSpeed * dt * pointsPerRadian
        let stickY = padLook.y * settings.stickLookSpeed * dt * pointsPerRadian
        g.look = SIMD2<Float>(touchLook.x + stickX, touchLook.y - stickY)
        g.r2 = max(held.contains(.r2) ? 1 : 0, padR2)
        g.l2 = max(held.contains(.l2) ? 1 : 0, padL2)
        g.held = held.union(padHeld)
        g.pressed = Set(pressedEdges).union(padEdges)
        touchLook = .zero
        pressedEdges.removeAll()
        padEdges.removeAll()
        return g
    }
}

/// Persists the control settings in UserDefaults.
enum ControlSettingsStore {
    // v2: faster look defaults and the corrected look direction. Older v1 data is ignored so
    // existing installs pick up the corrected controls and new defaults.
    private static let key = "emberline.controlSettings.v2"
    private static let legacyKey = "emberline.controlSettings.v1"

    static func load() -> ControlSettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode(ControlSettings.self, from: data) else {
            return .defaults
        }
        return decoded.clamped()
    }

    static func save(_ settings: ControlSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: key)
            UserDefaults.standard.removeObject(forKey: legacyKey)
        }
    }
}

/// Small state model for the SwiftUI overlay. It updates a few times per second,
/// never every frame, so SwiftUI does not drive the render loop.
final class HudModel: ObservableObject {
    @Published var started = false
    @Published var paused = false
    @Published var fps = 0
    @Published var info = HudInfo()
    @Published var errorMessage: String?
    /// Neural graphics settings model (persisted) and live overlay snapshot.
    let neural = NeuralGraphicsModel()
    @Published var neuralOverlay = OverlaySnapshot()
    @Published var settings: ControlSettings {
        didSet {
            if settings != oldValue { ControlSettingsStore.save(settings) }
        }
    }

    init() {
        self.settings = ControlSettingsStore.load()
    }

    func resetSettings() {
        settings = .defaults
    }
}
