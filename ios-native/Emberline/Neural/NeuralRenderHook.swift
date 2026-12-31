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
            // Sub-pixel jitter for temporal accumulation (cancelled by the MetalFX scaler).
            let j = temporal.nextJitter(scaleX: 2.0 / Float(max(decision.internalWidth, 1)),
                                        scaleY: 2.0 / Float(max(decision.internalHeight, 1)))
            temporal.setJitter(j)
            p.jitter = j
        }
        p.useDetail = decision.useNeuralDetail
        p.detailAmount = decision.detailAmount
        p.useAO = decision.ambientOcclusion
        p.useFrameGen = decision.useFrameGen
        p.useNeuralSR = decision.useNeuralSR
        return p
    }

    // MARK: - Core ML super-resolution hooks

    func neuralSRCaptureTarget(contentWidth: Int, contentHeight: Int) -> MTLTexture? {
        superResolution.captureTarget(contentWidth: contentWidth, contentHeight: contentHeight)
    }

    func neuralSRSubmitCapture(commandBuffer: MTLCommandBuffer) {
        superResolution.submitCapture(commandBuffer: commandBuffer)
    }

    func neuralSRPresentTexture() -> MTLTexture? {
        superResolution.presentTexture()
    }

    func neuralSRContentRegion() -> SIMD4<Float> {
        superResolution.presentRegion()
    }

    /// Renderer hook: capture the finished frame for Core ML frame interpolation.
    func neuralCaptureFrame(commandBuffer: MTLCommandBuffer, texture: MTLTexture) {
        guard frameGen.activeBackend == .rife,
              let captureBuf = frameGen.acquireCaptureBuffer() else { return }

        // Buffers are created with IOSurface and Metal compatibility attributes, so capture
        // writes directly into the exact pixel buffer Core ML will read after completion.
        guard let dst = frameGen.makeCaptureTexture(for: captureBuf) else { return }

        superResolution.encode(commandBuffer: commandBuffer, input: texture, output: dst, amount: 0, sceneLuma: nil, lumaWidth: 0, lumaHeight: 0)

        let intensity = lastPresentedDecision?.frameGenIntensity ?? 50
        commandBuffer.addCompletedHandler { [weak self] _ in
            guard let self else { return }
            DispatchQueue.main.async {
                self.frameGen.recordRenderedFrame(pixelBuffer: captureBuf, intensity: intensity)
            }
        }
    }

    /// Renderer hook: the frame was committed. Record the real metrics.
    func neuralFramePresented(internalWidth: Int, internalHeight: Int, outputWidth: Int, outputHeight: Int, viewProjection: Mat4, useMetalFX: Bool, gpuSeconds: Double) {
        let now = CACurrentMediaTime()
        let cpuMs = monitor.beginFrame()
        monitor.recordCPU(ms: cpuMs)
        monitor.recordGPU(seconds: gpuSeconds)
        monitor.presentedTick(now)
        _ = viewProjection
        _ = useMetalFX
        guard let decision = lastPresentedDecision else { return }
        frameDidPresent(now: now, simFPS: lastSimFPS, internalSize: (internalWidth, internalHeight), outputSize: (outputWidth, outputHeight), decision: decision)
    }

    /// Called by GameEngine once per simulation step so the overlay shows the real sim rate.
    func noteSimulationFPS(_ fps: Double) { lastSimFPS = fps }
}
