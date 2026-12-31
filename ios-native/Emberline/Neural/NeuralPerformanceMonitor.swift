import Foundation
import QuartzCore
import Metal
import os

/// Real performance metrics. Every number here is measured locally:
/// - frame times from CACurrentMediaTime on the main thread (CPU) and from command-buffer
///   GPU timestamps (GPU),
/// - render FPS from frame deltas, presentation FPS from the display link callbacks,
/// - memory from the task's physical footprint (Darwin), thermal state from ProcessInfo.
final class NeuralPerformanceMonitor {
    struct Metrics {
        var renderFPS: Double = 0
        var presentedFPS: Double = 0
        var simulationFPS: Double = 60
        var generatedFrames: Int = 0
        var frameGenPercent: Int = 0
        var cpuMs: Double = 0
        var gpuMs: Double = 0
        var neuralMs: Double = 0
        var internalWidth: Int = 0
        var internalHeight: Int = 0
        var outputWidth: Int = 0
        var outputHeight: Int = 0
        var memoryMB: Double = 0
        var thermalState: String = "nominal"
        var neuralModel: String = "—"
        var upscalerMethod: String = "—"
        var frameGenMethod: String = "—"
        var frameGenActive: Bool = false
    }

    private(set) var metrics = Metrics()
    private var lastFrameTime: CFTimeInterval = 0
    private var renderFrameAccum: Double = 0
    private var renderFrames = 0
    private var presentFrameAccum: Double = 0
    private var presentFrames = 0
    private var cpuAccum: Double = 0
    private var cpuFrames = 0
    private var gpuAccum: Double = 0
    private var gpuFrames = 0
    private var neuralAccum: Double = 0
    private var neuralFrames = 0
    private var lastPublish: CFTimeInterval = 0
    private var lastGPUStart: CFTimeInterval?

    private let lock = NSLock()

    /// Call once per rendered frame (main thread). Returns CPU time of the previous frame's encode.
    func beginFrame() -> Double {
        let now = CACurrentMediaTime()
        var cpu = 0.0
        if lastFrameTime > 0 {
            let dt = now - lastFrameTime
            renderFrameAccum += dt
            renderFrames += 1
            if let s = lastGPUStart { cpu = (now - s) * 1000.0 }
        }
        lastFrameTime = now
        lastGPUStart = now
        return max(cpu, 0)
    }

    /// GPU time from command buffer timestamps (seconds), or nil when unavailable.
    func recordGPU(seconds: Double?) {
        guard let s = seconds, s.isFinite, s >= 0, s < 5 else { return }
        lock.lock(); gpuAccum += s * 1000.0; gpuFrames += 1; lock.unlock()
    }

    func recordCPU(ms: Double) { if ms.isFinite && ms >= 0 && ms < 500 { cpuAccum += ms; cpuFrames += 1 } }
    func recordNeural(ms: Double) { if ms.isFinite && ms >= 0 && ms < 2000 { neuralAccum += ms; neuralFrames += 1 } }
    func recordPresentedFrame() { presentFrames += 1 }

    /// Publishes a snapshot at most every 0.25 s.
    func publish(now: CFTimeInterval, simFPS: Double, generated: Int, intensity: Int, internalSize: (Int, Int), outputSize: (Int, Int), model: String, upscaler: String, frameGen: String, active: Bool) -> Metrics? {
        if now - lastPublish < 0.25 { return nil }
        lastPublish = now
        if renderFrameAccum > 0 { metrics.renderFPS = Double(renderFrames) / renderFrameAccum }
        renderFrameAccum = 0; renderFrames = 0
        if let s = lastGPUStart { _ = s }
        if gpuFrames > 0 { metrics.gpuMs = gpuAccum / Double(gpuFrames) }
        gpuAccum = 0; gpuFrames = 0
        if cpuFrames > 0 { metrics.cpuMs = cpuAccum / Double(cpuFrames) }
        cpuAccum = 0; cpuFrames = 0
        if neuralFrames > 0 { metrics.neuralMs = neuralAccum / Double(neuralFrames) }
        neuralAccum = 0; neuralFrames = 0
        metrics.simulationFPS = simFPS
        metrics.generatedFrames = generated
        metrics.frameGenPercent = intensity
        metrics.internalWidth = internalSize.0; metrics.internalHeight = internalSize.1
        metrics.outputWidth = outputSize.0; metrics.outputHeight = outputSize.1
        metrics.neuralModel = model
        metrics.upscalerMethod = upscaler
        metrics.frameGenMethod = frameGen
        metrics.frameGenActive = active
        metrics.memoryMB = NeuralPerformanceMonitor.physicalFootprintMB()
        metrics.thermalState = NeuralPerformanceMonitor.thermalText(ProcessInfo.processInfo.thermalState)
        return metrics
    }

    func recordPresentedFrameIfNeeded(now: CFTimeInterval) -> Double? {
        _ = now
        return nil
    }

    /// Presentation FPS, computed from display-link timestamps supplied by the canvas.
    private var lastPresentTime: CFTimeInterval = 0
    func presentedTick(_ t: CFTimeInterval) {
        if lastPresentTime > 0 {
            presentFrameAccum += (t - lastPresentTime)
            if presentFrameAccum >= 0.5 {
                metrics.presentedFPS = Double(presentFrames) / presentFrameAccum
                presentFrameAccum = 0; presentFrames = 0
            }
        }
        lastPresentTime = t
        presentFrames += 1
    }

    static func physicalFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return Double(info.phys_footprint) / 1_048_576.0
    }

    static func thermalText(_ s: ProcessInfo.ThermalState) -> String {
        switch s {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }
}
