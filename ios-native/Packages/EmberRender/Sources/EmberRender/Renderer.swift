// Metal renderer.
//
// Frame order (one command buffer per rendered frame):
//  1. Screen-space AO + contact shadows from the previous frame's G-buffer (compute).
//  2. One face of the camera-relative reflection probe (cube map, mipmapped).
//  3. Three cascaded sun shadow maps (static city culled on the GPU into an indirect command
//     buffer when supported, otherwise on the CPU; vehicles and people instanced).
//  4. HDR scene pass (MSAA rgba16Float colour + G-buffer): sky, static city by material run
//     (frustum + LOD culled), instanced vehicles / wheels / people, weapon, muzzle flash,
//     then blended road decals. Clustered local lights (street lamps, headlights, beacons).
//  5. Reflections: hardware ray tracing against the city acceleration structure when the
//     device supports it, otherwise screen-space marching with the probe as fallback.
//  6. Volumetric light, bloom, auto exposure (luminance reduction), depth of field,
//     motion vectors.
//  7. Composite (motion blur, DOF, flares, ACES, LUT grading, rain, grain).
//  8. Output stage (MetalFX temporal upscale or resample, neural detail) and frame
//     generation (GPU motion-vector warp or RIFE through the app hooks).
import Foundation
import Metal
import MetalKit
import CoreVideo
#if os(iOS) && !targetEnvironment(simulator)
import MetalFX
#endif
import EmberCore
import EmberWorld
import EmberGame

public enum RendererError: Error {
    case noCommandQueue
    case noLibrary
    case missingShader(String)
    case noPipelineResources
}

/// User-facing post-processing and feature toggles.
public struct RenderSettings: Equatable {
    public var motionBlur = true
    public var depthOfField = true
    public var lensFlare = true
    public var filmGrain = true
    public var chromaticAberration = false
    public var colorGrading = true
    public var autoExposure = true
    public var rainOverlay = true
    public var contactShadows = true
    public var parallax = true
    public var probes = true
    public var gpuCulling = true
    public var volumetricLocal = true
    public init() {}
}

public final class Renderer {
    public static let farPlane: Float = 3500
    static let maxLights = 256
    static let maxInstances = 16384
    static let framesInFlight = 3
    static let shadowFar: Float = 220

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let textures: TextureLibrary
    private let world: StaticWorld?
    private let drawableFormat: MTLPixelFormat
    private let samples: Int
    /// Format of the internal tonemapped chain (composite -> upscale -> frame generation).
    private let ldrFormat: MTLPixelFormat = .rgba16Float

    // Render pipelines.
    private let scenePipeline: MTLRenderPipelineState
    private let decalPipeline: MTLRenderPipelineState
    private let skyPipeline: MTLRenderPipelineState
    private let shadowPipeline: MTLRenderPipelineState
    private let probePipeline: MTLRenderPipelineState
    private let probeSkyPipeline: MTLRenderPipelineState
    private let brightPipeline: MTLRenderPipelineState
    private let blurPipeline: MTLRenderPipelineState
    private let ssrPipeline: MTLRenderPipelineState
    private let volumetricPipeline: MTLRenderPipelineState
    private let dofPipeline: MTLRenderPipelineState
    private let compositePipeline: MTLRenderPipelineState
    private let compositePipelineLDR: MTLRenderPipelineState
    private var copyPipelines: [UInt: MTLRenderPipelineState] = [:]
    private let copyFunction: MTLFunction
    private let postVertexFunction: MTLFunction

    // Compute pipelines.
    private var luminancePipeline: MTLComputePipelineState?
    private var warpPipeline: MTLComputePipelineState?
    private var aoPipeline: MTLComputePipelineState?
    private var detailPipeline: MTLComputePipelineState?
    private var motionPipeline: MTLComputePipelineState?
    private var rtPipeline: MTLComputePipelineState?
    private var cullPipeline: MTLComputePipelineState?
    private var cullArgumentEncoder: MTLArgumentEncoder?

    // Depth states.
    private let sceneDepthState: MTLDepthStencilState
    private let skyDepthState: MTLDepthStencilState
    private let decalDepthState: MTLDepthStencilState

    // Shadows.
    private var shadowTexture: MTLTexture
    private var shadowSize: Int

    // Probe + dummies + grading.
    private let probeCube: MTLTexture
    private let probeDepth: MTLTexture
    private var probeFace = 0
    private var probeCenter = Vec3(0, 0, 0)
    private var probeValid = false
    private let dummyCube: MTLTexture
    private let dummy3D: MTLTexture
    private let dummy2D: MTLTexture
    private var lutTexture: MTLTexture?
    private var lutParams: ColorGrading.Params?
    private let adaptBuffer: MTLBuffer

    // Ray tracing.
    private var accel: MTLAccelerationStructure?
    private var rtTable: MTLBuffer?

    // Per-frame ring buffers.
    private struct FrameSlot {
        let instances: MTLBuffer
        let lights: MTLBuffer
        let cells: MTLBuffer
        var icbs: [MTLIndirectCommandBuffer] = []
        var icbArgs: [MTLBuffer] = []
        var cullUniforms: [MTLBuffer] = []
    }
    private var slots: [FrameSlot] = []
    private var slotIndex = 0
    private let inFlight = DispatchSemaphore(value: Renderer.framesInFlight)
    private let identityInstance: MTLBuffer
    private var instanceCursor = 0
    private var lightGrid = LightGrid(cellsPerSide: 32, cellSize: 12, maxPerCell: 15)

    public var neuralHooks: NeuralRenderHooks?
    public var settings = RenderSettings()

    private var prevViewProjection: Mat4 = .identity
    private var hasPrevFrame = false

    // Size-dependent targets.
    private var targetWidth = 0
    private var targetHeight = 0
    private var reflectionScaleKey: Float = 1
    private var sceneMSAA: MTLTexture?
    private var sceneResolved: MTLTexture?
    private var depthTarget: MTLTexture?
    private var gbufferMSAA: MTLTexture?
    private var gbufferResolved: MTLTexture?
    private var reflectionTarget: MTLTexture?
    private var volumetricTarget: MTLTexture?
    private var dofTarget: MTLTexture?
    private var bloomA: MTLTexture?
    private var bloomB: MTLTexture?

    // Dynamic mesh caches.
    private var vehicleMeshes: [Int: VehicleMeshSet] = [:]
    private var characterMeshes: [CharacterMeshKey: (near: StaticMesh, far: StaticMesh?)] = [:]
    private var characterMissing: Set<CharacterMeshKey> = []
    private var weaponMeshes: [Int: [(part: WeaponPart, mesh: StaticMesh)]] = [:]
    private var muzzleMesh: StaticMesh?
    private var loggedFirstFrame = false

    // Frame generation.
    private enum Pending {
        case texture(MTLTexture)
        case rife(tag: Int, prev: MTLTexture, cur: MTLTexture, motion: MTLTexture?)
    }
    private var pending: Pending?
    private var outputRing: [MTLTexture] = []
    private var outputRingIndex = 0
    private var lastRealOutput: MTLTexture?
    private var heldFrame: MTLTexture?
    private var lastMotion: MTLTexture?
    private var generatedTexture: MTLTexture?
    private var cvCache: CVMetalTextureCache?
    private var cvRing: [(buffer: CVPixelBuffer, texture: MTLTexture, cv: CVMetalTexture)] = []
    private var cvRingIndex = 0
    private var cvHeldIndex: Int?
    private var frameGenTag = 0

    public var hasPendingPresent: Bool { pending != nil }

    // MARK: - Init

    public init(device: MTLDevice, city: CityModel, colorPixelFormat: MTLPixelFormat, sampleCount: Int) throws {
        self.device = device
        self.drawableFormat = colorPixelFormat
        let requested = Swift.max(1, sampleCount)
        self.samples = device.supportsTextureSampleCount(requested) ? requested : 1

        guard let queue = device.makeCommandQueue() else { throw RendererError.noCommandQueue }
        self.queue = queue
        guard let library = device.makeDefaultLibrary() else { throw RendererError.noLibrary }
        let required = ["ember_scene_vertex", "ember_scene_fragment", "ember_sky_vertex", "ember_sky_fragment",
                        "ember_shadow_vertex", "ember_post_vertex", "ember_bloom_bright", "ember_bloom_blur", "ember_bloom_composite",
                        "ember_ssr_fragment", "ember_volumetric_fragment", "ember_probe_fragment", "ember_probe_sky_vertex",
                        "ember_probe_sky_fragment", "ember_dof_fragment", "ember_copy_fragment"]
        var fn: [String: MTLFunction] = [:]
        for name in required {
            guard let f = library.makeFunction(name: name) else { throw RendererError.missingShader(name) }
            fn[name] = f
        }
        // Optional kernels (ray tracing and GPU culling are not built for the Simulator).
        for name in ["ember_luminance", "ember_framegen_warp", "ember_neural_ao", "ember_neural_detail", "ember_neural_motion",
                     "ember_rt_reflections", "ember_cull"] {
            if let f = library.makeFunction(name: name) { fn[name] = f }
        }
        copyFunction = fn["ember_copy_fragment"]!
        postVertexFunction = fn["ember_post_vertex"]!

        // Vertex layout: GeoVertex (position 0, normal 16, uv 32, tangent 48; stride 64).
        let vd = MTLVertexDescriptor()
        vd.attributes[0].format = .float3; vd.attributes[0].offset = 0; vd.attributes[0].bufferIndex = 0
        vd.attributes[1].format = .float3; vd.attributes[1].offset = 16; vd.attributes[1].bufferIndex = 0
        vd.attributes[2].format = .float2; vd.attributes[2].offset = 32; vd.attributes[2].bufferIndex = 0
        vd.attributes[3].format = .float4; vd.attributes[3].offset = 48; vd.attributes[3].bufferIndex = 0
        vd.layouts[0].stride = MemoryLayout<GeoVertex>.stride
        vd.layouts[0].stepFunction = .perVertex

        let hdr: MTLPixelFormat = .rgba16Float
        let sceneDesc = MTLRenderPipelineDescriptor()
        sceneDesc.label = "EmberScene"
        sceneDesc.vertexFunction = fn["ember_scene_vertex"]
        sceneDesc.fragmentFunction = fn["ember_scene_fragment"]
        sceneDesc.vertexDescriptor = vd
        sceneDesc.colorAttachments[0].pixelFormat = hdr
        sceneDesc.colorAttachments[1].pixelFormat = hdr
        sceneDesc.depthAttachmentPixelFormat = .depth32Float
        sceneDesc.rasterSampleCount = samples
        scenePipeline = try device.makeRenderPipelineState(descriptor: sceneDesc)

        // Decals: blend colour (rgb only), leave the G-buffer and depth untouched.
        let decalDesc = sceneDesc.copy() as! MTLRenderPipelineDescriptor
        decalDesc.label = "EmberDecal"
        decalDesc.colorAttachments[0].isBlendingEnabled = true
        decalDesc.colorAttachments[0].rgbBlendOperation = .add
        decalDesc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        decalDesc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        decalDesc.colorAttachments[0].writeMask = [.red, .green, .blue]
        decalDesc.colorAttachments[1].writeMask = []
        decalPipeline = try device.makeRenderPipelineState(descriptor: decalDesc)

        let skyDesc = MTLRenderPipelineDescriptor()
        skyDesc.label = "EmberSky"
        skyDesc.vertexFunction = fn["ember_sky_vertex"]
        skyDesc.fragmentFunction = fn["ember_sky_fragment"]
        skyDesc.colorAttachments[0].pixelFormat = hdr
        skyDesc.colorAttachments[1].pixelFormat = hdr
        skyDesc.depthAttachmentPixelFormat = .depth32Float
        skyDesc.rasterSampleCount = samples
        skyPipeline = try device.makeRenderPipelineState(descriptor: skyDesc)

        // Shadow pipeline: depth only. It has no fragment function, so it can execute
        // indirect command buffers built by the GPU culling kernel.
        let shadowDesc = MTLRenderPipelineDescriptor()
        shadowDesc.label = "EmberShadow"
        shadowDesc.vertexFunction = fn["ember_shadow_vertex"]
        shadowDesc.vertexDescriptor = vd
        shadowDesc.depthAttachmentPixelFormat = .depth32Float
        shadowDesc.supportIndirectCommandBuffers = fn["ember_cull"] != nil
        shadowPipeline = try device.makeRenderPipelineState(descriptor: shadowDesc)

        let probeDesc = MTLRenderPipelineDescriptor()
        probeDesc.label = "EmberProbe"
        probeDesc.vertexFunction = fn["ember_scene_vertex"]
        probeDesc.fragmentFunction = fn["ember_probe_fragment"]
        probeDesc.vertexDescriptor = vd
        probeDesc.colorAttachments[0].pixelFormat = hdr
        probeDesc.depthAttachmentPixelFormat = .depth32Float
        probePipeline = try device.makeRenderPipelineState(descriptor: probeDesc)

        let probeSkyDesc = MTLRenderPipelineDescriptor()
        probeSkyDesc.label = "EmberProbeSky"
        probeSkyDesc.vertexFunction = fn["ember_probe_sky_vertex"]
        probeSkyDesc.fragmentFunction = fn["ember_probe_sky_fragment"]
        probeSkyDesc.colorAttachments[0].pixelFormat = hdr
        probeSkyDesc.depthAttachmentPixelFormat = .depth32Float
        probeSkyPipeline = try device.makeRenderPipelineState(descriptor: probeSkyDesc)

        func post(_ name: String, _ format: MTLPixelFormat) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.label = name
            d.vertexFunction = fn["ember_post_vertex"]
            d.fragmentFunction = fn[name]
            d.colorAttachments[0].pixelFormat = format
            return try device.makeRenderPipelineState(descriptor: d)
        }
        brightPipeline = try post("ember_bloom_bright", hdr)
        blurPipeline = try post("ember_bloom_blur", hdr)
        ssrPipeline = try post("ember_ssr_fragment", hdr)
        volumetricPipeline = try post("ember_volumetric_fragment", hdr)
        dofPipeline = try post("ember_dof_fragment", hdr)
        compositePipeline = try post("ember_bloom_composite", colorPixelFormat)
        compositePipelineLDR = try post("ember_bloom_composite", .rgba16Float)

        func depthState(_ compare: MTLCompareFunction, _ write: Bool) throws -> MTLDepthStencilState {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = compare
            d.isDepthWriteEnabled = write
            guard let s = device.makeDepthStencilState(descriptor: d) else { throw RendererError.noPipelineResources }
            return s
        }
        sceneDepthState = try depthState(.less, true)
        skyDepthState = try depthState(.always, false)
        decalDepthState = try depthState(.lessEqual, false)

        shadowSize = 2048
        guard let sh = Renderer.makeShadowTexture(device, size: shadowSize) else { throw RendererError.noPipelineResources }
        shadowTexture = sh

        // Reflection probe (128 px cube, mipmapped for rough reflections) and dummies.
        let cubeDesc = MTLTextureDescriptor.textureCubeDescriptor(pixelFormat: hdr, size: 128, mipmapped: true)
        cubeDesc.usage = [.renderTarget, .shaderRead]
        cubeDesc.storageMode = .private
        let pdDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: 128, height: 128, mipmapped: false)
        pdDesc.usage = [.renderTarget]
        pdDesc.storageMode = .private
        let dcDesc = MTLTextureDescriptor.textureCubeDescriptor(pixelFormat: hdr, size: 1, mipmapped: false)
        dcDesc.usage = [.shaderRead]
        let d3Desc = MTLTextureDescriptor()
        d3Desc.textureType = .type3D
        d3Desc.pixelFormat = hdr
        d3Desc.width = 1; d3Desc.height = 1; d3Desc.depth = 1
        d3Desc.usage = [.shaderRead]
        let d2Desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: hdr, width: 1, height: 1, mipmapped: false)
        d2Desc.usage = [.shaderRead]
        guard let cube = device.makeTexture(descriptor: cubeDesc), let pdepth = device.makeTexture(descriptor: pdDesc),
              let dcube = device.makeTexture(descriptor: dcDesc), let d3 = device.makeTexture(descriptor: d3Desc),
              let d2 = device.makeTexture(descriptor: d2Desc),
              let adapt = device.makeBuffer(length: 16, options: .storageModeShared) else { throw RendererError.noPipelineResources }
        cube.label = "ReflectionProbe"
        probeCube = cube
        probeDepth = pdepth
        let zeroHalf = [UInt16](repeating: 0, count: 4)
        for face in 0..<6 {
            zeroHalf.withUnsafeBytes { dcube.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, slice: face, withBytes: $0.baseAddress!, bytesPerRow: 8, bytesPerImage: 8) }
        }
        zeroHalf.withUnsafeBytes {
            d3.replace(region: MTLRegionMake3D(0, 0, 0, 1, 1, 1), mipmapLevel: 0, slice: 0, withBytes: $0.baseAddress!, bytesPerRow: 8, bytesPerImage: 8)
            d2.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 8)
        }
        dummyCube = dcube
        dummy3D = d3
        dummy2D = d2
        adapt.contents().bindMemory(to: Float.self, capacity: 4).initialize(repeating: 0, count: 4)
        adaptBuffer = adapt

        var ident = InstanceData()
        guard let idBuf = device.makeBuffer(bytes: &ident, length: MemoryLayout<InstanceData>.stride, options: .storageModeShared) else { throw RendererError.noPipelineResources }
        identityInstance = idBuf

        guard let textures = TextureLibrary(device: device) else { throw RendererError.noPipelineResources }
        self.textures = textures
        let geometry = WorldMeshBuilder.build(city: city)
        world = StaticWorld(geometry: geometry, device: device)

        for _ in 0..<Renderer.framesInFlight {
            guard let ib = device.makeBuffer(length: MemoryLayout<InstanceData>.stride * Renderer.maxInstances, options: .storageModeShared),
                  let lb = device.makeBuffer(length: 48 * Renderer.maxLights, options: .storageModeShared),
                  let cb = device.makeBuffer(length: lightGrid.cells.count * 4, options: .storageModeShared) else { throw RendererError.noPipelineResources }
            slots.append(FrameSlot(instances: ib, lights: lb, cells: cb))
        }

        var flash = GeometryBuilder()
        flash.addEllipsoid(center: Vec3(0, 0, 0), radii: Vec3(0.05, 0.05, 0.09), segments: 10, rings: 6)
        muzzleMesh = MeshFactory.makeMesh(flash, device: device)

        // Compute pipelines.
        func compute(_ name: String) -> MTLComputePipelineState? {
            guard let f = fn[name] else { return nil }
            return try? device.makeComputePipelineState(function: f)
        }
        luminancePipeline = compute("ember_luminance")
        warpPipeline = compute("ember_framegen_warp")
        aoPipeline = compute("ember_neural_ao")
        detailPipeline = compute("ember_neural_detail")
        motionPipeline = compute("ember_neural_motion")
        #if !targetEnvironment(simulator)
        if device.supportsRaytracing, let w = world, let built = w.makeAccelerationStructure(device: device, queue: queue, textures: textures) {
            rtPipeline = compute("ember_rt_reflections")
            accel = built.accel
            rtTable = built.table
        }
        if device.supportsFamily(.apple4), let f = fn["ember_cull"], let w = world {
            cullPipeline = try? device.makeComputePipelineState(function: f)
            cullArgumentEncoder = f.makeArgumentEncoder(bufferIndex: 2)
            if cullPipeline != nil, let enc = cullArgumentEncoder { buildCullResources(world: w, encoder: enc) }
        }
        #endif
        #if os(iOS) && !targetEnvironment(simulator)
        metalFXEnabled = MTLFXTemporalScalerDescriptor.supportsDevice(device)
        #endif
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cvCache)
        NSLog("EMBERLINE native: renderer ready (records=%d, rt=%@, gpuCull=%@, samples=%d)",
              world?.records.count ?? 0, rtPipeline != nil ? "yes" : "no", cullPipeline != nil ? "yes" : "no", samples)
    }

    private static func makeShadowTexture(_ device: MTLDevice, size: Int) -> MTLTexture? {
        let d = MTLTextureDescriptor()
        d.textureType = .type2DArray
        d.pixelFormat = .depth32Float
        d.width = size; d.height = size; d.arrayLength = 3
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        let t = device.makeTexture(descriptor: d)
        t?.label = "ShadowCascades"
        return t
    }

    /// One indirect command buffer per shadow cascade per frame in flight.
    private func buildCullResources(world: StaticWorld, encoder: MTLArgumentEncoder) {
        let d = MTLIndirectCommandBufferDescriptor()
        d.commandTypes = [.drawIndexed]
        d.inheritBuffers = true
        d.inheritPipelineState = true
        d.maxVertexBufferBindCount = 0
        d.maxFragmentBufferBindCount = 0
        let count = max(world.records.count, 1)
        for s in slots.indices {
            for _ in 0..<3 {
                guard let icb = device.makeIndirectCommandBuffer(descriptor: d, maxCommandCount: count, options: .storageModePrivate),
                      let arg = device.makeBuffer(length: encoder.encodedLength, options: .storageModeShared),
                      let cu = device.makeBuffer(length: MemoryLayout<CullUniforms>.stride, options: .storageModeShared) else {
                    cullPipeline = nil
                    return
                }
                encoder.setArgumentBuffer(arg, offset: 0)
                encoder.setIndirectCommandBuffer(icb, index: 0)
                slots[s].icbs.append(icb)
                slots[s].icbArgs.append(arg)
                slots[s].cullUniforms.append(cu)
            }
        }
    }

    // MARK: - Targets

    private func ensureTargets(width: Int, height: Int, reflectionScale: Float) -> Bool {
        let rs = Swift.min(Swift.max(reflectionScale, 0.5), 1.0)
        if width == targetWidth && height == targetHeight && rs == reflectionScaleKey && sceneResolved != nil { return true }
        targetWidth = width
        targetHeight = height
        reflectionScaleKey = rs

        func make(_ label: String, format: MTLPixelFormat, w: Int, h: Int, samples: Int, usage: MTLTextureUsage) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: max(1, w), height: max(1, h), mipmapped: false)
            d.textureType = samples > 1 ? .type2DMultisample : .type2D
            d.sampleCount = samples
            d.usage = usage
            d.storageMode = .private
            let t = device.makeTexture(descriptor: d)
            t?.label = label
            return t
        }
        let hdr: MTLPixelFormat = .rgba16Float
        let rw = Int(Float(width) * 0.5 * rs), rh = Int(Float(height) * 0.5 * rs)
        guard let resolved = make("SceneResolved", format: hdr, w: width, h: height, samples: 1, usage: [.renderTarget, .shaderRead]),
              let depth = make("Depth", format: .depth32Float, w: width, h: height, samples: samples, usage: [.renderTarget, .shaderRead]),
              let gbuffer = make("GBufferResolved", format: hdr, w: width, h: height, samples: 1, usage: [.renderTarget, .shaderRead]),
              let refl = make("Reflections", format: hdr, w: rw, h: rh, samples: 1, usage: [.renderTarget, .shaderRead, .shaderWrite]),
              let vol = make("Volumetrics", format: hdr, w: width / 2, h: height / 2, samples: 1, usage: [.renderTarget, .shaderRead]),
              let dof = make("DepthOfField", format: hdr, w: width / 2, h: height / 2, samples: 1, usage: [.renderTarget, .shaderRead]),
              let bloomW = make("BloomA", format: hdr, w: width / 2, h: height / 2, samples: 1, usage: [.renderTarget, .shaderRead]),
              let bloomT = make("BloomB", format: hdr, w: width / 2, h: height / 2, samples: 1, usage: [.renderTarget, .shaderRead]) else {
            return false
        }
        sceneResolved = resolved
        depthTarget = depth
        gbufferResolved = gbuffer
        reflectionTarget = refl
        volumetricTarget = vol
        dofTarget = dof
        bloomA = bloomW
        bloomB = bloomT
        if samples > 1 {
            guard let msaa = make("SceneMSAA", format: hdr, w: width, h: height, samples: samples, usage: [.renderTarget]),
                  let gmsaa = make("GBufferMSAA", format: hdr, w: width, h: height, samples: samples, usage: [.renderTarget]) else { return false }
            sceneMSAA = msaa
            gbufferMSAA = gmsaa
        } else {
            sceneMSAA = nil
            gbufferMSAA = nil
        }
        hasPrevFrame = false
        return true
    }

    private func makeTexture(_ label: String, format: MTLPixelFormat, width: Int, height: Int, usage: MTLTextureUsage) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: max(1, width), height: max(1, height), mipmapped: false)
        d.usage = usage
        d.storageMode = .private
        let t = device.makeTexture(descriptor: d)
        t?.label = label
        return t
    }

    private var ldrIntermediate: MTLTexture?
    private var ldrFinal: MTLTexture?
    private var ldrScratch: MTLTexture?
    private var aoTexture: MTLTexture?

    private func ensure(_ t: inout MTLTexture?, _ label: String, _ format: MTLPixelFormat, _ w: Int, _ h: Int, _ usage: MTLTextureUsage) -> MTLTexture? {
        if let x = t, x.width == w, x.height == h, x.pixelFormat == format { return x }
        t = makeTexture(label, format: format, width: w, height: h, usage: usage)
        return t
    }

    private func ensureOutputRing(width: Int, height: Int) -> Bool {
        if outputRing.count == 3, outputRing[0].width == width, outputRing[0].height == height { return true }
        outputRing = (0..<3).compactMap { makeTexture("Output\($0)", format: ldrFormat, width: width, height: height, usage: [.renderTarget, .shaderRead, .shaderWrite]) }
        lastRealOutput = nil
        heldFrame = nil
        pending = nil
        cvHeldIndex = nil
        return outputRing.count == 3
    }

    private func copyPipeline(for format: MTLPixelFormat) -> MTLRenderPipelineState? {
        if let p = copyPipelines[format.rawValue] { return p }
        let d = MTLRenderPipelineDescriptor()
        d.label = "Copy\(format.rawValue)"
        d.vertexFunction = postVertexFunction
        d.fragmentFunction = copyFunction
        d.colorAttachments[0].pixelFormat = format
        guard let p = try? device.makeRenderPipelineState(descriptor: d) else { return nil }
        copyPipelines[format.rawValue] = p
        return p
    }

    /// Filtered copy (any size, any format) with a full-screen triangle.
    private func encodeCopy(_ commandBuffer: MTLCommandBuffer, from src: MTLTexture, to dst: MTLTexture, label: String) {
        guard let pipe = copyPipeline(for: dst.pixelFormat), let enc = postEncoder(commandBuffer, target: dst, label: label) else { return }
        enc.setRenderPipelineState(pipe)
        enc.setFragmentTexture(src, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
    }

    // MARK: - Draw

    public func draw(in view: MTKView, camera: CameraState, time: Float, snapshot: SessionSnapshot, environment env: EnvironmentState) {
        if !loggedFirstFrame {
            loggedFirstFrame = true
            NSLog("EMBERLINE native: first draw call size=%.0fx%.0f", view.drawableSize.width, view.drawableSize.height)
        }
        inFlight.wait()
        var committed = false
        defer { if !committed { inFlight.signal() } }
        guard let drawable = view.currentDrawable, let commandBuffer = queue.makeCommandBuffer() else { return }
        commandBuffer.label = "EmberFrame"

        let outW = Int(max(view.drawableSize.width, 1))
        let outH = Int(max(view.drawableSize.height, 1))
        var np = NeuralRenderParams()
        if let hooks = neuralHooks { np = hooks.neuralParams(drawableWidth: outW, drawableHeight: outH) }
        var iw = outW, ih = outH
        if np.internalWidth > 0 && np.internalHeight > 0 && np.useTemporalScale {
            iw = min(np.internalWidth, outW); ih = min(np.internalHeight, outH)
        }
        let useNeural = np.useTemporalScale && (iw != outW || ih != outH)
        let frameGenOn = np.frameGen != .off && warpPipeline != nil && motionPipeline != nil

        // Shadow resolution follows the quality decision.
        let wantShadow = np.shadowQuality >= 0.75 ? 2048 : 1024
        if wantShadow != shadowSize, let t = Renderer.makeShadowTexture(device, size: wantShadow) {
            shadowTexture = t
            shadowSize = wantShadow
        }

        guard ensureTargets(width: iw, height: ih, reflectionScale: np.reflectionScale),
              let resolved = sceneResolved, let depth = depthTarget, let gbuffer = gbufferResolved,
              let reflected = reflectionTarget, let volumetrics = volumetricTarget, let dofTex = dofTarget,
              let bloomA = bloomA, let bloomB = bloomB else { return }

        slotIndex = (slotIndex + 1) % slots.count
        let slot = slots[slotIndex]
        instanceCursor = 0

        let aspect = Float(iw) / Float(ih)
        let jitter: SIMD2<Float> = (useNeural && np.useMetalFX) ? np.jitter : .zero
        lastJitterNDC = jitter
        var frame = makeFrame(camera: camera, aspect: aspect, time: time, jitter: jitter, env: env, width: iw, height: ih)
        let invCurrentVP = frame.viewProjection.inverse()
        let prevVP = hasPrevFrame ? prevViewProjection : frame.viewProjection
        frame.invViewProjection = invCurrentVP
        frame.prevViewProjection = prevVP
        let eye = camera.eye
        let fwd = Vec3(frame.cameraForward.x, frame.cameraForward.y, frame.cameraForward.z)
        let right = Vec3(frame.cameraRight.x, frame.cameraRight.y, frame.cameraRight.z)
        let up = Vec3(frame.cameraUp.x, frame.cameraUp.y, frame.cameraUp.z)

        // Shadow cascades fitted to the camera frustum.
        let splits = ShadowCascades.splits(near: 0.5, far: Renderer.shadowFar, count: 3)
        let cascades = ShadowCascades.fit(eye: eye, forward: fwd, right: right, up: up,
                                          tanHalfX: frame.cameraForward.w, tanHalfY: frame.cameraRight.w,
                                          lightDirection: env.lightDirection, near: 0.5, splits: splits, resolution: shadowSize)
        if cascades.count == 3 {
            frame.lightViewProjection = cascades[0].viewProjection
            frame.cascade1 = cascades[1].viewProjection
            frame.cascade2 = cascades[2].viewProjection
            frame.cascadeSplits = SIMD4<Float>(cascades[0].splitFar, cascades[1].splitFar, cascades[2].splitFar, 1)
        }

        // Local lights: street lamps and shop signs at night or in heavy overcast, vehicle
        // headlights / tail lights / beacons, and the muzzle flash.
        var lights: [LocalLight] = []
        let staticScale = Swift.min(1, env.night + env.cloudCover * 0.45)
        if staticScale > 0.02, let w = world {
            lights.reserveCapacity(w.lights.count + snapshot.vehicles.count * 4)
            for var l in w.lights { l.intensity *= staticScale; lights.append(l) }
        }
        let headlightsOn = env.night > 0.25 || env.cloudCover > 0.75 || env.rain > 0.3
        for v in snapshot.vehicles {
            let p = v.model.transformPoint(Vec3(0, 0, 0))
            if EmberCore.length(p - eye) > 120 { continue }
            let spec = VehicleCatalog.all[((v.specIndex % VehicleCatalog.count) + VehicleCatalog.count) % VehicleCatalog.count]
            let hw = spec.width * 0.5 * 0.7, hl = spec.length * 0.5
            if headlightsOn {
                let dir = EmberCore.normalize(v.model.transformDirection(Vec3(0, -0.15, 1)))
                for sx: Float in [-1, 1] {
                    lights.append(LocalLight(position: v.model.transformPoint(Vec3(sx * hw, 0.7, hl)), radius: 28,
                                             color: Vec3(1.0, 0.93, 0.82), intensity: 9, direction: dir, spotCos: 0.82))
                }
                lights.append(LocalLight(position: v.model.transformPoint(Vec3(0, 0.75, -hl - 0.1)), radius: 4,
                                         color: Vec3(1.0, 0.08, 0.04), intensity: v.brakeLights ? 3 : 0.8))
            } else if v.brakeLights {
                lights.append(LocalLight(position: v.model.transformPoint(Vec3(0, 0.75, -hl - 0.1)), radius: 4,
                                         color: Vec3(1.0, 0.08, 0.04), intensity: 2))
            }
            if v.emergency {
                let red = v.flash
                lights.append(LocalLight(position: v.model.transformPoint(Vec3(0, spec.height + 0.15, 0)), radius: 12,
                                         color: red ? Vec3(1, 0.05, 0.03) : Vec3(0.1, 0.25, 1), intensity: 6))
            }
        }
        if let w = snapshot.weapon, w.muzzleFlash > 0.04 {
            let kind = WeaponCatalog.all[((w.weaponIndex % WeaponCatalog.count) + WeaponCatalog.count) % WeaponCatalog.count].kind
            let p = w.model.transformPoint(Vec3(0, 0.074, muzzleOffset(kind) + 0.1))
            lights.append(LocalLight(position: p, radius: 9, color: Vec3(1.0, 0.72, 0.35), intensity: 25 * w.muzzleFlash))
        }
        lightGrid.build(lights: lights, center: eye, maxLights: Renderer.maxLights)
        let lp = slot.lights.contents().bindMemory(to: SIMD4<Float>.self, capacity: Renderer.maxLights * 3)
        for (i, l) in lightGrid.lights.enumerated() {
            let g = l.gpu
            lp[i * 3] = g.0; lp[i * 3 + 1] = g.1; lp[i * 3 + 2] = g.2
        }
        lightGrid.cells.withUnsafeBytes { raw in
            if let b = raw.baseAddress { slot.cells.contents().copyMemory(from: b, byteCount: min(raw.count, slot.cells.length)) }
        }
        frame.lightGrid = SIMD4<Float>(lightGrid.originX, lightGrid.originZ, lightGrid.cellSize, Float(lightGrid.cellsPerSide))
        let useRT = np.useRayTracing && rtPipeline != nil && accel != nil
        let runAO = hasPrevFrame && aoPipeline != nil && (np.useAO || settings.contactShadows)
        var flags: UInt32 = 0
        if useRT { flags |= 1 }
        if settings.probes && probeValid { flags |= 2 }
        if settings.parallax { flags |= 4 }
        if settings.contactShadows && runAO { flags |= 8 }
        frame.lightInfo = SIMD4<Float>(Float(lightGrid.lights.count), Float(lightGrid.maxPerCell), Float(flags), Float(shadowSize))
        let probeTex: MTLTexture = (settings.probes && probeValid) ? probeCube : dummyCube

        // Dynamic draws (uploaded once, used by the shadow and scene passes).
        let dynamics = buildDynamicDraws(snapshot: snapshot, eye: eye, slot: slot)

        // 1. AO + contact shadows from the previous frame's G-buffer.
        var aoTex: MTLTexture = textures.white
        if runAO, let pipe = aoPipeline, let ao = ensure(&aoTexture, "AOContact", .rgba8Unorm, iw, ih, [.shaderRead, .shaderWrite]),
           let cenc = commandBuffer.makeComputeCommandEncoder() {
            cenc.label = "AO+Contact"
            cenc.setComputePipelineState(pipe)
            cenc.setTexture(gbuffer, index: 0)
            cenc.setTexture(ao, index: 1)
            var p = SIMD4<Float>(Float(max(6, min(iw, ih) / 90)), Renderer.farPlane, np.useAO ? 0.9 : 0, settings.contactShadows ? 1 : 0)
            cenc.setBytes(&p, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            cenc.setBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            dispatch2D(cenc, pipe, iw, ih)
            cenc.endEncoding()
            aoTex = ao
        }

        // 2. Reflection probe: one cube face per frame around a camera-relative point.
        if settings.probes { encodeProbeFace(commandBuffer, frame: frame, eye: eye) }

        // 3. Shadow cascades.
        if cascades.count == 3 { encodeShadows(commandBuffer, frame: &frame, cascades: cascades, dynamics: dynamics, slot: slot, eye: eye) }

        // 4. Scene pass.
        let scenePass = MTLRenderPassDescriptor()
        scenePass.colorAttachments[0].loadAction = .clear
        scenePass.colorAttachments[0].clearColor = MTLClearColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 1.0)
        scenePass.colorAttachments[0].storeAction = samples > 1 ? .multisampleResolve : .store
        scenePass.colorAttachments[0].texture = sceneMSAA ?? resolved
        scenePass.colorAttachments[0].resolveTexture = samples > 1 ? resolved : nil
        scenePass.colorAttachments[1].loadAction = .clear
        scenePass.colorAttachments[1].clearColor = MTLClearColor(red: 0.5, green: 0.5, blue: 0.0, alpha: 1.0)
        scenePass.colorAttachments[1].storeAction = samples > 1 ? .multisampleResolve : .store
        scenePass.colorAttachments[1].texture = gbufferMSAA ?? gbuffer
        scenePass.colorAttachments[1].resolveTexture = samples > 1 ? gbuffer : nil
        scenePass.depthAttachment.loadAction = .clear
        scenePass.depthAttachment.clearDepth = 1.0
        scenePass.depthAttachment.storeAction = .store
        scenePass.depthAttachment.texture = depth
        guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: scenePass) else { return }
        enc.label = "Scene"
        enc.setCullMode(.none)
        enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentBuffer(slot.lights, offset: 0, index: 5)
        enc.setFragmentBuffer(slot.cells, offset: 0, index: 6)
        enc.setFragmentTexture(shadowTexture, index: 3)
        enc.setFragmentTexture(aoTex, index: 5)
        enc.setFragmentTexture(probeTex, index: 7)

        enc.setRenderPipelineState(skyPipeline)
        enc.setDepthStencilState(skyDepthState)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        enc.setRenderPipelineState(scenePipeline)
        enc.setDepthStencilState(sceneDepthState)
        let viewFrustum = Frustum(viewProjection: frame.viewProjection)
        if let w = world {
            enc.setVertexBuffer(w.vertexBuffer, offset: 0, index: 0)
            enc.setVertexBuffer(identityInstance, offset: 0, index: 4)
            for run in w.runs where !run.isDecal {
                let vis = w.visible(run: run, frustum: viewFrustum, camera: eye, shadowPass: false)
                if vis.isEmpty { continue }
                let d = run.material.descriptor(in: textures)
                var u = drawUniforms(d, shading: run.material.shading)
                bindMaterial(enc, d, &u)
                w.draw(enc, records: vis)
            }
        }
        for dd in dynamics {
            guard let d = dd.descriptor else { continue }
            var u = dd.uniforms
            enc.setVertexBuffer(dd.mesh.vertexBuffer, offset: 0, index: 0)
            enc.setVertexBuffer(dd.instanceBuffer, offset: dd.instanceOffset, index: 4)
            bindMaterial(enc, d, &u)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: dd.mesh.indexCount, indexType: .uint32, indexBuffer: dd.mesh.indexBuffer,
                                      indexBufferOffset: 0, instanceCount: dd.instanceCount)
        }
        if let w = world, w.runs.contains(where: { $0.isDecal }) {
            enc.setRenderPipelineState(decalPipeline)
            enc.setDepthStencilState(decalDepthState)
            enc.setVertexBuffer(w.vertexBuffer, offset: 0, index: 0)
            enc.setVertexBuffer(identityInstance, offset: 0, index: 4)
            for run in w.runs where run.isDecal {
                let vis = w.visible(run: run, frustum: viewFrustum, camera: eye, shadowPass: false)
                if vis.isEmpty { continue }
                let d = run.material.descriptor(in: textures)
                var u = drawUniforms(d, shading: run.material.shading)
                bindMaterial(enc, d, &u)
                w.draw(enc, records: vis)
            }
        }
        enc.endEncoding()

        // 5. Reflections (ray traced or screen space).
        var refl = ReflectionUniforms()
        refl.params = SIMD4<Float>(1.0, ReflectionTrace.maxDistance, ReflectionTrace.thicknessBase, ReflectionTrace.thicknessScale)
        refl.screen = SIMD4<Float>(Float(reflected.width), Float(reflected.height), Renderer.farPlane, Float(ReflectionTrace.maxSteps))
        var tracedRT = false
        if useRT, let pipe = rtPipeline, let a = accel, let table = rtTable, let w = world, let cenc = commandBuffer.makeComputeCommandEncoder() {
            cenc.label = "RTReflections"
            cenc.setComputePipelineState(pipe)
            cenc.setTexture(resolved, index: 0)
            cenc.setTexture(gbuffer, index: 1)
            cenc.setTexture(reflected, index: 2)
            cenc.setTexture(probeTex, index: 3)
            cenc.setBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 0)
            cenc.setBytes(&refl, length: MemoryLayout<ReflectionUniforms>.stride, index: 1)
            cenc.setAccelerationStructure(a, bufferIndex: 2)
            cenc.setBuffer(table, offset: 0, index: 3)
            cenc.setBuffer(w.vertexBuffer, offset: 0, index: 4)
            cenc.setBuffer(w.indexBuffer, offset: 0, index: 5)
            dispatch2D(cenc, pipe, reflected.width, reflected.height)
            cenc.endEncoding()
            tracedRT = true
        }
        if !tracedRT, let renc = postEncoder(commandBuffer, target: reflected, label: "SSR") {
            renc.setRenderPipelineState(ssrPipeline)
            renc.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            renc.setFragmentBytes(&refl, length: MemoryLayout<ReflectionUniforms>.stride, index: 2)
            renc.setFragmentTexture(resolved, index: 0)
            renc.setFragmentTexture(gbuffer, index: 1)
            renc.setFragmentTexture(probeTex, index: 2)
            renc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            renc.endEncoding()
        }

        // 6a. Volumetric light.
        var vol = VolumetricUniforms()
        vol.params = SIMD4<Float>(VolumetricLight.intensity, VolumetricLight.maxDistance,
                                  VolumetricLight.density + env.fogDensity * 0.5, VolumetricLight.heightFalloff)
        vol.phase = SIMD4<Float>(VolumetricLight.anisotropy, Float(VolumetricLight.steps), Renderer.farPlane, settings.volumetricLocal ? 1 : 0)
        vol.screen = SIMD4<Float>(Float(volumetrics.width), Float(volumetrics.height), env.rain, 0)
        if let venc = postEncoder(commandBuffer, target: volumetrics, label: "Volumetrics") {
            venc.setRenderPipelineState(volumetricPipeline)
            venc.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            venc.setFragmentBytes(&vol, length: MemoryLayout<VolumetricUniforms>.stride, index: 2)
            venc.setFragmentBuffer(slot.lights, offset: 0, index: 5)
            venc.setFragmentBuffer(slot.cells, offset: 0, index: 6)
            venc.setFragmentTexture(gbuffer, index: 0)
            venc.setFragmentTexture(shadowTexture, index: 1)
            venc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            venc.endEncoding()
        }

        // 6b. Post constants.
        var post = makePost(frame: frame, env: env, camera: camera, aspect: aspect, time: time)

        // 6c. Bloom.
        let halfW = Float(max(bloomA.width, 1)), halfH = Float(max(bloomA.height, 1))
        if let b = postEncoder(commandBuffer, target: bloomA, label: "BloomBright") {
            b.setRenderPipelineState(brightPipeline)
            b.setFragmentTexture(resolved, index: 0)
            b.setFragmentBytes(&post, length: MemoryLayout<PostUniforms>.stride, index: 1)
            b.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            b.endEncoding()
        }
        var blur = post
        blur.params.z = 1.0 / halfW; blur.params.w = 0
        if let b = postEncoder(commandBuffer, target: bloomB, label: "BloomBlurH") {
            b.setRenderPipelineState(blurPipeline)
            b.setFragmentTexture(bloomA, index: 0)
            b.setFragmentBytes(&blur, length: MemoryLayout<PostUniforms>.stride, index: 1)
            b.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            b.endEncoding()
        }
        blur.params.z = 0; blur.params.w = 1.0 / halfH
        if let b = postEncoder(commandBuffer, target: bloomA, label: "BloomBlurV") {
            b.setRenderPipelineState(blurPipeline)
            b.setFragmentTexture(bloomB, index: 0)
            b.setFragmentBytes(&blur, length: MemoryLayout<PostUniforms>.stride, index: 1)
            b.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            b.endEncoding()
        }

        // 6d. Auto exposure.
        if settings.autoExposure, let pipe = luminancePipeline, let cenc = commandBuffer.makeComputeCommandEncoder() {
            cenc.label = "Luminance"
            cenc.setComputePipelineState(pipe)
            cenc.setTexture(resolved, index: 0)
            cenc.setBuffer(adaptBuffer, offset: 0, index: 0)
            var p = SIMD4<Float>(min(max(lastFrameDelta, 1.0 / 240.0), 0.25), 0.02, 4.0, 0)
            cenc.setBytes(&p, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
            cenc.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            cenc.endEncoding()
        }

        // 6e. Depth of field.
        var dofInput: MTLTexture = dummy2D
        if settings.depthOfField, let denc = postEncoder(commandBuffer, target: dofTex, label: "DOF") {
            denc.setRenderPipelineState(dofPipeline)
            denc.setFragmentBytes(&post, length: MemoryLayout<PostUniforms>.stride, index: 1)
            denc.setFragmentTexture(resolved, index: 0)
            denc.setFragmentTexture(gbuffer, index: 1)
            denc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            denc.endEncoding()
            dofInput = dofTex
        } else {
            post.effects.y = 0
        }

        // 6f. Motion vectors (motion blur, MetalFX, frame generation).
        var motion: MTLTexture?
        if hasPrevFrame && (settings.motionBlur || useNeural || frameGenOn) {
            motion = encodeMotion(commandBuffer: commandBuffer, depth: depth, invVP: invCurrentVP, prevVP: prevVP)
        }
        if motion == nil { post.effects.x = 0 }

        // LUT.
        let lut = settings.colorGrading ? colorLUT(env: env) : nil
        if lut == nil { post.effects2.y = 0 }

        func bindComposite(_ c: MTLRenderCommandEncoder) {
            c.setFragmentBytes(&post, length: MemoryLayout<PostUniforms>.stride, index: 1)
            c.setFragmentBuffer(adaptBuffer, offset: 0, index: 2)
            c.setFragmentTexture(resolved, index: 0)
            c.setFragmentTexture(bloomA, index: 1)
            c.setFragmentTexture(reflected, index: 2)
            c.setFragmentTexture(volumetrics, index: 3)
            c.setFragmentTexture(dofInput, index: 4)
            c.setFragmentTexture(motion ?? dummy2D, index: 5)
            c.setFragmentTexture(lut ?? dummy3D, index: 6)
            c.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }

        // 7 + 8. Composite and output.
        var presentTexture: MTLTexture? = nil   // texture to copy into the drawable (nil = composite wrote the drawable)
        var realOutput: MTLTexture? = nil
        if frameGenOn {
            guard ensureOutputRing(width: outW, height: outH) else { return }
            outputRingIndex = (outputRingIndex + 1) % 3
            realOutput = outputRing[outputRingIndex]
        }
        if useNeural {
            guard let ldr = ensure(&ldrIntermediate, "LDRInternal", ldrFormat, iw, ih, [.renderTarget, .shaderRead]),
                  let final = realOutput ?? ensure(&ldrFinal, "NeuralFinal", ldrFormat, outW, outH, [.renderTarget, .shaderRead, .shaderWrite]) else { return }
            if let c = postEncoder(commandBuffer, target: ldr, label: "CompositeLDR") {
                c.setRenderPipelineState(compositePipelineLDR)
                bindComposite(c)
                c.endEncoding()
            }
            neuralOutputStage(commandBuffer: commandBuffer, np: np, ldr: ldr, final: final, depth: depth, motion: motion)
            presentTexture = final
        } else if let out = realOutput {
            if let c = postEncoder(commandBuffer, target: out, label: "Composite") {
                c.setRenderPipelineState(compositePipelineLDR)
                bindComposite(c)
                c.endEncoding()
            }
            presentTexture = out
        } else if let c = postEncoder(commandBuffer, target: drawable.texture, label: "Composite") {
            c.setRenderPipelineState(compositePipeline)
            bindComposite(c)
            c.endEncoding()
        }

        // Frame generation (the display cadence is unchanged; generated frames are shown on
        // the tick after a rendered frame, which the engine spends presenting instead of rendering).
        var keepAlive: [AnyObject] = []
        if frameGenOn, let cur = realOutput {
            let generate = neuralHooks?.frameGenShouldGenerate() ?? false
            switch np.frameGen {
            case .motionWarp:
                heldFrame = nil
                cvHeldIndex = nil
                if generate, let prev = lastRealOutput, let m = motion, let g = encodeWarp(commandBuffer, prev: prev, cur: cur, motion: m) {
                    presentTexture = g
                    pending = .texture(cur)
                    neuralHooks?.frameGenDidPresentGenerated(rife: false)
                } else {
                    presentTexture = cur
                }
            case .rife(let mw, let mh):
                // One rendered frame of delay: show the held frame, keep the new one.
                presentTexture = heldFrame ?? cur
                let curCV = copyToPixelBuffer(commandBuffer, from: cur, width: mw, height: mh)
                if generate, let prev = heldFrame, let curIdx = curCV, let prevIdx = cvHeldIndex, prevIdx != curIdx {
                    frameGenTag += 1
                    let tag = frameGenTag
                    pending = .rife(tag: tag, prev: prev, cur: cur, motion: motion)
                    let a = cvRing[prevIdx].buffer, b = cvRing[curIdx].buffer
                    commandBuffer.addCompletedHandler { [weak self] _ in
                        DispatchQueue.main.async { self?.neuralHooks?.frameGenSubmit(previous: a, current: b, tag: tag) }
                    }
                }
                if let i = curCV { keepAlive.append(cvRing[i].cv) }
                heldFrame = cur
                cvHeldIndex = curCV
            case .off:
                presentTexture = cur
            }
            lastRealOutput = cur
            lastMotion = motion
        } else {
            lastRealOutput = nil
            heldFrame = nil
            pending = nil
        }
        if let t = presentTexture { encodeCopy(commandBuffer, from: t, to: drawable.texture, label: "Present") }

        let useMTLFX = useNeural && np.useMetalFX
        let vp = frame.viewProjection
        let sem = inFlight
        commandBuffer.addCompletedHandler { [weak self] cb in
            _ = keepAlive
            let gpu = cb.gpuEndTime > cb.gpuStartTime ? cb.gpuEndTime - cb.gpuStartTime : 0
            sem.signal()
            DispatchQueue.main.async {
                guard let self else { return }
                self.lastGPUSeconds = gpu
                self.neuralHooks?.neuralFramePresented(internalWidth: iw, internalHeight: ih, outputWidth: outW, outputHeight: outH,
                                                       viewProjection: vp, useMetalFX: useMTLFX, gpuSeconds: gpu)
            }
        }
        if lastFrameTime > 0 { lastFrameDelta = max(time - lastFrameTime, 1.0 / 240.0) }
        lastFrameTime = time
        prevViewProjection = frame.viewProjection
        hasPrevFrame = true
        commandBuffer.present(drawable)
        committed = true
        commandBuffer.commit()
    }

    /// Presents the generated or held frame queued by the last rendered frame (no rendering).
    public func presentPending(in view: MTKView) {
        guard let p = pending else { return }
        pending = nil
        guard let drawable = view.currentDrawable, let commandBuffer = queue.makeCommandBuffer() else { return }
        commandBuffer.label = "EmberPresentGenerated"
        var keep: [AnyObject] = []
        switch p {
        case .texture(let t):
            encodeCopy(commandBuffer, from: t, to: drawable.texture, label: "PresentHeld")
        case .rife(let tag, let prev, let cur, let motion):
            if let pb = neuralHooks?.frameGenTakeGenerated(tag: tag), let made = metalTexture(for: pb) {
                keep.append(made.1)
                encodeCopy(commandBuffer, from: made.0, to: drawable.texture, label: "PresentRIFE")
                neuralHooks?.frameGenDidPresentGenerated(rife: true)
            } else if let m = motion, let g = encodeWarp(commandBuffer, prev: prev, cur: cur, motion: m) {
                encodeCopy(commandBuffer, from: g, to: drawable.texture, label: "PresentWarp")
                neuralHooks?.frameGenDidPresentGenerated(rife: false)
            } else {
                encodeCopy(commandBuffer, from: prev, to: drawable.texture, label: "PresentPrev")
            }
        }
        commandBuffer.addCompletedHandler { _ in _ = keep }
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    // MARK: - Frame generation helpers

    private func encodeWarp(_ commandBuffer: MTLCommandBuffer, prev: MTLTexture, cur: MTLTexture, motion: MTLTexture) -> MTLTexture? {
        guard let pipe = warpPipeline,
              let g = ensure(&generatedTexture, "Generated", ldrFormat, cur.width, cur.height, [.shaderRead, .shaderWrite, .renderTarget]),
              let cenc = commandBuffer.makeComputeCommandEncoder() else { return nil }
        cenc.label = "FrameGenWarp"
        cenc.setComputePipelineState(pipe)
        cenc.setTexture(prev, index: 0)
        cenc.setTexture(cur, index: 1)
        cenc.setTexture(motion, index: 2)
        cenc.setTexture(g, index: 3)
        var p = SIMD4<Float>(0.5, 0, 0, 0)
        cenc.setBytes(&p, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        dispatch2D(cenc, pipe, g.width, g.height)
        cenc.endEncoding()
        return g
    }

    private func metalTexture(for pb: CVPixelBuffer) -> (MTLTexture, CVMetalTexture)? {
        guard let cache = cvCache else { return nil }
        var cv: CVMetalTexture?
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let st = CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, pb, nil, .bgra8Unorm_srgb, w, h, 0, &cv)
        guard st == kCVReturnSuccess, let c = cv, let t = CVMetalTextureGetTexture(c) else { return nil }
        return (t, c)
    }

    /// Copies a rendered frame into the next model-sized BGRA pixel buffer; returns its ring index.
    private func copyToPixelBuffer(_ commandBuffer: MTLCommandBuffer, from src: MTLTexture, width: Int, height: Int) -> Int? {
        guard width > 0, height > 0 else { return nil }
        if cvRing.count != 3 || CVPixelBufferGetWidth(cvRing[0].buffer) != width || CVPixelBufferGetHeight(cvRing[0].buffer) != height {
            cvRing = []
            cvHeldIndex = nil
            for _ in 0..<3 {
                let attrs: [String: Any] = [
                    kCVPixelBufferMetalCompatibilityKey as String: true,
                    kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
                ]
                var pb: CVPixelBuffer?
                guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb) == kCVReturnSuccess,
                      let buffer = pb, let made = metalTexture(for: buffer) else { cvRing = []; return nil }
                cvRing.append((buffer, made.0, made.1))
            }
        }
        cvRingIndex = (cvRingIndex + 1) % cvRing.count
        encodeCopy(commandBuffer, from: src, to: cvRing[cvRingIndex].texture, label: "FrameGenCapture")
        return cvRingIndex
    }

    // MARK: - Probe

    private func encodeProbeFace(_ commandBuffer: MTLCommandBuffer, frame: FrameUniforms, eye: Vec3) {
        guard let w = world else { return }
        // Re-centre when the camera has moved far from the capture point (all faces refresh in 6 frames).
        let snapped = Vec3((eye.x / 8).rounded() * 8, max(eye.y, 1.5) + 1, (eye.z / 8).rounded() * 8)
        if !probeValid || EmberCore.length(snapped - probeCenter) > 24 { probeCenter = snapped }
        let faces: [(Vec3, Vec3)] = [(Vec3(1, 0, 0), Vec3(0, 1, 0)), (Vec3(-1, 0, 0), Vec3(0, 1, 0)),
                                     (Vec3(0, 1, 0), Vec3(0, 0, -1)), (Vec3(0, -1, 0), Vec3(0, 0, 1)),
                                     (Vec3(0, 0, 1), Vec3(0, 1, 0)), (Vec3(0, 0, -1), Vec3(0, 1, 0))]
        let face = probeFace
        probeFace = (probeFace + 1) % 6
        let (f, u) = faces[face]
        var proj = Mat4.perspective(fovYRadians: Float.pi / 2, aspect: 1, near: 0.3, far: 900)
        proj.c0.x = -proj.c0.x
        let view = Mat4.lookAt(eye: probeCenter, target: probeCenter + f, up: u)
        var pf = frame
        pf.viewProjection = proj * view
        pf.cameraPos = SIMD4<Float>(probeCenter.x, probeCenter.y, probeCenter.z, frame.cameraPos.w)
        let r = EmberCore.normalize(EmberCore.cross(f, u))
        pf.cameraForward = SIMD4<Float>(f.x, f.y, f.z, 1)
        pf.cameraRight = SIMD4<Float>(-r.x, -r.y, -r.z, 1)
        pf.cameraUp = SIMD4<Float>(u.x, u.y, u.z, frame.cameraUp.w)

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = probeCube
        pass.colorAttachments[0].slice = face
        pass.colorAttachments[0].level = 0
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = probeDepth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        enc.label = "ProbeFace\(face)"
        enc.setCullMode(.none)
        enc.setVertexBytes(&pf, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentBytes(&pf, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setRenderPipelineState(probeSkyPipeline)
        enc.setDepthStencilState(skyDepthState)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.setRenderPipelineState(probePipeline)
        enc.setDepthStencilState(sceneDepthState)
        enc.setVertexBuffer(w.vertexBuffer, offset: 0, index: 0)
        enc.setVertexBuffer(identityInstance, offset: 0, index: 4)
        let fr = Frustum(viewProjection: pf.viewProjection)
        for run in w.runs where !run.isDecal {
            var vis: [Int] = []
            for i in run.range {
                let rec = w.records[i]
                // Far stand-ins (and always-drawn ground/roads) keep the probe cheap.
                if rec.lod == 0 { continue }
                if LODSelect.distance(probeCenter, rec.bounds) > 600 { continue }
                if fr.intersects(rec.bounds) { vis.append(i) }
            }
            if vis.isEmpty { continue }
            let d = run.material.descriptor(in: textures)
            var uni = drawUniforms(d, shading: run.material.shading)
            enc.setVertexBytes(&uni, length: MemoryLayout<DrawUniforms>.stride, index: 2)
            enc.setFragmentBytes(&uni, length: MemoryLayout<DrawUniforms>.stride, index: 2)
            enc.setFragmentTexture(d.albedo, index: 0)
            enc.setFragmentTexture(d.emissive ?? textures.black, index: 2)
            w.draw(enc, records: vis)
        }
        enc.endEncoding()
        if let blit = commandBuffer.makeBlitCommandEncoder() {
            blit.label = "ProbeMips"
            blit.generateMipmaps(for: probeCube)
            blit.endEncoding()
        }
        if face == 5 { probeValid = true }
    }

    // MARK: - Shadows

    private func encodeShadows(_ commandBuffer: MTLCommandBuffer, frame: inout FrameUniforms, cascades: [ShadowCascade],
                               dynamics: [DynamicDraw], slot: FrameSlot, eye: Vec3) {
        let useGPU = settings.gpuCulling && cullPipeline != nil && slot.icbs.count == 3 && world != nil
        if useGPU, let w = world, let pipe = cullPipeline, let cenc = commandBuffer.makeComputeCommandEncoder() {
            cenc.label = "ShadowCull"
            cenc.setComputePipelineState(pipe)
            cenc.setBuffer(w.recordBuffer, offset: 0, index: 0)
            cenc.setBuffer(w.indexBuffer, offset: 0, index: 3)
            for c in 0..<3 {
                let fr = Frustum(viewProjection: cascades[c].viewProjection)
                var cu = CullUniforms()
                let pl = fr.planes
                if pl.count == 6 { cu.planes = (pl[0], pl[1], pl[2], pl[3], pl[4], pl[5]) }
                cu.camera = SIMD4<Float>(eye.x, eye.y, eye.z, StaticWorld.lodDistance)
                cu.info = SIMD4<UInt32>(UInt32(w.records.count), UInt32(c + 1), 0, 0)
                slot.cullUniforms[c].contents().copyMemory(from: &cu, byteCount: MemoryLayout<CullUniforms>.stride)
                cenc.setBuffer(slot.cullUniforms[c], offset: 0, index: 1)
                cenc.setBuffer(slot.icbArgs[c], offset: 0, index: 2)
                cenc.useResource(slot.icbs[c], usage: .write)
                let tw = pipe.threadExecutionWidth
                cenc.dispatchThreads(MTLSize(width: w.records.count, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: tw, height: 1, depth: 1))
            }
            cenc.endEncoding()
        }
        for c in 0..<3 {
            let pass = MTLRenderPassDescriptor()
            pass.depthAttachment.texture = shadowTexture
            pass.depthAttachment.slice = c
            pass.depthAttachment.loadAction = .clear
            pass.depthAttachment.storeAction = .store
            pass.depthAttachment.clearDepth = 1.0
            guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { continue }
            enc.label = "ShadowCascade\(c)"
            enc.setRenderPipelineState(shadowPipeline)
            enc.setDepthStencilState(sceneDepthState)
            enc.setCullMode(.none)
            enc.setDepthBias(0.0005 * Float(c + 1), slopeScale: 1.6, clamp: 0.01)
            enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            var sp = ShadowPassUniforms(viewProjection: cascades[c].viewProjection, params: SIMD4<Float>(Float(c), 0, 0, 0))
            enc.setVertexBytes(&sp, length: MemoryLayout<ShadowPassUniforms>.stride, index: 3)
            if let w = world {
                enc.setVertexBuffer(w.vertexBuffer, offset: 0, index: 0)
                enc.setVertexBuffer(identityInstance, offset: 0, index: 4)
                var u = DrawUniforms()
                if useGPU {
                    // Foliage sway is not applied in the GPU-culled path (one shared DrawUniforms).
                    enc.setVertexBytes(&u, length: MemoryLayout<DrawUniforms>.stride, index: 2)
                    enc.useResource(w.indexBuffer, usage: .read, stages: .vertex)
                    enc.executeCommandsInBuffer(slot.icbs[c], range: 0..<w.records.count)
                } else {
                    let fr = Frustum(viewProjection: cascades[c].viewProjection)
                    for run in w.runs where !run.isDecal {
                        let vis = w.visible(run: run, frustum: fr, camera: eye, shadowPass: true)
                        if vis.isEmpty { continue }
                        u.material = run.material.shading.material
                        enc.setVertexBytes(&u, length: MemoryLayout<DrawUniforms>.stride, index: 2)
                        w.draw(enc, records: vis)
                    }
                }
            }
            // Vehicles and people only in the two near cascades.
            if c < 2 {
                for dd in dynamics where dd.castsShadow {
                    var u = DrawUniforms()
                    u.model = dd.uniforms.model
                    enc.setVertexBytes(&u, length: MemoryLayout<DrawUniforms>.stride, index: 2)
                    enc.setVertexBuffer(dd.mesh.vertexBuffer, offset: 0, index: 0)
                    enc.setVertexBuffer(dd.instanceBuffer, offset: dd.instanceOffset, index: 4)
                    enc.drawIndexedPrimitives(type: .triangle, indexCount: dd.mesh.indexCount, indexType: .uint32, indexBuffer: dd.mesh.indexBuffer,
                                              indexBufferOffset: 0, instanceCount: dd.instanceCount)
                }
            }
            enc.endEncoding()
        }
    }

    // MARK: - Dynamic draws

    private struct DynamicDraw {
        var mesh: StaticMesh
        var descriptor: MaterialDescriptor?
        var uniforms: DrawUniforms
        var instanceBuffer: MTLBuffer
        var instanceOffset: Int
        var instanceCount: Int
        var castsShadow: Bool
    }

    /// Writes instances into the frame's instance buffer; returns the byte offset.
    private func upload(_ list: [InstanceData], slot: FrameSlot) -> Int? {
        guard !list.isEmpty, instanceCursor + list.count <= Renderer.maxInstances else { return nil }
        let stride = MemoryLayout<InstanceData>.stride
        let offset = instanceCursor * stride
        list.withUnsafeBytes { raw in
            if let b = raw.baseAddress { (slot.instances.contents() + offset).copyMemory(from: b, byteCount: raw.count) }
        }
        instanceCursor += list.count
        return offset
    }

    private func buildDynamicDraws(snapshot: SessionSnapshot, eye: Vec3, slot: FrameSlot) -> [DynamicDraw] {
        var out: [DynamicDraw] = []
        let white = SIMD3<Float>(1, 1, 1)

        // Vehicles, grouped by model and LOD.
        var bySpec: [Int: [VehicleSnapshot]] = [:]
        for v in snapshot.vehicles {
            let n = VehicleCatalog.count
            bySpec[((v.specIndex % n) + n) % n, default: []].append(v)
        }
        for (spec, list) in bySpec.sorted(by: { $0.key < $1.key }) {
            let set = vehicleMeshes(for: spec)
            func inst(_ v: VehicleSnapshot) -> InstanceData {
                let beacon: Float = v.emergency ? (v.flash ? 1 : 2) : 0
                return InstanceData(model: v.model, tint: SIMD4<Float>(v.paint.x, v.paint.y, v.paint.z, 1),
                                    params: SIMD4<Float>(v.dirt, v.damage, v.brakeLights ? 1 : 0, beacon))
            }
            var near: [InstanceData] = [], far: [InstanceData] = []
            for v in list {
                let p = v.model.transformPoint(Vec3(0, 0, 0))
                if EmberCore.length(p - eye) > VehicleMeshBuilder.lodDistance { far.append(inst(v)) } else { near.append(inst(v)) }
            }
            let nearOff = upload(near, slot: slot), farOff = upload(far, slot: slot)
            for part in set.body {
                let d = part.part.descriptor(paint: white, brakeLights: false, flash: part.part == .beaconRed, emergency: true, textures: textures)
                let u = drawUniforms(d, shading: part.part.shading)
                if let off = nearOff {
                    out.append(DynamicDraw(mesh: part.mesh, descriptor: d, uniforms: u, instanceBuffer: slot.instances, instanceOffset: off, instanceCount: near.count, castsShadow: part.part != .glass))
                }
                if let off = farOff {
                    out.append(DynamicDraw(mesh: part.lod1 ?? part.mesh, descriptor: d, uniforms: u, instanceBuffer: slot.instances, instanceOffset: off, instanceCount: far.count, castsShadow: part.part != .glass))
                }
            }
            // Wheels: one instance list per wheel position (spin and steering per vehicle).
            for wheel in set.wheels {
                let wl = list.map { v -> InstanceData in
                    var m = v.model * Mat4.translation(wheel.pivot)
                    if wheel.front { m = m * Mat4.rotationY(v.steerAngle) }
                    m = m * Mat4.rotationX(v.wheelSpin)
                    return InstanceData(model: m, tint: SIMD4<Float>(1, 1, 1, 0), params: SIMD4<Float>(v.dirt, 0, 0, 0))
                }
                guard let off = upload(wl, slot: slot) else { continue }
                for (part, mesh) in wheel.parts {
                    let d = part.descriptor(paint: white, brakeLights: false, flash: false, emergency: false, textures: textures)
                    out.append(DynamicDraw(mesh: mesh, descriptor: d, uniforms: drawUniforms(d, shading: part.shading), instanceBuffer: slot.instances,
                                           instanceOffset: off, instanceCount: wl.count, castsShadow: true))
                }
            }
        }

        // People, grouped by body, part, layer and LOD.
        struct CharKey: Hashable { let body: Int; let part: RigPart; let layer: RigLayer; let far: Bool }
        var groups: [CharKey: [InstanceData]] = [:]
        var order: [CharKey] = []
        for c in snapshot.characters {
            let p = c.root.transformPoint(Vec3(0, 0, 0))
            let isFar = EmberCore.length(p - eye) > CharacterMeshBuilder.lodDistance
            for part in c.parts {
                let k = CharKey(body: c.bodyIndex, part: part.part, layer: part.layer, far: isFar)
                if groups[k] == nil { order.append(k) }
                groups[k, default: []].append(InstanceData(model: c.root * part.model))
            }
        }
        for k in order {
            guard let list = groups[k] else { continue }
            let body = characterBody(k.body)
            guard let meshes = characterMesh(bodyIndex: k.body, body: body, part: k.part, layer: k.layer),
                  let off = upload(list, slot: slot) else { continue }
            let d = CharacterMeshBuilder.descriptor(body: body, layer: k.layer, textures: textures)
            let model: ShadingModel
            switch k.layer {
            case .skin: model = .skin
            case .hair, .hairSide: model = .hair
            default: model = .standard
            }
            let u = drawUniforms(d, shading: (SIMD4<Float>(model.rawValue, 0, 0, 0), SIMD4<Float>(0, 0, 0, 0)))
            out.append(DynamicDraw(mesh: k.far ? (meshes.far ?? meshes.near) : meshes.near, descriptor: d, uniforms: u,
                                   instanceBuffer: slot.instances, instanceOffset: off, instanceCount: list.count, castsShadow: k.layer != .eyes))
        }

        // First-person / held weapon and muzzle flash.
        if let w = snapshot.weapon {
            for (part, mesh) in weaponMeshes(for: w.weaponIndex) {
                let d = part.descriptor(textures: textures)
                var u = drawUniforms(d, shading: (SIMD4<Float>(ShadingModel.standard.rawValue, 0, 0, 0), SIMD4<Float>(0, 0, 0.2, 0)))
                u.model = w.model
                out.append(DynamicDraw(mesh: mesh, descriptor: d, uniforms: u, instanceBuffer: identityInstance, instanceOffset: 0, instanceCount: 1, castsShadow: true))
            }
            if w.muzzleFlash > 0.04, let muzzle = muzzleMesh {
                let kind = WeaponCatalog.all[((w.weaponIndex % WeaponCatalog.count) + WeaponCatalog.count) % WeaponCatalog.count].kind
                let flash = w.muzzleFlash
                let s = 0.7 + 1.1 * flash
                let m = w.model * Mat4.translation(Vec3(0, 0.074, muzzleOffset(kind))) * Mat4.scale(Vec3(s, s, s + flash * 0.8))
                let d = MaterialDescriptor(albedo: textures.white, normal: nil, emissive: textures.white,
                                           baseColor: SIMD4<Float>(1.0, 0.72, 0.32, 1), roughness: 0.5, metallic: 0,
                                           hasAlbedo: false, hasNormal: false, emissiveStrength: 5.0 + 9.0 * flash)
                var u = drawUniforms(d, shading: (SIMD4<Float>(ShadingModel.emissiveOnly.rawValue, 0, 0, 0), SIMD4<Float>(0, 0, 0, 0)))
                u.model = m
                out.append(DynamicDraw(mesh: muzzle, descriptor: d, uniforms: u, instanceBuffer: identityInstance, instanceOffset: 0, instanceCount: 1, castsShadow: false))
            }
        }
        return out
    }

    // MARK: - Material helpers

    private func drawUniforms(_ d: MaterialDescriptor, shading: (material: SIMD4<Float>, material2: SIMD4<Float>)) -> DrawUniforms {
        var u = DrawUniforms(
            model: .identity,
            baseColor: d.baseColor,
            pbr: SIMD4<Float>(d.hasAlbedo ? 1 : 0, d.hasNormal ? 1 : 0, d.roughness, d.metallic),
            emissive: SIMD4<Float>(d.emissiveColor.x, d.emissiveColor.y, d.emissiveColor.z, d.emissiveStrength),
            extra: SIMD4<Float>(d.tiling, d.normalStrength, d.aoStrength, d.hasORM ? 1 : 0)
        )
        u.material = shading.material
        u.material2 = shading.material2
        if !settings.parallax || d.height == nil { u.material.w = 0 }
        return u
    }

    private func bindMaterial(_ enc: MTLRenderCommandEncoder, _ d: MaterialDescriptor, _ u: inout DrawUniforms) {
        enc.setVertexBytes(&u, length: MemoryLayout<DrawUniforms>.stride, index: 2)
        enc.setFragmentBytes(&u, length: MemoryLayout<DrawUniforms>.stride, index: 2)
        enc.setFragmentTexture(d.albedo, index: 0)
        enc.setFragmentTexture(d.normal ?? textures.white, index: 1)
        enc.setFragmentTexture(d.emissive ?? textures.black, index: 2)
        enc.setFragmentTexture(d.orm ?? textures.white, index: 4)
        enc.setFragmentTexture(d.height ?? textures.white, index: 6)
    }

    // MARK: - Colour grading LUT

    private func colorLUT(env: EnvironmentState) -> MTLTexture? {
        let params = ColorGrading.params(for: env)
        if let t = lutTexture, let p = lutParams, p == params { return t }
        let size = 32
        let data = ColorGrading.makeLUT(size: size, params: params)
        guard data.count >= size * size * size * 4 else { return lutTexture }
        if lutTexture == nil {
            let d = MTLTextureDescriptor()
            d.textureType = .type3D
            d.pixelFormat = .rgba16Float
            d.width = size; d.height = size; d.depth = size
            d.usage = [.shaderRead]
            d.storageMode = .shared
            lutTexture = device.makeTexture(descriptor: d)
            lutTexture?.label = "GradingLUT"
        }
        guard let t = lutTexture else { return nil }
        var halves = [UInt16](repeating: 0, count: data.count)
        for i in 0..<data.count { halves[i] = Renderer.half(data[i]) }
        halves.withUnsafeBytes { raw in
            t.replace(region: MTLRegionMake3D(0, 0, 0, size, size, size), mipmapLevel: 0, slice: 0, withBytes: raw.baseAddress!,
                      bytesPerRow: size * 8, bytesPerImage: size * size * 8)
        }
        lutParams = params
        return t
    }

    /// Float -> IEEE half (round to nearest, no NaN handling needed for colour data).
    static func half(_ f: Float) -> UInt16 {
        let bits = f.bitPattern
        let sign = UInt16((bits >> 16) & 0x8000)
        let exp = Int((bits >> 23) & 0xFF) - 127 + 15
        let mant = bits & 0x7FFFFF
        if exp <= 0 {
            if exp < -10 { return sign }
            let m = (mant | 0x800000) >> UInt32(1 - exp)
            return sign | UInt16((m + 0x1000) >> 13)
        }
        if exp >= 31 { return sign | 0x7C00 }
        let r = UInt32(exp) << 10 | ((mant + 0x1000) >> 13)
        return sign | UInt16(min(r, 0x7BFF))
    }

    // MARK: - Neural output stage

    private var metalFXScaler: AnyObject?
    private var metalFXEnabled = false
    private var metalFXHistoryValid = false
    private var lastFrameTime: Float = 0
    private var lastFrameDelta: Float = 1.0 / 60.0
    private var lastJitterNDC: SIMD2<Float> = .zero
    public private(set) var lastGPUSeconds: Double = 0

    /// Matches `MotionUniforms` in Shaders.metal.
    private struct MotionUniforms {
        var invCurrentViewProjection: Mat4
        var prevViewProjection: Mat4
        var scissor: SIMD4<Float>
    }

    /// MetalFX temporal upscale (or resample fallback) into `final`, then the detail pass.
    private func neuralOutputStage(commandBuffer: MTLCommandBuffer, np: NeuralRenderParams, ldr: MTLTexture, final: MTLTexture, depth: MTLTexture, motion: MTLTexture?) {
        if np.useMetalFX, let m = motion, encodeMetalFX(commandBuffer: commandBuffer, input: ldr, depth: depth, motion: m, output: final) {
            // MetalFX wrote `final`.
        } else {
            encodeBilinear(commandBuffer: commandBuffer, from: ldr, to: final)
        }
        if np.useDetail, let detailPipe = detailPipeline,
           let scratch = ensure(&ldrScratch, "NeuralScratch", final.pixelFormat, final.width, final.height, [.shaderRead, .shaderWrite]) {
            computePass(commandBuffer: commandBuffer, pipeline: detailPipe, input: final, output: scratch, label: "NeuralDetail",
                        params: SIMD4<Float>(np.detailAmount, 0, 0, 0), width: final.width, height: final.height)
            blitCopy(commandBuffer: commandBuffer, from: scratch, to: final)
        }
    }

    private func dispatch2D(_ cenc: MTLComputeCommandEncoder, _ pipe: MTLComputePipelineState, _ w: Int, _ h: Int) {
        let tw = pipe.threadExecutionWidth, th = max(1, pipe.maxTotalThreadsPerThreadgroup / tw)
        cenc.dispatchThreads(MTLSize(width: max(w, 1), height: max(h, 1), depth: 1), threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
    }

    private func computePass(commandBuffer: MTLCommandBuffer, pipeline: MTLComputePipelineState, input: MTLTexture, output: MTLTexture, label: String, params: SIMD4<Float>, width: Int, height: Int) {
        guard let cenc = commandBuffer.makeComputeCommandEncoder() else { return }
        cenc.label = label
        cenc.setComputePipelineState(pipeline)
        cenc.setTexture(input, index: 0)
        cenc.setTexture(output, index: 1)
        var p = params
        cenc.setBytes(&p, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        dispatch2D(cenc, pipeline, width, height)
        cenc.endEncoding()
    }

    private func blitCopy(commandBuffer: MTLCommandBuffer, from src: MTLTexture, to dst: MTLTexture) {
        guard let blit = commandBuffer.makeBlitCommandEncoder() else { return }
        blit.copy(from: src, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: min(src.width, dst.width), height: min(src.height, dst.height), depth: 1),
                  to: dst, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()
    }

    /// Motion vectors in input pixels from the current depth (current and previous VP).
    private func encodeMotion(commandBuffer: MTLCommandBuffer, depth: MTLTexture, invVP: Mat4, prevVP: Mat4) -> MTLTexture? {
        guard let pipe = motionPipeline else { return nil }
        let w = depth.width, h = depth.height
        guard let motion = makeTexture("Motion", format: .rgba16Float, width: w, height: h, usage: [.shaderRead, .shaderWrite]),
              let cenc = commandBuffer.makeComputeCommandEncoder() else { return nil }
        cenc.label = "NeuralMotion"
        cenc.setComputePipelineState(pipe)
        cenc.setTexture(depth, index: 0)
        cenc.setTexture(motion, index: 1)
        var m = MotionUniforms(invCurrentViewProjection: invVP, prevViewProjection: prevVP, scissor: SIMD4<Float>(Float(w), Float(h), 0, 0))
        cenc.setBytes(&m, length: MemoryLayout<MotionUniforms>.stride, index: 0)
        dispatch2D(cenc, pipe, w, h)
        cenc.endEncoding()
        return motion
    }

    /// MetalFX temporal upscale (LDR internal -> full-size output). Returns false and leaves the
    /// caller to run the resample fallback when MetalFX is not available for this device/size.
    private func encodeMetalFX(commandBuffer: MTLCommandBuffer, input: MTLTexture, depth: MTLTexture, motion: MTLTexture, output: MTLTexture) -> Bool {
        #if os(iOS) && !targetEnvironment(simulator)
        guard metalFXEnabled else { return false }
        if let s = metalFXScaler as? MTLFXTemporalScaler,
           s.inputWidth == input.width, s.inputHeight == input.height, s.outputWidth == output.width, s.outputHeight == output.height {
            configureMetalFX(s, input: input, depth: depth, motion: motion, output: output)
            s.encode(commandBuffer: commandBuffer)
            return true
        }
        let d = MTLFXTemporalScalerDescriptor()
        d.inputWidth = input.width; d.inputHeight = input.height
        d.outputWidth = output.width; d.outputHeight = output.height
        d.colorTextureFormat = input.pixelFormat
        d.depthTextureFormat = depth.pixelFormat
        d.motionTextureFormat = motion.pixelFormat
        d.outputTextureFormat = output.pixelFormat
        d.isInputContentPropertiesEnabled = false
        guard let s = d.makeTemporalScaler(device: device) else { return false }
        metalFXScaler = s
        metalFXHistoryValid = false
        configureMetalFX(s, input: input, depth: depth, motion: motion, output: output)
        s.encode(commandBuffer: commandBuffer)
        return true
        #else
        return false
        #endif
    }

    #if os(iOS) && !targetEnvironment(simulator)
    private func configureMetalFX(_ s: MTLFXTemporalScaler, input: MTLTexture, depth: MTLTexture, motion: MTLTexture, output: MTLTexture) {
        s.colorTexture = input
        s.depthTexture = depth
        s.motionTexture = motion
        s.outputTexture = output
        // Motion vectors are in input pixels; the scaler wants UV-space motion.
        s.motionVectorScaleX = Float(input.width)
        s.motionVectorScaleY = Float(input.height)
        // Cancel the sub-pixel jitter applied to the projection (NDC offset -> pixel offset).
        s.jitterOffsetX = lastJitterNDC.x * 0.5 * Float(input.width)
        s.jitterOffsetY = lastJitterNDC.y * 0.5 * Float(input.height)
        s.isDepthReversed = false
        s.preExposure = 1.0
        s.reset = !metalFXHistoryValid
        s.fence = nil
        metalFXHistoryValid = true
    }
    #endif

    /// Resample fallback (the detail kernel with amount 0 resamples to the output size).
    private func encodeBilinear(commandBuffer: MTLCommandBuffer, from src: MTLTexture, to dst: MTLTexture) {
        if src.width != dst.width || src.height != dst.height {
            if let pipe = detailPipeline {
                computePass(commandBuffer: commandBuffer, pipeline: pipe, input: src, output: dst, label: "NeuralResample",
                            params: .zero, width: dst.width, height: dst.height)
            } else {
                encodeCopy(commandBuffer, from: src, to: dst, label: "Resample")
            }
            return
        }
        blitCopy(commandBuffer: commandBuffer, from: src, to: dst)
    }

    // MARK: - Encoders

    private func postEncoder(_ commandBuffer: MTLCommandBuffer, target: MTLTexture, label: String) -> MTLRenderCommandEncoder? {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass)
        enc?.label = label
        return enc
    }

    // MARK: - Dynamic mesh caches

    private func vehicleMeshes(for specIndex: Int) -> VehicleMeshSet {
        let n = VehicleCatalog.count
        let idx = ((specIndex % n) + n) % n
        if let cached = vehicleMeshes[idx] { return cached }
        let built = VehicleMeshBuilder.build(spec: VehicleCatalog.all[idx], device: device)
        vehicleMeshes[idx] = built
        return built
    }

    private func weaponMeshes(for weaponIndex: Int) -> [(part: WeaponPart, mesh: StaticMesh)] {
        let n = WeaponCatalog.count
        let idx = ((weaponIndex % n) + n) % n
        if let cached = weaponMeshes[idx] { return cached }
        let built = WeaponMeshBuilder.build(weaponIndex: idx, device: device)
        weaponMeshes[idx] = built
        return built
    }

    private func characterMesh(bodyIndex: Int, body: CharacterBody, part: RigPart, layer: RigLayer) -> (near: StaticMesh, far: StaticMesh?)? {
        let key = CharacterMeshKey(body: bodyIndex, part: part, layer: layer)
        if let cached = characterMeshes[key] { return cached }
        if characterMissing.contains(key) { return nil }
        if let mesh = CharacterMeshBuilder.buildLOD(body: body, part: part, layer: layer, device: device) {
            characterMeshes[key] = mesh
            return mesh
        }
        characterMissing.insert(key)
        return nil
    }

    private func muzzleOffset(_ kind: WeaponKind) -> Float {
        switch kind {
        case .pistol: return 0.21
        case .revolver: return 0.26
        case .smg: return 0.30
        case .shotgun: return 0.59
        case .rifle: return 0.76
        case .carbine: return 0.62
        }
    }

    // MARK: - Frame constants

    private func makeFrame(camera: CameraState, aspect: Float, time: Float, jitter: SIMD2<Float>, env: EnvironmentState, width: Int, height: Int) -> FrameUniforms {
        let fov = camera.fovYDegrees * Float.pi / 180
        let view = Mat4.lookAt(eye: camera.eye, target: camera.target, up: Vec3(0, 1, 0))
        var proj = Mat4.perspective(fovYRadians: fov, aspect: aspect, near: 0.2, far: Renderer.farPlane)
        if jitter.x != 0 || jitter.y != 0 {
            proj.c2.x += jitter.x
            proj.c2.y += jitter.y
        }
        let tanHalf = ftan(fov * 0.5)
        var f = FrameUniforms()
        f.viewProjection = proj * view
        f.cameraPos = SIMD4<Float>(camera.eye.x, camera.eye.y, camera.eye.z, time)
        let fwd = EmberCore.normalize(camera.target - camera.eye)
        let right = EmberCore.normalize(EmberCore.cross(fwd, Vec3(0, 1, 0)))
        let up = EmberCore.cross(right, fwd)
        f.cameraForward = SIMD4<Float>(fwd.x, fwd.y, fwd.z, tanHalf * aspect)
        f.cameraRight = SIMD4<Float>(right.x, right.y, right.z, tanHalf)
        f.cameraUp = SIMD4<Float>(up.x, up.y, up.z, Renderer.farPlane)

        let l = env.lightDirection, s = env.sunDirection, m = env.moonDirection
        f.sunDir = SIMD4<Float>(l.x, l.y, l.z, env.lightIntensity)
        f.sunColor = SIMD4<Float>(env.lightColor.x, env.lightColor.y, env.lightColor.z, 1)
        f.skyColor = SIMD4<Float>(env.skyZenith.x, env.skyZenith.y, env.skyZenith.z, env.ambientIntensity)
        f.groundColor = SIMD4<Float>(env.groundColor.x, env.groundColor.y, env.groundColor.z, probeValid ? 1 : 0)
        f.fogColor = SIMD4<Float>(env.fogColor.x, env.fogColor.y, env.fogColor.z, max(env.fogDensity, 0.00025))
        let sunVis = smoothstep(-0.02, 0.06, s.y) * (1 - env.cloudCover * 0.85)
        f.horizonColor = SIMD4<Float>(env.skyHorizon.x, env.skyHorizon.y, env.skyHorizon.z, sunVis)
        let clearNight = env.night * (1 - env.cloudCover)
        f.sunTrue = SIMD4<Float>(s.x, s.y, s.z, clearNight)
        f.moonDir = SIMD4<Float>(m.x, m.y, m.z, clearNight)
        f.env = SIMD4<Float>(env.wetness, env.rain, env.cloudCover, env.night)
        f.env2 = SIMD4<Float>(env.puddles, env.lightning, env.wind, env.hours)
        f.screen = SIMD4<Float>(Float(width), Float(height), 1 / Float(max(width, 1)), 1 / Float(max(height, 1)))
        return f
    }

    private func makePost(frame: FrameUniforms, env: EnvironmentState, camera: CameraState, aspect: Float, time: Float) -> PostUniforms {
        var p = PostUniforms()
        p.params = SIMD4<Float>(1.05 * powf(2, env.exposureBias), 0.4, 0, 0)
        p.params2 = SIMD4<Float>(1.8, 0.6, aspect, 0.28)
        p.effects = SIMD4<Float>(settings.motionBlur ? 0.5 : 0, settings.depthOfField ? 1 : 0, settings.lensFlare ? 1 : 0, settings.filmGrain ? 1 : 0)
        p.effects2 = SIMD4<Float>(settings.chromaticAberration ? 1 : 0, settings.colorGrading ? 1 : 0, time, settings.autoExposure ? 0.6 : 0)
        let focus = EmberCore.length(camera.target - camera.eye)
        p.dof = SIMD4<Float>(max(focus, 2), 140, Renderer.farPlane, settings.rainOverlay ? env.rain : 0)
        // Sun position on screen for flares.
        let s = env.sunDirection
        let sp = Vec4(camera.eye.x + s.x * 1000, camera.eye.y + s.y * 1000, camera.eye.z + s.z * 1000, 1)
        let vp = frame.viewProjection
        let clip = vp.c0 * sp.x + vp.c1 * sp.y + vp.c2 * sp.z + vp.c3 * sp.w
        var visible: Float = 0
        var uv = SIMD2<Float>(0.5, 0.5)
        if clip.w > 0 {
            let ndc = SIMD2<Float>(clip.x / clip.w, clip.y / clip.w)
            uv = SIMD2<Float>(ndc.x * 0.5 + 0.5, 0.5 - ndc.y * 0.5)
            let inside: Float = (abs(ndc.x) < 1.2 && abs(ndc.y) < 1.2) ? 1 : 0
            visible = inside * frame.horizonColor.w
        }
        p.sun = SIMD4<Float>(uv.x, uv.y, visible, 0.35)
        return p
    }
}

/// Shading parameters for vehicle parts (DrawUniforms.material / material2).
extension VehiclePart {
    var shading: (material: SIMD4<Float>, material2: SIMD4<Float>) {
        func p(_ m: ShadingModel, role: Float = 0, grime: Float = 0, night: Float = 0, clearcoat: Float = 0, flake: Float = 0) -> (SIMD4<Float>, SIMD4<Float>) {
            (SIMD4<Float>(m.rawValue, role, grime, 0), SIMD4<Float>(0.3, night, clearcoat, flake))
        }
        switch self {
        case .paint: return p(.carPaint, clearcoat: 1, flake: 0.5)
        case .stripeRed: return p(.standard, clearcoat: 0.8)
        case .glass: return p(.glass)
        case .chrome: return p(.standard, clearcoat: 0.3)
        case .trim, .cargo: return p(.standard, grime: 0.2)
        case .rubber: return p(.standard, grime: 0.4)
        case .lightWhite: return p(.standard, clearcoat: 0.6)
        case .lightRed: return p(.standard, role: 1, clearcoat: 0.6)
        case .beaconRed: return p(.standard, role: 2)
        case .beaconBlue: return p(.standard, role: 3)
        case .sign: return p(.standard)
        }
    }
}
