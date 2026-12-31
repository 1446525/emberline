// Structs shared with Shaders.metal. Field order and types must match the Metal
// declarations in Emberline/Shaders/Shaders.metal byte for byte.
import Foundation
import Metal
import EmberCore

/// Per-frame constants: matrices, camera basis and lighting.
public struct FrameUniforms {
    public var viewProjection: Mat4 = .zero
    public var lightViewProjection: Mat4 = .zero
    /// xyz = eye position, w = time in seconds.
    public var cameraPos: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 0)
    /// xyz = forward, w = tanHalfFovX.
    public var cameraForward: SIMD4<Float> = SIMD4<Float>(0, 0, 1, 1)
    /// xyz = right, w = tanHalfFovY.
    public var cameraRight: SIMD4<Float> = SIMD4<Float>(1, 0, 0, 1)
    public var cameraUp: SIMD4<Float> = SIMD4<Float>(0, 1, 0, 0)
    /// xyz = direction to the sun, w = sun intensity.
    public var sunDir: SIMD4<Float> = SIMD4<Float>(0, 1, 0, 1)
    /// rgb = sun colour, w = exposure.
    public var sunColor: SIMD4<Float> = SIMD4<Float>(1, 1, 1, 1)
    /// rgb = zenith sky colour, w = ambient intensity.
    public var skyColor: SIMD4<Float> = SIMD4<Float>(0.4, 0.5, 0.8, 0.4)
    /// rgb = ground bounce colour.
    public var groundColor: SIMD4<Float> = SIMD4<Float>(0.2, 0.2, 0.2, 0)
    /// rgb = horizon and fog colour, w = fog density.
    public var fogColor: SIMD4<Float> = SIMD4<Float>(0.7, 0.7, 0.7, 0.0005)

    public init() {}
}

/// Per-draw constants.
public struct DrawUniforms {
    public var model: Mat4 = .identity
    /// rgb = tint, a = unused.
    public var baseColor: SIMD4<Float> = SIMD4<Float>(1, 1, 1, 1)
    /// x = hasAlbedo, y = hasNormal, z = roughness (a multiplier when extra.w = 1), w = metallic (added to the ORM metalness when extra.w = 1).
    public var pbr: SIMD4<Float> = SIMD4<Float>(0, 0, 0.8, 0)
    /// rgb = emissive tint, a = emissive strength.
    public var emissive: SIMD4<Float> = SIMD4<Float>(1, 1, 1, 0)
    /// x = UV tiling, y = normal strength, z = AO strength, w = 1 when the ORM texture is valid.
    public var extra: SIMD4<Float> = SIMD4<Float>(1, 1, 1, 0)

    public init() {}

    public init(model: Mat4, baseColor: SIMD4<Float>, pbr: SIMD4<Float>, emissive: SIMD4<Float>, extra: SIMD4<Float> = SIMD4<Float>(1, 1, 1, 0)) {
        self.model = model
        self.baseColor = baseColor
        self.pbr = pbr
        self.emissive = emissive
        self.extra = extra
    }
}

/// Full-screen post-processing constants.
public struct PostUniforms {
    /// x = exposure, y = bloom strength, z = blur direction X, w = blur direction Y.
    public var params: SIMD4<Float> = SIMD4<Float>(1.05, 0.85, 0, 0)
    /// x = bloom threshold, y = knee, z = aspect, w = vignette.
    public var params2: SIMD4<Float> = SIMD4<Float>(1.0, 0.6, 1.0, 0.28)

    public init() {}

    public init(params: SIMD4<Float>, params2: SIMD4<Float>) {
        self.params = params
        self.params2 = params2
    }
}

/// Reflection pass constants (ember_ssr_fragment).
public struct ReflectionUniforms {
    /// x = intensity, y = max distance (m), z = thickness base (m), w = thickness growth per metre.
    public var params: SIMD4<Float> = SIMD4<Float>(1.0, 38, 0.18, 0.16)
    /// x = reflection target width (px), y = height (px), z = far plane (m), w = max steps.
    public var screen: SIMD4<Float> = SIMD4<Float>(1, 1, 3500, 28)

    public init() {}

    public init(params: SIMD4<Float>, screen: SIMD4<Float>) {
        self.params = params
        self.screen = screen
    }
}

/// Volumetric light pass constants (ember_volumetric_fragment).
public struct VolumetricUniforms {
    /// x = intensity, y = max distance (m), z = fog density at height 0 (1/m), w = height falloff (1/m).
    public var params: SIMD4<Float> = SIMD4<Float>(1.2, 90, 0.006, 0.035)
    /// x = Henyey-Greenstein anisotropy, y = steps, z = far plane (m), w = unused.
    public var phase: SIMD4<Float> = SIMD4<Float>(0.6, 32, 3500, 0)
    /// x = target width (px), y = height (px), z, w = unused.
    public var screen: SIMD4<Float> = SIMD4<Float>(1, 1, 0, 0)

    public init() {}

    public init(params: SIMD4<Float>, phase: SIMD4<Float>, screen: SIMD4<Float>) {
        self.params = params
        self.phase = phase
        self.screen = screen
    }
}

/// Neural pipeline parameters the app passes to the renderer each frame. The renderer never
/// decides policy: the app's NeuralRenderingEngine computes these from the user's settings and
/// the measured device state.
public struct NeuralRenderParams {
    public var internalWidth: Int = 0
    public var internalHeight: Int = 0
    public var useTemporalScale: Bool = false
    public var useMetalFX: Bool = false
    public var useDetail: Bool = false
    public var detailAmount: Float = 0.25
    public var useDenoise: Bool = false
    public var denoiseStrength: Float = 0.35
    public var useAO: Bool = false
    public var reflectionScale: Float = 1.0
    public var shadowQuality: Float = 1.0
    public var useRayTracing: Bool = false
    public var jitter: SIMD2<Float> = .zero
    public var useFrameGen: Bool = false
    /// True when the app's bundled Core ML super-resolution model owns the upscale stage.
    public var useNeuralSR: Bool = false
    public init() {}
}

/// The renderer calls these hooks at fixed points of the frame. The app implements them
/// with real GPU work; the renderer works without hooks (native resolution, no neural passes).
public protocol NeuralRenderHooks: AnyObject {
    /// Parameters for the frame being drawn. `drawableWidth/Height` are the view drawable size.
    func neuralParams(drawableWidth: Int, drawableHeight: Int) -> NeuralRenderParams
    /// Optional hook: captures the finished rendered frame into the frame generation pipeline.
    func neuralCaptureFrame(commandBuffer: MTLCommandBuffer, texture: MTLTexture)
    /// Optional hooks for the bundled Core ML super-resolution model. The renderer draws the
    /// internal frame into the capture texture the engine provides, and samples the newest
    /// finished model output in its output stage.
    func neuralSRCaptureTarget(contentWidth: Int, contentHeight: Int) -> MTLTexture?
    func neuralSRSubmitCapture(commandBuffer: MTLCommandBuffer)
    func neuralSRPresentTexture() -> MTLTexture?
    func neuralSRContentRegion() -> SIMD4<Float>
    /// Reports the real metrics of the frame that was just committed.
    func neuralFramePresented(internalWidth: Int, internalHeight: Int, outputWidth: Int, outputHeight: Int, viewProjection: Mat4, useMetalFX: Bool, gpuSeconds: Double)
}

extension NeuralRenderHooks {
    public func neuralCaptureFrame(commandBuffer: MTLCommandBuffer, texture: MTLTexture) {}
    public func neuralSRCaptureTarget(contentWidth: Int, contentHeight: Int) -> MTLTexture? { nil }
    public func neuralSRSubmitCapture(commandBuffer: MTLCommandBuffer) {}
    public func neuralSRPresentTexture() -> MTLTexture? { nil }
    public func neuralSRContentRegion() -> SIMD4<Float> { SIMD4<Float>(0, 0, 1, 1) }
}
