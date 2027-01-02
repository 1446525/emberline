import Foundation
import Metal
import QuartzCore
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
            // Sub-pixel jitter in input pixels (Halton, -0.5...0.5), used by MetalFX only. The
            // renderer converts it to the projection offset and the MetalFX jitterOffset using
            // Apple's convention. The Core ML super-resolution path does not jitter.
            if decision.useMetalFX {
                let j = temporal.nextJitter()
                temporal.setJitter(j)
                p.jitter = j
            }
        }
        p.useDetail = decision.useNeuralDetail
        p.detailAmount = decision.detailAmount
        p.useAO = decision.ambientOcclusion
        p.useFrameGen = decision.useFrameGen
        p.useNeuralSR = decision.useNeuralSR
        return p
    }

    // MARK: - Core ML super-resolution hooks

    func neuralSRCaptureTarget() -> MTLTexture? {
        superResolution.captureTarget()
    }

    func neuralSRSubmitCapture(commandBuffer: MTLCommandBuffer) {
        superResolution.submitCapture(commandBuffer: commandBuffer)
    }

    func neuralSRPresentTexture() -> MTLTexture? {
        superResolution.presentTexture()
    }

    func neuralSRPresented(commandBuffer: MTLCommandBuffer) {
        superResolution.presented(commandBuffer: commandBuffer)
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
