import Foundation
import Combine

/// Live touch state written by the SwiftUI controls and read by the engine.
final class TouchInput {
    /// x = right, y = forward, each in -1...1.
    var move = SIMD2<Float>(0, 0)
    /// Accumulated look drag in screen points since the last frame.
    var lookDelta = SIMD2<Float>(0, 0)
    var sprintHeld = false
    var jumpQueued = false
}

/// Small state model for the SwiftUI overlay. It updates a few times per second,
/// never every frame, so SwiftUI does not drive the render loop.
final class HudModel: ObservableObject {
    @Published var started = false
    @Published var paused = false
    @Published var fps = 0
    @Published var location = "Port Caligo"
    @Published var errorMessage: String?
}
