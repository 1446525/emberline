// Structs shared with the Metal shaders. Field order and types must match
// Emberline/Shaders/ShaderCommon.h byte for byte (all members are float4 / float4x4 / uint4
// so there is no implicit padding on either side).
import Foundation
import EmberCore

/// Per-frame constants: matrices, camera basis, environment and lighting.
public struct FrameUniforms {
    public var viewProjection: Mat4 = .zero
    /// Cascade 0 (kept as `lightViewProjection` for the volumetric and probe passes).
    public var lightViewProjection: Mat4 = .zero
    public var cascade1: Mat4 = .zero
    public var cascade2: Mat4 = .zero
    public var invViewProjection: Mat4 = .identity
    public var prevViewProjection: Mat4 = .identity
    /// xyz = eye position, w = time in seconds.
    public var cameraPos: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 0)
    /// xyz = forward, w = tanHalfFovX.
    public var cameraForward: SIMD4<Float> = SIMD4<Float>(0, 0, 1, 1)
    /// xyz = right, w = tanHalfFovY.
    public var cameraRight: SIMD4<Float> = SIMD4<Float>(1, 0, 0, 1)
    /// xyz = up, w = far plane.
    public var cameraUp: SIMD4<Float> = SIMD4<Float>(0, 1, 0, 3500)
    /// xyz = direction to the dominant light (sun or moon), w = intensity.
    public var sunDir: SIMD4<Float> = SIMD4<Float>(0, 1, 0, 1)
    /// rgb = light colour, w = exposure (linear multiplier).
    public var sunColor: SIMD4<Float> = SIMD4<Float>(1, 1, 1, 1)
    /// rgb = zenith sky colour, w = ambient intensity.
    public var skyColor: SIMD4<Float> = SIMD4<Float>(0.4, 0.5, 0.8, 0.4)
    /// rgb = ground bounce colour, w = probe count.
    public var groundColor: SIMD4<Float> = SIMD4<Float>(0.2, 0.2, 0.2, 0)
    /// rgb = fog colour, w = fog density (1/m).
    public var fogColor: SIMD4<Float> = SIMD4<Float>(0.7, 0.7, 0.7, 0.0005)
    /// rgb = sky horizon colour, w = sun disc visibility (0 at night / overcast).
    public var horizonColor: SIMD4<Float> = SIMD4<Float>(0.7, 0.75, 0.85, 1)
    /// xyz = true sun direction (can be below the horizon), w = moon intensity.
    public var sunTrue: SIMD4<Float> = SIMD4<Float>(0, 1, 0, 0)
    /// xyz = moon direction, w = star visibility.
    public var moonDir: SIMD4<Float> = SIMD4<Float>(0, -1, 0, 0)
    /// x = cascade 0 far, y = cascade 1 far, z = cascade 2 far, w = shadow softness.
    public var cascadeSplits: SIMD4<Float> = SIMD4<Float>(20, 60, 200, 1)
    /// x = wetness, y = rain, z = cloud cover, w = night factor.
    public var env: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 0)
    /// x = puddles, y = lightning, z = wind, w = hour of day.
    public var env2: SIMD4<Float> = SIMD4<Float>(0, 0, 0.3, 17)
    /// x = grid origin X, y = grid origin Z, z = cell size, w = cells per side.
    public var lightGrid: SIMD4<Float> = SIMD4<Float>(0, 0, 12, 32)
    /// x = light count, y = max per cell, z = feature flags (bit 0 RT, bit 1 probes, bit 2 POM, bit 3 contact shadows), w = shadow map size.
    public var lightInfo: SIMD4<Float> = SIMD4<Float>(0, 15, 0, 2048)
    /// x = internal width, y = height, z = 1/width, w = 1/height.
    public var screen: SIMD4<Float> = SIMD4<Float>(1, 1, 1, 1)

    public init() {}
}

/// Per-draw constants.
public struct DrawUniforms {
    public var model: Mat4 = .identity
    /// rgb = tint, a = alpha (decals).
    public var baseColor: SIMD4<Float> = SIMD4<Float>(1, 1, 1, 1)
    /// x = hasAlbedo, y = hasNormal, z = roughness (a multiplier when extra.w = 1), w = metallic.
    public var pbr: SIMD4<Float> = SIMD4<Float>(0, 0, 0.8, 0)
    /// rgb = emissive tint, a = emissive strength.
    public var emissive: SIMD4<Float> = SIMD4<Float>(1, 1, 1, 0)
    /// x = UV tiling, y = normal strength, z = AO strength, w = 1 when the ORM texture is valid.
    public var extra: SIMD4<Float> = SIMD4<Float>(1, 1, 1, 0)
    /// x = shading model (ShadingModel), y = wind sway amount, z = grime amount, w = parallax depth (UV units).
    public var material: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 0)
    /// x = puddle receptivity, y = night emissive boost (0 = constant), z = clearcoat, w = metallic flake.
    public var material2: SIMD4<Float> = SIMD4<Float>(1, 0, 0, 0)

    public init() {}

    public init(model: Mat4, baseColor: SIMD4<Float>, pbr: SIMD4<Float>, emissive: SIMD4<Float>, extra: SIMD4<Float> = SIMD4<Float>(1, 1, 1, 0)) {
        self.model = model
        self.baseColor = baseColor
        self.pbr = pbr
        self.emissive = emissive
        self.extra = extra
    }
}

/// Shading models understood by ember_scene_fragment (DrawUniforms.material.x).
enum ShadingModel: Float {
    case standard = 0, skin = 1, hair = 2, carPaint = 3, foliage = 4, facade = 5, water = 6, glass = 7, decal = 8, emissiveOnly = 9
}

/// Per-instance data for instanced draws (vehicles, characters, static world = identity).
public struct InstanceData {
    public var model: Mat4 = .identity
    /// rgb = paint override, w = 1 to apply it.
    public var tint: SIMD4<Float> = SIMD4<Float>(1, 1, 1, 0)
    /// x = dirt, y = damage, z = emissive multiplier, w = seed.
    public var params: SIMD4<Float> = SIMD4<Float>(0, 0, 1, 0)

    public init() {}
    public init(model: Mat4, tint: SIMD4<Float> = SIMD4<Float>(1, 1, 1, 0), params: SIMD4<Float> = SIMD4<Float>(0, 0, 1, 0)) {
        self.model = model; self.tint = tint; self.params = params
    }
}

/// Per-pass constants for the shadow cascades.
struct ShadowPassUniforms {
    var viewProjection: Mat4 = .identity
    /// x = cascade index, y = depth bias, z = slope bias, w = unused.
    var params: SIMD4<Float> = .zero
}

/// Full-screen post-processing constants.
public struct PostUniforms {
    /// x = exposure, y = bloom strength, z = blur direction X, w = blur direction Y.
    public var params: SIMD4<Float> = SIMD4<Float>(1.05, 0.85, 0, 0)
    /// x = bloom threshold, y = knee, z = aspect, w = vignette.
    public var params2: SIMD4<Float> = SIMD4<Float>(1.0, 0.6, 1.0, 0.28)
    /// x = motion blur strength, y = DOF strength, z = lens flare, w = film grain.
    public var effects: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 0)
    /// x = chromatic aberration, y = LUT strength, z = time, w = auto exposure on.
    public var effects2: SIMD4<Float> = SIMD4<Float>(0, 1, 0, 1)
    /// x = DOF focus distance (m), y = focus range (m), z = far plane, w = rain overlay.
    public var dof: SIMD4<Float> = SIMD4<Float>(12, 30, 3500, 0)
    /// xy = sun position in UV (for flares), z = sun visible, w = unused.
    public var sun: SIMD4<Float> = SIMD4<Float>(0.5, 0.5, 0, 0)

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
    /// x = Henyey-Greenstein anisotropy, y = steps, z = far plane (m), w = local light scattering.
    public var phase: SIMD4<Float> = SIMD4<Float>(0.6, 32, 3500, 1)
    /// x = target width (px), y = height (px), z = rain, w = unused.
    public var screen: SIMD4<Float> = SIMD4<Float>(1, 1, 0, 0)

    public init() {}

    public init(params: SIMD4<Float>, phase: SIMD4<Float>, screen: SIMD4<Float>) {
        self.params = params
        self.phase = phase
        self.screen = screen
    }
}

/// One reflection probe (matches ProbeInfo in ShaderCommon.h).
struct ProbeInfo {
    /// xyz = capture position, w = influence radius.
    var position: SIMD4<Float> = .zero
    /// 9 SH coefficients (rgb in xyz) for diffuse irradiance.
    var sh: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) =
        (.zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero)
}

/// Culling record for one static (material, chunk, LOD) draw.
struct CullRecord {
    /// xyz = AABB min, w = LOD (0 or 1).
    var boundsMin: SIMD4<Float> = .zero
    /// xyz = AABB max, w = shadow caster class (0 = always, 1 = near cascades only).
    var boundsMax: SIMD4<Float> = .zero
    /// x = index count, y = first index, z = base vertex, w = unused.
    var draw: SIMD4<UInt32> = .zero
}

/// Per-view culling constants.
struct CullUniforms {
    /// Six frustum planes.
    var planes: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero, .zero, .zero)
    /// xyz = LOD reference position (main camera), w = LOD switch distance.
    var camera: SIMD4<Float> = .zero
    /// x = record count, y = view kind (0 main, 1..3 cascade), z = max shadow class, w = unused.
    var info: SIMD4<UInt32> = .zero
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
    /// Frame generation for this rendered frame.
    public var frameGen: FrameGenMode = .off
    public init() {}
}

/// How the renderer generates frames between rendered frames.
public enum FrameGenMode: Equatable {
    case off
    /// GPU motion-vector interpolation inside the renderer.
    case motionWarp
    /// RIFE Core ML interpolation supplied by the app through the hooks (motion warp fills in
    /// when the model has not finished in time). `modelWidth/Height` is the model input size.
    case rife(modelWidth: Int, modelHeight: Int)
}

/// The renderer calls these hooks at fixed points of the frame. The app implements them
/// with real GPU work; the renderer works without hooks (native resolution, no neural passes).
public protocol NeuralRenderHooks: AnyObject {
    /// Parameters for the frame being drawn. `drawableWidth/Height` are the view drawable size.
    func neuralParams(drawableWidth: Int, drawableHeight: Int) -> NeuralRenderParams
    /// Reports the real metrics of the frame that was just committed.
    func neuralFramePresented(internalWidth: Int, internalHeight: Int, outputWidth: Int, outputHeight: Int, viewProjection: Mat4, useMetalFX: Bool, gpuSeconds: Double)
    /// True when this rendered frame should get a generated frame after it (intensity cadence).
    func frameGenShouldGenerate() -> Bool
    /// RIFE: two consecutive rendered frames at the model size (BGRA). `tag` identifies the pair.
    func frameGenSubmit(previous: CVPixelBufferRef, current: CVPixelBufferRef, tag: Int)
    /// RIFE: the generated frame for `tag`, if the model finished it.
    func frameGenTakeGenerated(tag: Int) -> CVPixelBufferRef?
    /// A generated (not rendered) frame was presented.
    func frameGenDidPresentGenerated(rife: Bool)
}

import CoreVideo
public typealias CVPixelBufferRef = CVPixelBuffer
