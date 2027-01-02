// Metal renderer: shadow map pass, HDR scene pass (MSAA into rgba16Float, plus a G-buffer
// target with octahedral normals, roughness and linear depth), a half-resolution reflection
// pass that marches one reflection ray per pixel, a half-resolution volumetric light pass
// that marches the view ray through height fog against the sun shadow map, bloom (bright
// pass + separable blur) and a composite pass (reflections, volumetric light, ACES tonemap,
// vignette) into the drawable. All work is encoded on the main thread from MTKView's draw
// callback.
import Foundation
import Metal
import MetalKit
import simd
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

/// Six normalized clip-space planes used for coarse sphere culling of vehicles and characters.
private struct ViewFrustum {
    private var planes: [SIMD4<Float>] = []

    init(viewProjection vp: Mat4) {
        let c0 = vp.c0, c1 = vp.c1, c2 = vp.c2, c3 = vp.c3
        func normalizePlane(_ v: SIMD4<Float>) -> SIMD4<Float> {
            let n = SIMD3<Float>(v.x, v.y, v.z)
            let len = max(EmberCore.length(n), 1e-6)
            return SIMD4<Float>(v.x / len, v.y / len, v.z / len, v.w / len)
        }
        planes = [
            normalizePlane(c3 + c0),   // left
            normalizePlane(c3 - c0),   // right
            normalizePlane(c3 + c1),   // bottom
            normalizePlane(c3 - c1),   // top
            normalizePlane(c2),        // near (Metal z >= 0)
            normalizePlane(c3 - c2)    // far
        ]
    }

    func intersects(center: Vec3, radius: Float) -> Bool {
        for p in planes {
            if p.x * center.x + p.y * center.y + p.z * center.z + p.w < -radius { return false }
        }
        return true
    }
}

public final class Renderer {
    public static let shadowSize = 2048
    public static let nearShadowSize = 1024
    public static let nearPlane: Float = 0.2
    public static let farPlane: Float = 3500

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let textures: TextureLibrary
    private let scenePipeline: MTLRenderPipelineState
    private let skyPipeline: MTLRenderPipelineState
    private let shadowPipeline: MTLRenderPipelineState
    private let brightPipeline: MTLRenderPipelineState
    private let blurPipeline: MTLRenderPipelineState
    private let compositePipeline: MTLRenderPipelineState
    private let ssrPipeline: MTLRenderPipelineState
    private let volumetricPipeline: MTLRenderPipelineState
    private let ssaoPipeline: MTLRenderPipelineState
    private let sceneDepthState: MTLDepthStencilState
    private let skyDepthState: MTLDepthStencilState
    private let shadowDepthState: MTLDepthStencilState
    private let shadowTexture: MTLTexture
    private let nearShadowTexture: MTLTexture
    private let staticBatches: [(material: SceneMaterial, mesh: StaticMesh)]
    private let drawableFormat: MTLPixelFormat
    private let samples: Int
    private let sunAzimuth: Vec3
    private let moonDir: Vec3
    private let shadowHalfExtent: Float = 70
    private let nearShadowHalfExtent: Float = 16

    /// Neural pipeline hooks, set by the app target. Optional: the renderer works without them.
    public var neuralHooks: NeuralRenderHooks?

    // Output stage targets (full drawable size).
    private var compositePipelineLDR: MTLRenderPipelineState?
    private var copyPipeline: MTLRenderPipelineState?
    private var neuralSRPresentPipeline: MTLRenderPipelineState?
    private var gbufferResolvePipeline: MTLComputePipelineState?
    private var prevViewProjection: Mat4 = .identity
    private var hasPrevFrame = false
    private var jitterX: Float = 0
    private var jitterY: Float = 0

    // Offscreen render targets, recreated when the drawable size changes.
    private var targetWidth = 0
    private var targetHeight = 0
    private var sceneMSAA: MTLTexture?
    private var sceneResolved: MTLTexture?
    private var depthTarget: MTLTexture?
    private var depthResolvedTarget: MTLTexture?
    private var gbufferMSAA: MTLTexture?
    private var gbufferResolved: MTLTexture?
    private var reflectionTarget: MTLTexture?
    private var volumetricTarget: MTLTexture?
    private var ssaoTarget: MTLTexture?
    private var bloomA: MTLTexture?
    private var bloomB: MTLTexture?
    private var prevCameraEye: Vec3?
    private var prevCameraForward: Vec3?

    // Dynamic mesh caches.
    private var vehicleMeshes: [Int: [(part: VehiclePart, mesh: StaticMesh)]] = [:]
    private var characterMeshes: [CharacterMeshKey: StaticMesh] = [:]
    private var characterMissing: Set<CharacterMeshKey> = []
    private var weaponMeshes: [Int: [(part: WeaponPart, mesh: StaticMesh)]] = [:]
    private var muzzleMesh: StaticMesh?
    private var loggedFirstFrame = false

    public init(device: MTLDevice, city: CityModel, colorPixelFormat: MTLPixelFormat, sampleCount: Int) throws {
        self.device = device
        self.drawableFormat = colorPixelFormat
        self.sunAzimuth = EmberCore.normalize(Vec3(-0.62, 0, -0.48))
        self.moonDir = EmberCore.normalize(Vec3(0.42, 0.62, 0.36))
        let requested = Swift.max(1, sampleCount)
        self.samples = device.supportsTextureSampleCount(requested) ? requested : 1

        guard let queue = device.makeCommandQueue() else { throw RendererError.noCommandQueue }
        self.queue = queue
        guard let library = device.makeDefaultLibrary() else { throw RendererError.noLibrary }
        let names = ["ember_scene_vertex", "ember_scene_fragment", "ember_sky_vertex", "ember_sky_fragment",
                     "ember_shadow_vertex", "ember_post_vertex", "ember_bloom_bright", "ember_bloom_blur", "ember_bloom_composite",
                     "ember_ssr_fragment", "ember_ssao_fragment", "ember_volumetric_fragment",
                     "ember_neural_motion", "ember_neural_detail", "ember_neural_ao", "ember_metalfx_guides",
                     "ember_frame_copy_fragment", "ember_neural_sr_present_fragment"]
        var functions: [String: MTLFunction] = [:]
        for name in names {
            guard let fn = library.makeFunction(name: name) else { throw RendererError.missingShader(name) }
            functions[name] = fn
        }

        // Vertex layout: GeoVertex (position 0, normal 16, uv 32, tangent 48; stride 64).
        let vd = MTLVertexDescriptor()
        vd.attributes[0].format = .float3
        vd.attributes[0].offset = 0
        vd.attributes[0].bufferIndex = 0
        vd.attributes[1].format = .float3
        vd.attributes[1].offset = 16
        vd.attributes[1].bufferIndex = 0
        vd.attributes[2].format = .float2
        vd.attributes[2].offset = 32
        vd.attributes[2].bufferIndex = 0
        vd.attributes[3].format = .float4
        vd.attributes[3].offset = 48
        vd.attributes[3].bufferIndex = 0
        vd.layouts[0].stride = MemoryLayout<GeoVertex>.stride
        vd.layouts[0].stepFunction = .perVertex

        let hdrFormat: MTLPixelFormat = .rgba16Float

        let sceneDesc = MTLRenderPipelineDescriptor()
        sceneDesc.label = "EmberScene"
        sceneDesc.vertexFunction = functions["ember_scene_vertex"]
        sceneDesc.fragmentFunction = functions["ember_scene_fragment"]
        sceneDesc.vertexDescriptor = vd
        sceneDesc.colorAttachments[0].pixelFormat = hdrFormat
        sceneDesc.colorAttachments[1].pixelFormat = hdrFormat
        sceneDesc.depthAttachmentPixelFormat = .depth32Float
        sceneDesc.rasterSampleCount = self.samples
        self.scenePipeline = try device.makeRenderPipelineState(descriptor: sceneDesc)

        let skyDesc = MTLRenderPipelineDescriptor()
        skyDesc.label = "EmberSky"
        skyDesc.vertexFunction = functions["ember_sky_vertex"]
        skyDesc.fragmentFunction = functions["ember_sky_fragment"]
        skyDesc.colorAttachments[0].pixelFormat = hdrFormat
        skyDesc.colorAttachments[1].pixelFormat = hdrFormat
        skyDesc.depthAttachmentPixelFormat = .depth32Float
        skyDesc.rasterSampleCount = self.samples
        self.skyPipeline = try device.makeRenderPipelineState(descriptor: skyDesc)

        let shadowDesc = MTLRenderPipelineDescriptor()
        shadowDesc.label = "EmberShadow"
        shadowDesc.vertexFunction = functions["ember_shadow_vertex"]
        shadowDesc.fragmentFunction = nil
        shadowDesc.vertexDescriptor = vd
        shadowDesc.depthAttachmentPixelFormat = .depth32Float
        self.shadowPipeline = try device.makeRenderPipelineState(descriptor: shadowDesc)

        func postDescriptor(_ label: String, pixelFormat: MTLPixelFormat) -> MTLRenderPipelineDescriptor {
            let d = MTLRenderPipelineDescriptor()
            d.label = label
            d.vertexFunction = functions["ember_post_vertex"]
            d.fragmentFunction = functions[label]
            d.colorAttachments[0].pixelFormat = pixelFormat
            // Output is opaque; keep blending off so no straight/premultiplied alpha mix happens.
            d.colorAttachments[0].isBlendingEnabled = false
            return d
        }
        self.brightPipeline = try device.makeRenderPipelineState(descriptor: postDescriptor("ember_bloom_bright", pixelFormat: hdrFormat))
        self.blurPipeline = try device.makeRenderPipelineState(descriptor: postDescriptor("ember_bloom_blur", pixelFormat: hdrFormat))
        self.compositePipeline = try device.makeRenderPipelineState(descriptor: postDescriptor("ember_bloom_composite", pixelFormat: colorPixelFormat))
        // LDR HDR->tonemapped intermediate (used when the neural upscale stage is active).
        let ldrDesc = MTLRenderPipelineDescriptor()
        ldrDesc.label = "EmberNeuralComposite"
        ldrDesc.vertexFunction = functions["ember_post_vertex"]
        ldrDesc.fragmentFunction = functions["ember_bloom_composite"]
        ldrDesc.colorAttachments[0].pixelFormat = colorPixelFormat
        ldrDesc.colorAttachments[0].isBlendingEnabled = false
        self.compositePipelineLDR = try device.makeRenderPipelineState(descriptor: ldrDesc)
        // Full-screen scaled copy (fallback upscale, deferred/off-screen frame presentation,
        // and the super-resolution model input capture).
        self.copyPipeline = try device.makeRenderPipelineState(descriptor: postDescriptor("ember_frame_copy_fragment", pixelFormat: colorPixelFormat))
        // Super-resolution result: crops the model's 16:9 output to the drawable aspect and
        // stretches it into the final LDR texture.
        self.neuralSRPresentPipeline = try? device.makeRenderPipelineState(descriptor: postDescriptor("ember_neural_sr_present_fragment", pixelFormat: colorPixelFormat))
        self.ssrPipeline = try device.makeRenderPipelineState(descriptor: postDescriptor("ember_ssr_fragment", pixelFormat: hdrFormat))
        self.ssaoPipeline = try device.makeRenderPipelineState(descriptor: postDescriptor("ember_ssao_fragment", pixelFormat: .r8Unorm))
        self.volumetricPipeline = try device.makeRenderPipelineState(descriptor: postDescriptor("ember_volumetric_fragment", pixelFormat: hdrFormat))

        guard let sceneDepth = Renderer.makeDepthState(device, compare: .less, write: true),
              let skyDepth = Renderer.makeDepthState(device, compare: .always, write: false),
              let shadowDepth = Renderer.makeDepthState(device, compare: .less, write: true) else {
            throw RendererError.noPipelineResources
        }
        self.sceneDepthState = sceneDepth
        self.skyDepthState = skyDepth
        self.shadowDepthState = shadowDepth

        let shadowDescTex = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float, width: Renderer.shadowSize, height: Renderer.shadowSize, mipmapped: false
        )
        shadowDescTex.usage = [.renderTarget, .shaderRead]
        shadowDescTex.storageMode = .private
        guard let shadow = device.makeTexture(descriptor: shadowDescTex) else { throw RendererError.noPipelineResources }
        shadow.label = "ShadowMap"
        self.shadowTexture = shadow
        let nearDescTex = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float, width: Renderer.nearShadowSize, height: Renderer.nearShadowSize, mipmapped: false
        )
        nearDescTex.usage = [.renderTarget, .shaderRead]
        nearDescTex.storageMode = .private
        guard let nearShadow = device.makeTexture(descriptor: nearDescTex) else { throw RendererError.noPipelineResources }
        nearShadow.label = "NearShadowMap"
        self.nearShadowTexture = nearShadow

        guard let textures = TextureLibrary(device: device) else { throw RendererError.noPipelineResources }
        self.textures = textures
        self.staticBatches = WorldMeshBuilder.build(city: city, device: device)

        // Muzzle flash billboard mesh (a small glowing sphere that scales with the flash amount).
        var flash = GeometryBuilder()
        flash.addEllipsoid(center: Vec3(0, 0, 0), radii: Vec3(0.05, 0.05, 0.09), segments: 32, rings: 16)
        self.muzzleMesh = MeshFactory.makeMesh(flash, device: device)
        buildNeuralPipelines(functions)
        if let fn = library.makeFunction(name: "ember_resolve_gbuffer") {
            gbufferResolvePipeline = try? device.makeComputePipelineState(function: fn)
        }
    }

    private static func makeDepthState(_ device: MTLDevice, compare: MTLCompareFunction, write: Bool) -> MTLDepthStencilState? {
        let desc = MTLDepthStencilDescriptor()
        desc.depthCompareFunction = compare
        desc.isDepthWriteEnabled = write
        return device.makeDepthStencilState(descriptor: desc)
    }

    // MARK: - Targets

    private func ensureTargets(width: Int, height: Int, outputWidth: Int, outputHeight: Int) -> Bool {
        if width == targetWidth && height == targetHeight && outputWidth == outputTargetWidth && outputHeight == outputTargetHeight && sceneResolved != nil { return true }
        targetWidth = width
        targetHeight = height
        outputTargetWidth = outputWidth
        outputTargetHeight = outputHeight

        func make(_ label: String, format: MTLPixelFormat, w: Int, h: Int, samples: Int, usage: MTLTextureUsage, storage: MTLStorageMode) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: max(1, w), height: max(1, h), mipmapped: false)
            d.textureType = samples > 1 ? .type2DMultisample : .type2D
            d.sampleCount = samples
            d.usage = usage
            d.storageMode = storage
            let t = device.makeTexture(descriptor: d)
            t?.label = label
            return t
        }

        let hdr: MTLPixelFormat = .rgba16Float
        guard let resolved = make("SceneResolved", format: hdr, w: width, h: height, samples: 1, usage: [.renderTarget, .shaderRead], storage: .private),
              let depth = make("Depth", format: .depth32Float, w: width, h: height, samples: samples, usage: [.renderTarget, .shaderRead], storage: .private),
              let depthResolved = make("DepthResolved", format: .depth32Float, w: width, h: height, samples: 1, usage: [.renderTarget, .shaderRead], storage: .private),
              let gbuffer = make("GBufferResolved", format: hdr, w: width, h: height, samples: 1, usage: [.renderTarget, .shaderRead, .shaderWrite], storage: .private),
              let refl = make("Reflections", format: hdr, w: width / 2, h: height / 2, samples: 1, usage: [.renderTarget, .shaderRead], storage: .private),
              let vol = make("Volumetrics", format: hdr, w: width / 2, h: height / 2, samples: 1, usage: [.renderTarget, .shaderRead], storage: .private),
              let ssao = make("SSAO", format: .r8Unorm, w: width / 2, h: height / 2, samples: 1, usage: [.renderTarget, .shaderRead], storage: .private),
              let bloomW = make("BloomA", format: hdr, w: width / 2, h: height / 2, samples: 1, usage: [.renderTarget, .shaderRead], storage: .private),
              let bloomT = make("BloomB", format: hdr, w: width / 2, h: height / 2, samples: 1, usage: [.renderTarget, .shaderRead], storage: .private) else {
            return false
        }
        sceneResolved = resolved
        depthTarget = depth
        depthResolvedTarget = depthResolved
        gbufferResolved = gbuffer
        reflectionTarget = refl
        volumetricTarget = vol
        ssaoTarget = ssao
        bloomA = bloomW
        bloomB = bloomT
        if samples > 1 {
            guard let msaa = make("SceneMSAA", format: hdr, w: width, h: height, samples: samples, usage: [.renderTarget], storage: .private),
                  let gmsaa = make("GBufferMSAA", format: hdr, w: width, h: height, samples: samples, usage: [.renderTarget, .shaderRead], storage: .private) else { return false }
            sceneMSAA = msaa
            gbufferMSAA = gmsaa
        } else {
            sceneMSAA = nil
            gbufferMSAA = nil
        }
        return true
    }

    // MARK: - Frame

    @discardableResult
    public func draw(in view: MTKView, camera: CameraState, time: Float, snapshot: SessionSnapshot,
                     deferPresentation: Bool = false, onGPUComplete: (() -> Void)? = nil) -> MTLTexture? {
        if !loggedFirstFrame {
            loggedFirstFrame = true
            NSLog("EMBERLINE native: first draw call size=%.0fx%.0f", view.drawableSize.width, view.drawableSize.height)
        }
        let drawable: CAMetalDrawable? = deferPresentation ? nil : view.currentDrawable
        if !deferPresentation && drawable == nil { return nil }
        guard let commandBuffer = queue.makeCommandBuffer() else { return nil }

        let outW = Int(max(view.drawableSize.width, 1))
        let outH = Int(max(view.drawableSize.height, 1))
        var np = NeuralRenderParams()
        if let hooks = neuralHooks { np = hooks.neuralParams(drawableWidth: outW, drawableHeight: outH) }
        var iw = outW, ih = outH
        if np.internalWidth > 0 && np.internalHeight > 0 && np.useTemporalScale {
            iw = min(np.internalWidth, outW); ih = min(np.internalHeight, outH)
        }
        let useNeural = np.useTemporalScale && (iw != outW || ih != outH)

        let frameDelta: Float = hasPrevFrame ? min(max(time - lastFrameTime, 1.0 / 240.0), 0.1) : 1.0 / 60.0
        lastFrameTime = time
        lastFrameDelta = frameDelta

        guard ensureTargets(width: iw, height: ih, outputWidth: outW, outputHeight: outH),
              let resolved = sceneResolved, let depth = depthTarget, let depthResolved = depthResolvedTarget,
              let gbuffer = gbufferResolved, let reflected = reflectionTarget, let volumetrics = volumetricTarget,
              let ssao = ssaoTarget, let bloomA = bloomA, let bloomB = bloomB else { return nil }
        let neuralDepth = samples > 1 ? depthResolved : depth

        let useSR = np.useNeuralSR && (iw != outW || ih != outH)
        let aspect = Float(iw) / Float(ih)
        let outAspect = Float(outW) / Float(outH)
        // Sub-pixel jitter in input pixels (-0.5...0.5). Apple's MetalFX convention (WWDC22
        // session 10103 and the "Applying temporal antialiasing and upscaling using MetalFX"
        // sample): the projection gets an NDC offset of -2 * jitter / internalSize, and the
        // scaler's jitterOffset is (jitter.x, -jitter.y).
        let pixelJitter: SIMD2<Float> = (useNeural && np.useMetalFX) ? np.jitter : .zero
        let ndcJitter = SIMD2<Float>(-2.0 * pixelJitter.x / Float(max(iw, 1)),
                                     -2.0 * pixelJitter.y / Float(max(ih, 1)))
        lastJitterMetalFX = SIMD2<Float>(pixelJitter.x, -pixelJitter.y)
        // Super-resolution draws at the model's 16:9 input shape. Widen the vertical FOV so the
        // model frame covers the whole drawable without letterbox bars, then crop the result
        // to the drawable aspect below (the visible view keeps the camera's FOV).
        var frameCamera = camera
        if useSR && outAspect > aspect {
            let halfFov = Double(camera.fovYDegrees) * Double.pi / 360.0
            let t = tan(halfFov) * Double(outAspect / aspect)
            frameCamera.fovYDegrees = Float(2.0 * atan(t) * 180.0 / Double.pi)
        }
        var srRegion = SIMD4<Float>(0, 0, 1, 1)
        if useSR {
            if outAspect >= aspect {
                let f = aspect / max(outAspect, 0.0001)
                srRegion = SIMD4<Float>(0, (1 - f) * 0.5, 1, f)
            } else {
                let f = outAspect / max(aspect, 0.0001)
                srRegion = SIMD4<Float>((1 - f) * 0.5, 0, f, 1)
            }
        }
        // A cut (vehicle enter/exit, teleport, respawn) or a frame without the scaler drops the
        // temporal history so MetalFX cannot blend the previous view into the new one.
        let camFwdNow = EmberCore.normalize(camera.target - camera.eye)
        if !(useNeural && np.useMetalFX) {
            metalFXHistoryValid = false
            metalFXDenoisedHistoryValid = false
        } else if let pe = prevCameraEye, let pf = prevCameraForward,
                  EmberCore.distance(camera.eye, pe) > 2.0 || EmberCore.dot(camFwdNow, pf) < 0.6 {
            metalFXHistoryValid = false
            metalFXDenoisedHistoryValid = false
        }
        var frame = makeFrame(camera: frameCamera, aspect: aspect, time: time, jitter: ndcJitter)
        let invCurrentVP = frame.viewProjection.inverse()
        let prevVP = hasPrevFrame ? prevViewProjection : frame.viewProjection
        lastFrameInvVP = invCurrentVP
        lastFramePrevVP = prevVP
        var reflUniforms = ReflectionUniforms()
        reflUniforms.params = SIMD4<Float>(1.0, ReflectionTrace.maxDistance, ReflectionTrace.thicknessBase, ReflectionTrace.thicknessScale)
        reflUniforms.screen = SIMD4<Float>(Float(reflected.width), Float(reflected.height), Renderer.farPlane, Float(ReflectionTrace.maxSteps))
        var volUniforms = VolumetricUniforms()
        volUniforms.params = SIMD4<Float>(VolumetricLight.intensity, VolumetricLight.maxDistance, VolumetricLight.density, VolumetricLight.heightFalloff)
        volUniforms.phase = SIMD4<Float>(VolumetricLight.anisotropy, Float(VolumetricLight.steps), Renderer.farPlane, 0)
        volUniforms.screen = SIMD4<Float>(Float(volumetrics.width), Float(volumetrics.height), 0, 0)

        // View-frustum culling + distance sorting for the dynamic actors. Buildings and props are
        // merged static batches; vehicles/characters outside the camera frustum are skipped in
        // both the shadow passes and the scene pass.
        let frustum = ViewFrustum(viewProjection: frame.viewProjection)
        let camEye = camera.eye
        let vehicleCount = VehicleCatalog.count
        var vehicles: [(specIndex: Int, model: Mat4, paint: SIMD3<Float>, brake: Bool, emergency: Bool, flash: Bool, distance: Float)] = []
        vehicles.reserveCapacity(snapshot.vehicles.count)
        for v in snapshot.vehicles {
            let center = Vec3(v.model.c3.x, v.model.c3.y + 0.8, v.model.c3.z)
            let spec = VehicleCatalog.all[((v.specIndex % vehicleCount) + vehicleCount) % vehicleCount]
            let radius = max(spec.length, spec.width) * 0.62 + 0.8
            if !frustum.intersects(center: center, radius: radius) { continue }
            vehicles.append((v.specIndex, v.model, v.paint, v.brakeLights, v.emergency, v.flash, EmberCore.distance(center, camEye)))
        }
        var characters: [(bodyIndex: Int, root: Mat4, parts: [PartDraw], distance: Float)] = []
        characters.reserveCapacity(snapshot.characters.count)
        for c in snapshot.characters {
            let center = Vec3(c.root.c3.x, c.root.c3.y + 0.9, c.root.c3.z)
            if !frustum.intersects(center: center, radius: 1.7) { continue }
            characters.append((c.bodyIndex, c.root, c.parts, EmberCore.distance(center, camEye)))
        }

        // Ambient occlusion comes only from the same-frame SSAO pass applied in the
        // composite. The old neural AO sampled the previous frame's G-buffer, which lagged the
        // camera by one frame (dark halos that swam over the ground) and doubled the SSAO.
        aoTargetStorage = nil
        aoScale = 0

        // 1. Cascaded shadow maps: a tight near cascade around the camera target for crisp
        // contact shadows, and the wide far cascade for the street grid.
        let shadowCascades: [(texture: MTLTexture, viewProjection: Mat4, label: String)] = [
            (nearShadowTexture, frame.nearLightViewProjection, "ShadowNear"),
            (shadowTexture, frame.lightViewProjection, "ShadowFar")
        ]
        for cascade in shadowCascades {
            let shadowPass = MTLRenderPassDescriptor()
            shadowPass.depthAttachment.texture = cascade.texture
            shadowPass.depthAttachment.loadAction = .clear
            shadowPass.depthAttachment.storeAction = .store
            shadowPass.depthAttachment.clearDepth = 1.0
            if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: shadowPass) {
                enc.label = cascade.label
                enc.setRenderPipelineState(shadowPipeline)
                enc.setDepthStencilState(shadowDepthState)
                var shadowFrame = frame
                shadowFrame.lightViewProjection = cascade.viewProjection
                enc.setVertexBytes(&shadowFrame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                for batch in staticBatches { drawShadow(enc, mesh: batch.mesh, model: .identity) }
                for v in vehicles where v.distance < 160 {
                    for (_, mesh) in vehicleMeshes(for: v.specIndex) { drawShadow(enc, mesh: mesh, model: v.model) }
                }
                for c in characters where c.distance < 60 {
                    let body = characterBody(c.bodyIndex)
                    for part in c.parts where isCharacterPartVisible(part.part, layer: part.layer, distance: c.distance) {
                        if let mesh = characterMesh(bodyIndex: c.bodyIndex, body: body, part: part.part, layer: part.layer) {
                            drawShadow(enc, mesh: mesh, model: c.root * part.model)
                        }
                    }
                }
                enc.endEncoding()
            }
        }

        // 2. Scene pass.
        let scenePass = MTLRenderPassDescriptor()
        scenePass.colorAttachments[0].loadAction = .clear
        scenePass.colorAttachments[0].clearColor = MTLClearColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 1.0)
        scenePass.colorAttachments[0].storeAction = samples > 1 ? .multisampleResolve : .store
        scenePass.colorAttachments[0].texture = sceneMSAA ?? resolved
        scenePass.colorAttachments[0].resolveTexture = samples > 1 ? resolved : nil
        // The G-buffer stores geometry (normal, roughness, depth), not colour: a standard MSAA
        // resolve averages foreground and background samples at every silhouette, producing
        // depth/normals that lie on neither surface. Resolve it with the nearest-sample compute
        // kernel when available, and fall back to the hardware resolve otherwise.
        let resolveGBuffer = samples > 1 && gbufferResolvePipeline != nil
        scenePass.colorAttachments[1].loadAction = .clear
        scenePass.colorAttachments[1].clearColor = MTLClearColor(red: 0.5, green: 0.5, blue: 0.0, alpha: 1.0)
        scenePass.colorAttachments[1].storeAction = samples > 1 ? (resolveGBuffer ? .store : .multisampleResolve) : .store
        scenePass.colorAttachments[1].texture = gbufferMSAA ?? gbuffer
        scenePass.colorAttachments[1].resolveTexture = (samples > 1 && !resolveGBuffer) ? gbuffer : nil
        scenePass.depthAttachment.loadAction = .clear
        scenePass.depthAttachment.clearDepth = 1.0
        scenePass.depthAttachment.texture = depth
        if samples > 1 {
            scenePass.depthAttachment.resolveTexture = neuralDepth
            scenePass.depthAttachment.storeAction = .multisampleResolve
        } else {
            scenePass.depthAttachment.storeAction = .store
        }

        guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: scenePass) else {
            commandBuffer.commit()
            return nil
        }
        enc.label = "Scene"
        enc.setCullMode(.none)
        enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentBytes(&reflUniforms, length: MemoryLayout<ReflectionUniforms>.stride, index: 3)
        enc.setFragmentTexture(shadowTexture, index: 3)
        enc.setFragmentTexture(nearShadowTexture, index: 6)

        enc.setRenderPipelineState(skyPipeline)
        enc.setDepthStencilState(skyDepthState)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        enc.setRenderPipelineState(scenePipeline)
        enc.setDepthStencilState(sceneDepthState)

        for batch in staticBatches {
            draw(enc, mesh: batch.mesh, descriptor: batch.material.descriptor(in: textures), model: .identity, ao: aoTarget, aoScale: aoScale)
        }
        for v in vehicles {
            for (part, mesh) in vehicleMeshes(for: v.specIndex) where isVehiclePartVisible(part, distance: v.distance) {
                let d = part.descriptor(paint: v.paint, brakeLights: v.brake, flash: v.flash, emergency: v.emergency, textures: textures)
                draw(enc, mesh: mesh, descriptor: d, model: v.model, ao: aoTarget, aoScale: aoScale)
            }
        }
        for c in characters {
            let body = characterBody(c.bodyIndex)
            for part in c.parts where isCharacterPartVisible(part.part, layer: part.layer, distance: c.distance) {
                guard let mesh = characterMesh(bodyIndex: c.bodyIndex, body: body, part: part.part, layer: part.layer) else { continue }
                let d = CharacterMeshBuilder.descriptor(body: body, layer: part.layer, textures: textures)
                draw(enc, mesh: mesh, descriptor: d, model: c.root * part.model, ao: aoTarget, aoScale: aoScale)
            }
        }
        if let w = snapshot.weapon {
            for (part, mesh) in weaponMeshes(for: w.weaponIndex) {
                draw(enc, mesh: mesh, descriptor: part.descriptor(textures: textures), model: w.model, ao: nil, aoScale: 0)
            }
            if w.muzzleFlash > 0.04, let muzzle = muzzleMesh {
                let kind = WeaponCatalog.all[((w.weaponIndex % WeaponCatalog.count) + WeaponCatalog.count) % WeaponCatalog.count].kind
                let flash = w.muzzleFlash
                let s = 0.7 + 1.1 * flash
                let m = w.model * Mat4.translation(Vec3(0, 0.074, muzzleOffset(kind))) * Mat4.scale(Vec3(s, s, s + flash * 0.8))
                let d = MaterialDescriptor(albedo: textures.white, normal: nil, emissive: textures.white,
                                           baseColor: SIMD4<Float>(1.0, 0.72, 0.32, 1), roughness: 0.5, metallic: 0,
                                           hasAlbedo: false, hasNormal: false, emissiveStrength: 5.0 + 9.0 * flash)
                draw(enc, mesh: muzzle, descriptor: d, model: m, ao: nil, aoScale: 0)
            }
        }
        enc.endEncoding()

        // 2a. Resolve the MSAA G-buffer by nearest sample before any pass reads it as geometry.
        if resolveGBuffer, let gmsaa = gbufferMSAA, let resolvePipe = gbufferResolvePipeline,
           let cenc = commandBuffer.makeComputeCommandEncoder() {
            cenc.label = "ResolveGBuffer"
            cenc.setComputePipelineState(resolvePipe)
            cenc.setTexture(gmsaa, index: 0)
            cenc.setTexture(gbuffer, index: 1)
            let tw = resolvePipe.threadExecutionWidth
            let th = resolvePipe.maxTotalThreadsPerThreadgroup / tw
            cenc.dispatchThreads(MTLSize(width: iw, height: ih, depth: 1), threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
            cenc.endEncoding()
        }

        // 2a. Screen-space ambient occlusion (half resolution) from the current frame's G-buffer.
        let ssaoEnabled = np.useAO
        if ssaoEnabled, let aoEnc = postEncoder(commandBuffer, target: ssao, label: "SSAO") {
            var aoUniforms = ReflectionUniforms()
            aoUniforms.params = SIMD4<Float>(0.85, 0, 1.0, 0)
            aoUniforms.screen = SIMD4<Float>(Float(ssao.width), Float(ssao.height), Renderer.farPlane, 0)
            aoEnc.setRenderPipelineState(ssaoPipeline)
            aoEnc.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            aoEnc.setFragmentBytes(&aoUniforms, length: MemoryLayout<ReflectionUniforms>.stride, index: 2)
            aoEnc.setFragmentTexture(gbuffer, index: 0)
            aoEnc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            aoEnc.endEncoding()
        }

        // 2b. Reflections.
        if let enc = postEncoder(commandBuffer, target: reflected, label: "Reflections") {
            enc.setRenderPipelineState(ssrPipeline)
            enc.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            enc.setFragmentBytes(&reflUniforms, length: MemoryLayout<ReflectionUniforms>.stride, index: 2)
            enc.setFragmentTexture(resolved, index: 0)
            enc.setFragmentTexture(gbuffer, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        // 2c. Volumetrics.
        if let enc = postEncoder(commandBuffer, target: volumetrics, label: "Volumetrics") {
            enc.setRenderPipelineState(volumetricPipeline)
            enc.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            enc.setFragmentBytes(&volUniforms, length: MemoryLayout<VolumetricUniforms>.stride, index: 2)
            enc.setFragmentTexture(gbuffer, index: 0)
            enc.setFragmentTexture(shadowTexture, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }

        let halfW = Float(max(bloomA.width, 1)), halfH = Float(max(bloomA.height, 1))
        var post = PostUniforms()
        let nightFactor = frame.weather.y
        let camFwd = EmberCore.normalize(camera.target - camera.eye)
        var motionAmount: Float = 0
        if let pe = prevCameraEye, let pf = prevCameraForward {
            let moved = EmberCore.distance(camera.eye, pe)
            let turned = Float(acos(Double(clamp(EmberCore.dot(camFwd, pf), -1, 1))))
            motionAmount = min(0.6, moved * 0.14 + turned * 0.55)
        }
        prevCameraEye = camera.eye
        prevCameraForward = camFwd
        let focusDistance = max(2, min(120, EmberCore.distance(camera.eye, camera.target)))
        post.params = SIMD4<Float>(1.05 + 0.22 * nightFactor, 0.85, 0, 0)
        post.params2 = SIMD4<Float>(1.0, 0.6, aspect, 0.28)
        post.params3 = SIMD4<Float>(focusDistance, 0.26, motionAmount, 0.035)

        if let enc = postEncoder(commandBuffer, target: bloomA, label: "BloomBright") {
            enc.setRenderPipelineState(brightPipeline)
            enc.setFragmentTexture(resolved, index: 0)
            enc.setFragmentBytes(&post, length: MemoryLayout<PostUniforms>.stride, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        post.params.z = 1.0 / halfW; post.params.w = 0.0
        if let enc = postEncoder(commandBuffer, target: bloomB, label: "BloomBlurH") {
            enc.setRenderPipelineState(blurPipeline)
            enc.setFragmentTexture(bloomA, index: 0)
            enc.setFragmentBytes(&post, length: MemoryLayout<PostUniforms>.stride, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        post.params.z = 0.0; post.params.w = 1.0 / halfH
        if let enc = postEncoder(commandBuffer, target: bloomA, label: "BloomBlurV") {
            enc.setRenderPipelineState(blurPipeline)
            enc.setFragmentTexture(bloomB, index: 0)
            enc.setFragmentBytes(&post, length: MemoryLayout<PostUniforms>.stride, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }

        // 6. Composite. The final image always goes into an LDR texture first (then is copied
        // into the drawable), so the frame-generation hook can sample exactly what is displayed.
        // Off-screen (deferred) frames alternate between two LDR/final slots so the next frame can
        // render while an earlier one is still waiting to be presented.
        let slot = deferPresentation ? deferredSlot : 0
        guard let ldr = ensureLDR(width: iw, height: ih, slot: slot), let compLDR = compositePipelineLDR else {
            commandBuffer.commit()
            return nil
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = ldr
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        if let cenc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
            cenc.label = "CompositeLDR"
            cenc.setRenderPipelineState(compLDR)
            cenc.setFragmentTexture(resolved, index: 0)
            cenc.setFragmentTexture(bloomA, index: 1)
            cenc.setFragmentTexture(reflected, index: 2)
            cenc.setFragmentTexture(volumetrics, index: 3)
            cenc.setFragmentTexture(ssaoEnabled ? ssao : textures.white, index: 4)
            cenc.setFragmentTexture(gbuffer, index: 5)
            cenc.setFragmentBytes(&post, length: MemoryLayout<PostUniforms>.stride, index: 1)
            cenc.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 2)
            cenc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            cenc.endEncoding()
        }
        var motionTex: MTLTexture?
        if (useNeural && !useSR) || np.useFrameGen {
            motionTex = encodeMotion(commandBuffer: commandBuffer, depth: neuralDepth, invVP: invCurrentVP, prevVP: prevVP)
        }
        if useSR, let captureTarget = neuralHooks?.neuralSRCaptureTarget(), let capturePipe = copyPipeline {
            // Copy the low-resolution frame into the super-resolution model input (same size,
            // same sRGB format, so the pixels are unchanged).
            let capPass = MTLRenderPassDescriptor()
            capPass.colorAttachments[0].texture = captureTarget
            capPass.colorAttachments[0].loadAction = .dontCare
            capPass.colorAttachments[0].storeAction = .store
            if let cenc = commandBuffer.makeRenderCommandEncoder(descriptor: capPass) {
                cenc.label = "NeuralSRCapture"
                cenc.setRenderPipelineState(capturePipe)
                cenc.setFragmentTexture(ldr, index: 0)
                cenc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                cenc.endEncoding()
                neuralHooks?.neuralSRSubmitCapture(commandBuffer: commandBuffer)
            }
        }
        let presentedTexture: MTLTexture
        if useNeural, let final = ensureFinal(width: outW, height: outH, slot: slot) {
            neuralOutputStage(commandBuffer: commandBuffer, np: np, ldr: ldr, final: final,
                              depth: neuralDepth, gbuffer: gbuffer, motion: motionTex,
                              useSR: useSR, srRegion: srRegion)
            presentedTexture = final
            // Present: copy the neural output stage into the drawable (scaled if needed).
            if let drawable { copyTexture(commandBuffer: commandBuffer, from: final, to: drawable.texture) }
        } else {
            presentedTexture = ldr
            if let drawable { copyTexture(commandBuffer: commandBuffer, from: ldr, to: drawable.texture) }
        }
        if np.useFrameGen {
            // Frame generation works on the internal-resolution colour (matching the depth and
            // motion textures) and targets the full output size when it produces its result.
            let inputs = NeuralFrameGenInputs(
                color: ldr, depth: neuralDepth, motion: motionTex,
                viewMatrix: lastViewMatrix, projectionMatrix: lastProjectionMatrix,
                fieldOfViewDegrees: camera.fovYDegrees, nearPlane: Renderer.nearPlane,
                farPlane: Renderer.farPlane, deltaTime: frameDelta,
                width: outW, height: outH)
            neuralHooks?.neuralFrameGenInputs(inputs, commandBuffer: commandBuffer)
        }

        // Read the real GPU frame time from the command buffer's own timestamps.
        let useMTLFX = useNeural && np.useMetalFX
        commandBuffer.addCompletedHandler { [weak self] cb in
            let gpu = cb.gpuEndTime > cb.gpuStartTime ? cb.gpuEndTime - cb.gpuStartTime : 0
            DispatchQueue.main.async {
                guard let self else { return }
                self.lastGPUSeconds = gpu
                self.neuralHooks?.neuralFramePresented(internalWidth: iw, internalHeight: ih, outputWidth: outW, outputHeight: outH,
                                                       viewProjection: frame.viewProjection, useMetalFX: useMTLFX, gpuSeconds: gpu)
                onGPUComplete?()
            }
        }
        prevViewProjection = frame.viewProjection
        hasPrevFrame = true
        if let drawable { commandBuffer.present(drawable) }
        commandBuffer.commit()
        if deferPresentation { deferredSlot = (deferredSlot + 1) % 3 }
        return presentedTexture
    }

    /// Presents an offscreen frame texture into the view's next drawable. Encoded on the
    /// renderer's own command queue so it is ordered after the command buffer that produced
    /// `texture` (and before the next render that reuses its target).
    @discardableResult
    public func present(texture: MTLTexture, in view: MTKView) -> Bool {
        guard let drawable = view.currentDrawable, let commandBuffer = queue.makeCommandBuffer() else { return false }
        copyTexture(commandBuffer: commandBuffer, from: texture, to: drawable.texture)
        commandBuffer.present(drawable)
        commandBuffer.commit()
        return true
    }

    /// Copies `src` into `dst`; uses a full-screen render pass when the sizes differ so the
    /// image always fills the destination instead of sitting in a corner.
    private func copyTexture(commandBuffer: MTLCommandBuffer, from src: MTLTexture, to dst: MTLTexture) {
        if src.width == dst.width && src.height == dst.height {
            blitCopy(commandBuffer: commandBuffer, from: src, to: dst)
            return
        }
        if let pipe = copyPipeline {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = dst
            pass.colorAttachments[0].loadAction = .dontCare
            pass.colorAttachments[0].storeAction = .store
            if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
                enc.label = "PostCopy"
                enc.setRenderPipelineState(pipe)
                enc.setFragmentTexture(src, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
                return
            }
        }
        blitCopy(commandBuffer: commandBuffer, from: src, to: dst)
    }

    /// Core ML super-resolution, MetalFX temporal upscale, or resample fallback into `final`,
    /// then the detail pass (MetalFX / resample only; never on top of the model output).
    private func neuralOutputStage(commandBuffer: MTLCommandBuffer, np: NeuralRenderParams, ldr: MTLTexture, final: MTLTexture, depth: MTLTexture, gbuffer: MTLTexture, motion: MTLTexture?, useSR: Bool, srRegion: SIMD4<Float>) {
        if useSR, let srPipe = neuralSRPresentPipeline {
            // The model output (2x the 16:9 internal frame) is cropped to the drawable aspect and
            // stretched into `final`. Before the first model result the current low-resolution
            // frame is shown through the same crop. No sharpening pass runs on top of it.
            let srTexture = neuralHooks?.neuralSRPresentTexture()
            let source = srTexture ?? ldr
            if let enc = postEncoder(commandBuffer, target: final, label: "NeuralSRPresent") {
                enc.setRenderPipelineState(srPipe)
                enc.setFragmentTexture(source, index: 0)
                var region = srRegion
                enc.setFragmentBytes(&region, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
                if srTexture != nil {
                    neuralHooks?.neuralSRPresented(commandBuffer: commandBuffer)
                }
            }
            return
        }
        if np.useMetalFX, let m = motion, encodeMetalFX(commandBuffer: commandBuffer, input: ldr, depth: depth, motion: m, gbuffer: gbuffer, output: final) {
            // MetalFX wrote `final`.
        } else {
            encodeBilinear(commandBuffer: commandBuffer, from: ldr, to: final)
        }
        if np.useDetail, let detailPipe = detailPipeline, let scratch = ensureScratch(width: final.width, height: final.height) {
            computePass(commandBuffer: commandBuffer, pipeline: detailPipe, input: final, output: scratch, label: "NeuralDetail", params: SIMD4<Float>(np.detailAmount, 0, 0, 0), width: final.width, height: final.height)
            blitCopy(commandBuffer: commandBuffer, from: scratch, to: final)
        }
    }

    private func computePass(commandBuffer: MTLCommandBuffer, pipeline: MTLComputePipelineState, input: MTLTexture, output: MTLTexture, label: String, params: SIMD4<Float>, width: Int, height: Int) {
        guard let cenc = commandBuffer.makeComputeCommandEncoder() else { return }
        cenc.label = label
        cenc.setComputePipelineState(pipeline)
        cenc.setTexture(input, index: 0)
        cenc.setTexture(output, index: 1)
        var p = params
        cenc.setBytes(&p, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        let w = pipeline.threadExecutionWidth, h = pipeline.maxTotalThreadsPerThreadgroup / w
        cenc.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
        cenc.endEncoding()
    }

    private func blitCopy(commandBuffer: MTLCommandBuffer, from src: MTLTexture, to dst: MTLTexture) {
        guard let blit = commandBuffer.makeBlitCommandEncoder() else { return }
        blit.copy(from: src, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: src.width, height: src.height, depth: 1),
                  to: dst, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()
    }

    // MARK: - Neural helpers

    private var outputTargetWidth = 0
    private var outputTargetHeight = 0
    private var ldrIntermediates: [MTLTexture?] = [nil, nil, nil]
    private var ldrFinals: [MTLTexture?] = [nil, nil, nil]
    private var deferredSlot = 0
    private var ldrScratch: MTLTexture?
    private var aoTargetStorage: MTLTexture?
    private var aoPipeline: MTLComputePipelineState?
    private var detailPipeline: MTLComputePipelineState?
    private var motionPipeline: MTLComputePipelineState?
    private var metalFXScaler: AnyObject?
    private var metalFXDenoisedScaler: AnyObject?
    private var metalFXEnabled = false
    private var metalFXDenoisedEnabled = false
    private var metalFXGuidePipeline: MTLComputePipelineState?
    private var guideNormal: MTLTexture?
    private var guideRoughness: MTLTexture?
    private var metalFXHistoryValid = false
    private var metalFXDenoisedHistoryValid = false
    private var lastFrameInvVP: Mat4 = .identity
    private var lastFramePrevVP: Mat4 = .identity
    private var lastViewMatrix: Mat4 = .identity
    private var lastProjectionMatrix: Mat4 = .identity
    private var lastFrameTime: Float = 0
    private var lastFrameDelta: Float = 1.0 / 60.0
    private var lastJitterMetalFX: SIMD2<Float> = .zero
    public private(set) var lastGPUSeconds: Double = 0

    /// Matches `MotionUniforms` in Shaders.metal.
    private struct MotionUniforms {
        var invCurrentViewProjection: Mat4
        var prevViewProjection: Mat4
        var scissor: SIMD4<Float>
    }

    private func buildNeuralPipelines(_ functions: [String: MTLFunction]) {
        if let f = functions["ember_neural_detail"] { detailPipeline = try? device.makeComputePipelineState(function: f) }
        if let f = functions["ember_neural_motion"] { motionPipeline = try? device.makeComputePipelineState(function: f) }
        if let f = functions["ember_neural_ao"] { aoPipeline = try? device.makeComputePipelineState(function: f) }
        if let f = functions["ember_metalfx_guides"] { metalFXGuidePipeline = try? device.makeComputePipelineState(function: f) }
        #if os(iOS) && !targetEnvironment(simulator)
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let d = MTLFXTemporalDenoisedScalerDescriptor()
            d.inputWidth = 640; d.inputHeight = 360; d.outputWidth = 1280; d.outputHeight = 720
            d.colorTextureFormat = drawableFormat; d.depthTextureFormat = .depth32Float
            d.motionTextureFormat = .rg16Float; d.outputTextureFormat = drawableFormat
            d.diffuseAlbedoTextureFormat = drawableFormat
            d.specularAlbedoTextureFormat = drawableFormat
            d.normalTextureFormat = .rgba16Float
            d.roughnessTextureFormat = .r8Unorm
            metalFXDenoisedEnabled = MTLFXTemporalDenoisedScalerDescriptor.supportsDevice(device)
        }
        #endif
        if #available(iOS 16.0, *) {
            let d = MTLFXTemporalScalerDescriptor()
            d.inputWidth = 640; d.inputHeight = 360; d.outputWidth = 1280; d.outputHeight = 720
            d.colorTextureFormat = drawableFormat; d.depthTextureFormat = .depth32Float
            d.motionTextureFormat = .rg16Float; d.outputTextureFormat = drawableFormat
            metalFXEnabled = MTLFXTemporalScalerDescriptor.supportsDevice(device)
        }
        #endif
    }

    private func makeTexture(_ label: String, format: MTLPixelFormat, width: Int, height: Int, usage: MTLTextureUsage, storage: MTLStorageMode = .private) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: max(1, width), height: max(1, height), mipmapped: false)
        d.usage = usage
        d.storageMode = storage
        let t = device.makeTexture(descriptor: d)
        t?.label = label
        return t
    }

    private func ensureLDR(width: Int, height: Int, slot: Int) -> MTLTexture? {
        let s = ((slot % 3) + 3) % 3
        if let l = ldrIntermediates[s], l.width == width, l.height == height { return l }
        ldrIntermediates[s] = makeTexture("LDREdge\(s)", format: drawableFormat, width: width, height: height, usage: [.renderTarget, .shaderRead])
        return ldrIntermediates[s]
    }

    private func ensureFinal(width: Int, height: Int, slot: Int) -> MTLTexture? {
        let s = ((slot % 3) + 3) % 3
        if let f = ldrFinals[s], f.width == width, f.height == height { return f }
        ldrFinals[s] = makeTexture("NeuralFinal\(s)", format: drawableFormat, width: width, height: height, usage: [.renderTarget, .shaderRead, .shaderWrite])
        return ldrFinals[s]
    }

    private func ensureScratch(width: Int, height: Int) -> MTLTexture? {
        if let s = ldrScratch, s.width == width, s.height == height { return s }
        ldrScratch = makeTexture("NeuralScratch", format: drawableFormat, width: width, height: height, usage: [.shaderRead, .shaderWrite])
        return ldrScratch
    }

    private func ensureAO(width: Int, height: Int) -> MTLTexture? {
        if let a = aoTargetStorage, a.width == width, a.height == height { return a }
        aoTargetStorage = makeTexture("NeuralAO", format: .rgba8Unorm, width: width, height: height, usage: [.shaderRead, .shaderWrite])
        return aoTargetStorage
    }

    private var aoTarget: MTLTexture? { aoTargetStorage }
    private var aoScale: Float = 1.0

    /// Motion vectors in input pixels from the current depth (current and previous VP).
    private func encodeMotion(commandBuffer: MTLCommandBuffer, depth: MTLTexture, invVP: Mat4, prevVP: Mat4) -> MTLTexture? {
        guard let pipe = motionPipeline else { return nil }
        let w = depth.width, h = depth.height
        guard let motion = makeTexture("Motion", format: .rg16Float, width: w, height: h, usage: [.renderTarget, .shaderRead, .shaderWrite]),
              let cenc = commandBuffer.makeComputeCommandEncoder() else { return nil }
        cenc.label = "NeuralMotion"
        cenc.setComputePipelineState(pipe)
        cenc.setTexture(depth, index: 0)
        cenc.setTexture(motion, index: 1)
        var m = MotionUniforms(invCurrentViewProjection: invVP, prevViewProjection: prevVP, scissor: SIMD4<Float>(Float(w), Float(h), 0, 0))
        cenc.setBytes(&m, length: MemoryLayout<MotionUniforms>.stride, index: 0)
        let tw = pipe.threadExecutionWidth, th = pipe.maxTotalThreadsPerThreadgroup / tw
        cenc.dispatchThreads(MTLSize(width: w, height: h, depth: 1), threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
        cenc.endEncoding()
        return motion
    }

    /// Decodes signed world-space normals and linear roughness from the G-buffer into the guide
    /// textures the MetalFX temporal denoised scaler evaluates.
    private func encodeMetalFXGuides(commandBuffer: MTLCommandBuffer, gbuffer: MTLTexture) -> (normal: MTLTexture, roughness: MTLTexture)? {
        guard let pipe = metalFXGuidePipeline,
              let normal = ensureGuideNormal(width: gbuffer.width, height: gbuffer.height),
              let roughness = ensureGuideRoughness(width: gbuffer.width, height: gbuffer.height),
              let cenc = commandBuffer.makeComputeCommandEncoder() else { return nil }
        cenc.label = "MetalFXGuides"
        cenc.setComputePipelineState(pipe)
        cenc.setTexture(gbuffer, index: 0)
        cenc.setTexture(normal, index: 1)
        cenc.setTexture(roughness, index: 2)
        let tw = pipe.threadExecutionWidth, th = pipe.maxTotalThreadsPerThreadgroup / tw
        cenc.dispatchThreads(MTLSize(width: gbuffer.width, height: gbuffer.height, depth: 1), threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
        cenc.endEncoding()
        return (normal, roughness)
    }

    private func ensureGuideNormal(width: Int, height: Int) -> MTLTexture? {
        if let t = guideNormal, t.width == width, t.height == height { return t }
        guideNormal = makeTexture("MetalFXNormal", format: .rgba16Float, width: width, height: height, usage: [.shaderRead, .shaderWrite])
        return guideNormal
    }

    private func ensureGuideRoughness(width: Int, height: Int) -> MTLTexture? {
        if let t = guideRoughness, t.width == width, t.height == height { return t }
        guideRoughness = makeTexture("MetalFXRoughness", format: .r8Unorm, width: width, height: height, usage: [.shaderRead, .shaderWrite])
        return guideRoughness
    }

    /// MetalFX temporal upscale (LDR internal -> full-size output). Uses the temporal denoised
    /// scaler when available, falling back to the plain temporal scaler on older systems; returns
    /// false and leaves the caller to run the bilinear fallback when MetalFX did not run.
    private func encodeMetalFX(commandBuffer: MTLCommandBuffer, input: MTLTexture, depth: MTLTexture, motion: MTLTexture, gbuffer: MTLTexture, output: MTLTexture) -> Bool {
        #if os(iOS) && !targetEnvironment(simulator)
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if encodeMetalFXDenoised(commandBuffer: commandBuffer, input: input, depth: depth, motion: motion, gbuffer: gbuffer, output: output) {
                return true
            }
        }
        #endif
        guard #available(iOS 16.0, *), metalFXEnabled else { return false }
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
    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    private func encodeMetalFXDenoised(commandBuffer: MTLCommandBuffer, input: MTLTexture, depth: MTLTexture, motion: MTLTexture, gbuffer: MTLTexture, output: MTLTexture) -> Bool {
        guard metalFXDenoisedEnabled, let guides = encodeMetalFXGuides(commandBuffer: commandBuffer, gbuffer: gbuffer) else { return false }
        if let s = metalFXDenoisedScaler as? MTLFXTemporalDenoisedScaler,
           s.inputWidth == input.width, s.inputHeight == input.height, s.outputWidth == output.width, s.outputHeight == output.height {
            configureMetalFXDenoised(s, input: input, depth: depth, motion: motion, output: output, normal: guides.normal, roughness: guides.roughness)
            s.encode(commandBuffer: commandBuffer)
            return true
        }
        let d = MTLFXTemporalDenoisedScalerDescriptor()
        d.inputWidth = input.width; d.inputHeight = input.height
        d.outputWidth = output.width; d.outputHeight = output.height
        d.colorTextureFormat = input.pixelFormat
        d.depthTextureFormat = depth.pixelFormat
        d.motionTextureFormat = motion.pixelFormat
        d.outputTextureFormat = output.pixelFormat
        d.diffuseAlbedoTextureFormat = input.pixelFormat
        d.specularAlbedoTextureFormat = input.pixelFormat
        d.normalTextureFormat = guides.normal.pixelFormat
        d.roughnessTextureFormat = guides.roughness.pixelFormat
        guard let s = d.makeTemporalDenoisedScaler(device: device) else { return false }
        metalFXDenoisedScaler = s
        metalFXDenoisedHistoryValid = false
        configureMetalFXDenoised(s, input: input, depth: depth, motion: motion, output: output, normal: guides.normal, roughness: guides.roughness)
        s.encode(commandBuffer: commandBuffer)
        return true
    }

    @available(iOS 26.0, *)
    private func configureMetalFXDenoised(_ s: MTLFXTemporalDenoisedScaler, input: MTLTexture, depth: MTLTexture, motion: MTLTexture, output: MTLTexture, normal: MTLTexture, roughness: MTLTexture) {
        s.colorTexture = input
        s.depthTexture = depth
        s.motionTexture = motion
        s.outputTexture = output
        // This engine is rasterised, so the current colour buffer doubles as the albedo guide and
        // the signed world normals / linear roughness come from the G-buffer guide pass.
        s.diffuseAlbedoTexture = input
        s.specularAlbedoTexture = input
        s.normalTexture = normal
        s.roughnessTexture = roughness
        // Motion vectors are (current - previous) in input pixels (top-left origin); MetalFX
        // expects (previous - current) pixel offsets, so negate them.
        s.motionVectorScaleX = -1.0
        s.motionVectorScaleY = -1.0
        // Cancel the sub-pixel jitter applied to the projection (NDC offset -> pixel offset).
        s.jitterOffsetX = lastJitterMetalFX.x
        s.jitterOffsetY = lastJitterMetalFX.y
        s.isDepthReversed = false
        s.preExposure = 1.0
        s.shouldResetHistory = !metalFXDenoisedHistoryValid
        s.fence = nil
        s.worldToViewMatrix = simd_float4x4(columns: (lastViewMatrix.c0, lastViewMatrix.c1, lastViewMatrix.c2, lastViewMatrix.c3))
        s.viewToClipMatrix = simd_float4x4(columns: (lastProjectionMatrix.c0, lastProjectionMatrix.c1, lastProjectionMatrix.c2, lastProjectionMatrix.c3))
        metalFXDenoisedHistoryValid = true
    }
    #endif
    #endif

    #if os(iOS) && !targetEnvironment(simulator)
    @available(iOS 16.0, *)
    private func configureMetalFX(_ s: MTLFXTemporalScaler, input: MTLTexture, depth: MTLTexture, motion: MTLTexture, output: MTLTexture) {
        s.colorTexture = input
        s.depthTexture = depth
        s.motionTexture = motion
        s.outputTexture = output
        // Motion vectors are (current - previous) in input pixels (top-left origin); MetalFX
        // expects (previous - current) pixel offsets, so negate them.
        s.motionVectorScaleX = -1.0
        s.motionVectorScaleY = -1.0
        // Cancel the sub-pixel jitter applied to the projection (NDC offset -> pixel offset).
        s.jitterOffsetX = lastJitterMetalFX.x
        s.jitterOffsetY = lastJitterMetalFX.y
        s.isDepthReversed = false
        s.preExposure = 1.0
        s.reset = !metalFXHistoryValid
        s.fence = nil
        metalFXHistoryValid = true
    }
    #endif

    /// Bilinear upscale fallback (blit is a copy, not a filter): use the detail compute kernel
    /// with amount 0 to resample to the output size, so a resized view still gets a full frame.
    private func encodeBilinear(commandBuffer: MTLCommandBuffer, from src: MTLTexture, to dst: MTLTexture) {
        if src.width != dst.width || src.height != dst.height {
            if let pipe = detailPipeline {
                var zero = SIMD4<Float>(0, 0, 0, 0)
                if let cenc = commandBuffer.makeComputeCommandEncoder() {
                    cenc.label = "NeuralResample"
                    cenc.setComputePipelineState(pipe)
                    cenc.setTexture(src, index: 0)
                    cenc.setTexture(dst, index: 1)
                    cenc.setBytes(&zero, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
                    let tw = pipe.threadExecutionWidth, th = pipe.maxTotalThreadsPerThreadgroup / tw
                    cenc.dispatchThreads(MTLSize(width: dst.width, height: dst.height, depth: 1), threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
                    cenc.endEncoding()
                    return
                }
            }
            copyTexture(commandBuffer: commandBuffer, from: src, to: dst)
            return
        }
        blitCopy(commandBuffer: commandBuffer, from: src, to: dst)
    }

    // MARK: - Encoders and draws

    private func postEncoder(_ commandBuffer: MTLCommandBuffer, target: MTLTexture, label: String) -> MTLRenderCommandEncoder? {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass)
        enc?.label = label
        return enc
    }

    private func drawShadow(_ enc: MTLRenderCommandEncoder, mesh: StaticMesh, model: Mat4) {
        var draw = DrawUniforms(model: model, baseColor: SIMD4<Float>(1, 1, 1, 1), pbr: SIMD4<Float>(0, 0, 1, 0), emissive: SIMD4<Float>(1, 1, 1, 0))
        enc.setVertexBuffer(mesh.vertexBuffer, offset: 0, index: 0)
        enc.setVertexBytes(&draw, length: MemoryLayout<DrawUniforms>.stride, index: 2)
        enc.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount, indexType: .uint32, indexBuffer: mesh.indexBuffer, indexBufferOffset: 0)
    }

    private func draw(_ enc: MTLRenderCommandEncoder, mesh: StaticMesh, descriptor d: MaterialDescriptor, model: Mat4, ao: MTLTexture?, aoScale: Float) {
        var draw = DrawUniforms(
            model: model,
            baseColor: d.baseColor,
            pbr: SIMD4<Float>(d.hasAlbedo ? 1 : 0, d.hasNormal ? 1 : 0, d.roughness, d.metallic),
            emissive: SIMD4<Float>(d.emissiveColor.x, d.emissiveColor.y, d.emissiveColor.z, d.emissiveStrength),
            extra: SIMD4<Float>(d.tiling, d.normalStrength, d.aoStrength, d.hasORM ? 1 : 0)
        )
        enc.setVertexBuffer(mesh.vertexBuffer, offset: 0, index: 0)
        enc.setVertexBytes(&draw, length: MemoryLayout<DrawUniforms>.stride, index: 2)
        enc.setFragmentBytes(&draw, length: MemoryLayout<DrawUniforms>.stride, index: 2)
        enc.setFragmentTexture(d.albedo, index: 0)
        enc.setFragmentTexture(d.normal ?? textures.white, index: 1)
        enc.setFragmentTexture(d.emissive ?? textures.black, index: 2)
        enc.setFragmentTexture(d.orm ?? textures.white, index: 4)
        enc.setFragmentTexture(ao ?? textures.white, index: 5)
        enc.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount, indexType: .uint32, indexBuffer: mesh.indexBuffer, indexBufferOffset: 0)
    }

    // MARK: - Dynamic mesh caches

    private func isCharacterPartVisible(_ part: RigPart, layer: RigLayer, distance: Float) -> Bool {
        if distance > 55 { return layer != .eyes && layer != .hairSide && layer != .accent && layer != .hat }
        if distance > 26 { return layer != .eyes && layer != .hairSide }
        return true
    }

    private func isVehiclePartVisible(_ part: VehiclePart, distance: Float) -> Bool {
        if distance <= 95 { return true }
        switch part {
        case .trim, .chrome, .cargo, .sign, .stripeRed: return false
        default: return true
        }
    }

    private func mix3(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> {
        a + (b - a) * t
    }

    private func vehicleMeshes(for specIndex: Int) -> [(part: VehiclePart, mesh: StaticMesh)] {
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

    private func characterMesh(bodyIndex: Int, body: CharacterBody, part: RigPart, layer: RigLayer) -> StaticMesh? {
        let key = CharacterMeshKey(body: bodyIndex, part: part, layer: layer)
        if let cached = characterMeshes[key] { return cached }
        if characterMissing.contains(key) { return nil }
        if let mesh = CharacterMeshBuilder.build(body: body, part: part, layer: layer, device: device) {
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

    private func makeFrame(camera: CameraState, aspect: Float, time: Float, jitter: SIMD2<Float>) -> FrameUniforms {
        let fov = camera.fovYDegrees * Float.pi / 180
        let view = Mat4.lookAt(eye: camera.eye, target: camera.target, up: Vec3(0, 1, 0))
        var proj = Mat4.perspective(fovYRadians: fov, aspect: aspect, near: Renderer.nearPlane, far: Renderer.farPlane)
        // Unjittered camera matrices for the MetalFX denoised scaler guides.
        lastViewMatrix = view
        lastProjectionMatrix = proj
        if jitter.x != 0 || jitter.y != 0 {
            // Sub-pixel jitter in clip space: offset the projection translation terms.
            proj.c2.x += jitter.x
            proj.c2.y += jitter.y
        }
        let tanHalf = ftan(fov * 0.5)

        // Slow day/night cycle (40 minutes) starting in the late-afternoon golden hour, plus a
        // periodic weather wave that brings rain and wet surfaces.
        let dayCycle = (time / 2400 + 0.4285).truncatingRemainder(dividingBy: 1)
        let sunHeight = fsin(dayCycle * 6.2831853) * 0.92
        let daylight = smoothstep(-0.10, 0.16, sunHeight)
        let night = 1 - daylight
        let elevation = asin(Double(clamp(sunHeight, -0.98, 0.98)))
        let sunDirection = EmberCore.normalize(sunAzimuth * Float(cos(elevation)) + Vec3(0, 1, 0) * Float(sin(elevation)))
        let sunLight = EmberCore.normalize(Vec3(sunDirection.x, max(sunDirection.y, 0.06), sunDirection.z))
        let lightDir = EmberCore.normalize(sunLight * max(daylight, 0.001) + moonDir * max(night, 0.001))

        let weatherWave = 0.5 + 0.5 * fsin(time * 0.013 - 0.161)
        let rain = smoothstep(0.55, 0.82, weatherWave)
        let wetness = smoothstep(0.40, 0.78, weatherWave)

        var f = FrameUniforms()
        f.viewProjection = proj * view

        // Cascaded shadow cameras (near + far), each snapped to its own texel grid.
        func lightMatrix(halfExtent: Float, size: Int) -> Mat4 {
            let snap = (halfExtent * 2) / Float(size)
            let focus = Vec3(
                (camera.target.x / snap).rounded() * snap,
                0,
                (camera.target.z / snap).rounded() * snap
            )
            let lightEye = focus + lightDir * 150
            let lightView = Mat4.lookAt(eye: lightEye, target: focus, up: Vec3(0, 1, 0))
            let lightProj = Mat4.orthographic(halfExtent: halfExtent, near: 1, far: 340)
            return lightProj * lightView
        }
        f.lightViewProjection = lightMatrix(halfExtent: shadowHalfExtent, size: Renderer.shadowSize)
        f.nearLightViewProjection = lightMatrix(halfExtent: nearShadowHalfExtent, size: Renderer.nearShadowSize)

        f.cameraPos = SIMD4<Float>(camera.eye.x, camera.eye.y, camera.eye.z, time)
        let fwd = EmberCore.normalize(camera.target - camera.eye)
        let right = EmberCore.normalize(EmberCore.cross(fwd, Vec3(0, 1, 0)))
        let up = EmberCore.cross(right, fwd)
        f.cameraForward = SIMD4<Float>(fwd.x, fwd.y, fwd.z, tanHalf * aspect)
        f.cameraRight = SIMD4<Float>(right.x, right.y, right.z, tanHalf)
        f.cameraUp = SIMD4<Float>(up.x, up.y, up.z, 0)

        let high = smoothstep(0.15, 0.55, sunHeight)
        let golden = (1 - high) * daylight
        let sunCol = mix3(SIMD3<Float>(1.0, 0.84, 0.64), SIMD3<Float>(1.0, 0.96, 0.90), high)
        let moonCol = SIMD3<Float>(0.58, 0.70, 1.0)
        let lightCol = mix3(sunCol, moonCol, night)
        let intensity = (3.2 * daylight + 0.65 * night) * (1 - 0.5 * rain)
        let daySky = mix3(SIMD3<Float>(0.34, 0.54, 0.94), SIMD3<Float>(0.42, 0.38, 0.62), golden * 0.45)
        let sky = mix3(daySky, SIMD3<Float>(0.050, 0.080, 0.185), night)
        let ground = mix3(SIMD3<Float>(0.30, 0.27, 0.24), SIMD3<Float>(0.035, 0.038, 0.060), night)
        let fogDay = mix3(SIMD3<Float>(0.76, 0.74, 0.78), SIMD3<Float>(0.84, 0.62, 0.48), golden * 0.9)
        let fogCol = mix3(fogDay, SIMD3<Float>(0.035, 0.048, 0.10), night)
        let fogDensity = 0.00038 + 0.00014 * golden + 0.00042 * rain + 0.00030 * night
        let ambient = 0.92 * daylight + 0.48 * night

        f.sunDir = SIMD4<Float>(lightDir.x, lightDir.y, lightDir.z, intensity)
        f.sunColor = SIMD4<Float>(lightCol.x, lightCol.y, lightCol.z, 1.0)
        f.skyColor = SIMD4<Float>(sky.x, sky.y, sky.z, ambient)
        f.groundColor = SIMD4<Float>(ground.x, ground.y, ground.z, 0)
        f.fogColor = SIMD4<Float>(fogCol.x, fogCol.y, fogCol.z, fogDensity)
        f.weather = SIMD4<Float>(wetness, night, rain, 0)
        return f
    }
}
