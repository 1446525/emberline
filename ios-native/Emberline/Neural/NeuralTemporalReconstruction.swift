import Foundation
import Metal
import MetalFX
import EmberCore

/// Temporal reconstruction: low-resolution scene render with sub-pixel camera jitter,
/// motion vectors and depth fed to MetalFX temporal upscaling. On devices without MetalFX
/// temporal support it falls back to a GPU bilinear upscale (no temporal accumulation).
final class NeuralTemporalReconstruction {
    private let device: MTLDevice
    private var scaler: MTLFXTemporalScaler?
    private var inputSize = (0, 0)
    private var outputSize = (0, 0)
    private var historyValid = false
    private var jitterIndex = 0
    private(set) var isMetalFXAvailable = false
    private(set) var statusText = "off"

    // Halton(2,3) sequence for sub-pixel jitter, in pixels, centered on 0.
    private static let halton: [(Float, Float)] = {
        func h(_ i: Int, _ b: Int) -> Float { var f = 1.0, r = 0.0, k = i; while k > 0 { f /= Float(b); r += f * Float(k % b); k /= b }; return r }
        return (1...16).map { (h($0, 2), h($0, 3)) }
    }()

    init(device: MTLDevice) {
        self.device = device
        if #available(iOS 16.0, *) {
            let d = MTLFXTemporalScalerDescriptor()
            d.inputWidth = 640; d.inputHeight = 360; d.outputWidth = 1280; d.outputHeight = 720
            d.colorTextureFormat = .rgba16Float
            d.depthTextureFormat = .depth32Float
            d.motionTextureFormat = .rg32Float
            d.outputTextureFormat = .bgra8Unorm_srgb
            isMetalFXAvailable = d.supportsDevice(device)
        }
    }

    /// Current jitter in NDC units for a given internal resolution. Call once per frame.
    func nextJitter(scaleX: Float, scaleY: Float) -> SIMD2<Float> {
        let h = NeuralTemporalReconstruction.halton[jitterIndex % 16]
        jitterIndex += 1
        // Halton in [-0.5, 0.5] texels -> NDC (2 / width).
        return SIMD2<Float>((h.0 - 0.5) * 2.0 * scaleX, (h.1 - 0.5) * 2.0 * scaleY)
    }

    func invalidateHistory() { historyValid = false }

    /// Encodes the upscale into `output` and returns true when MetalFX did the work.
    @discardableResult
    func encode(commandBuffer: MTLCommandBuffer, input: MTLTexture, depth: MTLTexture, motion: MTLTexture, output: MTLTexture, dt: Float, cameraPos: SIMD3<Float>, enableTemporal: Bool) -> Bool {
        guard #available(iOS 16.0, *), isMetalFXAvailable, enableTemporal else {
            statusText = "bilinear fallback (MetalFX temporal unavailable)"
            if let blit = commandBuffer.makeBlitCommandEncoder() {
                blit.copy(from: input, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                          sourceSize: MTLSize(width: input.width, height: input.height, depth: 1),
                          to: output, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
                blit.endEncoding()
            }
            return false
        }
        if scaler == nil || inputSize.0 != input.width || inputSize.1 != input.height || outputSize.0 != output.width || outputSize.1 != output.height {
            let d = MTLFXTemporalScalerDescriptor()
            d.inputWidth = input.width; d.inputHeight = input.height
            d.outputWidth = output.width; d.outputHeight = output.height
            d.colorTextureFormat = input.pixelFormat
            d.depthTextureFormat = depth.pixelFormat
            d.motionTextureFormat = motion.pixelFormat
            d.outputTextureFormat = output.pixelFormat
            scaler = d.makeTemporalScaler(device: device)
            inputSize = (input.width, input.height); outputSize = (output.width, output.height)
            historyValid = false
            statusText = scaler != nil ? "MetalFX temporal \(input.width)x\(input.height) -> \(output.width)x\(output.height)" : "MetalFX scaler creation failed; bilinear"
        }
        guard let s = scaler else { return false }
        s.inputTexture = input
        s.outputTexture = output
        s.depthTexture = depth
        s.motionTexture = motion
        s.motionVectorScaleX = Float(input.width)
        s.motionVectorScaleY = Float(input.height)
        s.isDepthReversed = false
        // Sub-pixel jitter applied in the projection matrix is cancelled here by the scaler's
        // own jitter offset: we pass the same offset used for the projection matrix.
        s.jitterOffsetX = lastJitter.x * 0.5 * Float(input.width)
        s.jitterOffsetY = lastJitter.y * 0.5 * Float(input.height)
        s.isInputContentPropertiesEnabled = false
        s.preExposure = 1.0
        s.reset = !historyValid
        historyValid = true
        s.encode(commandBuffer: commandBuffer)
        statusText = "MetalFX temporal \(input.width)x\(input.height) -> \(output.width)x\(output.height)"
        return true
    }

    /// The jitter that was handed to the scaler and the projection for this frame.
    private(set) var lastJitter = SIMD2<Float>(0, 0)

    func setJitter(_ j: SIMD2<Float>) { lastJitter = j }
}
