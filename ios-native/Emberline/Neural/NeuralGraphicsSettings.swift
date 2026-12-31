import Foundation
import Combine

// Persisted graphcs settings for the on-device neural pipeline. Everything here drives
// real behaviour in the renderer; nothing is display-only.

enum GraphicsPreset: String, Codable, CaseIterable, Identifiable {
    case performance, balanced, quality, maximum
    var id: String { rawValue }
    var title: String {
        switch self {
        case .performance: return "Performance"
        case .balanced: return "Balanced"
        case .quality: return "Quality"
        case .maximum: return "Maximum Quality"
        }
    }
}

enum NeuralGraphicsQuality: String, Codable, CaseIterable, Identifiable {
    case off, fast, balanced, quality
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

enum FrameGenMethod: String, Codable, CaseIterable, Identifiable {
    case off, auto, videoToolbox, rife
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: return "Off"
        case .auto: return "Auto (best available)"
        case .videoToolbox: return "VideoToolbox low-latency"
        case .rife: return "RIFE 4.25 Lite (Core ML)"
        }
    }
}

enum UpscalerChoice: String, Codable, CaseIterable, Identifiable {
    case off, metalFX, neural
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: return "Off (native resolution)"
        case .metalFX: return "MetalFX Temporal"
        case .neural: return "PiperSR 2× (AI, Core ML)"
        }
    }
}

struct NeuralGraphicsSettings: Codable, Equatable {
    // Rendering quality
    var preset: GraphicsPreset = .balanced
    /// Internal render scale relative to the drawable (0.5 ... 1.0). Layout: width x height in landscape.
    var renderScale: Float = 0.75
    var dynamicResolution: Bool = true
    var temporalUpscaling: Bool = true
    var upscaler: UpscalerChoice = .neural
    var neuralSuperResolution: Bool = true
    var neuralDetailEnhancement: Bool = true
    var neuralDenoising: Bool = true
    var rayTracing: Bool = true
    var reflectionQuality: Float = 0.7
    var shadowQuality: Float = 0.75
    var ambientOcclusion: Bool = true

    // Frame generation
    var frameGeneration: Bool = false
    /// 0...100 %. Drives the scheduling policy, never an API parameter.
    var frameGenIntensity: Int = 50
    var frameGenMethod: FrameGenMethod = .auto
    var frameGenQuality: NeuralGraphicsQuality = .fast
    var motionAwareInterpolation: Bool = true
    var artifactCorrection: Bool = true

    // Performance
    var maxFPS: Int = 10000
    var performanceOverlay: Bool = false
    var automaticQuality: Bool = true
    var thermalAware: Bool = true
    /// Persisted settings layout. Version 2 moves existing installs to the bundled Core ML
    /// super-resolution upscaler once.
    var settingsRevision: Int = 2

    static let minFPS = 30
    static let maxAllowedFPS = 10000
    static let defaults = NeuralGraphicsSettings()

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = NeuralGraphicsSettings.defaults
        preset = try c.decodeIfPresent(GraphicsPreset.self, forKey: .preset) ?? d.preset
        renderScale = try c.decodeIfPresent(Float.self, forKey: .renderScale) ?? d.renderScale
        dynamicResolution = try c.decodeIfPresent(Bool.self, forKey: .dynamicResolution) ?? d.dynamicResolution
        temporalUpscaling = try c.decodeIfPresent(Bool.self, forKey: .temporalUpscaling) ?? d.temporalUpscaling
        upscaler = try c.decodeIfPresent(UpscalerChoice.self, forKey: .upscaler) ?? d.upscaler
        neuralSuperResolution = try c.decodeIfPresent(Bool.self, forKey: .neuralSuperResolution) ?? d.neuralSuperResolution
        neuralDetailEnhancement = try c.decodeIfPresent(Bool.self, forKey: .neuralDetailEnhancement) ?? d.neuralDetailEnhancement
        neuralDenoising = try c.decodeIfPresent(Bool.self, forKey: .neuralDenoising) ?? d.neuralDenoising
        rayTracing = try c.decodeIfPresent(Bool.self, forKey: .rayTracing) ?? d.rayTracing
        reflectionQuality = try c.decodeIfPresent(Float.self, forKey: .reflectionQuality) ?? d.reflectionQuality
        shadowQuality = try c.decodeIfPresent(Float.self, forKey: .shadowQuality) ?? d.shadowQuality
        ambientOcclusion = try c.decodeIfPresent(Bool.self, forKey: .ambientOcclusion) ?? d.ambientOcclusion
        frameGeneration = try c.decodeIfPresent(Bool.self, forKey: .frameGeneration) ?? d.frameGeneration
        frameGenIntensity = try c.decodeIfPresent(Int.self, forKey: .frameGenIntensity) ?? d.frameGenIntensity
        frameGenMethod = try c.decodeIfPresent(FrameGenMethod.self, forKey: .frameGenMethod) ?? d.frameGenMethod
        frameGenQuality = try c.decodeIfPresent(NeuralGraphicsQuality.self, forKey: .frameGenQuality) ?? d.frameGenQuality
        motionAwareInterpolation = try c.decodeIfPresent(Bool.self, forKey: .motionAwareInterpolation) ?? d.motionAwareInterpolation
        artifactCorrection = try c.decodeIfPresent(Bool.self, forKey: .artifactCorrection) ?? d.artifactCorrection
        maxFPS = try c.decodeIfPresent(Int.self, forKey: .maxFPS) ?? d.maxFPS
        performanceOverlay = try c.decodeIfPresent(Bool.self, forKey: .performanceOverlay) ?? d.performanceOverlay
        automaticQuality = try c.decodeIfPresent(Bool.self, forKey: .automaticQuality) ?? d.automaticQuality
        thermalAware = try c.decodeIfPresent(Bool.self, forKey: .thermalAware) ?? d.thermalAware
        settingsRevision = try c.decodeIfPresent(Int.self, forKey: .settingsRevision) ?? 1
    }

    func clamped() -> NeuralGraphicsSettings {
        var s = self
        s.renderScale = min(max(s.renderScale, 0.5), 1.0)
        s.reflectionQuality = min(max(s.reflectionQuality, 0.0), 1.0)
        s.shadowQuality = min(max(s.shadowQuality, 0.0), 1.0)
        s.frameGenIntensity = min(max(s.frameGenIntensity, 0), 100)
        s.maxFPS = min(max(s.maxFPS, Self.minFPS), Self.maxAllowedFPS)
        return s
    }

    /// Applies a preset: sets the concrete fields for that profile.
    mutating func apply(_ preset: GraphicsPreset) {
        self.preset = preset
        switch preset {
        case .performance:
            renderScale = 0.6; dynamicResolution = true; temporalUpscaling = true; upscaler = .neural
            neuralSuperResolution = true; neuralDetailEnhancement = false; neuralDenoising = true
            rayTracing = false; reflectionQuality = 0.4; shadowQuality = 0.5; ambientOcclusion = true
            frameGenQuality = .fast
        case .balanced:
            renderScale = 0.75; dynamicResolution = true; temporalUpscaling = true; upscaler = .neural
            neuralSuperResolution = true; neuralDetailEnhancement = true; neuralDenoising = true
            rayTracing = true; reflectionQuality = 0.7; shadowQuality = 0.75; ambientOcclusion = true
            frameGenQuality = .fast
        case .quality:
            renderScale = 0.9; dynamicResolution = true; temporalUpscaling = true; upscaler = .neural
            neuralSuperResolution = true; neuralDetailEnhancement = true; neuralDenoising = true
            rayTracing = true; reflectionQuality = 0.85; shadowQuality = 0.9; ambientOcclusion = true
            frameGenQuality = .balanced
        case .maximum:
            renderScale = 1.0; dynamicResolution = false; temporalUpscaling = true; upscaler = .neural
            neuralSuperResolution = true; neuralDetailEnhancement = true; neuralDenoising = true
            rayTracing = true; reflectionQuality = 1.0; shadowQuality = 1.0; ambientOcclusion = true
            frameGenQuality = .quality
        }
    }
}

enum NeuralGraphicsSettingsStore {
    private static let key = "emberline.neuralGraphics.v1"
    static func load() -> NeuralGraphicsSettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              var decoded = try? JSONDecoder().decode(NeuralGraphicsSettings.self, from: data) else {
            return .defaults
        }
        if decoded.settingsRevision < 2 {
            // Existing installs stored the old default (MetalFX). Move them to the bundled
            // Core ML super-resolution model once; the user can still pick MetalFX again.
            decoded.settingsRevision = 2
            decoded.upscaler = .neural
            save(decoded)
        }
        return decoded.clamped()
    }
    static func save(_ s: NeuralGraphicsSettings) {
        if let data = try? JSONEncoder().encode(s) { UserDefaults.standard.set(data, forKey: key) }
    }
}

/// Observable model for the Settings UI. Saves on every change.
final class NeuralGraphicsModel: ObservableObject {
    @Published var settings: NeuralGraphicsSettings {
        didSet { if settings != oldValue { NeuralGraphicsSettingsStore.save(settings) } }
    }
    /// Filled in by the engine so the UI can grey out unsupported controls.
    @Published var capabilities = NeuralCapabilityReport()

    init() { settings = NeuralGraphicsSettingsStore.load() }

    func setPreset(_ p: GraphicsPreset) {
        var s = settings
        s.apply(p)
        settings = s
    }
    func reset() { settings = .defaults }
}

/// What the current device supports. Filled at startup from real checks.
struct NeuralCapabilityReport: Equatable {
    var deviceName: String = "—"
    var gpuCores: Int = 0
    var supportsRayTracing: Bool = false
    var metalFXTemporal: Bool = false
    var metalFXFrameInterpolator: Bool = false
    var videoToolboxInterpolation: Bool = false
    var neuralEngineCores: Int = 0
    var rifeModelCount: Int = 0
    var rifeModelSize: String = "—"
    var physicalMemoryMB: Int = 0
    var osVersion: String = "—"
    var rifeStatus: String = "not loaded"
    var srStatus: String = "not loaded"
    var metalFXStatus: String = "not checked"
    var rayTracingStatus: String = "not checked"
    var vtStatus: String = "not checked"
    var notes: [String] = []
}
