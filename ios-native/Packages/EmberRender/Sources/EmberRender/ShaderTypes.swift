// Structs shared with Shaders.metal. Field order and types must match the Metal
// declarations in Emberline/Shaders/Shaders.metal byte for byte.
import Foundation
import Metal
import EmberCore

/// Per-frame constants: matrices, camera basis and lighting.
public struct FrameUniforms {
    public var viewProjection: Mat4 = .zero
    public var lightViewProjection: Mat4 = .zero
    /// Extra near shadow cascade (tight box around the camera target for crisp contact shadows).
    public var nearLightViewProjection: Mat4 = .zero
    /// xyz = eye position, w = time in seconds.
    public var cameraPos: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 0)
    /// xyz = forward, w = tanHalfFovX.
    public var cameraForward: SIMD4<Float> = SIMD4<Float>(0, 0, 1, 1)
    /// xyz = right, w = tanHalfFovY.
    public var cameraRight: SIMD4<Float> = SIMD4<Float>(1, 0, 0, 1)
    public var cameraUp: SIMD4<Float> = SIMD4<Float>(0, 1, 0, 0)
    /// xyz = direction to the sun (or moon at night), w = light intensity.
    public var sunDir: SIMD4<Float> = SIMD4<Float>(0, 1, 0, 1)
    /// rgb = light colour, w = exposure.
    public var sunColor: SIMD4<Float> = SIMD4<Float>(1, 1, 1, 1)
    /// rgb = zenith sky colour, w = ambient intensity.
    public var skyColor: SIMD4<Float> = SIMD4<Float>(0.4, 0.5, 0.8, 0.4)
    /// rgb = ground bounce colour.
    public var groundColor: SIMD4<Float> = SIMD4<Float>(0.2, 0.2, 0.2, 0)
    /// rgb = horizon and fog colour, w = fog density.
    public var fogColor: SIMD4<Float> = SIMD4<Float>(0.7, 0.7, 0.7, 0.0005)
    /// x = wetness 0...1, y = night factor 0...1, z = rain 0...1, w = unused.
    public var weather: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 0)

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
    /// x = depth-of-field focus distance, y = DOF strength, z = camera motion blur strength, w = film grain.
    public var params3: SIMD4<Float> = SIMD4<Float>(20, 0.22, 0, 0.035)

    public init() {}

    public init(params: SIMD4<Float>, params2: SIMD4<Float>, params3: SIMD4<Float> = SIMD4<Float>(20, 0.22, 0, 0.035)) {
        self.params = params
        self.params2 = params2
        self.params3 = params3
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
    public var useFrameGen: Bool = false
    /// True when the bundled Core ML super-resolution model produces the output frame: the
    /// internal size is the model's 16:9 input shape and the renderer crops the result to the
    /// drawable aspect.
    public var useNeuralSR: Bool = false
    /// Sub-pixel camera jitter in input pixels, range -0.5...0.5, Halton(2,3). Applied with the
    /// MetalFX convention: projection NDC offset = -2 * jitter / internalSize.
    public var jitter: SIMD2<Float> = .zero
    public init() {}
}

/// Inputs for the frame-generation hook: the final display-space colour, the depth and
/// screen-space motion vectors at the render resolution, and the camera state the
/// interpolator needs to scale reprojection and occlusion correctly.
public struct NeuralFrameGenInputs {
    public var color: MTLTexture
    public var depth: MTLTexture
    public var motion: MTLTexture?
    public var viewMatrix: Mat4
    public var projectionMatrix: Mat4
    public var fieldOfViewDegrees: Float
    public var nearPlane: Float
    public var farPlane: Float
    public var deltaTime: Float
    public var width: Int
    public var height: Int

    public init(color: MTLTexture, depth: MTLTexture, motion: MTLTexture?, viewMatrix: Mat4,
                projectionMatrix: Mat4, fieldOfViewDegrees: Float, nearPlane: Float,
                farPlane: Float, deltaTime: Float, width: Int, height: Int) {
        self.color = color
        self.depth = depth
        self.motion = motion
        self.viewMatrix = viewMatrix
        self.projectionMatrix = projectionMatrix
        self.fieldOfViewDegrees = fieldOfViewDegrees
        self.nearPlane = nearPlane
        self.farPlane = farPlane
        self.deltaTime = deltaTime
        self.width = width
        self.height = height
    }
}

/// The renderer calls these hooks at fixed points of the frame. The app implements them
/// with real GPU work; the renderer works without hooks (native resolution, no neural passes).
public protocol NeuralRenderHooks: AnyObject {
    /// Parameters for the frame being drawn. `drawableWidth/Height` are the view drawable size.
    func neuralParams(drawableWidth: Int, drawableHeight: Int) -> NeuralRenderParams
    /// Reports the real metrics of the frame that was just committed.
    func neuralFramePresented(internalWidth: Int, internalHeight: Int, outputWidth: Int, outputHeight: Int, viewProjection: Mat4, useMetalFX: Bool, gpuSeconds: Double)
    /// Called once the final display-space frame texture and its neural inputs (depth, motion
    /// vectors, camera matrices) are ready, before the command buffer is committed. Hooks may
    /// encode extra GPU work such as MetalFX frame interpolation or a frame-generation capture
    /// pass into `commandBuffer`; the colour texture is the exact image being presented this frame.
    func neuralFrameGenInputs(_ inputs: NeuralFrameGenInputs, commandBuffer: MTLCommandBuffer)
    /// Core ML super-resolution: the model input texture the renderer draws the low-resolution
    /// frame into, or nil when the model is unavailable, paused, or busy.
    func neuralSRCaptureTarget() -> MTLTexture?
    /// Called right after the capture copy into the target texture was encoded.
    func neuralSRSubmitCapture(commandBuffer: MTLCommandBuffer)
    /// Newest completed super-resolution texture, or nil before the first result.
    func neuralSRPresentTexture() -> MTLTexture?
    /// Called after the present pass that samples the texture from `neuralSRPresentTexture`
    /// was encoded, so the owner can keep that texture alive until the GPU is done.
    func neuralSRPresented(commandBuffer: MTLCommandBuffer)
}

public extension NeuralRenderHooks {
    func neuralFrameGenInputs(_ inputs: NeuralFrameGenInputs, commandBuffer: MTLCommandBuffer) {}
    func neuralSRCaptureTarget() -> MTLTexture? { nil }
    func neuralSRSubmitCapture(commandBuffer: MTLCommandBuffer) {}
    func neuralSRPresentTexture() -> MTLTexture? { nil }
    func neuralSRPresented(commandBuffer: MTLCommandBuffer) {}
}
