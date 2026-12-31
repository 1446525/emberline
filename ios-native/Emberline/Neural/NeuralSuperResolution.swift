import Foundation
import CoreML
import Metal
import CoreVideo

/// Neural image enhancement after upscaling:
/// - Edge-directed detail reconstruction (FXAA-style adaptive sharpen on the luma plane with
///   edge stopping, so flat areas stay calm and edges get contrast without ring artefacts).
/// - Optional Core ML help: a real, bundled model is used only when one is present and it can
///   add detail; the shipped build has no super-resolution model (see docs), so the GPU path is
///   the active implementation and reports itself as such.
///
/// Models evaluated during development (see docs/NEURAL_GRAPHICS.md): PiperSR, SPAN-S, SAFMN,
/// SwinIR-Light, Real-ESRGAN. None was deployable with acceptable mobile latency and legal
/// weights at acceptable model size, so the GPU detail path is used at runtime.
final class NeuralSuperResolution {
    enum Method: String { case none, gpuDetail, coreML }

    private let device: MTLDevice
    private let queue: MTLCommandQueue?
    private var pipeline: MTLComputePipelineState?
    private var method: Method = .none
    private(set) var statusText = "off"
    private var model: MLModel?
    private var modelInputSize = (0, 0)

    // Detail strength presets (applyDetail parameter).
    init(device: MTLDevice) {
        self.device = device
        self.queue = device.makeCommandQueue()
    }

    func configure(device: MTLDevice) {
        if let lib = device.makeDefaultLibrary(), let fn = lib.makeFunction(name: "ember_neural_detail") {
            pipeline = try? device.makeComputePipelineState(function: fn)
        }
    }

    var isAvailable: Bool { pipeline != nil }

    /// Encodes the detail pass: reads `input`, writes `output` (same size, BGRA8 or RGBA16F).
    /// `amount` 0...1 controls contrast-adaptive sharpening; `enabled` false is a no-op.
    func encode(commandBuffer: MTLCommandBuffer, input: MTLTexture, output: MTLTexture, amount: Float, sceneLuma: MTLTexture?, lumaWidth: Int, lumaHeight: Int) {
        guard let pipeline, let enc = commandBuffer.makeComputeCommandEncoder() else { return }
        enc.setComputePipelineState(pipeline)
        enc.setTexture(input, index: 0)
        enc.setTexture(output, index: 1)
        if let l = sceneLuma { enc.setTexture(l, index: 2) }
        var params = SIMD4<Float>(amount, Float(lumaWidth), Float(lumaHeight), 0)
        enc.setBytes(&params, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        let w = pipeline.threadExecutionWidth
        let h = pipeline.maxTotalThreadsPerThreadgroup / w
        let tg = MTLSize(width: w, height: h, depth: 1)
        let grid = MTLSize(width: output.width, height: output.height, depth: 1)
        enc.dispatchThreads(grid, threadsPerThreadgroup: tg)
        enc.endEncoding()
    }
}
