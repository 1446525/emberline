import Foundation
import Metal
import MetalKit
import QuartzCore
import CoreVideo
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
    let framePresentation: NeuralFramePresentation
    var capabilities = NeuralCapabilityReport()

    private var lastSettings: NeuralGraphicsSettings
    private var cachedDecision: NeuralFrameDecision?
    private var lastDecisionKey = ""
    private var configuredFrameGenRequest = ""
    /// Frame state shared with the renderer hooks (see NeuralRenderHook.swift).
    var lastPresentedDecision: NeuralFrameDecision?
    var lastSimFPS: Double = 60
    var frameGenConfiguring = false
    /// Last two captured rendered frames (at RIFE model resolution), used to submit adjacent pairs.
    var recentCaptures: [CVPixelBuffer] = []
    var lastCaptureTime: CFTimeInterval = 0
    /// Frame-generation pipeline (see NeuralFramePresentation.swift): rendered frames wait here in
    /// order (max 2), each with the token of the interpolated frame that should be shown before it.
    /// The GPU keeps rendering the next frame into the other output slot while the queue drains.
    var frameQueue: [NeuralDeferredFrame] = []
    /// Token requested by the render just encoded (0 = no interpolated frame for it).
    var lastRenderToken = 0
    /// Tokens whose pair could not be submitted (first frame, RIFE busy): show the real frame.
    var failedTokens: Set<Int> = []
    /// Monotonic id of the off-screen render currently being encoded.
    var nextDeferredRenderID = 0
    var lastDeferredRenderID = 0
    var nextGenerationToken = 0
    var lastDisplayTick: CFTimeInterval = 0
    var displayInterval: CFTimeInterval = 1.0 / 60.0

    init(device: MTLDevice, settingsModel: NeuralGraphicsModel, modelDirectory: URL?) {
        self.device = device
        self.settingsModel = settingsModel
        self.lastSettings = settingsModel.settings
        self.modelManager = NeuralModelManager(modelDirectory: modelDirectory)
        self.temporal = NeuralTemporalReconstruction(device: device)
        self.superResolution = NeuralSuperResolution(device: device)
        self.superResolution.configure(device: device, modelDirectory: modelDirectory)
        self.denoiser = NeuralDenoiser(device: device)
        self.motion = NeuralMotionEstimator(device: device)
        // Xcode compiles bundled .mlpackage files into .mlmodelc; accept both layouts.
        let rifeURLs = modelDirectory.map { dir in
            ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
                .filter { ($0.pathExtension == "mlpackage" || $0.pathExtension == "mlmodelc") && $0.lastPathComponent.hasPrefix("rife_") }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        } ?? []
        self.frameGen = NeuralFrameGeneration(device: device, modelURLs: rifeURLs)
        self.framePresentation = NeuralFramePresentation(device: device)
        let cap = NeuralDeviceCapabilities.query(device: device, modelDirectory: modelDirectory)
        self.capabilities = cap
        settingsModel.capabilities = cap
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
        let quality: NeuralGraphicsQuality = method == .off ? .off : s.frameGenQuality
        let request = "\(method.rawValue):\(intensity):\(quality.rawValue)"
        guard request != configuredFrameGenRequest else { return }
        frameGenConfiguring = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let result = self.frameGen.configure(method: method, intensity: intensity, quality: quality)
            DispatchQueue.main.async {
                self.frameGenConfiguring = false
                self.configuredFrameGenRequest = request
                self.recentCaptures.removeAll()
                self.frameQueue.removeAll()
                self.lastRenderToken = 0
                self.failedTokens.removeAll()
                self.nextDeferredRenderID = 0
                self.lastDeferredRenderID = 0
                self.frameGen.discardGeneratedFrame()
                self.framePresentation.discardPendingGeneration()
                self.framePresentation.resetGenerationState()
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
        let quality: NeuralGraphicsQuality = method == .off ? .off : s.frameGenQuality
        return "\(method.rawValue):\(intensity):\(quality.rawValue)" != configuredFrameGenRequest
    }

    /// Internal render target: 720p (720 lines at the output aspect ratio), upscaled into the
    /// 1080p-capped drawable (`MetalCanvasView`).
    static let internalRenderHeight = 720

    /// The pipeline decision for the next frame. Recomputed when settings change.
    func decision(requestedInternalSize: (Int, Int), outputSize: (Int, Int), now: CFTimeInterval) -> NeuralFrameDecision {
        let s = settingsModel.settings.clamped()
        var d = NeuralFrameDecision()
        d.settings = s
        let outW = max(outputSize.0, 1), outH = max(outputSize.1, 1)
        let aspect = Float(max(requestedInternalSize.0, 1)) / Float(max(requestedInternalSize.1, 1))
        // Internal render target: 720p, never larger than the 1080p-capped output. Everything
        // smaller than the output is upscaled into it (MetalFX temporal or resample fallback).
        let maxInternalHeight = min(Float(outH), Float(NeuralRenderingEngine.internalRenderHeight))
        let maxScale = maxInternalHeight / Float(outH)
        let requestedScale = min(s.renderScale, maxScale)
        // Dynamic quality (measured inputs come from the last published metrics).
        let m = monitor.metrics
        let decided = quality.update(now: now, requested: requestedScale, dynamic: s.dynamicResolution && s.automaticQuality,
                                     thermalAware: s.thermalAware, gpuMs: m.gpuMs, cpuMs: m.cpuMs, memoryMB: m.memoryMB)
        d.effectiveScale = min(decided.effectiveScale, maxScale)
        d.qualityReason = decided.reason
        func roundedEven(_ value: Float) -> Int { max(2, Int((value / 2).rounded()) * 2) }
        // Effective internal size at the decided scale (rounded to even pixels), capped at 720p.
        var h = roundedEven(Float(outH) * d.effectiveScale)
        var w = roundedEven(Float(h) * aspect)
        if aspect > 0 && w / h > 2 { w = h * 2 }
        let capH = roundedEven(maxInternalHeight)
        if h > capH {
            h = capH
            w = roundedEven(Float(capH) * aspect)
        }
        w = min(w, max(2, outW & ~1))
        h = min(h, max(2, outH & ~1))
        d.internalWidth = w; d.internalHeight = h
        var upscaling = w < outW || h < outH
        d.useTemporalUpscale = upscaling
        // Bundled Core ML super-resolution (PiperSR 2x). When selected and loaded it owns the
        // internal size (its fixed 16:9 model input) and upscales the frame itself; MetalFX
        // stays as the fallback while the model loads, while it is paused for being slow, or
        // when the model is missing.
        let wantsSR = s.upscaler == .neural && s.temporalUpscaling
        if wantsSR && superResolution.isModelLoaded {
            let ceiling: Int
            switch s.preset {
            case .performance: ceiling = 0
            case .balanced: ceiling = 1
            case .quality, .maximum: ceiling = 2
            }
            // Called every frame so measured inference time can raise/lower the tier and a
            // paused model can resume after its cool-down.
            _ = superResolution.selectTier(ceiling: ceiling)
        }
        d.useNeuralSR = wantsSR && superResolution.isModelAvailable
        if d.useNeuralSR {
            let shape = superResolution.currentShape
            d.internalWidth = shape.w
            d.internalHeight = shape.h
            d.effectiveScale = Float(shape.w) / Float(max(outW, 1))
            d.qualityReason = "PiperSR 2× \(shape.w)×\(shape.h)"
            d.useTemporalUpscale = true
            upscaling = true
        }
        d.useMetalFX = s.temporalUpscaling && (s.upscaler == .metalFX || (wantsSR && !d.useNeuralSR)) && temporal.isMetalFXAvailable && upscaling
        d.useNeuralDetail = s.neuralDetailEnhancement && s.neuralSuperResolution && superResolution.isAvailable && !d.useNeuralSR
        d.useDenoise = s.neuralDenoising && denoiser.isAvailable
        d.denoiseStrength = s.preset == .performance ? 0.25 : (s.preset == .quality ? 0.5 : 0.35)
        d.detailAmount = s.preset == .performance ? 0.15 : (s.preset == .quality ? 0.35 : 0.25)
        // Frame generation needs the renderer's internal-resolution colour/depth/motion at the
        // drawable aspect; the super-resolution model owns the frame while it is active.
        d.useFrameGen = s.frameGeneration && s.frameGenIntensity > 0 && frameGen.activeBackend != .none && !d.useNeuralSR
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
        let m = monitor.publish(now: now, simFPS: simFPS, generated: frameGen.displayedCount,
                                intensity: decision.frameGenIntensity,
                                internalSize: internalSize, outputSize: outputSize,
                                model: modelManager.activeModelName,
                                upscaler: decision.useNeuralSR ? superResolution.statusText : (decision.useMetalFX ? temporal.metalFXModelName : (decision.effectiveScale < 0.999 ? "Bilinear (fallback)" : "Native")),
                                frameGen: decision.useFrameGen ? frameGen.statusText : "off",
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

/// A rendered frame waiting to be presented, plus the token of the interpolated frame that
/// should be shown just before it.
struct NeuralDeferredFrame {
    var texture: MTLTexture
    var token: Int
    var interpShown: Bool
    var ready: Bool
    var readyAt: CFTimeInterval
    var renderID: Int
    var queuedAt: CFTimeInterval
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
