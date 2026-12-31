import Foundation
import Metal
import MetalKit
import QuartzCore
import EmberCore
import EmberRender

/// Central coordinator of the on-device neural graphics pipeline.
///
/// The engine owns settings, capabilities, the model manager, temporal reconstruction,
/// super-resolution/detail enhancement, denoising, frame generation, performance metrics and
/// dynamic quality. The renderer asks it, once per frame, for the pipeline decision; after the
/// frame is encoded the engine records real metrics. Everything runs locally; no network.
final class NeuralRenderingEngine {
    let device: MTLDevice
    let settingsModel: NeuralGraphicsModel
    let monitor = NeuralPerformanceMonitor()
    let modelManager: NeuralModelManager
    let temporal: NeuralTemporalReconstruction
    let superResolution: NeuralSuperResolution
    let denoiser: NeuralDenoiser
    let motion: NeuralMotionEstimator
    let occlusion = NeuralOcclusionHandler()
    let quality = NeuralQualityController()
    let frameGen: NeuralFrameGeneration
    var capabilities = NeuralCapabilityReport()

    private var lastSettings: NeuralGraphicsSettings
    private var cachedDecision: NeuralFrameDecision?
    private var lastDecisionKey = ""
    private var configuredFrameGenRequest = ""
    /// Frame state shared with the renderer hooks (see NeuralRenderHook.swift).
    var lastPresentedDecision: NeuralFrameDecision?
    var lastSimFPS: Double = 60
    var maxDisplayFPS: Int = 120
    var frameGenConfiguring = false

    init(device: MTLDevice, settingsModel: NeuralGraphicsModel, modelDirectory: URL?) {
        self.device = device
        self.settingsModel = settingsModel
        self.lastSettings = settingsModel.settings
        self.modelManager = NeuralModelManager(modelDirectory: modelDirectory)
        self.temporal = NeuralTemporalReconstruction(device: device)
        let superRes = NeuralSuperResolution(device: device)
        superRes.configure(device: device, modelDirectory: modelDirectory)
        self.superResolution = superRes
        self.denoiser = NeuralDenoiser(device: device)
        self.motion = NeuralMotionEstimator(device: device)
        // Xcode compiles bundled .mlpackage files into .mlmodelc; accept both layouts.
        let rifeURLs = modelDirectory.map { dir in
            ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
                .filter { ($0.pathExtension == "mlpackage" || $0.pathExtension == "mlmodelc") && $0.lastPathComponent.hasPrefix("rife_") }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        } ?? []
        self.frameGen = NeuralFrameGeneration(device: device, modelURLs: rifeURLs)
        let cap = NeuralDeviceCapabilities.query(device: device, modelDirectory: modelDirectory)
        var withSR = cap
        withSR.srStatus = superRes.statusText
        self.capabilities = withSR
        settingsModel.capabilities = withSR
        superRes.onInference = { [weak self] ms in self?.monitor.recordNeural(ms: ms) }
        configureFrameGeneration()
    }

    func configureFrameGeneration() {
        scheduleFrameGenConfigure()
    }

    func scheduleFrameGenConfigure() {
        guard !frameGenConfiguring else { return }
        let s = settingsModel.settings
        let method = s.frameGeneration && s.frameGenIntensity > 0 ? s.frameGenMethod : .off
        let intensity = method == .off ? 0 : min(max(s.frameGenIntensity, 0), 100)
        let request = "\(method.rawValue):\(intensity)"
        guard request != configuredFrameGenRequest else { return }
        frameGenConfiguring = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let result = self.frameGen.configure(method: method, intensity: intensity)
            DispatchQueue.main.async {
                self.frameGenConfiguring = false
                self.configuredFrameGenRequest = request
                self.capabilities.videoToolboxInterpolation = result.backend == .videoToolbox
                self.capabilities.rifeStatus = result.statusText
                self.capabilities.rifeModelCount = self.frameGen.availableModelSizes.count
                self.settingsModel.capabilities = self.capabilities
                if self.requiresFrameGenReconfigure { self.scheduleFrameGenConfigure() }
            }
        }
    }

    var requiresFrameGenReconfigure: Bool {
        let s = settingsModel.settings
        let method = s.frameGeneration && s.frameGenIntensity > 0 ? s.frameGenMethod : .off
        let intensity = method == .off ? 0 : min(max(s.frameGenIntensity, 0), 100)
        return "\(method.rawValue):\(intensity)" != configuredFrameGenRequest
    }

    /// The pipeline decision for the next frame. Recomputed when settings change.
    func decision(requestedInternalSize: (Int, Int), outputSize: (Int, Int), now: CFTimeInterval) -> NeuralFrameDecision {
        let s = settingsModel.settings.clamped()
        if s.preset != lastSettings.preset || s.renderScale != lastSettings.renderScale || s.dynamicResolution != lastSettings.dynamicResolution {
            quality.reset(scale: s.renderScale)
        }
        lastSettings = s
        var d = NeuralFrameDecision()
        d.settings = s
        // Dynamic quality (measured inputs come from the last published metrics).
        let m = monitor.metrics
        let decided = quality.update(now: now, requested: s.renderScale, dynamic: s.dynamicResolution && s.automaticQuality,
                                     thermalAware: s.thermalAware, gpuMs: m.gpuMs, cpuMs: m.cpuMs, memoryMB: m.memoryMB,
                                     targetFPS: s.maxFPS, maxDisplayFPS: maxDisplayFPS)
        d.effectiveScale = decided.effectiveScale
        d.qualityReason = decided.reason
        let aspect = Float(max(requestedInternalSize.0, 1)) / Float(max(requestedInternalSize.1, 1))
        let baseW = Float(outputSize.0), baseH = Float(outputSize.1)
        // Effective internal size at the decided scale (rounded to even pixels).
        var w = Int((baseW * d.effectiveScale).rounded())
        var h = Int((baseH * d.effectiveScale).rounded())
        w = max(2, w & ~1); h = max(2, h & ~1)
        if aspect > 0 && w / h > 2 { w = h * 2 }
        d.internalWidth = w; d.internalHeight = h
        d.useTemporalUpscale = s.temporalUpscaling && s.upscaler != .off && d.effectiveScale < 0.999
        d.useMetalFX = d.useTemporalUpscale && s.upscaler == .metalFX && temporal.isMetalFXAvailable
        // Bundled Core ML super-resolution (PiperSR 2x). When selected and loaded, it owns the
        // internal size and upscales the frame itself; MetalFX and bilinear stay as fallback.
        d.useNeuralSR = s.upscaler == .neural && superResolution.isModelAvailable
        if d.useNeuralSR {
            let baseTier: Int
            switch s.preset {
            case .performance: baseTier = 0
            case .balanced: baseTier = 1
            case .quality, .maximum: baseTier = 2
            }
            let tier = superResolution.selectTier(baseTier: baseTier, autoAdjust: s.automaticQuality, budgetMs: 33.0)
            let shape = NeuralSuperResolution.modelShapes[min(max(tier, 0), NeuralSuperResolution.modelShapes.count - 1)]
            // Aspect-fit the drawable inside the fixed 16:9 model input; the capture pass
            // letterboxes the remaining bars in black.
            var cw = shape.w, ch = shape.h
            if aspect >= Float(shape.w) / Float(shape.h) {
                ch = max(2, (Int((Float(shape.w) / aspect).rounded()) & ~1))
            } else {
                cw = max(2, (Int((Float(shape.h) * aspect).rounded()) & ~1))
            }
            cw = min(cw, shape.w)
            ch = min(ch, shape.h)
            d.internalWidth = cw
            d.internalHeight = ch
            d.effectiveScale = Float(cw) / Float(max(outputSize.0, 1))
            d.qualityReason = "PiperSR 2× \(shape.w)×\(shape.h)"
            d.useTemporalUpscale = true
            d.useMetalFX = false
        }
        d.useNeuralDetail = s.neuralDetailEnhancement && s.neuralSuperResolution && superResolution.isAvailable
        d.useDenoise = s.neuralDenoising && denoiser.isAvailable
        d.denoiseStrength = s.preset == .performance ? 0.25 : (s.preset == .quality ? 0.5 : 0.35)
        d.detailAmount = s.preset == .performance ? 0.15 : (s.preset == .quality ? 0.35 : 0.25)
        // Only RIFE currently feeds generated pixel buffers into the renderer's
        // presentation queue. Keep the unimplemented VideoToolbox backend from
        // activating the capture path without ever producing frames.
        d.useFrameGen = s.frameGeneration && s.frameGenIntensity > 0 && frameGen.activeBackend == .rife
        d.frameGenIntensity = s.frameGenIntensity
        d.frameGenBackend = frameGen.activeBackend
        d.reflectionScale = s.reflectionQuality
        d.shadowQuality = s.shadowQuality
        d.ambientOcclusion = s.ambientOcclusion
        d.useRayTracing = s.rayTracing && device.supportsRaytracing
        d.adaptive = s.dynamicResolution && s.automaticQuality
        cachedDecision = d
        return d
    }

    /// Called after the main frame is committed and presented.
    func frameDidPresent(now: CFTimeInterval, simFPS: Double, internalSize: (Int, Int), outputSize: (Int, Int), decision: NeuralFrameDecision) {
        let upscalerLabel: String
        if decision.useNeuralSR && superResolution.isModelAvailable {
            upscalerLabel = "PiperSR 2× (Core ML)"
        } else if decision.useMetalFX {
            upscalerLabel = "MetalFX Temporal"
        } else {
            upscalerLabel = decision.effectiveScale < 0.999 ? "Bilinear (fallback)" : "Native"
        }
        let m = monitor.publish(now: now, simFPS: simFPS, generated: frameGen.generatedCount,
                                intensity: decision.frameGenIntensity,
                                internalSize: internalSize, outputSize: outputSize,
                                model: modelManager.activeModelName,
                                upscaler: upscalerLabel,
                                frameGen: decision.useFrameGen ? "\(decision.frameGenBackend.rawValue) (\(frameGen.statusText))" : "off",
                                active: decision.useFrameGen)
        if let m = m {
            settingsModel.capabilities.rifeStatus = frameGen.statusText
            settingsModel.capabilities.rifeModelCount = frameGen.availableModelSizes.count
            settingsModel.capabilities.metalFXStatus = temporal.statusText
            settingsModel.capabilities.srStatus = superResolution.statusText
            settingsModel.capabilities.rayTracingStatus = device.supportsRaytracing ? "Metal 3 hardware ray tracing" : "unsupported (SSR)"
            settingsModel.objectWillChange.send()
            _ = m
        }
    }

    // MARK: - Frame Generation Hooks

    var hasGeneratedFrameReady: Bool {
        frameGen.hasGeneratedFrame
    }

    func takeGeneratedFrame() -> CVPixelBuffer? {
        frameGen.takeGeneratedFrame()
    }

    func noteGeneratedFramePresented() {
        let now = CACurrentMediaTime()
        monitor.presentedTick(now)
    }

    func resetFrameGenerationHistory() {
        frameGen.resetHistory()
    }

    /// Real overlay snapshot for the SwiftUI overlay.
    var overlaySnapshot: OverlaySnapshot {
        let m = monitor.metrics
        let d = cachedDecision
        return OverlaySnapshot(
            renderFPS: m.renderFPS, presentedFPS: m.presentedFPS, simFPS: m.simulationFPS,
            generatedFrames: m.generatedFrames, frameGenPercent: m.frameGenPercent,
            gpuMs: m.gpuMs, cpuMs: m.cpuMs, neuralMs: m.neuralMs,
            internalW: m.internalWidth, internalH: m.internalHeight,
            outputW: m.outputWidth, outputH: m.outputHeight,
            model: m.neuralModel, upscaler: m.upscalerMethod, frameGenMethod: m.frameGenMethod,
            memoryMB: m.memoryMB, thermal: m.thermalState,
            qualityReason: d?.qualityReason ?? "—",
            effectiveScale: d?.effectiveScale ?? 0,
            frameGenActive: m.frameGenActive,
            denoise: d?.useDenoise ?? false,
            detail: d?.useNeuralDetail ?? false,
            rayTracing: d?.useRayTracing ?? false
        )
    }
}

struct NeuralFrameDecision {
    var settings = NeuralGraphicsSettings()
    var effectiveScale: Float = 1
    var qualityReason: String = ""
    var internalWidth: Int = 0
    var internalHeight: Int = 0
    var useTemporalUpscale = false
    var useMetalFX = false
    var useNeuralDetail = false
    var useNeuralSR = false
    var useDenoise = false
    var denoiseStrength: Float = 0.35
    var detailAmount: Float = 0.25
    var useFrameGen = false
    var frameGenIntensity = 0
    var frameGenBackend: NeuralFrameGeneration.Backend = .none
    var reflectionScale: Float = 0.7
    var shadowQuality: Float = 0.75
    var ambientOcclusion = true
    var useRayTracing = false
    var adaptive = true
}

struct OverlaySnapshot: Equatable {
    var renderFPS: Double = 0
    var presentedFPS: Double = 0
    var simFPS: Double = 60
    var generatedFrames: Int = 0
    var frameGenPercent: Int = 0
    var gpuMs: Double = 0
    var cpuMs: Double = 0
    var neuralMs: Double = 0
    var internalW: Int = 0
    var internalH: Int = 0
    var outputW: Int = 0
    var outputH: Int = 0
    var model: String = "—"
    var upscaler: String = "—"
    var frameGenMethod: String = "—"
    var memoryMB: Double = 0
    var thermal: String = "—"
    var qualityReason: String = "—"
    var effectiveScale: Float = 0
    var frameGenActive: Bool = false
    var denoise: Bool = false
    var detail: Bool = false
    var rayTracing: Bool = false
}
