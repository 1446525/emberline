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
import MetalFX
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
    private let presentPipeline: MTLRenderPipelineState
    private let sharpenPipeline: MTLRenderPipelineState
    private let ssrPipeline: MTLRenderPipelineState
    private let volumetricPipeline: MTLRenderPipelineState
    private let sceneDepthState: MTLDepthStencilState
    private let skyDepthState: MTLDepthStencilState
    private let shadowDepthState: MTLDepthStencilState
    private let shadowTexture: MTLTexture
    private let staticBatches: [(material: SceneMaterial, mesh: StaticMesh)]
    private let drawableFormat: MTLPixelFormat
    private let samples: Int
    private let sunDir: Vec3
    private let shadowHalfExtent: Float = 70

    // Offscreen render targets, recreated when the drawable size or the upscale mode changes.
    private var targetDrawWidth = 0
    private var targetDrawHeight = 0
    private var targetAIUpscale = false
    /// Scene render resolution (half of the 4K-class output when AI upscaling is on).
    private var targetWidth = 0
    private var targetHeight = 0
    private var outputWidth = 0
    private var outputHeight = 0
    private var aiUpscaleActive = false
    private var sceneMSAA: MTLTexture?
    private var sceneResolved: MTLTexture?
    private var depthTarget: MTLTexture?
    private var gbufferMSAA: MTLTexture?
    private var gbufferResolved: MTLTexture?
    private var reflectionTarget: MTLTexture?
    private var volumetricTarget: MTLTexture?
    private var bloomA: MTLTexture?
    private var bloomB: MTLTexture?
    // AI upscaling: composite at the reduced render size, upscale to a 4K-class output.
    private var compositeTarget: MTLTexture?
    private var upscaledTarget: MTLTexture?
    private var spatialScaler: MTLFXSpatialScaler?
    /// Short status line: active upscaler (MetalFX / GPU fallback) and resolutions.
    public private(set) var upscaleStatus = "Native resolution"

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
                     "ember_ssr_fragment", "ember_volumetric_fragment", "ember_upscale_present", "ember_upscale_sharpen"]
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
            return d
        }
        self.brightPipeline = try device.makeRenderPipelineState(descriptor: postDescriptor("ember_bloom_bright", pixelFormat: hdrFormat))
        self.blurPipeline = try device.makeRenderPipelineState(descriptor: postDescriptor("ember_bloom_blur", pixelFormat: hdrFormat))
        self.compositePipeline = try device.makeRenderPipelineState(descriptor: postDescriptor("ember_bloom_composite", pixelFormat: colorPixelFormat))
        self.presentPipeline = try device.makeRenderPipelineState(descriptor: postDescriptor("ember_upscale_present", pixelFormat: colorPixelFormat))
        self.sharpenPipeline = try device.makeRenderPipelineState(descriptor: postDescriptor("ember_upscale_sharpen", pixelFormat: colorPixelFormat))
        self.ssrPipeline = try device.makeRenderPipelineState(descriptor: postDescriptor("ember_ssr_fragment", pixelFormat: hdrFormat))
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

        guard let textures = TextureLibrary(device: device) else { throw RendererError.noPipelineResources }
        self.textures = textures
        self.staticBatches = WorldMeshBuilder.build(city: city, device: device)

        // Muzzle flash billboard mesh (a small glowing sphere that scales with the flash amount).
        var flash = GeometryBuilder()
        flash.addEllipsoid(center: Vec3(0, 0, 0), radii: Vec3(0.05, 0.05, 0.09), segments: 10, rings: 6)
        self.muzzleMesh = MeshFactory.makeMesh(flash, device: device)
    }

    private static func makeDepthState(_ device: MTLDevice, compare: MTLCompareFunction, write: Bool) -> MTLDepthStencilState? {
        let desc = MTLDepthStencilDescriptor()
        desc.depthCompareFunction = compare
        desc.isDepthWriteEnabled = write
        return device.makeDepthStencilState(descriptor: desc)
    }

    // MARK: - Targets

    private func ensureTargets(drawableWidth: Int, drawableHeight: Int, aiUpscale4K: Bool) -> Bool {
        let drawW = max(1, drawableWidth)
        let drawH = max(1, drawableHeight)
        var outW = drawW
        var outH = drawH
        var renderW = drawW
        var renderH = drawH
        if aiUpscale4K {
            // 4K-class output: fit the drawable aspect inside 3840 x 2160.
            let scale = min(3840.0 / Float(drawW), 2160.0 / Float(drawH))
            outW = min(3840, max(2, Int((Float(drawW) * scale).rounded()) & ~1))
            outH = min(2160, max(2, Int((Float(drawH) * scale).rounded()) & ~1))
            // MetalFX spatial scaling supports up to 2x: render at half the output size.
            renderW = max(1, outW / 2)
            renderH = max(1, outH / 2)
        }
        if targetDrawWidth == drawW && targetDrawHeight == drawH && targetAIUpscale == aiUpscale4K && sceneResolved != nil {
            return true
        }
        targetDrawWidth = drawW
        targetDrawHeight = drawH
        targetAIUpscale = aiUpscale4K
        targetWidth = renderW
        targetHeight = renderH
        outputWidth = outW
        outputHeight = outH
        aiUpscaleActive = aiUpscale4K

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
        guard let resolved = make("SceneResolved", format: hdr, w: renderW, h: renderH, samples: 1, usage: [.renderTarget, .shaderRead], storage: .private),
              let depth = make("Depth", format: .depth32Float, w: renderW, h: renderH, samples: samples, usage: [.renderTarget], storage: .private),
              let gbuffer = make("GBufferResolved", format: hdr, w: renderW, h: renderH, samples: 1, usage: [.renderTarget, .shaderRead], storage: .private),
              let refl = make("Reflections", format: hdr, w: renderW / 2, h: renderH / 2, samples: 1, usage: [.renderTarget, .shaderRead], storage: .private),
              let vol = make("Volumetrics", format: hdr, w: renderW / 2, h: renderH / 2, samples: 1, usage: [.renderTarget, .shaderRead], storage: .private),
              let bloomW = make("BloomA", format: hdr, w: renderW / 2, h: renderH / 2, samples: 1, usage: [.renderTarget, .shaderRead], storage: .private),
              let bloomT = make("BloomB", format: hdr, w: renderW / 2, h: renderH / 2, samples: 1, usage: [.renderTarget, .shaderRead], storage: .private) else {
            sceneResolved = nil
            return false
        }
        sceneResolved = resolved
        depthTarget = depth
        gbufferResolved = gbuffer
        reflectionTarget = refl
        volumetricTarget = vol
        bloomA = bloomW
        bloomB = bloomT
        if samples > 1 {
            guard let msaa = make("SceneMSAA", format: hdr, w: renderW, h: renderH, samples: samples, usage: [.renderTarget], storage: .private),
                  let gmsaa = make("GBufferMSAA", format: hdr, w: renderW, h: renderH, samples: samples, usage: [.renderTarget], storage: .private) else {
                sceneResolved = nil
                return false
            }
            sceneMSAA = msaa
            gbufferMSAA = gmsaa
        } else {
            sceneMSAA = nil
            gbufferMSAA = nil
        }

        // AI upscaling: composite at the reduced render size, then upscale to the 4K-class
        // output. MetalFX (Apple's machine-learning spatial upscaler) is used when the GPU
        // supports it; otherwise a GPU sharpening pass does the upscale (for example in the
        // Simulator, which does not expose MetalFX).
        compositeTarget = nil
        upscaledTarget = nil
        spatialScaler = nil
        if aiUpscale4K {
            var scaler: MTLFXSpatialScaler?
            if MTLFXSpatialScalerDescriptor.supportsDevice(device) {
                let d = MTLFXSpatialScalerDescriptor()
                d.inputWidth = renderW
                d.inputHeight = renderH
                d.outputWidth = outW
                d.outputHeight = outH
                d.colorTextureFormat = drawableFormat
                d.outputTextureFormat = drawableFormat
                d.colorProcessingMode = .perceptual
                scaler = d.makeSpatialScaler(device: device)
            }
            let colorUsage = (scaler?.colorTextureUsage ?? [.shaderRead]).union([.renderTarget, .shaderRead])
            let outputUsage = (scaler?.outputTextureUsage ?? [.shaderRead]).union([.renderTarget, .shaderRead])
            guard let composite = make("CompositeLDR", format: drawableFormat, w: renderW, h: renderH, samples: 1, usage: colorUsage, storage: .private),
                  let upscaled = make("Upscaled4K", format: drawableFormat, w: outW, h: outH, samples: 1, usage: outputUsage, storage: .private) else {
                sceneResolved = nil
                return false
            }
            compositeTarget = composite
            upscaledTarget = upscaled
            if let s = scaler {
                s.colorTexture = composite
                s.outputTexture = upscaled
                s.inputContentWidth = renderW
                s.inputContentHeight = renderH
                spatialScaler = s
                upscaleStatus = String(format: "MetalFX AI upscale %d×%d → %d×%d (4K output)", renderW, renderH, outW, outH)
            } else {
                upscaleStatus = String(format: "GPU upscale (MetalFX unavailable) %d×%d → %d×%d", renderW, renderH, outW, outH)
            }
        } else {
            upscaleStatus = String(format: "Native %d×%d (AI upscaling off)", drawW, drawH)
        }
        return true
    }

    // MARK: - Frame

    public func draw(in view: MTKView, camera: CameraState, time: Float, snapshot: SessionSnapshot, aiUpscale4K: Bool = false) {
        guard let drawable = view.currentDrawable,
              let outPass = view.currentRenderPassDescriptor,
              let commandBuffer = queue.makeCommandBuffer() else { return }

        guard ensureTargets(drawableWidth: Int(max(view.drawableSize.width, 1)),
                            drawableHeight: Int(max(view.drawableSize.height, 1)),
                            aiUpscale4K: aiUpscale4K),
              let resolved = sceneResolved, let depth = depthTarget,
              let gbuffer = gbufferResolved, let reflected = reflectionTarget, let volumetrics = volumetricTarget,
              let bloomA = bloomA, let bloomB = bloomB else { return }
        if !loggedFirstFrame {
            loggedFirstFrame = true
            NSLog("EMBERLINE native: first draw call size=%.0fx%.0f | %@", view.drawableSize.width, view.drawableSize.height, upscaleStatus)
        }

        let width = targetWidth
        let height = targetHeight
        let aspect = Float(width) / Float(height)
        var frame = makeFrame(camera: camera, aspect: aspect, time: time)
        var reflUniforms = ReflectionUniforms()
        reflUniforms.params = SIMD4<Float>(1.0, ReflectionTrace.maxDistance, ReflectionTrace.thicknessBase, ReflectionTrace.thicknessScale)
        reflUniforms.screen = SIMD4<Float>(Float(reflected.width), Float(reflected.height), Renderer.farPlane, Float(ReflectionTrace.maxSteps))
        var volUniforms = VolumetricUniforms()
        volUniforms.params = SIMD4<Float>(VolumetricLight.intensity, VolumetricLight.maxDistance, VolumetricLight.density, VolumetricLight.heightFalloff)
        volUniforms.phase = SIMD4<Float>(VolumetricLight.anisotropy, Float(VolumetricLight.steps), Renderer.farPlane, 0)
        volUniforms.screen = SIMD4<Float>(Float(volumetrics.width), Float(volumetrics.height), 0, 0)

        // Gather dynamic draw items once per frame (builds meshes lazily).
        let vehicles = snapshot.vehicles.map { v -> (specIndex: Int, model: Mat4, paint: SIMD3<Float>, brake: Bool, emergency: Bool, flash: Bool) in
            (v.specIndex, v.model, v.paint, v.brakeLights, v.emergency, v.flash)
        }
        var characters: [(bodyIndex: Int, root: Mat4, parts: [PartDraw])] = []
        characters.reserveCapacity(snapshot.characters.count)
        for c in snapshot.characters { characters.append((c.bodyIndex, c.root, c.parts)) }

        // 1. Shadow map: static world, vehicles and characters.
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
            for batch in staticBatches {
                drawShadow(enc, mesh: batch.mesh, model: .identity)
            }
            for v in vehicles {
                for (_, mesh) in vehicleMeshes(for: v.specIndex) {
                    drawShadow(enc, mesh: mesh, model: v.model)
                }
            }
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

        // 2. Scene pass into the HDR target (MSAA when available, resolved to sceneResolved).
        let scenePass = MTLRenderPassDescriptor()
        scenePass.colorAttachments[0].loadAction = .clear
        scenePass.colorAttachments[0].clearColor = MTLClearColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 1.0)
        scenePass.colorAttachments[0].storeAction = samples > 1 ? .multisampleResolve : .store
        scenePass.colorAttachments[0].texture = sceneMSAA ?? resolved
        scenePass.colorAttachments[0].resolveTexture = samples > 1 ? resolved : nil
        // G-buffer: octahedral normal (rg), roughness (b), linear view depth / far (a).
        scenePass.colorAttachments[1].loadAction = .clear
        scenePass.colorAttachments[1].clearColor = MTLClearColor(red: 0.5, green: 0.5, blue: 0.0, alpha: 1.0)
        scenePass.colorAttachments[1].storeAction = samples > 1 ? .multisampleResolve : .store
        scenePass.colorAttachments[1].texture = gbufferMSAA ?? gbuffer
        scenePass.colorAttachments[1].resolveTexture = samples > 1 ? gbuffer : nil
        scenePass.depthAttachment.loadAction = .clear
        scenePass.depthAttachment.clearDepth = 1.0
        scenePass.depthAttachment.storeAction = .dontCare
        scenePass.depthAttachment.texture = depth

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

        // Static world.
        for batch in staticBatches {
            draw(enc, mesh: batch.mesh, descriptor: batch.material.descriptor(in: textures), model: .identity)
        }
        // Vehicles (per-spec mesh cache, tinted per vehicle).
        for v in vehicles {
            for (part, mesh) in vehicleMeshes(for: v.specIndex) {
                let d = part.descriptor(paint: v.paint, brakeLights: v.brake, flash: v.flash, emergency: v.emergency, textures: textures)
                draw(enc, mesh: mesh, descriptor: d, model: v.model)
            }
        }
        // Characters (per body/part/layer cache).
        for c in characters {
            let body = characterBody(c.bodyIndex)
            for part in c.parts {
                guard let mesh = characterMesh(bodyIndex: c.bodyIndex, body: body, part: part.part, layer: part.layer) else { continue }
                let d = CharacterMeshBuilder.descriptor(body: body, layer: part.layer, textures: textures)
                draw(enc, mesh: mesh, descriptor: d, model: c.root * part.model)
            }
        }
        // First-person weapon and muzzle flash.
        if let w = snapshot.weapon {
            for (part, mesh) in weaponMeshes(for: w.weaponIndex) {
                draw(enc, mesh: mesh, descriptor: part.descriptor(textures: textures), model: w.model)
            }
            if w.muzzleFlash > 0.04, let muzzle = muzzleMesh {
                let kind = WeaponCatalog.all[((w.weaponIndex % WeaponCatalog.count) + WeaponCatalog.count) % WeaponCatalog.count].kind
                let flash = w.muzzleFlash
                let s = 0.7 + 1.1 * flash
                let m = w.model * Mat4.translation(Vec3(0, 0.074, muzzleOffset(kind))) * Mat4.scale(Vec3(s, s, s + flash * 0.8))
                let d = MaterialDescriptor(albedo: textures.white, normal: nil, emissive: textures.white,
                                           baseColor: SIMD4<Float>(1.0, 0.72, 0.32, 1), roughness: 0.5, metallic: 0,
                                           hasAlbedo: false, hasNormal: false, emissiveStrength: 5.0 + 9.0 * flash)
                draw(enc, mesh: muzzle, descriptor: d, model: m)
            }
        }
        enc.endEncoding()

        // 2b. Ray-traced reflections at half resolution: one reflection ray per pixel marched
        // against the G-buffer depth and coloured from the resolved HDR scene.
        if let enc = postEncoder(commandBuffer, target: reflected, label: "Reflections") {
            enc.setRenderPipelineState(ssrPipeline)
            enc.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            enc.setFragmentBytes(&reflUniforms, length: MemoryLayout<ReflectionUniforms>.stride, index: 2)
            enc.setFragmentTexture(resolved, index: 0)
            enc.setFragmentTexture(gbuffer, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }

        // 2c. Volumetric lighting at half resolution: each pixel marches its view ray from the
        // eye to the scene depth through height fog, sampling the sun shadow map at every
        // step, so air in shadow scatters nothing and lit air forms visible light shafts.
        if let enc = postEncoder(commandBuffer, target: volumetrics, label: "Volumetrics") {
            enc.setRenderPipelineState(volumetricPipeline)
            enc.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            enc.setFragmentBytes(&volUniforms, length: MemoryLayout<VolumetricUniforms>.stride, index: 2)
            enc.setFragmentTexture(gbuffer, index: 0)
            enc.setFragmentTexture(shadowTexture, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }

        let halfW = Float(max(bloomA.width, 1))
        let halfH = Float(max(bloomA.height, 1))
        var post = PostUniforms()
        post.params = SIMD4<Float>(1.05, 0.85, 0, 0)
        post.params2 = SIMD4<Float>(1.0, 0.6, aspect, 0.28)

        // 3. Bloom bright pass: sceneResolved -> bloomA.
        if let enc = postEncoder(commandBuffer, target: bloomA, label: "BloomBright") {
            enc.setRenderPipelineState(brightPipeline)
            enc.setFragmentTexture(resolved, index: 0)
            enc.setFragmentBytes(&post, length: MemoryLayout<PostUniforms>.stride, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        // 4. Horizontal blur: bloomA -> bloomB.
        post.params.z = 1.0 / halfW
        post.params.w = 0.0
        if let enc = postEncoder(commandBuffer, target: bloomB, label: "BloomBlurH") {
            enc.setRenderPipelineState(blurPipeline)
            enc.setFragmentTexture(bloomA, index: 0)
            enc.setFragmentBytes(&post, length: MemoryLayout<PostUniforms>.stride, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        // 5. Vertical blur: bloomB -> bloomA.
        post.params.z = 0.0
        post.params.w = 1.0 / halfH
        if let enc = postEncoder(commandBuffer, target: bloomA, label: "BloomBlurV") {
            enc.setRenderPipelineState(blurPipeline)
            enc.setFragmentTexture(bloomB, index: 0)
            enc.setFragmentBytes(&post, length: MemoryLayout<PostUniforms>.stride, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        // 6. Composite: reflections + volumetric light + bloom + tonemap + vignette.
        // With AI upscaling the composite goes to the reduced-size LDR target, is upscaled to
        // the 4K-class output (MetalFX or GPU sharpening fallback) and is then copied into the
        // drawable. Without it the composite writes straight into the drawable.
        outPass.colorAttachments[0].loadAction = .dontCare
        outPass.colorAttachments[0].storeAction = .store
        if aiUpscaleActive, let composite = compositeTarget, let upscaled = upscaledTarget {
            if let enc = postEncoder(commandBuffer, target: composite, label: "Composite") {
                enc.setRenderPipelineState(compositePipeline)
                enc.setFragmentTexture(resolved, index: 0)
                enc.setFragmentTexture(bloomA, index: 1)
                enc.setFragmentTexture(reflected, index: 2)
                enc.setFragmentTexture(volumetrics, index: 3)
                enc.setFragmentBytes(&post, length: MemoryLayout<PostUniforms>.stride, index: 1)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
            }
            if let scaler = spatialScaler {
                scaler.colorTexture = composite
                scaler.outputTexture = upscaled
                scaler.inputContentWidth = width
                scaler.inputContentHeight = height
                scaler.encode(commandBuffer: commandBuffer)
            } else if let enc = postEncoder(commandBuffer, target: upscaled, label: "Upscale") {
                enc.setRenderPipelineState(sharpenPipeline)
                enc.setFragmentTexture(composite, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
            }
            guard let out = commandBuffer.makeRenderCommandEncoder(descriptor: outPass) else {
                commandBuffer.commit()
                return
            }
            out.label = "Present"
            out.setRenderPipelineState(presentPipeline)
            out.setFragmentTexture(upscaled, index: 0)
            out.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            out.endEncoding()
        } else {
            guard let out = commandBuffer.makeRenderCommandEncoder(descriptor: outPass) else {
                commandBuffer.commit()
                return
            }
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

        commandBuffer.present(drawable)
        commandBuffer.commit()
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

    private func draw(_ enc: MTLRenderCommandEncoder, mesh: StaticMesh, descriptor d: MaterialDescriptor, model: Mat4) {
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

    private func makeFrame(camera: CameraState, aspect: Float, time: Float) -> FrameUniforms {
        let fov = camera.fovYDegrees * Float.pi / 180
        let view = Mat4.lookAt(eye: camera.eye, target: camera.target, up: Vec3(0, 1, 0))
        let proj = Mat4.perspective(fovYRadians: fov, aspect: aspect, near: 0.2, far: Renderer.farPlane)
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
