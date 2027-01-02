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
    case off, auto, metalFX, videoToolbox, rife
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: return "Off"
        case .auto: return "Auto (best available)"
        case .metalFX: return "MetalFX Frame Interpolator"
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
        case .neural: return "Neural Super-Resolution (PiperSR 2×)"
        }
    }
}

struct NeuralGraphicsSettings: Codable, Equatable {
    // Rendering quality
    var preset: GraphicsPreset = .balanced
    /// Internal render scale relative to the 1080p-capped drawable (0.5 ... 1.0). Layout: width x height in landscape.
    /// The internal render is capped at 720p and upscaled into the output.
    var renderScale: Float = 0.75
    var dynamicResolution: Bool = true
    var temporalUpscaling: Bool = true
    var upscaler: UpscalerChoice = .metalFX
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
    var performanceOverlay: Bool = false
    var automaticQuality: Bool = true
    var thermalAware: Bool = true

    static let defaults = NeuralGraphicsSettings()

    func clamped() -> NeuralGraphicsSettings {
        var s = self
        s.renderScale = min(max(s.renderScale, 0.5), 1.0)
        s.reflectionQuality = min(max(s.reflectionQuality, 0.0), 1.0)
        s.shadowQuality = min(max(s.shadowQuality, 0.0), 1.0)
        s.frameGenIntensity = min(max(s.frameGenIntensity, 0), 100)
        return s
    }

    /// Applies a preset: sets the concrete fields for that profile.
    mutating func apply(_ preset: GraphicsPreset) {
        self.preset = preset
        switch preset {
        case .performance:
            renderScale = 0.6; dynamicResolution = true; temporalUpscaling = true; upscaler = .metalFX
            neuralSuperResolution = true; neuralDetailEnhancement = false; neuralDenoising = true
            rayTracing = false; reflectionQuality = 0.4; shadowQuality = 0.5; ambientOcclusion = true
            frameGenQuality = .fast
        case .balanced:
            renderScale = 0.75; dynamicResolution = true; temporalUpscaling = true; upscaler = .metalFX
            neuralSuperResolution = true; neuralDetailEnhancement = true; neuralDenoising = true
            rayTracing = true; reflectionQuality = 0.7; shadowQuality = 0.75; ambientOcclusion = true
            frameGenQuality = .fast
        case .quality:
            renderScale = 0.9; dynamicResolution = true; temporalUpscaling = true; upscaler = .metalFX
            neuralSuperResolution = true; neuralDetailEnhancement = true; neuralDenoising = true
            rayTracing = true; reflectionQuality = 0.85; shadowQuality = 0.9; ambientOcclusion = true
            frameGenQuality = .balanced
        case .maximum:
            renderScale = 1.0; dynamicResolution = false; temporalUpscaling = true; upscaler = .metalFX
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
              let decoded = try? JSONDecoder().decode(NeuralGraphicsSettings.self, from: data) else {
            return .defaults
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
    var metalFXStatus: String = "not checked"
    var srStatus: String = "not loaded"
    var rayTracingStatus: String = "not checked"
    var vtStatus: String = "not checked"
    var notes: [String] = []
}
