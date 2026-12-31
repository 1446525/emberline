import Foundation
import QuartzCore
import UIKit

/// Dynamic quality management from measured frame times, thermal state and memory pressure.
/// All decisions are observable: the effective internal scale and the reason are published to
/// the performance overlay and the settings report.
final class NeuralQualityController {
    struct Decision {
        var effectiveScale: Float
        var reason: String
        var reduced: Bool
    }

    private var smoothedGPU: Double = 0
    private var smoothedCPU: Double = 0
    private var lastChange: CFTimeInterval = 0
    private(set) var currentScale: Float = 0.75
    private(set) var reason: String = "initial"
    private var cooldown: CFTimeInterval = 1.2

    /// Returns the internal render scale for this frame given the user's requested scale.
    func update(now: CFTimeInterval, requested: Float, dynamic: Bool, thermalAware: Bool, gpuMs: Double, cpuMs: Double, memoryMB: Double, targetFPS: Int = 60, maxDisplayFPS: Int = 60) -> Decision {
        let g = gpuMs > 0 ? gpuMs : 0
        smoothedGPU = smoothedGPU == 0 ? g : smoothedGPU * 0.9 + g * 0.1
        smoothedCPU = smoothedCPU == 0 ? cpuMs : smoothedCPU * 0.9 + cpuMs * 0.1
        var target = requested
        var why = "user setting"
        // Cap the budget reference to the display's hardware refresh so high/uncapped maxFPS (up to 10000)
        // does not shrink internal resolution to 50% trying to hit a sub-millisecond budget.
        let budgetFPS = max(30, min(targetFPS, max(60, maxDisplayFPS)))
        let budget = (1000.0 / Double(budgetFPS)) * 1.014
        let thermal = ProcessInfo.processInfo.thermalState
        if thermalAware && (thermal == .serious || thermal == .critical) {
            target = min(target, thermal == .critical ? 0.55 : 0.65)
            why = thermal == .critical ? "thermal critical: scale capped" : "thermal serious: scale capped"
        }
        if memoryMB > 0 {
            let footprintLimit = physicalFraction(memoryMB)
            if footprintLimit {
                target = min(target, 0.6)
                why = "memory pressure: scale capped"
            }
        }
        if dynamic && !(thermalAware && (thermal == .serious || thermal == .critical)) {
            if smoothedGPU > budget * 1.08 || smoothedCPU > budget * 1.15 {
                target = max(0.5, target - 0.05)
                why = String(format: "GPU %.1f ms / CPU %.1f ms over budget", smoothedGPU, smoothedCPU)
            } else if smoothedGPU > 0 && smoothedGPU < budget * 0.78 && smoothedCPU < budget * 0.85 {
                target = min(requested, target + 0.025)
                why = String(format: "headroom (GPU %.1f ms)", smoothedGPU)
            }
        }
        if now - lastChange > 0.25 && target != currentScale {
            lastChange = now
            currentScale = target
            reason = why
        }
        currentScale = min(max(currentScale, 0.5), 1.0)
        return Decision(effectiveScale: currentScale, reason: reason, reduced: currentScale < requested - 0.001)
    }

    private func physicalFraction(_ mb: Double) -> Bool {
        let total = Double(ProcessInfo.processInfo.physicalMemory) / 1_048_576.0
        return total > 0 && mb > total * 0.72
    }

    func reset(scale: Float) { currentScale = scale; reason = "reset" }
}
