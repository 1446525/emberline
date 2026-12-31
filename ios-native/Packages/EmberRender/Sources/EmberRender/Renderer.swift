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
import CoreVideo
#if canImport(IOSurface)
import IOSurface
#endif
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

public final class Renderer {
    public static let shadowSize = 2048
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
    private let neuralResamplePipeline: MTLRenderPipelineState
    private let neuralPresentPipeline: MTLRenderPipelineState
    private let ssrPipeline: MTLRenderPipelineState
    private let volumetricPipeline: MTLRenderPipelineState
    private let sceneDepthState: MTLDepthStencilState
    private let skyDepthState: MTLDepthStencilState
    private let shadowDepthState: MTLDepthStencilState
    private let shadowTexture: MTLTexture
    private let staticBatches: [(material: SceneMaterial, mesh: StaticMesh)]
    private let drawableFormat: MTLPixelFormat
    private static let neuralColorFormat: MTLPixelFormat = .rgba16Float
    private let samples: Int
    private let sunDir: Vec3
    private let shadowHalfExtent: Float = 70

    /// Neural pipeline hooks, set by the app target. Optional: the renderer works without them.
    public var neuralHooks: NeuralRenderHooks?

    // Output stage targets (full drawable size).
    private var compositePipelineLDR: MTLRenderPipelineState?
    private var presentPipeline: MTLRenderPipelineState?
    private var neuralSRCapturePipeline: MTLRenderPipelineState?
    private var neuralSRPresentPipeline: MTLRenderPipelineState?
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
    private var depthMSAA: MTLTexture?
    private var gbufferMSAA: MTLTexture?
    private var gbufferResolved: MTLTexture?
    private var reflectionTarget: MTLTexture?
    private var volumetricTarget: MTLTexture?
    private var bloomA: MTLTexture?
    private var bloomB: MTLTexture?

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
        self.sunDir = EmberCore.normalize(Vec3(-0.62, 0.34, -0.48))
        let requested = Swift.max(1, sampleCount)
        self.samples = device.supportsTextureSampleCount(requested) ? requested : 1

        guard let queue = device.makeCommandQueue() else { throw RendererError.noCommandQueue }
        self.queue = queue
        guard let library = device.makeDefaultLibrary() else { throw RendererError.noLibrary }
        let names = ["ember_scene_vertex", "ember_scene_fragment", "ember_sky_vertex", "ember_sky_fragment",
                     "ember_shadow_vertex", "ember_post_vertex", "ember_bloom_bright", "ember_bloom_blur", "ember_bloom_composite",
                     "ember_ssr_fragment", "ember_volumetric_fragment", "ember_neural_present_fragment",
                     "ember_neural_sr_capture_fragment", "ember_neural_sr_present_fragment",
                     "ember_neural_motion", "ember_neural_detail", "ember_neural_ao"]
        var functions: [String: MTLFunction] = [:]
        for name in names {
            guard let fn = library.makeFunction(name: name) else { throw RendererError.missingShader(name) }
            functions[name] = fn
        }
        if let fn = library.makeFunction(name: "ember_present_fragment") {
            functions["ember_present_fragment"] = fn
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
            return d
        }
        self.brightPipeline = try device.makeRenderPipelineState(descriptor: postDescriptor("ember_bloom_bright", pixelFormat: hdrFormat))
        self.blurPipeline = try device.makeRenderPipelineState(descriptor: postDescriptor("ember_bloom_blur", pixelFormat: hdrFormat))
        self.compositePipeline = try device.makeRenderPipelineState(descriptor: postDescriptor("ember_bloom_composite", pixelFormat: colorPixelFormat))
        self.neuralResamplePipeline = try device.makeRenderPipelineState(descriptor: postDescriptor("ember_neural_present_fragment", pixelFormat: Self.neuralColorFormat))
        self.neuralPresentPipeline = try device.makeRenderPipelineState(descriptor: postDescriptor("ember_neural_present_fragment", pixelFormat: colorPixelFormat))
        // LDR HDR->tonemapped intermediate (used when the neural upscale stage is active).
        let ldrDesc = MTLRenderPipelineDescriptor()
        ldrDesc.label = "EmberNeuralComposite"
        ldrDesc.vertexFunction = functions["ember_post_vertex"]
        ldrDesc.fragmentFunction = functions["ember_bloom_composite"]
        ldrDesc.colorAttachments[0].pixelFormat = Self.neuralColorFormat
        self.compositePipelineLDR = try device.makeRenderPipelineState(descriptor: ldrDesc)
        self.ssrPipeline = try device.makeRenderPipelineState(descriptor: postDescriptor("ember_ssr_fragment", pixelFormat: hdrFormat))
        self.volumetricPipeline = try device.makeRenderPipelineState(descriptor: postDescriptor("ember_volumetric_fragment", pixelFormat: hdrFormat))
        if functions["ember_present_fragment"] != nil {
            self.presentPipeline = try? device.makeRenderPipelineState(descriptor: postDescriptor("ember_present_fragment", pixelFormat: colorPixelFormat))
        }
        if functions["ember_neural_sr_capture_fragment"] != nil {
            self.neuralSRCapturePipeline = try? device.makeRenderPipelineState(descriptor: postDescriptor("ember_neural_sr_capture_fragment", pixelFormat: .bgra8Unorm_srgb))
        }
        if functions["ember_neural_sr_present_fragment"] != nil {
            self.neuralSRPresentPipeline = try? device.makeRenderPipelineState(descriptor: postDescriptor("ember_neural_sr_present_fragment", pixelFormat: Self.neuralColorFormat))
        }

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

        guard let textures = TextureLibrary(device: device) else { throw RendererError.noPipelineResources }
        self.textures = textures
        self.staticBatches = WorldMeshBuilder.build(city: city, device: device)

        // Muzzle flash billboard mesh (a small glowing sphere that scales with the flash amount).
        var flash = GeometryBuilder()
        flash.addEllipsoid(center: Vec3(0, 0, 0), radii: Vec3(0.05, 0.05, 0.09), segments: 10, rings: 6)
        self.muzzleMesh = MeshFactory.makeMesh(flash, device: device)
        buildNeuralPipelines(functions)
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
        let depth: MTLTexture
        let depthMultisample: MTLTexture?
        if samples > 1 {
            guard let msaa = make("DepthMSAA", format: .depth32Float, w: width, h: height, samples: samples, usage: [.renderTarget], storage: .private),
                  let resolvedDepth = make("DepthResolved", format: .depth32Float, w: width, h: height, samples: 1, usage: [.renderTarget, .shaderRead], storage: .private) else {
                return false
            }
            depth = resolvedDepth
            depthMultisample = msaa
        } else {
            guard let singleDepth = make("Depth", format: .depth32Float, w: width, h: height, samples: 1, usage: [.renderTarget, .shaderRead], storage: .private) else {
                return false
            }
            depth = singleDepth
            depthMultisample = nil
        }
        guard let resolved = make("SceneResolved", format: hdr, w: width, h: height, samples: 1, usage: [.renderTarget, .shaderRead], storage: .private),
              let gbuffer = make("GBufferResolved", format: hdr, w: width, h: height, samples: 1, usage: [.renderTarget, .shaderRead], storage: .private),
              let refl = make("Reflections", format: hdr, w: width / 2, h: height / 2, samples: 1, usage: [.renderTarget, .shaderRead], storage: .private),
              let vol = make("Volumetrics", format: hdr, w: width / 2, h: height / 2, samples: 1, usage: [.renderTarget, .shaderRead], storage: .private),
              let bloomW = make("BloomA", format: hdr, w: width / 2, h: height / 2, samples: 1, usage: [.renderTarget, .shaderRead], storage: .private),
              let bloomT = make("BloomB", format: hdr, w: width / 2, h: height / 2, samples: 1, usage: [.renderTarget, .shaderRead], storage: .private) else {
            return false
        }
        sceneResolved = resolved
        depthTarget = depth
        depthMSAA = depthMultisample
        gbufferResolved = gbuffer
        reflectionTarget = refl
        volumetricTarget = vol
        bloomA = bloomW
        bloomB = bloomT
        if samples > 1 {
            guard let msaa = make("SceneMSAA", format: hdr, w: width, h: height, samples: samples, usage: [.renderTarget], storage: .private),
                  let gmsaa = make("GBufferMSAA", format: hdr, w: width, h: height, samples: samples, usage: [.renderTarget], storage: .private) else { return false }
            sceneMSAA = msaa
            gbufferMSAA = gmsaa
        } else {
            sceneMSAA = nil
            gbufferMSAA = nil
        }
        return true
    }

    // MARK: - Frame

    public func draw(in view: MTKView, camera: CameraState, time: Float, snapshot: SessionSnapshot) {
        if !loggedFirstFrame {
            loggedFirstFrame = true
            NSLog("EMBERLINE native: first draw call size=%.0fx%.0f", view.drawableSize.width, view.drawableSize.height)
        }
        guard let drawable = view.currentDrawable,
              let outPass = view.currentRenderPassDescriptor,
              let commandBuffer = queue.makeCommandBuffer() else { return }

        let outW = Int(max(view.drawableSize.width, 1))
        let outH = Int(max(view.drawableSize.height, 1))
        var np = NeuralRenderParams()
        if let hooks = neuralHooks { np = hooks.neuralParams(drawableWidth: outW, drawableHeight: outH) }
        var iw = outW, ih = outH
        if np.internalWidth > 0 && np.internalHeight > 0 && np.useTemporalScale {
            iw = min(np.internalWidth, outW); ih = min(np.internalHeight, outH)
        }
        let useNeural = np.useDetail || (np.useTemporalScale && (iw != outW || ih != outH)) || np.useFrameGen

        guard ensureTargets(width: iw, height: ih, outputWidth: outW, outputHeight: outH),
              let resolved = sceneResolved, let depth = depthTarget,
              let gbuffer = gbufferResolved, let reflected = reflectionTarget, let volumetrics = volumetricTarget,
              let bloomA = bloomA, let bloomB = bloomB else { return }

        let aspect = Float(iw) / Float(ih)
        let jitter: SIMD2<Float> = (useNeural && np.useMetalFX) ? np.jitter : .zero
        var frame = makeFrame(camera: camera, aspect: aspect, time: time, jitter: jitter)
        let invCurrentVP = frame.viewProjection.inverse()
        let prevVP = hasPrevFrame ? prevViewProjection : frame.viewProjection
        lastJitterNDC = jitter
        lastFrameInvVP = invCurrentVP
        lastFramePrevVP = prevVP
        var reflUniforms = ReflectionUniforms()
        reflUniforms.params = SIMD4<Float>(1.0, ReflectionTrace.maxDistance, ReflectionTrace.thicknessBase, ReflectionTrace.thicknessScale)
        reflUniforms.screen = SIMD4<Float>(Float(reflected.width), Float(reflected.height), Renderer.farPlane, Float(ReflectionTrace.maxSteps))
        var volUniforms = VolumetricUniforms()
        volUniforms.params = SIMD4<Float>(VolumetricLight.intensity, VolumetricLight.maxDistance, VolumetricLight.density, VolumetricLight.heightFalloff)
        volUniforms.phase = SIMD4<Float>(VolumetricLight.anisotropy, Float(VolumetricLight.steps), Renderer.farPlane, 0)
        volUniforms.screen = SIMD4<Float>(Float(volumetrics.width), Float(volumetrics.height), 0, 0)

        let vehicles = snapshot.vehicles.map { v -> (specIndex: Int, model: Mat4, paint: SIMD3<Float>, brake: Bool, emergency: Bool, flash: Bool) in
            (v.specIndex, v.model, v.paint, v.brakeLights, v.emergency, v.flash)
        }
        var characters: [(bodyIndex: Int, root: Mat4, parts: [PartDraw])] = []
        characters.reserveCapacity(snapshot.characters.count)
        for c in snapshot.characters { characters.append((c.bodyIndex, c.root, c.parts)) }

        // 2a. Neural ambient occlusion from the previous frame's G-buffer (runs before the
        // scene pass overwrites it in this command buffer).
        if np.useAO, hasPrevFrame, let aoPipe = aoPipeline, let ao = ensureAO(width: iw, height: ih) {
            aoTargetStorage = ao
            aoScale = 1
            if let cenc = commandBuffer.makeComputeCommandEncoder() {
                cenc.label = "NeuralAO"
                cenc.setComputePipelineState(aoPipe)
                cenc.setTexture(gbuffer, index: 0)
                cenc.setTexture(ao, index: 1)
                var aoParams = SIMD4<Float>(Float(max(6, min(iw, ih) / 90)), Renderer.farPlane, 0.9, 0)
                cenc.setBytes(&aoParams, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
                let w = aoPipe.threadExecutionWidth, h = aoPipe.maxTotalThreadsPerThreadgroup / w
                cenc.dispatchThreads(MTLSize(width: iw, height: ih, depth: 1), threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
                cenc.endEncoding()
            }
        } else {
            aoTargetStorage = nil
            aoScale = 0
        }

        // 1. Shadow map.
        let shadowPass = MTLRenderPassDescriptor()
        shadowPass.depthAttachment.texture = shadowTexture
        shadowPass.depthAttachment.loadAction = .clear
        shadowPass.depthAttachment.storeAction = .store
        shadowPass.depthAttachment.clearDepth = 1.0
        if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: shadowPass) {
            enc.label = "Shadow"
            enc.setRenderPipelineState(shadowPipeline)
            enc.setDepthStencilState(shadowDepthState)
            enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            for batch in staticBatches { drawShadow(enc, mesh: batch.mesh, model: .identity) }
            for v in vehicles { for (_, mesh) in vehicleMeshes(for: v.specIndex) { drawShadow(enc, mesh: mesh, model: v.model) } }
            for c in characters {
                let body = characterBody(c.bodyIndex)
                for part in c.parts {
                    if let mesh = characterMesh(bodyIndex: c.bodyIndex, body: body, part: part.part, layer: part.layer) {
                        drawShadow(enc, mesh: mesh, model: c.root * part.model)
                    }
                }
            }
            enc.endEncoding()
        }

        // 2. Scene pass.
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
        scenePass.depthAttachment.storeAction = samples > 1 ? .multisampleResolve : .store
        scenePass.depthAttachment.texture = depthMSAA ?? depth
        scenePass.depthAttachment.resolveTexture = samples > 1 ? depth : nil
        if samples > 1 { scenePass.depthAttachment.depthResolveFilter = .min }

        guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: scenePass) else {
            commandBuffer.commit()
            return
        }
        enc.label = "Scene"
        enc.setCullMode(.none)
        enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentBytes(&reflUniforms, length: MemoryLayout<ReflectionUniforms>.stride, index: 3)
        enc.setFragmentTexture(shadowTexture, index: 3)

        enc.setRenderPipelineState(skyPipeline)
        enc.setDepthStencilState(skyDepthState)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        enc.setRenderPipelineState(scenePipeline)
        enc.setDepthStencilState(sceneDepthState)

        for batch in staticBatches {
            draw(enc, mesh: batch.mesh, descriptor: batch.material.descriptor(in: textures), model: .identity, ao: aoTarget, aoScale: aoScale)
        }
        for v in vehicles {
            for (part, mesh) in vehicleMeshes(for: v.specIndex) {
                let d = part.descriptor(paint: v.paint, brakeLights: v.brake, flash: v.flash, emergency: v.emergency, textures: textures)
                draw(enc, mesh: mesh, descriptor: d, model: v.model, ao: aoTarget, aoScale: aoScale)
            }
        }
        for c in characters {
            let body = characterBody(c.bodyIndex)
            for part in c.parts {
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
        post.params = SIMD4<Float>(1.05, 0.85, 0, 0)
        post.params2 = SIMD4<Float>(1.0, 0.6, aspect, 0.28)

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

        // 6. Composite.
        if useNeural, let ldr = ensureLDR(width: iw, height: ih), let compLDR = compositePipelineLDR, let final = ensureFinal(width: outW, height: outH) {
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
                cenc.setFragmentBytes(&post, length: MemoryLayout<PostUniforms>.stride, index: 1)
                cenc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                cenc.endEncoding()
            }
            neuralOutputStage(commandBuffer: commandBuffer, np: np, ldr: ldr, final: final, depth: depth, gbuffer: gbuffer)
            if np.useNeuralSR, let captureTarget = neuralHooks?.neuralSRCaptureTarget(contentWidth: iw, contentHeight: ih),
               let capturePipe = neuralSRCapturePipeline {
                encodeNeuralSRCapture(commandBuffer: commandBuffer, source: ldr, target: captureTarget, pipeline: capturePipe)
                neuralHooks?.neuralSRSubmitCapture(commandBuffer: commandBuffer)
            }
            if np.useFrameGen {
                neuralHooks?.neuralCaptureFrame(commandBuffer: commandBuffer, texture: final)
            }
            // Present through a render pass. Neural intermediates are linear RGBA16F textures;
            // the drawable's sRGB format performs the final display conversion.
            outPass.colorAttachments[0].loadAction = .dontCare
            outPass.colorAttachments[0].storeAction = .store
            if let out = commandBuffer.makeRenderCommandEncoder(descriptor: outPass) {
                out.label = "NeuralPresent"
                out.setRenderPipelineState(neuralPresentPipeline)
                out.setFragmentTexture(final, index: 0)
                out.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                out.endEncoding()
            }
        } else {
            outPass.colorAttachments[0].loadAction = .dontCare
            outPass.colorAttachments[0].storeAction = .store
            // When the drawable is larger than the internal composite, the plain composite path
            // only runs at native size (useNeural is false at native size).
            if let out = commandBuffer.makeRenderCommandEncoder(descriptor: outPass) {
                out.label = "Composite"
                out.setRenderPipelineState(compositePipeline)
                out.setFragmentTexture(resolved, index: 0)
                out.setFragmentTexture(bloomA, index: 1)
                out.setFragmentTexture(reflected, index: 2)
                out.setFragmentTexture(volumetrics, index: 3)
                out.setFragmentBytes(&post, length: MemoryLayout<PostUniforms>.stride, index: 1)
                out.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                out.endEncoding()
            }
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
            }
        }
        prevViewProjection = frame.viewProjection
        hasPrevFrame = true
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    // MARK: - Frame Generation Presentation

    /// Presents an AI-generated frame (from Core ML RIFE) directly to the swapchain.
    @discardableResult
    public func presentGeneratedFrame(in view: MTKView, pixelBuffer: CVPixelBuffer) -> Bool {
        guard let drawable = view.currentDrawable,
              let commandBuffer = queue.makeCommandBuffer() else { return false }

        let pw = CVPixelBufferGetWidth(pixelBuffer)
        let ph = CVPixelBufferGetHeight(pixelBuffer)
        guard pw > 0, ph > 0 else { return false }

        var srcTexture: MTLTexture?
        #if canImport(IOSurface)
        if let surface = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue() {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: pw, height: ph, mipmapped: false)
            desc.usage = [.shaderRead, .shaderWrite]
            srcTexture = device.makeTexture(descriptor: desc, iosurface: surface, plane: 0)
        }
        #endif

        if srcTexture == nil {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: pw, height: ph, mipmapped: false)
            desc.usage = [.shaderRead]
            if let tex = device.makeTexture(descriptor: desc) {
                CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
                if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
                    let stride = CVPixelBufferGetBytesPerRow(pixelBuffer)
                    tex.replace(region: MTLRegionMake2D(0, 0, pw, ph), mipmapLevel: 0, withBytes: base, bytesPerRow: stride)
                    srcTexture = tex
                }
                CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly)
            }
        }

        guard let source = srcTexture else { return false }

        var encodedToDrawable = false
        if let pipe = presentPipeline, let outPass = view.currentRenderPassDescriptor {
            outPass.colorAttachments[0].loadAction = .dontCare
            outPass.colorAttachments[0].storeAction = .store
            if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: outPass) {
                enc.label = "PresentGeneratedFrame"
                enc.setRenderPipelineState(pipe)
                enc.setFragmentTexture(source, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
                encodedToDrawable = true
            }
        }
        if !encodedToDrawable {
            let outW = Int(max(view.drawableSize.width, 1))
            let outH = Int(max(view.drawableSize.height, 1))
            if let final = ensureFinal(width: outW, height: outH) {
                encodeBilinear(commandBuffer: commandBuffer, from: source, to: final)
                blitCopy(commandBuffer: commandBuffer, from: final, to: drawable.texture)
            }
        }

        commandBuffer.addCompletedHandler { [weak self] cb in
            let gpu = cb.gpuEndTime > cb.gpuStartTime ? cb.gpuEndTime - cb.gpuStartTime : 0
            DispatchQueue.main.async {
                self?.lastGPUSeconds = gpu
            }
        }

        commandBuffer.present(drawable)
        commandBuffer.commit()
        return true
    }

    /// Core ML super-resolution result, MetalFX temporal upscale, or resample fallback into
    /// `final`, then the detail pass.
    private func neuralOutputStage(commandBuffer: MTLCommandBuffer, np: NeuralRenderParams, ldr: MTLTexture, final: MTLTexture, depth: MTLTexture, gbuffer: MTLTexture) {
        var usedSRModel = false
        if np.useNeuralSR, let srTexture = neuralHooks?.neuralSRPresentTexture(), let srPipe = neuralSRPresentPipeline {
            let region = neuralHooks?.neuralSRContentRegion() ?? SIMD4<Float>(0, 0, 1, 1)
            if let enc = postEncoder(commandBuffer, target: final, label: "NeuralSRPresent") {
                enc.setRenderPipelineState(srPipe)
                enc.setFragmentTexture(srTexture, index: 0)
                var r = region
                enc.setFragmentBytes(&r, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
                usedSRModel = true
            }
        }
        var motionTex: MTLTexture?
        if !usedSRModel && np.useMetalFX && hasPrevFrame {
            motionTex = encodeMotion(commandBuffer: commandBuffer, depth: depth, invVP: lastFrameInvVP, prevVP: lastFramePrevVP)
        }
        if usedSRModel {
            // The Core ML super-resolution model produced the frame.
        } else if np.useMetalFX, let m = motionTex, encodeMetalFX(commandBuffer: commandBuffer, input: ldr, depth: depth, motion: m, output: final) {
            // MetalFX wrote `final`.
        } else {
            encodeBilinear(commandBuffer: commandBuffer, from: ldr, to: final)
        }
        if np.useDetail, let detailPipe = detailPipeline, let scratch = ensureScratch(width: final.width, height: final.height) {
            computePass(commandBuffer: commandBuffer, pipeline: detailPipe, input: final, output: scratch, label: "NeuralDetail", params: SIMD4<Float>(np.detailAmount, 0, 0, 0), width: final.width, height: final.height)
            blitCopy(commandBuffer: commandBuffer, from: scratch, to: final)
        }
    }

    /// Draws the internal LDR frame into the model's fixed input texture (sRGB BGRA8). The
    /// content is centred and the uncovered bars are written as black.
    private func encodeNeuralSRCapture(commandBuffer: MTLCommandBuffer, source: MTLTexture, target: MTLTexture, pipeline: MTLRenderPipelineState) {
        let tw = max(target.width, 1), th = max(target.height, 1)
        let sw = max(source.width, 1), sh = max(source.height, 1)
        let ox = Float(max(tw - sw, 0)) * 0.5
        let oy = Float(max(th - sh, 0)) * 0.5
        let region = SIMD4<Float>(ox / Float(tw), oy / Float(th), Float(min(sw, tw)) / Float(tw), Float(min(sh, th)) / Float(th))
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        enc.label = "NeuralSRCapture"
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentTexture(source, index: 0)
        var r = region
        enc.setFragmentBytes(&r, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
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
    private var ldrIntermediate: MTLTexture?
    private var ldrFinal: MTLTexture?
    private var ldrScratch: MTLTexture?
    private var aoTargetStorage: MTLTexture?
    private var aoPipeline: MTLComputePipelineState?
    private var detailPipeline: MTLComputePipelineState?
    private var motionPipeline: MTLComputePipelineState?
    private var metalFXScaler: AnyObject?
    private var metalFXEnabled = false
    private var metalFXHistoryValid = false
    private var lastFrameInvVP: Mat4 = .identity
    private var lastFramePrevVP: Mat4 = .identity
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

    private func buildNeuralPipelines(_ functions: [String: MTLFunction]) {
        if let f = functions["ember_neural_detail"] { detailPipeline = try? device.makeComputePipelineState(function: f) }
        if let f = functions["ember_neural_motion"] { motionPipeline = try? device.makeComputePipelineState(function: f) }
        if let f = functions["ember_neural_ao"] { aoPipeline = try? device.makeComputePipelineState(function: f) }
        #if os(iOS) && !targetEnvironment(simulator)
        if #available(iOS 16.0, *) {
            let d = MTLFXTemporalScalerDescriptor()
            d.inputWidth = 640; d.inputHeight = 360; d.outputWidth = 1280; d.outputHeight = 720
            d.colorTextureFormat = Self.neuralColorFormat; d.depthTextureFormat = .depth32Float
            d.motionTextureFormat = .rgba16Float; d.outputTextureFormat = Self.neuralColorFormat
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

    private func ensureLDR(width: Int, height: Int) -> MTLTexture? {
        if let l = ldrIntermediate, l.width == width, l.height == height { return l }
        ldrIntermediate = makeTexture("LDREdge", format: Self.neuralColorFormat, width: width, height: height, usage: [.renderTarget, .shaderRead])
        return ldrIntermediate
    }

    private func ensureFinal(width: Int, height: Int) -> MTLTexture? {
        if let f = ldrFinal, f.width == width, f.height == height { return f }
        ldrFinal = makeTexture("NeuralFinal", format: Self.neuralColorFormat, width: width, height: height, usage: [.renderTarget, .shaderRead, .shaderWrite])
        return ldrFinal
    }

    private func ensureScratch(width: Int, height: Int) -> MTLTexture? {
        if let s = ldrScratch, s.width == width, s.height == height { return s }
        ldrScratch = makeTexture("NeuralScratch", format: Self.neuralColorFormat, width: width, height: height, usage: [.shaderRead, .shaderWrite])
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
        guard let motion = makeTexture("Motion", format: .rgba16Float, width: w, height: h, usage: [.shaderRead, .shaderWrite]),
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

    /// MetalFX temporal upscale (LDR internal -> full-size output). Returns false and leaves the
    /// caller to run the bilinear fallback when MetalFX is not available for this device/size.
    private func encodeMetalFX(commandBuffer: MTLCommandBuffer, input: MTLTexture, depth: MTLTexture, motion: MTLTexture, output: MTLTexture) -> Bool {
        #if os(iOS) && !targetEnvironment(simulator)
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
    @available(iOS 16.0, *)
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

    /// Linear-filter fallback to the output size. A render pass samples the full source into the
    /// full destination, even if the detail compute pipeline is unavailable.
    private func encodeBilinear(commandBuffer: MTLCommandBuffer, from src: MTLTexture, to dst: MTLTexture) {
        guard let enc = postEncoder(commandBuffer, target: dst, label: "NeuralResample") else { return }
        enc.setRenderPipelineState(neuralResamplePipeline)
        enc.setFragmentTexture(src, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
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
        var proj = Mat4.perspective(fovYRadians: fov, aspect: aspect, near: 0.2, far: Renderer.farPlane)
        if jitter.x != 0 || jitter.y != 0 {
            // Sub-pixel jitter in clip space: offset the projection translation terms.
            proj.c2.x += jitter.x
            proj.c2.y += jitter.y
        }
        let tanHalf = ftan(fov * 0.5)

        var f = FrameUniforms()
        f.viewProjection = proj * view

        // Shadow camera follows the camera target, snapped to the shadow texel grid.
        let snap = (shadowHalfExtent * 2) / Float(Renderer.shadowSize)
        let focus = Vec3(
            (camera.target.x / snap).rounded() * snap,
            0,
            (camera.target.z / snap).rounded() * snap
        )
        let lightEye = focus + sunDir * 150
        let lightView = Mat4.lookAt(eye: lightEye, target: focus, up: Vec3(0, 1, 0))
        let lightProj = Mat4.orthographic(halfExtent: shadowHalfExtent, near: 1, far: 340)
        f.lightViewProjection = lightProj * lightView

        f.cameraPos = SIMD4<Float>(camera.eye.x, camera.eye.y, camera.eye.z, time)
        let fwd = EmberCore.normalize(camera.target - camera.eye)
        let right = EmberCore.normalize(EmberCore.cross(fwd, Vec3(0, 1, 0)))
        let up = EmberCore.cross(right, fwd)
        f.cameraForward = SIMD4<Float>(fwd.x, fwd.y, fwd.z, tanHalf * aspect)
        f.cameraRight = SIMD4<Float>(right.x, right.y, right.z, tanHalf)
        f.cameraUp = SIMD4<Float>(up.x, up.y, up.z, 0)

        // Late afternoon: warm low sun, cool sky fill, light warm haze.
        f.sunDir = SIMD4<Float>(sunDir.x, sunDir.y, sunDir.z, 3.2)
        f.sunColor = SIMD4<Float>(1.0, 0.84, 0.64, 1.0)
        f.skyColor = SIMD4<Float>(0.36, 0.54, 0.94, 0.92)
        f.groundColor = SIMD4<Float>(0.30, 0.27, 0.24, 0)
        f.fogColor = SIMD4<Float>(0.82, 0.66, 0.54, 0.00042)
        return f
    }
}
