import Foundation
import CoreML
import Metal
import CoreVideo
import VideoToolbox
#if canImport(IOSurface)
import IOSurface
#endif

/// Real frame generation through RIFE 4.25 Lite Core ML models bundled in the app
/// (rife_WxH.mlpackage, float16). VideoToolbox can be selected explicitly on supported SDKs,
/// but its processor output is not yet connected to the renderer's presentation queue.
/// Everything runs on the device. When no backend is usable the engine reports "off".
///
/// The settings slider 0...100% is a scheduling policy, not an API parameter: the engine asks
/// for a generated frame on a fraction of rendered frames that matches the intensity, so the
/// generated frames fill the gaps between rendered frames without adding more than one
/// interpolation per rendered frame.
final class NeuralFrameGeneration {
    enum Backend: String { case none, videoToolbox, rife }

    struct Result {
        var backend: Backend = .none
        var statusText: String = "off"
    }

    private let device: MTLDevice
    let modelURLs: [URL]
    private var loaded: [String: MLModel] = [:]
    private(set) var activeBackend: Backend = .none
    private(set) var statusText: String = "off"
    private(set) var loadError: String?
    private(set) var generatedCount: Int = 0
    private(set) var generatedTotal: Int = 0

    // VideoToolbox session (iOS 26+).
    private var vtProcessor: AnyObject?
    private var vtWidth = 0
    private var vtHeight = 0
    private var vtStatusText = "not initialised"

    // RIFE state.
    private var rifeW = 0
    private var rifeH = 0
    private var rifeModel: MLModel?
    private var nextOutputs: [MLMultiArray] = []
    private var renderQueue = DispatchQueue(label: "emberline.frameGen", qos: .userInitiated)
    private var pending = false
    private var historyEpoch = 0
    private(set) var lastGenerated: CVPixelBuffer?
    private var outputPool: [CVPixelBuffer] = []

    init(device: MTLDevice, modelURLs: [URL]) {
        self.device = device
        self.modelURLs = modelURLs.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    var modelWidth: Int { rifeW }
    var modelHeight: Int { rifeH }

    var availableModelSizes: [(w: Int, h: Int, url: URL)] {
        modelURLs.compactMap { url in
            let name = url.lastPathComponent.replacingOccurrences(of: ".mlmodelc", with: "").replacingOccurrences(of: ".mlpackage", with: "")
            let parts = name.split(separator: "_").last?.split(separator: "x") ?? []
            guard parts.count == 2, let d0 = Int(parts[0]), let d1 = Int(parts[1]) else { return nil }
            let h = min(d0, d1)
            let w = max(d0, d1)
            return (w, h, url)
        }.sorted { $0.w * $0.h < $1.w * $1.h }
    }

    /// Picks the bundled model whose resolution best matches the requested internal size.
    func pickModel(forWidth w: Int, height h: Int) -> (w: Int, h: Int, url: URL)? {
        let all = availableModelSizes
        let reqW = max(w, h)
        let reqH = min(w, h)
        let cands = all.filter { $0.w <= reqW + 16 && $0.h <= reqH + 16 }
        if let best = cands.last { return best }
        return all.first
    }

    /// Initialises the best backend for the method. Blocking; call from a background thread.
    @discardableResult
    func configure(method: FrameGenMethod, intensity: Int) -> Result {
        if method == .off || intensity <= 0 {
            activeBackend = .none; statusText = "off (disabled or 0%)"
            return Result(backend: .none, statusText: statusText)
        }
        if method == .videoToolbox {
            if #available(iOS 26.0, *), let r = tryVideoToolbox() { return r }
            statusText = "VideoToolbox unavailable: \(vtStatusText)"
            return Result(backend: .none, statusText: statusText)
        }
        if method == .auto || method == .rife {
            if let r = loadSmallestRife() { return r }
        }
        activeBackend = .none
        if statusText == "off" || statusText.isEmpty { statusText = "unavailable: no frame-generation backend" }
        return Result(backend: .none, statusText: statusText)
    }

    /// Apple's low-latency frame interpolation (VTLowLatencyFrameInterpolationConfiguration and
    /// VTFrameProcessor) needs the iOS 26 SDK. This project builds with Xcode 16.4 (iOS 18.5 SDK),
    /// where those symbols do not exist; the path is compiled only with -DENABLE_VT26 (Xcode 26+).
    private func tryVideoToolbox() -> Result? {
        #if ENABLE_VT26
        if #available(iOS 26.0, *) {
            let w = 640, h = 360
            let cfg = VTLowLatencyFrameInterpolationConfiguration(frameWidth: w, frameHeight: h, numberOfInterpolatedFrames: 1)
            guard cfg.isSupported else { vtStatusText = "configuration not supported on this device"; return nil }
            do {
                let proc = VTFrameProcessor()
                try proc.startSession(configuration: cfg)
                vtProcessor = proc
                vtWidth = w; vtHeight = h
                activeBackend = .videoToolbox
                statusText = "VideoToolbox low-latency \(w)x\(h)"
                return Result(backend: .videoToolbox, statusText: statusText)
            } catch {
                vtStatusText = "startSession failed: \(error.localizedDescription)"
                return nil
            }
        }
        #endif
        vtStatusText = "VideoToolbox low-latency needs the iOS 26 SDK (build not enabled)"
        return nil
    }

    private func loadSmallestRife() -> Result? {
        guard let pick = availableModelSizes.first else { statusText = "no RIFE model in bundle"; return nil }
        do {
            let cfg = MLModelConfiguration()
            cfg.computeUnits = .all
            let model = try MLModel(contentsOf: pick.url, configuration: cfg)
            rifeModel = model
            if let shape = model.modelDescription.inputDescriptionsByName["img0"]?.multiArrayConstraint?.shape, shape.count == 4 {
                rifeH = shape[2].intValue
                rifeW = shape[3].intValue
            } else {
                rifeW = pick.w
                rifeH = pick.h
            }
            activeBackend = .rife
            statusText = "RIFE 4.25 Lite \(rifeW)x\(rifeH) Core ML"
            return Result(backend: .rife, statusText: statusText)
        } catch {
            loadError = "RIFE load failed: \(error.localizedDescription)"
            statusText = loadError ?? "RIFE load failed"
            return nil
        }
    }

    private func makeBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        var pb: CVPixelBuffer?
        let st = CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
        return st == kCVReturnSuccess ? pb : nil
    }

    // MARK: - Frame Capture Helpers

    private var captureBufferA: CVPixelBuffer?
    private var captureBufferB: CVPixelBuffer?
    private var useBufferA = true
    private var lastCapturedBuffer: CVPixelBuffer?

    func acquireCaptureBuffer() -> CVPixelBuffer? {
        // Core ML reads the last submitted pair on renderQueue. Do not recycle either
        // capture buffer until inference has finished and pending is cleared on main.
        guard !pending else { return nil }
        let w = rifeW > 0 ? rifeW : 320
        let h = rifeH > 0 ? rifeH : 192
        if useBufferA {
            if captureBufferA == nil || CVPixelBufferGetWidth(captureBufferA!) != w || CVPixelBufferGetHeight(captureBufferA!) != h {
                captureBufferA = makeBuffer(width: w, height: h)
            }
            useBufferA = false
            return captureBufferA
        } else {
            if captureBufferB == nil || CVPixelBufferGetWidth(captureBufferB!) != w || CVPixelBufferGetHeight(captureBufferB!) != h {
                captureBufferB = makeBuffer(width: w, height: h)
            }
            useBufferA = true
            return captureBufferB
        }
    }

    func makeCaptureTexture(for pixelBuffer: CVPixelBuffer) -> MTLTexture? {
        let w = CVPixelBufferGetWidth(pixelBuffer)
        let h = CVPixelBufferGetHeight(pixelBuffer)
        #if canImport(IOSurface)
        if let surface = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue() {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
            desc.usage = [.shaderWrite, .shaderRead, .renderTarget]
            return device.makeTexture(descriptor: desc, iosurface: surface, plane: 0)
        }
        #endif
        return nil
    }

    func recordRenderedFrame(pixelBuffer: CVPixelBuffer, intensity: Int) {
        guard activeBackend == .rife else { return }
        if let prev = lastCapturedBuffer, shouldGenerate(intensity: intensity) {
            submit(previous: prev, current: pixelBuffer, intensity: intensity)
        }
        lastCapturedBuffer = pixelBuffer
    }

    func resetHistory() {
        historyEpoch += 1
        lastCapturedBuffer = nil
        lastGenerated = nil
        generatedQueue.removeAll()
    }

    /// True when a new frame may be generated for this rendered frame. The intensity slider
    /// decides the cadence: 100% = every rendered frame gets one generated frame between it and
    /// the next; 50% = every second; 25% = every fourth; 1...100 maps linearly.
    private var cadenceCounter = 0
    func shouldGenerate(intensity: Int) -> Bool {
        guard activeBackend != .none, intensity > 0 else { return false }
        cadenceCounter += 1
        let period = max(1, Int((100.0 / Double(min(intensity, 100))).rounded()))
        return cadenceCounter % period == 0
    }

    /// Asynchronously generates the intermediate frame between `previous` and `current`
    /// (both BGRA8, any size; they are resampled to the model size). Result appears in
    /// `takeGeneratedFrame()` on the main thread on a later tick.
    func submit(previous: CVPixelBuffer, current: CVPixelBuffer, intensity: Int) {
        guard activeBackend == .rife, let model = rifeModel, !pending else { return }
        pending = true
        let epoch = historyEpoch
        let w = rifeW, h = rifeH
        renderQueue.async { [weak self] in
            guard let self else { return }
            var result: CVPixelBuffer?
            if let out = self.makeBuffer(width: w, height: h),
               let a = Self.makeArray(w: w, h: h), let b = Self.makeArray(w: w, h: h) {
                Self.fill(a, from: previous, w: w, h: h)
                Self.fill(b, from: current, w: w, h: h)
                do {
                    let provider = try MLDictionaryFeatureProvider(dictionary: ["img0": MLFeatureValue(multiArray: a), "img1": MLFeatureValue(multiArray: b)])
                    let pred = try model.prediction(from: provider)
                    if let frame = pred.featureValue(for: "frame")?.multiArrayValue {
                        Self.copy(frame, to: out, w: w, h: h)
                        result = out
                    }
                } catch {
                    self.loadError = "RIFE inference failed: \(error.localizedDescription)"
                }
            }
            DispatchQueue.main.async {
                if epoch == self.historyEpoch, let r = result {
                    self.lastGenerated = r
                    self.generatedQueue.append(r)
                    self.generatedCount += 1
                    self.generatedTotal += 1
                }
                self.pending = false
            }
        }
    }

    private var generatedQueue: [CVPixelBuffer] = []

    var hasGeneratedFrame: Bool {
        lastGenerated != nil || !generatedQueue.isEmpty
    }

    /// Main thread: returns and clears the most recent generated frame.
    func takeGeneratedFrame() -> CVPixelBuffer? {
        if !generatedQueue.isEmpty {
            let f = generatedQueue.removeFirst()
            if generatedQueue.isEmpty { lastGenerated = nil }
            return f
        }
        let f = lastGenerated
        lastGenerated = nil
        return f
    }

    // MARK: - Core ML helpers (float16 [1,3,H,W], values in [-1,1])

    private static func makeArray(w: Int, h: Int) -> MLMultiArray? {
        try? MLMultiArray(shape: [1, 3, NSNumber(value: h), NSNumber(value: w)], dataType: .float16)
    }

    private static func fill(_ a: MLMultiArray, from pb: CVPixelBuffer, w: Int, h: Int) {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let pw = CVPixelBufferGetWidth(pb), ph = CVPixelBufferGetHeight(pb)
        let stride = CVPixelBufferGetBytesPerRow(pb)
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return }
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        let count = w * h
        let out = a.dataPointer.assumingMemoryBound(to: Float16.self)
        for y in 0..<h {
            let sy = min(ph - 1, y * ph / h)
            for x in 0..<w {
                let sx = min(pw - 1, x * pw / w)
                let p = ptr + sy * stride + sx * 4
                let b = Float(p[0]) * (1.0 / 255.0), g = Float(p[1]) * (1.0 / 255.0), r = Float(p[2]) * (1.0 / 255.0)
                out[x + w * y] = Float16(r * 2.0 - 1.0)
                out[count + x + w * y] = Float16(g * 2.0 - 1.0)
                out[2 * count + x + w * y] = Float16(b * 2.0 - 1.0)
            }
        }
    }

    private static func copy(_ a: MLMultiArray, to pb: CVPixelBuffer, w: Int, h: Int) {
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        let stride = CVPixelBufferGetBytesPerRow(pb)
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return }
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        let count = w * h
        let src = a.dataPointer.assumingMemoryBound(to: Float16.self)
        let pw = CVPixelBufferGetWidth(pb), ph = CVPixelBufferGetHeight(pb)
        for y in 0..<min(h, ph) {
            for x in 0..<min(w, pw) {
                let r = (Float(src[x + w * y]) + 1.0) * 0.5
                let g = (Float(src[count + x + w * y]) + 1.0) * 0.5
                let b = (Float(src[2 * count + x + w * y]) + 1.0) * 0.5
                let p = ptr + y * stride + x * 4
                p[0] = UInt8(min(max(b, 0), 1) * 255.0)
                p[1] = UInt8(min(max(g, 0), 1) * 255.0)
                p[2] = UInt8(min(max(r, 0), 1) * 255.0)
                p[3] = 255
            }
        }
    }
}
