import Foundation
import Metal
#if os(iOS) && !targetEnvironment(simulator)
import MetalFX
#endif
import EmberCore

/// Temporal reconstruction: low-resolution scene render with sub-pixel camera jitter,
/// motion vectors and depth fed to MetalFX temporal upscaling. On devices without MetalFX
/// temporal support it falls back to a GPU bilinear upscale (no temporal accumulation).
final class NeuralTemporalReconstruction {
    private let device: MTLDevice
    #if os(iOS) && !targetEnvironment(simulator)
    private var scaler: MTLFXTemporalScaler?
    #endif
    private var inputSize = (0, 0)
    private var outputSize = (0, 0)
    private var historyValid = false
    private var jitterIndex = 0
    private(set) var isMetalFXAvailable = false
    private(set) var metalFXModelName = "MTLFXTemporalDenoisedScaler"
    private(set) var statusText = "off"

    // Halton(2,3) sequence for sub-pixel jitter, 32 phases (the phase count Apple's MetalFX
    // sample uses for 2x upscaling).
    private static let halton: [(Float, Float)] = {
        func h(_ i: Int, _ b: Int) -> Float {
            var f: Float = 1.0
            var r: Float = 0.0
            var k = i
            while k > 0 {
                f /= Float(b)
                r += f * Float(k % b)
                k /= b
            }
            return r
        }
        return (1...32).map { (h($0, 2), h($0, 3)) }
    }()

    init(device: MTLDevice) {
        self.device = device
        #if os(iOS) && !targetEnvironment(simulator)
        var supported = false
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let d = MTLFXTemporalDenoisedScalerDescriptor()
            d.inputWidth = 640; d.inputHeight = 360; d.outputWidth = 1280; d.outputHeight = 720
            d.colorTextureFormat = .bgra8Unorm_srgb
            d.depthTextureFormat = .depth32Float
            d.motionTextureFormat = .rg16Float
            d.outputTextureFormat = .bgra8Unorm_srgb
            d.diffuseAlbedoTextureFormat = .bgra8Unorm_srgb
            d.specularAlbedoTextureFormat = .bgra8Unorm_srgb
            d.normalTextureFormat = .rgba16Float
            d.roughnessTextureFormat = .r8Unorm
            supported = MTLFXTemporalDenoisedScalerDescriptor.supportsDevice(device)
            if supported { metalFXModelName = "MTLFXTemporalDenoisedScaler" }
        }
        #endif
        if !supported {
            if #available(iOS 16.0, *) {
                let d = MTLFXTemporalScalerDescriptor()
                d.inputWidth = 640; d.inputHeight = 360; d.outputWidth = 1280; d.outputHeight = 720
                d.colorTextureFormat = .bgra8Unorm_srgb
                d.depthTextureFormat = .depth32Float
                d.motionTextureFormat = .rg16Float
                d.outputTextureFormat = .bgra8Unorm_srgb
                supported = MTLFXTemporalScalerDescriptor.supportsDevice(device)
                if supported { metalFXModelName = "MTLFXTemporalScaler" }
            }
        }
        isMetalFXAvailable = supported
        #endif
    }

    /// Current jitter in input pixels, range (-0.5, 0.5), following Apple's MetalFX sample
    /// (WWDC22 session 10103 / "Applying temporal antialiasing and upscaling using MetalFX"):
    /// - the projection gets an NDC offset of `-2 * jitter / internalSize` on columns.2,
    /// - `MTLFXTemporalScaler.jitterOffset` gets `(jitter.x, -jitter.y)`.
    /// Call once per frame.
    func nextJitter() -> SIMD2<Float> {
        let h = NeuralTemporalReconstruction.halton[jitterIndex % 32]
        jitterIndex += 1
        return SIMD2<Float>(h.0 - 0.5, h.1 - 0.5)
    }

    func invalidateHistory() { historyValid = false }

    /// Encodes the upscale into `output` and returns true when MetalFX did the work.
    /// (The renderer now performs the MetalFX upscale in EmberRender; this remains for
    /// capability checks and the jitter sequence.)
    @discardableResult
    func encode(commandBuffer: MTLCommandBuffer, input: MTLTexture, depth: MTLTexture, motion: MTLTexture, output: MTLTexture, dt: Float, cameraPos: SIMD3<Float>, enableTemporal: Bool) -> Bool {
        statusText = isMetalFXAvailable ? "\(metalFXModelName) available (renderer stage)" : "bilinear fallback (MetalFX unavailable)"
        return false
    }

    /// The jitter that was handed to the scaler and the projection for this frame.
    private(set) var lastJitter = SIMD2<Float>(0, 0)

    func setJitter(_ j: SIMD2<Float>) { lastJitter = j }
}
