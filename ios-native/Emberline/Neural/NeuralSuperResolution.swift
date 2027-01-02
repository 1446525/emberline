import Foundation
import CoreML
import Metal
import CoreVideo
import QuartzCore
import Accelerate
#if canImport(IOSurface)
import IOSurface
#endif

/// On-device neural super-resolution (PiperSR 2x, ModelPiper, CC BY 4.0).
///
/// PiperSR is a 453K-parameter convolutional network built for the Apple Neural Engine. It
/// doubles the resolution of a fixed-size frame; the bundled model accepts 640x360, 854x480 and
/// 1280x720 (16:9) inputs and returns exactly twice those sizes.
///
/// Pipeline:
/// - The renderer draws the 3D scene at the model's 16:9 input size with the vertical FOV
///   widened so the visible phone frame is a centred crop of that frame. The model input is
///   filled edge to edge (no letterbox bars, so padded black borders cannot bleed into the
///   output).
/// - Two input buffers (IOSurface-backed BGRA CVPixelBuffer + MTLTexture) let the GPU draw
///   frame N+1 while frame N is converted and sent to the Neural Engine.
/// - Tensor conversion uses vImage (one vectorised pass per plane) instead of Swift pixel loops.
/// - Outputs are written into one of three rotating textures. The renderer samples the newest
///   completed result and never overwrites a texture the GPU is still reading.
/// - The tier starts at 640x360; it is raised only when inference is fast, lowered when it is
///   slow, and the model pauses (MetalFX takes over) for a while if even 640x360 is too slow.
final class NeuralSuperResolution {
    /// Model input sizes in landscape orientation, smallest (fastest) first.
    static let modelShapes: [(w: Int, h: Int)] = [(640, 360), (854, 480), (1280, 720)]

    private struct Slot {
        var buffer: CVPixelBuffer
        var texture: MTLTexture
        var inUse: Bool
    }

    /// Reference-counted float plane scratch (alpha dummy + three output planes). A worker
    /// closure holds it while vImage writes into it, so a tier change cannot free it early.
    private final class Scratch {
        let pointer: UnsafeMutablePointer<Float>
        let count: Int
        init(count: Int) {
            self.count = count
            self.pointer = UnsafeMutablePointer<Float>.allocate(capacity: count)
        }
        deinit { pointer.deallocate() }
    }

    private let device: MTLDevice
    private let worker = DispatchQueue(label: "emberline.superResolution", qos: .userInitiated)
    private var detailPipeline: MTLComputePipelineState?
    private var model: MLModel?
    private var modelURL: URL?
    private var isLoading = false
    private(set) var isModelLoaded = false
    private(set) var loadError: String?
    private(set) var statusText = "loading PiperSR 2×"

    // Tier and timing (main thread).
    private var tier = 0
    private var tierShape = (w: 0, h: 0)
    private var smoothedInferenceMs: Double = 0
    private var inferenceSamples = 0
    private var lastTierChange: CFTimeInterval = 0
    private var throttledUntil: CFTimeInterval = 0
    private var isThrottled = false
    private(set) var lastInferenceMs: Double = 0

    // Input ring (main thread).
    private var inputSlots: [Slot] = []
    private var pendingInputSlot: Int?
    private var readyInputs: [Int] = []
    private var inferenceBusy = false
    private var ringGeneration = 0
    private var scratch: Scratch?

    // Output ring (main thread).
    private var outputSlots: [Slot] = []
    private var latestOutputSlot: Int?
    private var pendingPresentSlot: Int?
    private var gpuUseCount: [Int] = [0, 0, 0]

    init(device: MTLDevice) {
        self.device = device
    }

    /// Compiles the GPU detail kernel (fallback sharpening) and starts loading the bundled
    /// PiperSR Core ML model on a background queue. Safe to call once at start-up.
    func configure(device: MTLDevice, modelDirectory: URL?) {
        if let lib = device.makeDefaultLibrary(), let fn = lib.makeFunction(name: "ember_neural_detail") {
            detailPipeline = try? device.makeComputePipelineState(function: fn)
        }
        guard let dir = modelDirectory else {
            statusText = "PiperSR model not bundled"
            return
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        let candidates = names.filter {
            $0.hasPrefix("pipersr_") && ($0.hasSuffix(".mlmodelc") || $0.hasSuffix(".mlpackage"))
        }.sorted()
        guard let name = candidates.first else {
            statusText = "PiperSR model not bundled"
            return
        }
        modelURL = dir.appendingPathComponent(name)
        #if targetEnvironment(simulator)
        loadError = "Core ML super-resolution is disabled in the Simulator (no Neural Engine)"
        statusText = "unavailable (Simulator)"
        #else
        ensureModelLoaded()
        #endif
    }

    private func ensureModelLoaded() {
        guard !isModelLoaded, !isLoading, let url = modelURL else { return }
        isLoading = true
        statusText = "loading PiperSR 2×"
        worker.async { [weak self] in
            var loaded: MLModel?
            var failure: String?
            do {
                let cfg = MLModelConfiguration()
                // The PiperSR model card specifies .cpuAndNeuralEngine: every op runs on the
                // ANE, and .all silently routes work to the GPU (measured slower by the author).
                cfg.computeUnits = .cpuAndNeuralEngine
                let m = try MLModel(contentsOf: url, configuration: cfg)
                // Warm-up prediction: compiles the ANE graph once so the first visible frame
                // does not take the hit. Its time is not counted in the tier measurements.
                let shape = NeuralSuperResolution.modelShapes[0]
                if let input = try? MLMultiArray(shape: [1, 3, NSNumber(value: shape.h), NSNumber(value: shape.w)], dataType: .float32) {
                    memset(input.dataPointer, 0, shape.w * shape.h * 3 * MemoryLayout<Float>.size)
                    if let provider = try? MLDictionaryFeatureProvider(dictionary: ["input": MLFeatureValue(multiArray: input)]) {
                        _ = try? m.prediction(from: provider)
                    }
                }
                loaded = m
            } catch {
                failure = "PiperSR load failed: \(error.localizedDescription)"
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.isLoading = false
                if let loaded {
                    self.model = loaded
                    self.isModelLoaded = true
                    self.loadError = nil
                    self.tier = 0
                    self.lastTierChange = CACurrentMediaTime()
                    self.smoothedInferenceMs = 0
                    self.inferenceSamples = 0
                    self.ensureRing()
                    self.updateStatusText()
                } else {
                    self.loadError = failure
                    self.statusText = failure ?? "PiperSR load failed"
                }
            }
        }
    }

    /// True when the Core ML super-resolution model loaded and is not paused for being slow.
    var isModelAvailable: Bool { model != nil && !isThrottled }

    /// True when the GPU detail kernel exists (used for sharpening and as fallback).
    var isAvailable: Bool { detailPipeline != nil }

    /// Input shape of the tier currently selected.
    var currentShape: (w: Int, h: Int) {
        Self.modelShapes[min(max(tier, 0), Self.modelShapes.count - 1)]
    }

    // MARK: - Tier selection (main thread)

    /// Chooses the model input tier from the measured inference time. Starts at 640x360
    /// (tier 0) and only moves up when inference is fast; drops a tier or pauses the model
    /// when it is slow. `ceiling` is the tier the selected graphics preset allows.
    func selectTier(ceiling: Int) -> Int {
        let now = CACurrentMediaTime()
        if isThrottled {
            guard now >= throttledUntil else { return tier }
            isThrottled = false
            inferenceSamples = 0
            smoothedInferenceMs = 0
            lastTierChange = now
            updateStatusText()
        }
        let cap = min(max(ceiling, 0), Self.modelShapes.count - 1)
        if tier > cap {
            // The preset lowered the ceiling: step down right away.
            tier = cap
            lastTierChange = now
            inferenceSamples = 0
            smoothedInferenceMs = 0
            ensureRing()
            updateStatusText()
            return tier
        }
        guard inferenceSamples >= 8, now - lastTierChange > 0.9 else { return tier }
        if smoothedInferenceMs > 34 {
            if tier > 0 {
                tier -= 1
                lastTierChange = now
                inferenceSamples = 0
                smoothedInferenceMs = 0
                ensureRing()
                updateStatusText()
            } else {
                // Even the smallest tier is too slow for real-time on this device: pause the
                // model (MetalFX or the bilinear path draws instead) and release the queued
                // captures so nothing is stuck waiting while it is paused.
                isThrottled = true
                throttledUntil = now + 8
                inferenceSamples = 0
                latestOutputSlot = nil
                pendingPresentSlot = nil
                pendingInputSlot = nil
                readyInputs.removeAll()
                for i in inputSlots.indices { inputSlots[i].inUse = false }
                updateStatusText()
            }
        } else if smoothedInferenceMs < 16 && tier < cap {
            tier += 1
            lastTierChange = now
            inferenceSamples = 0
            smoothedInferenceMs = 0
            ensureRing()
            updateStatusText()
        }
        return tier
    }

    private func updateStatusText() {
        guard isModelLoaded else { return }
        let s = Self.modelShapes[min(max(tier, 0), Self.modelShapes.count - 1)]
        let ms = Int(smoothedInferenceMs.rounded())
        if isThrottled {
            statusText = "PiperSR paused (\(ms) ms, too slow) — MetalFX fallback"
        } else if inferenceSamples > 0 {
            statusText = "PiperSR 2× \(s.w)×\(s.h) → \(s.w * 2)×\(s.h * 2) (Core ML, \(ms) ms)"
        } else {
            statusText = "PiperSR 2× \(s.w)×\(s.h) → \(s.w * 2)×\(s.h * 2) (Core ML)"
        }
    }

    // MARK: - Renderer hooks (main thread)

    /// The model input texture the renderer should draw into for this frame, or nil when the
    /// model is unavailable, paused, or both input buffers are still in use.
    func captureTarget() -> MTLTexture? {
        guard isModelAvailable, !inputSlots.isEmpty else { return nil }
        if let pending = pendingInputSlot, pending < inputSlots.count {
            // A previous target was never submitted; release it.
            inputSlots[pending].inUse = false
            pendingInputSlot = nil
        }
        guard let idx = inputSlots.firstIndex(where: { !$0.inUse }) else { return nil }
        inputSlots[idx].inUse = true
        pendingInputSlot = idx
        return inputSlots[idx].texture
    }

    /// Called right after the renderer encoded the capture copy into the target texture.
    func submitCapture(commandBuffer: MTLCommandBuffer) {
        guard let idx = pendingInputSlot, idx < inputSlots.count else { return }
        pendingInputSlot = nil
        let gen = ringGeneration
        commandBuffer.addCompletedHandler { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.ringGeneration == gen, idx < self.inputSlots.count else { return }
                self.captureFinished(idx)
            }
        }
    }

    /// Newest completed super-resolution texture, or nil before the first result (the renderer
    /// then shows the current low-resolution frame through the same crop).
    func presentTexture() -> MTLTexture? {
        guard isModelAvailable, let slot = latestOutputSlot, slot < outputSlots.count else { return nil }
        pendingPresentSlot = slot
        return outputSlots[slot].texture
    }

    /// Called by the renderer after it encoded the present pass that samples the texture
    /// returned by `presentTexture()`. Keeps that output slot out of the writer's reach until
    /// the GPU command buffer has finished reading it.
    func presented(commandBuffer: MTLCommandBuffer) {
        guard let slot = pendingPresentSlot, slot < gpuUseCount.count else { return }
        pendingPresentSlot = nil
        gpuUseCount[slot] += 1
        commandBuffer.addCompletedHandler { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, slot < self.gpuUseCount.count else { return }
                self.gpuUseCount[slot] = max(0, self.gpuUseCount[slot] - 1)
            }
        }
    }

    // MARK: - Ring management (main thread)

    private func ensureRing() {
        let shape = Self.modelShapes[min(max(tier, 0), Self.modelShapes.count - 1)]
        if shape.w == tierShape.w && shape.h == tierShape.h && inputSlots.count == 2 && outputSlots.count == 3 { return }
        ringGeneration &+= 1
        tierShape = (shape.w, shape.h)
        pendingInputSlot = nil
        readyInputs.removeAll()
        latestOutputSlot = nil
        pendingPresentSlot = nil
        gpuUseCount = [0, 0, 0]
        inputSlots = []
        outputSlots = []
        for _ in 0..<2 {
            guard let pb = makePixelBuffer(width: shape.w, height: shape.h),
                  let tex = makeTexture(from: pb, usage: [.renderTarget, .shaderRead]) else { break }
            inputSlots.append(Slot(buffer: pb, texture: tex, inUse: false))
        }
        for _ in 0..<3 {
            guard let pb = makePixelBuffer(width: shape.w * 2, height: shape.h * 2),
                  let tex = makeTexture(from: pb, usage: [.shaderRead]) else { break }
            outputSlots.append(Slot(buffer: pb, texture: tex, inUse: false))
        }
        // Scratch holds the three float32 output planes (2w x 2h each = 12x the input pixel
        // count, used when the model returns float16) plus one alpha plane for the input
        // conversion.
        let floats = shape.w * shape.h * 13
        if scratch == nil || scratch!.count < floats {
            scratch = Scratch(count: floats)
        }
    }

    private func captureFinished(_ idx: Int) {
        guard isModelAvailable else {
            inputSlots[idx].inUse = false
            return
        }
        readyInputs.append(idx)
        // Keep at most two frames waiting; drop the oldest so the model works on the newest.
        while readyInputs.count > 2 {
            let drop = readyInputs.removeFirst()
            if drop < inputSlots.count { inputSlots[drop].inUse = false }
        }
        startNextInference()
    }

    private func pickOutputSlot() -> Int? {
        guard !outputSlots.isEmpty else { return nil }
        for i in outputSlots.indices where gpuUseCount[i] == 0 && i != latestOutputSlot { return i }
        return nil
    }

    private func startNextInference() {
        guard !inferenceBusy, isModelAvailable, let activeModel = model,
              let idx = readyInputs.first, idx < inputSlots.count,
              let outIdx = pickOutputSlot(), outIdx < outputSlots.count,
              let scratch = scratch else { return }
        readyInputs.removeFirst()
        inferenceBusy = true
        let gen = ringGeneration
        let shape = tierShape
        let inputBuffer = inputSlots[idx].buffer
        let outputBuffer = outputSlots[outIdx].buffer
        let started = CACurrentMediaTime()
        worker.async { [weak self] in
            var failure: String?
            do {
                let input = try NeuralSuperResolution.makeInputArray(from: inputBuffer, width: shape.w, height: shape.h,
                                                                    alphaScratch: scratch.pointer + 12 * shape.w * shape.h)
                // The input buffer is free again as soon as its pixels are in the tensor.
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.ringGeneration == gen, idx < self.inputSlots.count else { return }
                    self.inputSlots[idx].inUse = false
                }
                let provider = try MLDictionaryFeatureProvider(dictionary: ["input": MLFeatureValue(multiArray: input)])
                let prediction = try activeModel.prediction(from: provider)
                guard let output = prediction.featureValue(for: "clip_0")?.multiArrayValue else {
                    throw NSError(domain: "Emberline.NeuralSR", code: 1, userInfo: [NSLocalizedDescriptionKey: "PiperSR returned no output array"])
                }
                let outShape = output.shape.map { $0.intValue }
                guard outShape.count == 4, outShape[2] == shape.h * 2, outShape[3] == shape.w * 2 else {
                    throw NSError(domain: "Emberline.NeuralSR", code: 2, userInfo: [NSLocalizedDescriptionKey: "PiperSR output shape mismatch \(outShape)"])
                }
                try NeuralSuperResolution.writeOutput(output, to: outputBuffer, width: shape.w * 2, height: shape.h * 2,
                                                      scratch: scratch.pointer)
            } catch {
                failure = "PiperSR inference failed: \(error.localizedDescription)"
            }
            let ms = (CACurrentMediaTime() - started) * 1000.0
            DispatchQueue.main.async {
                guard let self else { return }
                self.finishInference(generation: gen, outputSlot: outIdx, ms: ms, failure: failure)
            }
        }
    }

    private func finishInference(generation gen: Int, outputSlot outIdx: Int, ms: Double, failure: String?) {
        inferenceBusy = false
        if ringGeneration == gen {
            if let failure {
                model = nil
                isModelLoaded = false
                loadError = failure
                statusText = failure
                latestOutputSlot = nil
                for i in inputSlots.indices { inputSlots[i].inUse = false }
                readyInputs.removeAll()
            } else {
                lastInferenceMs = ms
                smoothedInferenceMs = inferenceSamples == 0 ? ms : smoothedInferenceMs * 0.8 + ms * 0.2
                inferenceSamples += 1
                latestOutputSlot = outIdx
                updateStatusText()
            }
        }
        startNextInference()
    }

    // MARK: - Buffers

    private func makePixelBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        var pb: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
        return status == kCVReturnSuccess ? pb : nil
    }

    private func makeTexture(from pixelBuffer: CVPixelBuffer, usage: MTLTextureUsage) -> MTLTexture? {
        let w = CVPixelBufferGetWidth(pixelBuffer), h = CVPixelBufferGetHeight(pixelBuffer)
        guard w > 0, h > 0 else { return nil }
        #if canImport(IOSurface)
        if let surface = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue() {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: w, height: h, mipmapped: false)
            desc.usage = usage
            return device.makeTexture(descriptor: desc, iosurface: surface, plane: 0)
        }
        #endif
        return nil
    }

    // MARK: - Core ML tensor conversion (NCHW RGB, values in [0, 1]) via vImage

    private static func makeInputArray(from pixelBuffer: CVPixelBuffer, width: Int, height: Int,
                                       alphaScratch: UnsafeMutablePointer<Float>) throws -> MLMultiArray {
        let count = width * height
        let array = try MLMultiArray(shape: [1, 3, NSNumber(value: height), NSNumber(value: width)], dataType: .float32)
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return array }
        let rowBytes = width * MemoryLayout<Float>.size
        var src = vImage_Buffer(data: base, height: vImagePixelCount(height), width: vImagePixelCount(width),
                                rowBytes: CVPixelBufferGetBytesPerRow(pixelBuffer))
        let dst = array.dataPointer.assumingMemoryBound(to: Float.self)
        var planeR = vImage_Buffer(data: UnsafeMutableRawPointer(dst), height: vImagePixelCount(height),
                                   width: vImagePixelCount(width), rowBytes: rowBytes)
        var planeG = vImage_Buffer(data: UnsafeMutableRawPointer(dst + count), height: vImagePixelCount(height),
                                   width: vImagePixelCount(width), rowBytes: rowBytes)
        var planeB = vImage_Buffer(data: UnsafeMutableRawPointer(dst + 2 * count), height: vImagePixelCount(height),
                                   width: vImagePixelCount(width), rowBytes: rowBytes)
        var discarded = vImage_Buffer(data: UnsafeMutableRawPointer(alphaScratch), height: vImagePixelCount(height),
                                      width: vImagePixelCount(width), rowBytes: rowBytes)
        let maxFloat: [Float] = [1, 1, 1, 1]
        let minFloat: [Float] = [0, 0, 0, 0]
        // vImage's ARGB8888 source is read as bytes (A, R, G, B). The pixel buffer is BGRA
        // (B, G, R, A), so route the destination pointers accordingly: the "alpha" destination
        // receives B, "red" receives G, "green" receives R, and A goes into the scratch plane.
        let err = vImageConvert_ARGB8888toPlanarF(&src, &planeB, &planeG, &planeR, &discarded,
                                                  maxFloat, minFloat, vImage_Flags(kvImageNoFlags))
        if err != kvImageNoError {
            throw NSError(domain: "Emberline.NeuralSR", code: 4, userInfo: [NSLocalizedDescriptionKey: "vImage input conversion failed (\(err))"])
        }
        return array
    }

    private static func writeOutput(_ array: MLMultiArray, to pixelBuffer: CVPixelBuffer, width: Int, height: Int,
                                    scratch: UnsafeMutablePointer<Float>) throws {
        let count = width * height
        let strides = array.strides.map { $0.intValue }
        guard strides.count == 4, strides[3] == 1, strides[2] == width else {
            throw NSError(domain: "Emberline.NeuralSR", code: 3, userInfo: [NSLocalizedDescriptionKey: "PiperSR output layout is not row-major NCHW"])
        }
        let rowBytes = width * MemoryLayout<Float>.size
        var planeR = vImage_Buffer()
        var planeG = vImage_Buffer()
        var planeB = vImage_Buffer()
        if array.dataType == .float16 {
            // Convert the three float16 planes into the float32 scratch planes.
            let src = array.dataPointer.assumingMemoryBound(to: Float16.self)
            for c in 0..<3 {
                var srcPlane = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: src + c * count),
                                             height: vImagePixelCount(height), width: vImagePixelCount(width),
                                             rowBytes: width * MemoryLayout<Float16>.size)
                var dstPlane = vImage_Buffer(data: UnsafeMutableRawPointer(scratch + c * count),
                                             height: vImagePixelCount(height), width: vImagePixelCount(width),
                                             rowBytes: rowBytes)
                let err = vImageConvert_Planar16FtoPlanarF(&srcPlane, &dstPlane, vImage_Flags(kvImageNoFlags))
                if err != kvImageNoError {
                    throw NSError(domain: "Emberline.NeuralSR", code: 5, userInfo: [NSLocalizedDescriptionKey: "vImage float16 conversion failed (\(err))"])
                }
            }
            planeR = vImage_Buffer(data: UnsafeMutableRawPointer(scratch), height: vImagePixelCount(height),
                                   width: vImagePixelCount(width), rowBytes: rowBytes)
            planeG = vImage_Buffer(data: UnsafeMutableRawPointer(scratch + count), height: vImagePixelCount(height),
                                   width: vImagePixelCount(width), rowBytes: rowBytes)
            planeB = vImage_Buffer(data: UnsafeMutableRawPointer(scratch + 2 * count), height: vImagePixelCount(height),
                                   width: vImagePixelCount(width), rowBytes: rowBytes)
        } else if array.dataType == .float32 {
            let src = array.dataPointer.assumingMemoryBound(to: Float.self)
            planeR = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: src), height: vImagePixelCount(height),
                                   width: vImagePixelCount(width), rowBytes: rowBytes)
            planeG = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: src + count), height: vImagePixelCount(height),
                                   width: vImagePixelCount(width), rowBytes: rowBytes)
            planeB = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: src + 2 * count), height: vImagePixelCount(height),
                                   width: vImagePixelCount(width), rowBytes: rowBytes)
        } else {
            throw NSError(domain: "Emberline.NeuralSR", code: 6, userInfo: [NSLocalizedDescriptionKey: "PiperSR output is not float16 or float32"])
        }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            throw NSError(domain: "Emberline.NeuralSR", code: 7, userInfo: [NSLocalizedDescriptionKey: "PiperSR output buffer is not writable"])
        }
        var dest = vImage_Buffer(data: base, height: vImagePixelCount(height), width: vImagePixelCount(width),
                                 rowBytes: CVPixelBufferGetBytesPerRow(pixelBuffer))
        let maxFloat: [Float] = [1, 1, 1, 1]
        let minFloat: [Float] = [0, 0, 0, 0]
        // BGRX8888 destination memory is (B, G, R, X) = the pixel buffer's BGRA byte order.
        let err = vImageConvert_PlanarFToBGRX8888(&planeB, &planeG, &planeR, 255, &dest,
                                                  maxFloat, minFloat, vImage_Flags(kvImageNoFlags))
        if err != kvImageNoError {
            throw NSError(domain: "Emberline.NeuralSR", code: 8, userInfo: [NSLocalizedDescriptionKey: "vImage output conversion failed (\(err))"])
        }
    }
}
