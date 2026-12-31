import Foundation
import CoreML
import Metal
import CoreVideo
import QuartzCore
#if canImport(IOSurface)
import IOSurface
#endif

/// On-device neural super-resolution.
///
/// The real upscaler is PiperSR 2x (ModelPiper, CC BY 4.0): a 453K-parameter convolutional
/// network built for the Apple Neural Engine and bundled in the app as a Core ML package.
/// It doubles the resolution of a fixed-size frame; the model enumerates 640x360, 854x480 and
/// 1280x720 (and their transposed portrait shapes). The renderer draws the 3D scene at the
/// chosen model input size (aspect-fitted and letterboxed inside the model input texture), the
/// engine runs inference on a background queue, and the renderer samples the newest result.
///
/// The GPU contrast-adaptive detail kernel (`ember_neural_detail`) stays as a post pass when
/// "neural detail enhancement" is on, as the frame-generation capture copy, and as the fallback
/// while the model has no finished frame (first frames, or the Simulator which has no ANE).
final class NeuralSuperResolution {
    enum Method: String { case none, gpuDetail, coreML }

    /// Model input sizes in landscape orientation (the app is landscape-only). PiperSR 2x
    /// enumerates these fixed shapes and outputs exactly twice the width and height.
    static let modelShapes: [(w: Int, h: Int)] = [(640, 360), (854, 480), (1280, 720)]

    private let device: MTLDevice
    private let renderQueue = DispatchQueue(label: "emberline.superResolution", qos: .userInitiated)
    private var pipeline: MTLComputePipelineState?
    private(set) var method: Method = .none
    private(set) var statusText = "off"
    private var model: MLModel?
    private var modelURL: URL?
    private(set) var loadError: String?
    private(set) var isModelLoaded = false

    // Model I/O for the frame in flight (main thread).
    private var currentTier = -1
    private var requestedBaseTier = -1
    private var lastTierChange: CFTimeInterval = 0
    private var busy = false
    private var captureBuffer: CVPixelBuffer?
    private var captureTexture: MTLTexture?
    private var captureWidth = 0
    private var captureHeight = 0
    private var pendingContent = (w: 0, h: 0)

    // Output ring (main thread) + latest finished frame.
    private var outputBuffers: [CVPixelBuffer] = []
    private var outputTextures: [MTLTexture] = []
    private var outputWidth = 0
    private var outputHeight = 0
    private var presentedSlot = 0
    private var nextSlot = 0
    private var latestFrame: (texture: MTLTexture, region: SIMD4<Float>, timestamp: CFTimeInterval)?

    private(set) var lastInferenceMs: Double = 0
    private var smoothedInferenceMs: Double = 0
    /// Called on the main thread after each successful inference with the measured milliseconds.
    var onInference: ((Double) -> Void)?

    init(device: MTLDevice) {
        self.device = device
    }

    /// Compiles the detail pipeline and loads the bundled Core ML model if one is present.
    func configure(device: MTLDevice, modelDirectory: URL?) {
        if let lib = device.makeDefaultLibrary(), let fn = lib.makeFunction(name: "ember_neural_detail") {
            pipeline = try? device.makeComputePipelineState(function: fn)
        }
        method = pipeline != nil ? .gpuDetail : .none
        statusText = pipeline != nil ? "GPU detail (Core ML model not used)" : "off"
        if let dir = modelDirectory {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            let candidates = names.filter {
                $0.hasPrefix("pipersr_") && ($0.hasSuffix(".mlmodelc") || $0.hasSuffix(".mlpackage"))
            }.sorted()
            if let n = candidates.first { modelURL = dir.appendingPathComponent(n) }
        }
        #if targetEnvironment(simulator)
        if modelURL != nil {
            loadError = "Core ML super-resolution is disabled in the Simulator (no Neural Engine)"
            statusText = loadError ?? "unavailable"
        }
        #else
        ensureModelLoaded()
        #endif
    }

    private func ensureModelLoaded() {
        guard !isModelLoaded, model == nil, let url = modelURL else { return }
        do {
            let cfg = MLModelConfiguration()
            // The PiperSR model card specifies .cpuAndNeuralEngine: every op runs on the ANE,
            // and .all silently routes work to the GPU (measured 23.6% slower by the author).
            cfg.computeUnits = .cpuAndNeuralEngine
            let m = try MLModel(contentsOf: url, configuration: cfg)
            model = m
            isModelLoaded = true
            method = .coreML
            statusText = Self.status(for: max(currentTier, 0))
        } catch {
            loadError = "PiperSR load failed: \(error.localizedDescription)"
            statusText = loadError ?? "PiperSR load failed"
        }
    }

    /// True when the Core ML super-resolution model loaded and can be used.
    var isModelAvailable: Bool { model != nil }

    /// True when the GPU detail kernel exists (used for the detail pass and as fallback).
    var isAvailable: Bool { pipeline != nil }

    private static func status(for tier: Int) -> String {
        let s = modelShapes[min(max(tier, 0), modelShapes.count - 1)]
        return "PiperSR 2× \(s.w)×\(s.h) → \(s.w * 2)×\(s.h * 2) (Core ML)"
    }

    /// Chooses the model input tier from the preset and the measured inference time.
    /// Tiers: 0 = 640x360 (fast), 1 = 854x480, 2 = 1280x720 (best). Automatic quality only
    /// lowers the tier when the measured inference time is over budget, so the frame rate holds.
    func selectTier(baseTier: Int, autoAdjust: Bool, budgetMs: Double) -> Int {
        let base = min(max(baseTier, 0), Self.modelShapes.count - 1)
        let now = CACurrentMediaTime()
        if currentTier < 0 || requestedBaseTier != base {
            requestedBaseTier = base
            currentTier = base
            lastTierChange = now
            smoothedInferenceMs = 0
            if isModelLoaded { statusText = Self.status(for: currentTier) }
        } else if autoAdjust, currentTier > 0, smoothedInferenceMs > budgetMs * 1.2, now - lastTierChange > 0.8 {
            currentTier -= 1
            lastTierChange = now
            smoothedInferenceMs = 0
            if isModelLoaded { statusText = Self.status(for: currentTier) }
        }
        return currentTier
    }

    // MARK: - Capture (renderer -> engine)

    /// Main thread: the texture the renderer should draw the internal frame into for the next
    /// inference. Returns nil while an inference is in flight or when the model is unavailable.
    func captureTarget(contentWidth: Int, contentHeight: Int) -> MTLTexture? {
        guard model != nil, !busy else { return nil }
        let shape = Self.modelShapes[min(max(currentTier, 0), Self.modelShapes.count - 1)]
        if captureWidth != shape.w || captureHeight != shape.h || captureTexture == nil {
            captureWidth = shape.w
            captureHeight = shape.h
            captureBuffer = nil
            captureTexture = nil
            if let pb = makePixelBuffer(width: shape.w, height: shape.h) {
                captureBuffer = pb
                captureTexture = makeTexture(from: pb, usage: [.renderTarget])
            }
        }
        guard captureBuffer != nil, let tex = captureTexture else { return nil }
        pendingContent = (contentWidth, contentHeight)
        busy = true
        return tex
    }

    /// Main thread: called after the capture render pass has been committed. Adds a completion
    /// handler on the GPU command buffer, then runs PiperSR on the background queue.
    func submitCapture(commandBuffer: MTLCommandBuffer) {
        commandBuffer.addCompletedHandler { [weak self] _ in
            DispatchQueue.main.async {
                self?.runInference()
            }
        }
    }

    private func runInference() {
        guard busy, let activeModel = model, let inputBuffer = captureBuffer, captureTexture != nil else {
            busy = false
            return
        }
        let inW = captureWidth, inH = captureHeight
        let outW = inW * 2, outH = inH * 2
        ensureOutputPool(width: outW, height: outH)
        guard outputBuffers.count >= 2 else {
            busy = false
            loadError = "PiperSR: could not allocate output buffers"
            statusText = loadError ?? "PiperSR: output allocation failed"
            return
        }
        var slot = (nextSlot + 1) % outputBuffers.count
        if slot == presentedSlot { slot = (slot + 1) % outputBuffers.count }
        nextSlot = slot
        let outputBuffer = outputBuffers[slot]
        let outputTexture = outputTextures[slot]
        let cw = pendingContent.w, ch = pendingContent.h
        let start = CACurrentMediaTime()
        renderQueue.async { [weak self] in
            var failure: String?
            var ms = 0.0
            do {
                let input = try Self.makeInputArray(from: inputBuffer, width: inW, height: inH)
                let provider = try MLDictionaryFeatureProvider(dictionary: [
                    "input": MLFeatureValue(multiArray: input),
                ])
                let prediction = try activeModel.prediction(from: provider)
                guard let output = prediction.featureValue(for: "clip_0")?.multiArrayValue else {
                    throw NSError(domain: "Emberline.NeuralSR", code: 1, userInfo: [NSLocalizedDescriptionKey: "PiperSR returned no output array"])
                }
                let shape = output.shape.map { $0.intValue }
                guard shape.count == 4, shape[2] == outH, shape[3] == outW else {
                    throw NSError(domain: "Emberline.NeuralSR", code: 2, userInfo: [NSLocalizedDescriptionKey: "PiperSR output shape mismatch \(shape)"])
                }
                Self.writeOutput(output, to: outputBuffer, width: outW, height: outH)
            } catch {
                failure = "PiperSR inference failed: \(error.localizedDescription)"
            }
            ms = (CACurrentMediaTime() - start) * 1000.0
            let region = Self.contentRegion(inputW: inW, inputH: inH, contentW: cw, contentH: ch)
            DispatchQueue.main.async {
                guard let self else { return }
                if let failure {
                    self.model = nil
                    self.isModelLoaded = false
                    self.loadError = failure
                    self.statusText = failure
                    self.latestFrame = nil
                } else {
                    self.latestFrame = (outputTexture, region, CACurrentMediaTime())
                    self.presentedSlot = slot
                    self.lastInferenceMs = ms
                    self.smoothedInferenceMs = self.smoothedInferenceMs == 0 ? ms : self.smoothedInferenceMs * 0.7 + ms * 0.3
                    self.onInference?(ms)
                }
                self.busy = false
            }
        }
    }

    // MARK: - Presentation (engine -> renderer)

    /// Main thread: newest finished super-resolution frame, if it is fresh.
    func presentTexture() -> MTLTexture? {
        guard let frame = latestFrame else { return nil }
        if CACurrentMediaTime() - frame.timestamp > 0.5 { return nil }
        return frame.texture
    }

    /// Main thread: valid content region (u0, v0, widthUV, heightUV) of the newest frame.
    func presentRegion() -> SIMD4<Float> {
        latestFrame?.region ?? SIMD4<Float>(0, 0, 1, 1)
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

    private func ensureOutputPool(width: Int, height: Int) {
        if outputWidth == width && outputHeight == height && outputBuffers.count >= 3 { return }
        outputWidth = width
        outputHeight = height
        outputBuffers = []
        outputTextures = []
        for _ in 0..<3 {
            guard let pb = makePixelBuffer(width: width, height: height), let tex = makeTexture(from: pb, usage: [.shaderRead]) else { break }
            outputBuffers.append(pb)
            outputTextures.append(tex)
        }
        presentedSlot = 0
        nextSlot = 0
        latestFrame = nil
    }

    private static func contentRegion(inputW: Int, inputH: Int, contentW: Int, contentH: Int) -> SIMD4<Float> {
        let cw = min(max(contentW, 1), inputW)
        let ch = min(max(contentH, 1), inputH)
        let ox = Float(max(inputW - cw, 0)) * 0.5 / Float(max(inputW, 1))
        let oy = Float(max(inputH - ch, 0)) * 0.5 / Float(max(inputH, 1))
        return SIMD4<Float>(ox, oy, Float(cw) / Float(max(inputW, 1)), Float(ch) / Float(max(inputH, 1)))
    }

    // MARK: - Core ML tensor conversion (NCHW RGB, values in [0, 1])

    private static func makeInputArray(from pixelBuffer: CVPixelBuffer, width: Int, height: Int) throws -> MLMultiArray {
        let count = width * height
        let array = try MLMultiArray(shape: [1, 3, NSNumber(value: height), NSNumber(value: width)], dataType: .float32)
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return array }
        let stride = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let src = base.assumingMemoryBound(to: UInt8.self)
        let dst = array.dataPointer.assumingMemoryBound(to: Float.self)
        let inv255: Float = 1.0 / 255.0
        for y in 0..<height {
            let row = src + y * stride
            let o = y * width
            for x in 0..<width {
                let p = row + x * 4
                let i = o + x
                // The capture texture is BGRA8 sRGB (R/G/B bytes at 2/1/0); the model wants RGB.
                dst[i] = Float(p[2]) * inv255
                dst[count + i] = Float(p[1]) * inv255
                dst[2 * count + i] = Float(p[0]) * inv255
            }
        }
        return array
    }

    private static func writeOutput(_ array: MLMultiArray, to pixelBuffer: CVPixelBuffer, width: Int, height: Int) {
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return }
        let stride = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let dst = base.assumingMemoryBound(to: UInt8.self)
        let strides = array.strides.map { $0.intValue }
        guard strides.count == 4 else { return }
        let sC = strides[1], sY = strides[2], sX = strides[3]
        let byte: (Float) -> UInt8 = { value in
            UInt8(min(max(value, 0.0), 1.0) * 255.0 + 0.5)
        }
        if array.dataType == .float16 {
            let src = array.dataPointer.assumingMemoryBound(to: Float16.self)
            for y in 0..<height {
                let row = dst + y * stride
                let rowOff = y * sY
                for x in 0..<width {
                    let off = rowOff + x * sX
                    let p = row + x * 4
                    p[0] = byte(Float(src[2 * sC + off]))
                    p[1] = byte(Float(src[sC + off]))
                    p[2] = byte(Float(src[off]))
                    p[3] = 255
                }
            }
        } else {
            let src = array.dataPointer.assumingMemoryBound(to: Float.self)
            for y in 0..<height {
                let row = dst + y * stride
                let rowOff = y * sY
                for x in 0..<width {
                    let off = rowOff + x * sX
                    let p = row + x * 4
                    p[0] = byte(src[2 * sC + off])
                    p[1] = byte(src[sC + off])
                    p[2] = byte(src[off])
                    p[3] = 255
                }
            }
        }
    }

    // MARK: - GPU detail kernel (fallback, post pass and frame-gen capture copy)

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
