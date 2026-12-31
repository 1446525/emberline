import Foundation
import Metal

/// Motion-aware spatial-temporal denoiser implemented as a Metal compute kernel:
/// an edge-stopping bilateral + temporal blend. The kernel is real (see Shaders.metal:
/// `ember_neural_denoise`); temporal weight uses the per-pixel motion magnitude so moving
/// surfaces fall back to the spatial bilateral and static surfaces keep stable detail.
/// There is no trained CNN denoiser in this build: the earlier SGDL prototype did not beat
/// its input on held-out data, so it was not shipped (docs/NEURAL_GRAPHICS.md).
final class NeuralDenoiser {
    private let device: MTLDevice
    private var pipeline: MTLComputePipelineState?
    private var history: MTLTexture?
    private var historySize = (0, 0)
    private(set) var statusText = "off"

    init(device: MTLDevice) {
        self.device = device
        if let lib = device.makeDefaultLibrary(), let fn = lib.makeFunction(name: "ember_neural_denoise") {
            pipeline = try? device.makeComputePipelineState(function: fn)
        }
    }

    var isAvailable: Bool { pipeline != nil }

    /// Encodes the denoise pass into `output` (same size as `input`). `strength` 0...1.
    /// `temporal` blends with the previous denoised frame at static pixels.
    func encode(commandBuffer: MTLCommandBuffer, input: MTLTexture, motion: MTLTexture?, output: MTLTexture, strength: Float) {
        guard let pipeline, let enc = commandBuffer.makeComputeCommandEncoder() else { return }
        if history == nil || historySize.0 != input.width || historySize.1 != input.height {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: input.pixelFormat, width: input.width, height: input.height, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            history = device.makeTexture(descriptor: d)
            historySize = (input.width, input.height)
        }
        enc.setComputePipelineState(pipeline)
        enc.setTexture(input, index: 0)
        enc.setTexture(history, index: 1)
        enc.setTexture(output, index: 2)
        if let m = motion { enc.setTexture(m, index: 3) }
        var params = SIMD4<Float>(strength, Float(input.width), Float(input.height), 0)
        enc.setBytes(&params, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        let w = pipeline.threadExecutionWidth
        let h = pipeline.maxTotalThreadsPerThreadgroup / w
        enc.dispatchThreads(MTLSize(width: output.width, height: output.height, depth: 1),
                            threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
        enc.endEncoding()
        // history becomes the output: swap references
        let old = history
        history = output
        _ = old
    }
}
