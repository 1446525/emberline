import Foundation
import Metal
import EmberCore
import simd

/// Per-pixel screen-space motion for the previous frame, reconstructed from depth and the
/// previous view-projection matrix (camera motion) plus the previous rigid transforms of the
/// large moving objects (vehicles). The output is an rg32Float texture in internal-resolution
/// pixel units, which is what MetalFX temporal scaling expects after motionVectorScale.
final class NeuralMotionEstimator {
    private let device: MTLDevice
    private var pipeline: MTLComputePipelineState?
    private var motion: MTLTexture?
    private var size = (0, 0)
    private var prevViewProjection: Mat4 = .identity
    private var hasPrev = false

    init(device: MTLDevice) {
        self.device = device
        if let lib = device.makeDefaultLibrary(), let fn = lib.makeFunction(name: "ember_neural_motion") {
            pipeline = try? device.makeComputePipelineState(function: fn)
        }
    }

    var isAvailable: Bool { pipeline != nil }

    /// Encodes the motion-vector pass. `depth` is the internal-resolution depth texture,
    /// `invViewProjection` the current inverse view-projection (world from clip).
    func encode(commandBuffer: MTLCommandBuffer, depth: MTLTexture, viewProjection: Mat4, prevViewProjection: Mat4) {
        guard let pipeline, let enc = commandBuffer.makeComputeCommandEncoder() else { return }
        if motion == nil || size.0 != depth.width || size.1 != depth.height {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg32Float, width: depth.width, height: depth.height, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            motion = device.makeTexture(descriptor: d)
            size = (depth.width, depth.height)
        }
        var params = MotionUniforms()
        params.currentViewProjection = viewProjection
        params.prevViewProjection = prevViewProjection
        enc.setComputePipelineState(pipeline)
        enc.setTexture(depth, index: 0)
        enc.setTexture(motion, index: 1)
        enc.setBytes(&params, length: MemoryLayout<MotionUniforms>.stride, index: 0)
        let w = pipeline.threadExecutionWidth
        let h = pipeline.maxTotalThreadsPerThreadgroup / w
        enc.dispatchThreads(MTLSize(width: depth.width, height: depth.height, depth: 1),
                            threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
        enc.endEncoding()
    }

    var texture: MTLTexture? { motion }
}

/// Must match `MotionUniforms` in Shaders.metal.
public struct MotionUniforms {
    public var currentViewProjection: Mat4 = .identity
    public var prevViewProjection: Mat4 = .identity
    public init() {}
}
