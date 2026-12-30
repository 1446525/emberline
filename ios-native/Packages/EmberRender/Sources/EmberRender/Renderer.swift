// Metal renderer: shadow map pass + sky + opaque PBR-lite scene pass.
// All work is encoded on the main thread from MTKView's draw callback.
import Foundation
import Metal
import MetalKit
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

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let textures: TextureLibrary
    private let scenePipeline: MTLRenderPipelineState
    private let skyPipeline: MTLRenderPipelineState
    private let shadowPipeline: MTLRenderPipelineState
    private let sceneDepthState: MTLDepthStencilState
    private let skyDepthState: MTLDepthStencilState
    private let shadowDepthState: MTLDepthStencilState
    private let shadowTexture: MTLTexture
    private let staticBatches: [(material: StaticMaterial, mesh: StaticMesh)]
    private let playerBatches: [(material: StaticMaterial, mesh: StaticMesh)]
    private let sunDir: Vec3
    private let shadowHalfExtent: Float = 70

    public init(device: MTLDevice, city: CityModel, colorPixelFormat: MTLPixelFormat, sampleCount: Int) throws {
        self.device = device
        self.sunDir = EmberCore.normalize(Vec3(-0.62, 0.34, -0.48))
        guard let queue = device.makeCommandQueue() else { throw RendererError.noCommandQueue }
        self.queue = queue
        guard let library = device.makeDefaultLibrary() else { throw RendererError.noLibrary }
        guard let sceneV = library.makeFunction(name: "ember_scene_vertex"),
              let sceneF = library.makeFunction(name: "ember_scene_fragment"),
              let skyV = library.makeFunction(name: "ember_sky_vertex"),
              let skyF = library.makeFunction(name: "ember_sky_fragment"),
              let shadowV = library.makeFunction(name: "ember_shadow_vertex") else {
            throw RendererError.missingShader("Shaders.metal")
        }
        let samples = Swift.max(1, sampleCount)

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
        vd.layouts[0].stride = MemoryLayout<EmberVertex>.stride
        vd.layouts[0].stepFunction = .perVertex

        let sceneDesc = MTLRenderPipelineDescriptor()
        sceneDesc.label = "EmberScene"
        sceneDesc.vertexFunction = sceneV
        sceneDesc.fragmentFunction = sceneF
        sceneDesc.vertexDescriptor = vd
        sceneDesc.colorAttachments[0].pixelFormat = colorPixelFormat
        sceneDesc.depthAttachmentPixelFormat = .depth32Float
        sceneDesc.rasterSampleCount = samples
        self.scenePipeline = try device.makeRenderPipelineState(descriptor: sceneDesc)

        let skyDesc = MTLRenderPipelineDescriptor()
        skyDesc.label = "EmberSky"
        skyDesc.vertexFunction = skyV
        skyDesc.fragmentFunction = skyF
        skyDesc.colorAttachments[0].pixelFormat = colorPixelFormat
        skyDesc.depthAttachmentPixelFormat = .depth32Float
        skyDesc.rasterSampleCount = samples
        self.skyPipeline = try device.makeRenderPipelineState(descriptor: skyDesc)

        let shadowDesc = MTLRenderPipelineDescriptor()
        shadowDesc.label = "EmberShadow"
        shadowDesc.vertexFunction = shadowV
        shadowDesc.fragmentFunction = nil
        shadowDesc.vertexDescriptor = vd
        shadowDesc.depthAttachmentPixelFormat = .depth32Float
        self.shadowPipeline = try device.makeRenderPipelineState(descriptor: shadowDesc)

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
        self.playerBatches = PlayerMeshBuilder.build(device: device)
    }

    private static func makeDepthState(_ device: MTLDevice, compare: MTLCompareFunction, write: Bool) -> MTLDepthStencilState? {
        let desc = MTLDepthStencilDescriptor()
        desc.depthCompareFunction = compare
        desc.isDepthWriteEnabled = write
        return device.makeDepthStencilState(descriptor: desc)
    }

    // MARK: - Frame

    public func draw(in view: MTKView, camera: CameraState, playerModel: Mat4, time: Float) {
        guard let drawable = view.currentDrawable,
              let pass = view.currentRenderPassDescriptor,
              let commandBuffer = queue.makeCommandBuffer() else { return }

        let width = Swift.max(Float(view.drawableSize.width), 1)
        let height = Swift.max(Float(view.drawableSize.height), 1)
        var frame = makeFrame(camera: camera, aspect: width / height, time: time)

        // 1. Shadow map (static world only).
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
                enc.setVertexBuffer(batch.mesh.vertexBuffer, offset: 0, index: 0)
                enc.drawIndexedPrimitives(type: .triangle, indexCount: batch.mesh.indexCount, indexType: .uint32, indexBuffer: batch.mesh.indexBuffer, indexBufferOffset: 0)
            }
            enc.endEncoding()
        }

        // 2. Main pass: sky, city, player.
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 1.0)
        guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            commandBuffer.commit()
            return
        }
        enc.label = "Main"
        enc.setCullMode(.none)
        enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)

        enc.setRenderPipelineState(skyPipeline)
        enc.setDepthStencilState(skyDepthState)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        enc.setRenderPipelineState(scenePipeline)
        enc.setDepthStencilState(sceneDepthState)
        enc.setFragmentTexture(shadowTexture, index: 3)
        for batch in staticBatches {
            drawBatch(enc, material: batch.material, mesh: batch.mesh, model: .identity)
        }
        for batch in playerBatches {
            drawBatch(enc, material: batch.material, mesh: batch.mesh, model: playerModel)
        }

        enc.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    private func drawBatch(_ enc: MTLRenderCommandEncoder, material: StaticMaterial, mesh: StaticMesh, model: Mat4) {
        let d = material.descriptor(in: textures)
        var draw = DrawUniforms(
            model: model,
            baseColor: d.baseColor,
            pbr: SIMD4<Float>(d.hasAlbedo ? 1 : 0, d.hasNormal ? 1 : 0, d.roughness, d.metallic),
            emissive: SIMD4<Float>(1, 1, 1, d.emissiveStrength)
        )
        enc.setVertexBuffer(mesh.vertexBuffer, offset: 0, index: 0)
        enc.setVertexBytes(&draw, length: MemoryLayout<DrawUniforms>.stride, index: 2)
        enc.setFragmentBytes(&draw, length: MemoryLayout<DrawUniforms>.stride, index: 2)
        enc.setFragmentTexture(d.albedo, index: 0)
        enc.setFragmentTexture(d.normal ?? textures.white, index: 1)
        enc.setFragmentTexture(d.emissive ?? textures.black, index: 2)
        enc.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount, indexType: .uint32, indexBuffer: mesh.indexBuffer, indexBufferOffset: 0)
    }

    private func makeFrame(camera: CameraState, aspect: Float, time: Float) -> FrameUniforms {
        let fov = camera.fovYDegrees * Float.pi / 180
        let view = Mat4.lookAt(eye: camera.eye, target: camera.target, up: Vec3(0, 1, 0))
        let proj = Mat4.perspective(fovYRadians: fov, aspect: aspect, near: 0.2, far: 3500)
        let tanHalf = ftan(fov * 0.5)

        var f = FrameUniforms()
        f.viewProjection = proj * view

        // Shadow camera follows the player (camera target), snapped to the shadow texel grid.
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

        // Golden hour: low warm sun, cool sky fill, thin warm haze.
        f.sunDir = SIMD4<Float>(sunDir.x, sunDir.y, sunDir.z, 3.0)
        f.sunColor = SIMD4<Float>(1.0, 0.86, 0.68, 1.05)
        f.skyColor = SIMD4<Float>(0.40, 0.56, 0.88, 0.46)
        f.groundColor = SIMD4<Float>(0.24, 0.21, 0.19, 0)
        f.fogColor = SIMD4<Float>(0.80, 0.66, 0.56, 0.00050)
        return f
    }
}
