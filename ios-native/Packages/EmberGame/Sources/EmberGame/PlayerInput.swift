// Frame input for the on-foot player controller. Higher layers (GameInput / GameSession)
// fill this from the touch UI or a controller; the controller never reads UIKit or SwiftUI.
import Foundation
import EmberCore

public struct PlayerInput: Equatable {
    /// x = strafe right, y = forward. The length is clamped to 1.
    public var move: SIMD2<Float>
    /// True only on the simulation step where the jump control was pressed.
    public var jump: Bool
    public var sprint: Bool
    /// True only on the step where the dodge button was pressed.
    public var dodge: Bool
    /// Hold to aim (slower movement, closer over-the-shoulder camera).
    public var aiming: Bool

    public init(move: SIMD2<Float> = .zero, jump: Bool = false, sprint: Bool = false, dodge: Bool = false, aiming: Bool = false) {
        self.move = move
        self.jump = jump
        self.sprint = sprint
        self.dodge = dodge
        self.aiming = aiming
    }
}

/// Buttons of the PS5 (DualSense) scheme. Touch controls and real controllers both map onto these.
public enum PadButton: String, CaseIterable, Hashable {
    case cross, circle, square, triangle
    case l1, r1, l2, r2, l3, r3
    case dpadUp, dpadDown, dpadLeft, dpadRight
    case options, touchpad

    /// On-screen face glyph used by the touch overlay.
    public var glyph: String {
        switch self {
        case .cross: return "✕"
        case .circle: return "○"
        case .square: return "□"
        case .triangle: return "△"
        case .l1: return "L1"
        case .r1: return "R1"
        case .l2: return "L2"
        case .r2: return "R2"
        case .l3: return "L3"
        case .r3: return "R3"
        case .dpadUp: return "▲"
        case .dpadDown: return "▼"
        case .dpadLeft: return "◀"
        case .dpadRight: return "▶"
        case .options: return "OPTIONS"
        case .touchpad: return "PAD"
        }
    }
}

/// One simulation step of input, already normalised by the pad layer.
public struct GameInput: Equatable {
    /// Left stick: x = right, y = forward (length <= 1). Also steering while driving.
    public var move: SIMD2<Float> = .zero
    /// Look delta in "points" (touch drag points, or stick deflection * points-per-second * dt).
    public var look: SIMD2<Float> = .zero
    /// R2 analog 0...1: fire on foot, throttle in a vehicle.
    public var r2: Float = 0
    /// L2 analog 0...1: aim on foot, brake / reverse in a vehicle.
    public var l2: Float = 0
    /// Buttons held during this step.
    public var held: Set<PadButton> = []
    /// Buttons that went down since the previous step.
    public var pressed: Set<PadButton> = []

    public init() {}

    public func isHeld(_ b: PadButton) -> Bool { held.contains(b) }
    public func wasPressed(_ b: PadButton) -> Bool { pressed.contains(b) }
}

/// Sensitivity and control options. Stored by the app (UserDefaults) and applied by GameSession.
public struct ControlSettings: Equatable, Codable {
    /// Look speed multiplier for touch drag and controller right stick (0.3 ... 3.0).
    public var lookSensitivity: Float = 1.0
    /// Extra look multiplier while aiming (0.2 ... 2.0).
    public var aimSensitivity: Float = 0.65
    /// Steering multiplier for vehicles (0.4 ... 2.0).
    public var steerSensitivity: Float = 1.0
    /// Flip vertical look.
    public var invertY: Bool = false
    /// Keep the on-foot camera centred behind the car while driving.
    public var autoRecenterCamera: Bool = true
    /// Haptic feedback on supported controllers / devices.
    public var vibration: Bool = true
    /// Touch drag base speed in radians per point (0.002 ... 0.02). 0.006 = a 300-point
    /// swipe turns the view about 103 degrees.
    public var touchLookScale: Float = 0.0060
    /// Right stick base speed in radians per second at full deflection (0.8 ... 8.0).
    public var stickLookSpeed: Float = 4.2
    /// Render the scene at half of a 4K-class output (3840 x 2160 max) and upscale it with
    /// MetalFX (a GPU sharpening pass is used when MetalFX is not available).
    public var aiUpscale4K: Bool = true
    /// Generate interpolated in-between frames between real frames.
    public var frameGeneration: Bool = false
    /// Output frames per real frame while frame generation is on (2 ... 4).
    public var frameGenRate: Int = 2

    public init() {}

    public static let defaults = ControlSettings()

    public func clamped() -> ControlSettings {
        var c = self
        c.lookSensitivity = clamp(lookSensitivity, 0.3, 3.0)
        c.aimSensitivity = clamp(aimSensitivity, 0.2, 2.0)
        c.steerSensitivity = clamp(steerSensitivity, 0.4, 2.0)
        c.touchLookScale = clamp(touchLookScale, 0.002, 0.02)
        c.stickLookSpeed = clamp(stickLookSpeed, 0.8, 8.0)
        c.frameGenRate = min(max(frameGenRate, 2), 4)
        return c
    }

    /// Base look speed for a right-stick deflection over `dt` seconds, in points.
    public func stickLookPoints(x: Float, dt: Float) -> Float {
        // 1 point = touchLookScale radians, so points = radians / touchLookScale.
        let radians = x * stickLookSpeed * dt
        return radians / max(touchLookScale, 0.0001)
    }
}
