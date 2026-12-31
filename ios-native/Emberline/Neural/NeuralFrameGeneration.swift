import Foundation
import CoreML
import Metal
import CoreVideo
import VideoToolbox

/// Real frame generation. Order of preference: VideoToolbox low-latency frame interpolation
/// (only on iOS 26+ when the configuration reports isSupported and a session starts), then
/// RIFE 4.25 Lite Core ML models bundled in the app (rife_WxH.mlpackage, float16).
/// Everything runs on the device. When no backend is usable the engine reports "off".
///
/// The settings slider 0...100% is a scheduling policy, not an API parameter: the engine asks
/// for a generated frame on a fraction of rendered frames that matches the intensity, so the
/// generated frames fill the gaps between rendered frames without adding more than one
/// interpolation per rendered frame.
final class NeuralFrameGeneration {
    enum Backend: String { case none, videoToolbox, rife, motionWarp }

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
    private(set) var rifeW = 0
    private(set) var rifeH = 0
    private var rifeModel: MLModel?
    private var nextOutputs: [MLMultiArray] = []
    private var renderQueue = DispatchQueue(label: "emberline.frameGen", qos: .userInitiated)
    private var pending = false
    private(set) var lastGenerated: CVPixelBuffer?
    private(set) var lastGeneratedTag = -1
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
    func configure(method: FrameGenMethod, intensity: Int) -> Result {
        if method == .off || intensity <= 0 {
            activeBackend = .none; statusText = "off (disabled or 0%)"
            return Result(backend: .none, statusText: statusText)
        }
        if method == .auto || method == .videoToolbox {
            if #available(iOS 26.0, *), let r = tryVideoToolbox() { return r }
            if method == .videoToolbox && activeBackend == .none {
                statusText = "VideoToolbox unavailable: \(vtStatusText)"
                if method == .videoToolbox { return Result(backend: .none, statusText: statusText) }
            }
        }
        if method == .auto || method == .rife {
            if let r = loadSmallestRife() { return r }
        }
        // GPU motion-vector warp in the renderer: always available, used directly or as the
        // fallback when no model-based backend could start.
        if method == .motionWarp || method == .auto || method == .rife {
            let why = method == .motionWarp ? "" : " (fallback: \(statusText))"
            activeBackend = .motionWarp
            statusText = "GPU motion-vector warp" + why
            return Result(backend: .motionWarp, statusText: statusText)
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
            rifeW = pick.w; rifeH = pick.h
            activeBackend = .rife
            statusText = "RIFE 4.25 Lite \(pick.w)x\(pick.h) Core ML"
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
    func submit(previous: CVPixelBuffer, current: CVPixelBuffer, intensity: Int, tag: Int = 0) {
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
                if let r = result { self.lastGenerated = r; self.lastGeneratedTag = tag }
                self.pending = false
            }
        }
    }

    /// Main thread: returns and clears the most recent generated frame.
    func takeGeneratedFrame() -> CVPixelBuffer? {
        let f = lastGenerated
        lastGenerated = nil
        return f
    }

    /// Main thread: the generated frame for `tag`, only if the model has finished that pair.
    func takeGeneratedFrame(tag: Int) -> CVPixelBuffer? {
        guard lastGeneratedTag == tag else { return nil }
        return takeGeneratedFrame()
    }

    /// Counts a generated frame that was actually presented (RIFE or GPU warp).
    func notePresentedGenerated() {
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
