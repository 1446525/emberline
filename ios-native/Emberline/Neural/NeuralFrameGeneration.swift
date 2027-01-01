import Foundation
import CoreML
import Metal
import CoreVideo
import VideoToolbox
import QuartzCore

/// Real frame generation. Order of preference: Apple's MetalFX frame interpolator
/// (`MTLFXFrameInterpolator`, iOS 26+ / Apple 5 GPU, needs the iOS 26 SDK), then VideoToolbox
/// low-latency frame interpolation (iOS 26+, compiled with `-DENABLE_VT26`), then the bundled
/// RIFE 4.25 Lite Core ML models (rife_WxH.mlpackage, float16). Everything runs on the device.
/// When no backend is usable the engine reports "off".
///
/// The settings slider 0...100% is a scheduling policy, not an API parameter: the engine asks
/// for a generated frame on a fraction of rendered frames that matches the intensity, so the
/// generated frames fill the gaps between rendered frames without adding more than one
/// interpolation per rendered frame.
final class NeuralFrameGeneration {
    enum Backend: String { case none, metalFX, videoToolbox, rife }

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
    /// Number of generated frames that were actually presented to the screen.
    private(set) var displayedCount: Int = 0
    /// Model resolution currently loaded by the RIFE backend (the capture/present size).
    private(set) var activeModelSize: (w: Int, h: Int)?
    var isPending: Bool { pending }

    // VideoToolbox session (iOS 26+).
    private var vtProcessor: AnyObject?
    private var vtWidth = 0
    private var vtHeight = 0
    private var vtStatusText = "not initialised"

    // RIFE state.
    private var rifeW = 0
    private var rifeH = 0
    private var rifeModel: MLModel?
    private var loadedRifeURL: URL?
    private var nextOutputs: [MLMultiArray] = []
    private var renderQueue = DispatchQueue(label: "emberline.frameGen", qos: .userInitiated)
    private var pending = false
    private var generatedFrames: [(buffer: CVPixelBuffer, token: Int, time: CFTimeInterval)] = []
    private var outputPool: [CVPixelBuffer] = []

    init(device: MTLDevice, modelURLs: [URL]) {
        self.device = device
        self.modelURLs = modelURLs.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    var availableModelSizes: [(w: Int, h: Int, url: URL)] {
        modelURLs.compactMap { url in
            let name = url.lastPathComponent.replacingOccurrences(of: ".mlmodelc", with: "").replacingOccurrences(of: ".mlpackage", with: "")
            let parts = name.split(separator: "_").last?.split(separator: "x") ?? []
            guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]) else { return nil }
            return (w, h, url)
        }.sorted { $0.w * $0.h < $1.w * $1.h }
    }

    /// Picks the bundled model whose resolution best matches the requested internal size.
    func pickModel(forWidth w: Int, height h: Int) -> (w: Int, h: Int, url: URL)? {
        let all = availableModelSizes
        let cands = all.filter { $0.w <= w + 16 && $0.h <= h + 16 }
        if let best = cands.last { return best }
        return all.first
    }

    /// Initialises the best backend for the method. Blocking; call from a background thread.
    @discardableResult
    func configure(method: FrameGenMethod, intensity: Int, quality: NeuralGraphicsQuality = .fast) -> Result {
        if method == .off || intensity <= 0 {
            activeBackend = .none; statusText = "off (disabled or 0%)"
            activeModelSize = nil
            return Result(backend: .none, statusText: statusText)
        }
        if method == .auto || method == .metalFX {
            if let r = tryMetalFX() { return r }
            if method == .metalFX {
                activeBackend = .none
                activeModelSize = nil
                return Result(backend: .none, statusText: statusText)
            }
        }
        if method == .auto || method == .videoToolbox {
            if #available(iOS 26.0, *), let r = tryVideoToolbox() { return r }
            if method == .videoToolbox && activeBackend == .none {
                statusText = "VideoToolbox unavailable: \(vtStatusText)"
                if method == .videoToolbox { return Result(backend: .none, statusText: statusText) }
            }
        }
        if method == .auto || method == .rife {
            if let r = loadRife(quality: quality) { return r }
        }
        activeBackend = .none
        activeModelSize = nil
        if statusText == "off" || statusText.isEmpty { statusText = "unavailable: no frame-generation backend" }
        return Result(backend: .none, statusText: statusText)
    }

    /// Apple's MetalFX frame interpolator (`MTLFXFrameInterpolator`). Needs the iOS 26 SDK
    /// (Swift 6.2 / Xcode 26) and an Apple 5 family GPU or later. The interpolator itself is
    /// created lazily by `NeuralFramePresentation` when the real render sizes and formats are known.
    private func tryMetalFX() -> Result? {
        guard NeuralDeviceCapabilities.metalFXFrameInterpolatorSupported(device: device) else {
            statusText = "MetalFX frame interpolator unavailable (needs iOS 26 and Apple 5 GPU)"
            return nil
        }
        activeBackend = .metalFX
        activeModelSize = nil
        statusText = "MetalFX Frame Interpolator"
        return Result(backend: .metalFX, statusText: statusText)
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

    private func adopt(_ model: MLModel, url: URL, fallback: (w: Int, h: Int)) {
        rifeModel = model
        loadedRifeURL = url
        var w = fallback.w, h = fallback.h
        // Trust the model's real input shape over the file name (WxH vs HxW naming varies).
        if let constraint = model.modelDescription.inputDescriptionsByName["img0"]?.multiArrayConstraint,
           constraint.shape.count == 4 {
            let sh = constraint.shape[2].intValue
            let sw = constraint.shape[3].intValue
            if sh > 0 && sw > 0 { h = sh; w = sw }
        }
        rifeW = w; rifeH = h
        activeBackend = .rife
        activeModelSize = (w, h)
        statusText = "RIFE 4.25 Lite \(w)x\(h) Core ML"
    }

    /// Loads a RIFE model sized for the requested quality preset. Larger models give sharper
    /// interpolated frames but take longer on the Neural Engine.
    private func loadRife(quality: NeuralGraphicsQuality) -> Result? {
        let all = availableModelSizes
        guard !all.isEmpty else { statusText = "no RIFE model in bundle"; return nil }
        let index: Int
        switch quality {
        case .off: index = 0
        case .fast: index = min(1, all.count - 1)
        case .balanced: index = min(2, all.count - 1)
        case .quality: index = min(4, all.count - 1)
        }
        let pick = all[index]
        if loadedRifeURL == pick.url, rifeModel != nil {
            rifeW = activeModelSize?.w ?? pick.w
            rifeH = activeModelSize?.h ?? pick.h
            activeBackend = .rife
            statusText = "RIFE 4.25 Lite \(rifeW)x\(rifeH) Core ML"
            return Result(backend: .rife, statusText: statusText)
        }
        let cfg = MLModelConfiguration()
        // Keep inference off the GPU so frame generation does not compete with rendering.
        cfg.computeUnits = .cpuAndNeuralEngine
        do {
            let model = try MLModel(contentsOf: pick.url, configuration: cfg)
            adopt(model, url: pick.url, fallback: (pick.w, pick.h))
            return Result(backend: .rife, statusText: statusText)
        } catch {
            // A .mlpackage copied as a resource is not compiled yet; compile it once and retry.
            if pick.url.pathExtension == "mlpackage", let compiled = try? MLModel.compileModel(at: pick.url),
               let model = try? MLModel(contentsOf: compiled, configuration: cfg) {
                adopt(model, url: pick.url, fallback: (pick.w, pick.h))
                return Result(backend: .rife, statusText: statusText)
            }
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
    /// (both BGRA8, any size; they are resampled to the model size). The result is tagged with
    /// `token` and appears in `peekGeneratedFrame(token:maxAge:)` on the main thread on a later tick.
    func submit(previous: CVPixelBuffer, current: CVPixelBuffer, intensity: Int, token: Int) {
        guard activeBackend == .rife, let model = rifeModel, !pending else { return }
        pending = true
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
                if let r = result {
                    self.generatedFrames.removeAll { $0.token == token }
                    self.generatedFrames.append((r, token, CACurrentMediaTime()))
                    if self.generatedFrames.count > 4 {
                        self.generatedFrames.removeFirst(self.generatedFrames.count - 4)
                    }
                    self.generatedCount += 1
                    self.generatedTotal += 1
                }
                self.pending = false
            }
        }
    }

    /// Main thread: returns the generated frame for `token` while it is still fresh enough to be
    /// shown between the two rendered frames it was interpolated from, without consuming it.
    func peekGeneratedFrame(token: Int, maxAge: CFTimeInterval = 0.35) -> CVPixelBuffer? {
        guard let idx = generatedFrames.firstIndex(where: { $0.token == token }) else { return nil }
        let f = generatedFrames[idx]
        if CACurrentMediaTime() - f.time > maxAge {
            generatedFrames.remove(at: idx)
            return nil
        }
        return f.buffer
    }

    /// Main thread: clears the generated frame once it has been presented.
    func consumeGeneratedFrame(token: Int) {
        generatedFrames.removeAll { $0.token == token }
    }

    /// Main thread: drops any generated frame that is no longer going to be presented.
    func discardGeneratedFrame() {
        generatedFrames.removeAll()
    }

    /// Main thread: drops the generated frame for one token.
    func discardGeneratedFrame(token: Int) {
        generatedFrames.removeAll { $0.token == token }
    }

    /// Main thread: called when a generated frame was presented to the screen.
    func noteGeneratedFrameDisplayed() {
        displayedCount += 1
    }

    /// Main thread: called when the GPU interpolator encoded a candidate frame.
    func noteGeneratedFrameSubmitted() {
        generatedCount += 1
        generatedTotal += 1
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
