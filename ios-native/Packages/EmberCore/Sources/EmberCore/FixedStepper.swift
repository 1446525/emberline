// Fixed-step simulation clock: the simulation steps at a constant 60 Hz no matter
// what frame rate the display runs at (60 or 120 Hz on ProMotion screens).
import Foundation

public struct FixedStepper {
    public let step: Float
    public private(set) var accumulator: Float = 0
    public let maxTicksPerFrame: Int

    public init(step: Float = 1.0 / 60.0, maxTicksPerFrame: Int = 8) {
        self.step = step
        self.maxTicksPerFrame = maxTicksPerFrame
    }

    public mutating func reset() {
        accumulator = 0
    }

    /// Adds `deltaTime` (clamped to `maxDelta`) and calls `body` once per fixed step.
    /// Returns the number of steps run.
    @discardableResult
    public mutating func advance(deltaTime: Float, maxDelta: Float = 0.1, _ body: (Float) -> Void) -> Int {
        accumulator += clamp(deltaTime, 0, maxDelta)
        var ticks = 0
        while accumulator >= step && ticks < maxTicksPerFrame {
            body(step)
            accumulator -= step
            ticks += 1
        }
        if ticks == maxTicksPerFrame {
            accumulator = 0
        }
        return ticks
    }
}
