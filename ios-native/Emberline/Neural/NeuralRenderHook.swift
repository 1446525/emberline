import Foundation
import Metal
import QuartzCore
import CoreVideo
import EmberCore
import EmberRender

/// Connects the renderer's per-frame hooks to the NeuralRenderingEngine: the engine decides the
/// internal resolution, temporal upscaling, detail, AO and jitter for the frame; the renderer
/// reports the real sizes and GPU time after the frame is committed.
extension NeuralRenderingEngine: NeuralRenderHooks {
    /// Renderer hook: parameters for the frame that is about to be encoded.
    func neuralParams(drawableWidth: Int, drawableHeight: Int) -> NeuralRenderParams {
        let now = CACurrentMediaTime()
        // Lazily (re)configure frame generation on the main thread when the user changes it.
        if requiresFrameGenReconfigure && !frameGenConfiguring {
            scheduleFrameGenConfigure()
        }
        let decision = decision(requestedInternalSize: (drawableWidth, drawableHeight),
                                outputSize: (drawableWidth, drawableHeight), now: now)
        lastPresentedDecision = decision
        var p = NeuralRenderParams()
        if decision.useTemporalUpscale {
            p.internalWidth = decision.internalWidth
            p.internalHeight = decision.internalHeight
            p.useTemporalScale = true
            p.useMetalFX = decision.useMetalFX
            // Sub-pixel jitter for temporal accumulation (cancelled by the MetalFX scaler).
            let j = temporal.nextJitter(scaleX: 2.0 / Float(max(decision.internalWidth, 1)),
                                        scaleY: 2.0 / Float(max(decision.internalHeight, 1)))
            temporal.setJitter(j)
            p.jitter = j
        }
        p.useDetail = decision.useNeuralDetail
        p.detailAmount = decision.detailAmount
        p.useAO = decision.ambientOcclusion
        p.reflectionScale = decision.reflectionScale
        p.shadowQuality = decision.shadowQuality
        p.useRayTracing = decision.useRayTracing
        if decision.useFrameGen {
            switch decision.frameGenBackend {
            case .rife where frameGen.rifeW > 0 && frameGen.rifeH > 0:
                p.frameGen = .rife(modelWidth: frameGen.rifeW, modelHeight: frameGen.rifeH)
            case .none:
                p.frameGen = .off
            default:
                // VideoToolbox interpolation is not wired into the Metal path; the GPU warp runs instead.
                p.frameGen = .motionWarp
            }
        }
        return p
    }

    /// Renderer hook: intensity cadence for frame generation.
    func frameGenShouldGenerate() -> Bool {
        frameGen.shouldGenerate(intensity: lastPresentedDecision?.frameGenIntensity ?? 0)
    }

    /// Renderer hook: run RIFE on a pair of rendered frames (model-sized BGRA buffers).
    func frameGenSubmit(previous: CVPixelBufferRef, current: CVPixelBufferRef, tag: Int) {
        frameGen.submit(previous: previous, current: current, intensity: lastPresentedDecision?.frameGenIntensity ?? 0, tag: tag)
    }

    /// Renderer hook: the RIFE result for `tag`, if it is ready.
    func frameGenTakeGenerated(tag: Int) -> CVPixelBufferRef? {
        frameGen.takeGeneratedFrame(tag: tag)
    }

    /// Renderer hook: a generated frame reached the display.
    func frameGenDidPresentGenerated(rife: Bool) {
        frameGen.notePresentedGenerated()
    }

    /// Renderer hook: the frame was committed. Record the real metrics.
    func neuralFramePresented(internalWidth: Int, internalHeight: Int, outputWidth: Int, outputHeight: Int, viewProjection: Mat4, useMetalFX: Bool, gpuSeconds: Double) {
        let now = CACurrentMediaTime()
        let cpuMs = monitor.beginFrame()
        monitor.recordCPU(ms: cpuMs)
        monitor.recordGPU(seconds: gpuSeconds)
        _ = viewProjection
        _ = useMetalFX
        guard let decision = lastPresentedDecision else { return }
        frameDidPresent(now: now, simFPS: lastSimFPS, internalSize: (internalWidth, internalHeight), outputSize: (outputWidth, outputHeight), decision: decision)
    }

    /// Called by GameEngine once per simulation step so the overlay shows the real sim rate.
    func noteSimulationFPS(_ fps: Double) { lastSimFPS = fps }
}
