import Foundation
import Metal
import MetalKit
import CoreVideo
import QuartzCore
import simd
import EmberCore
import EmberRender
#if os(iOS) && !targetEnvironment(simulator) && compiler(>=6.2)
import MetalFX
#endif

/// GPU side of frame generation.
///
/// Primary backend: Apple's MetalFX frame interpolator (`MTLFXFrameInterpolator`), encoded on the
/// renderer's own command buffer from the final colour, resolved depth and motion vectors, so an
/// interpolated frame is ready by the next display tick. Fallback: RIFE Core ML models fed from
/// a scaled GPU capture of the resolved frame into a BGRA CVPixelBuffer.
final class NeuralFramePresentation {
    private let device: MTLDevice
    private let queue: MTLCommandQueue?
    private var cache: CVMetalTextureCache?
    private var pipelines: [Int: MTLRenderPipelineState] = [:]

    #if os(iOS) && !targetEnvironment(simulator) && compiler(>=6.2)
    private struct InterpConfig: Equatable {
        var inputWidth: Int
        var inputHeight: Int
        var outputWidth: Int
        var outputHeight: Int
        var colorFormat: MTLPixelFormat
        var depthFormat: MTLPixelFormat
        var motionFormat: MTLPixelFormat
    }

    private var interpolator: AnyObject?
    private var interpConfig: InterpConfig?
    private var colorTextures: [MTLTexture] = []
    private var colorSlot = 0
    private var hasHistory = false
    private var outputTextures: [MTLTexture] = []
    private var outputSlot = 0
    private var sharedEvent: MTLSharedEvent?
    private var eventCounter: UInt64 = 0
    private var pendingGenerated: (texture: MTLTexture, event: UInt64, time: CFTimeInterval, token: Int)?
    private var needsHistoryReset = true
    private var lastInputTime: CFTimeInterval = 0
    #endif

    init(device: MTLDevice) {
        self.device = device
        self.queue = device.makeCommandQueue()
        var created: CVMetalTextureCache?
        _ = CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &created)
        self.cache = created
        #if os(iOS) && !targetEnvironment(simulator) && compiler(>=6.2)
        self.sharedEvent = device.makeSharedEvent()
        #endif
    }

    private func pipeline(format: MTLPixelFormat) -> MTLRenderPipelineState? {
        let key = Int(format.rawValue)
        if let p = pipelines[key] { return p }
        guard let library = device.makeDefaultLibrary(),
              let vertexFunction = library.makeFunction(name: "ember_post_vertex"),
              let fragmentFunction = library.makeFunction(name: "ember_frame_copy_fragment") else { return nil }
        let desc = MTLRenderPipelineDescriptor()
        desc.label = "FrameGenCopy"
        desc.vertexFunction = vertexFunction
        desc.fragmentFunction = fragmentFunction
        desc.colorAttachments[0].pixelFormat = format
        guard let p = try? device.makeRenderPipelineState(descriptor: desc) else { return nil }
        pipelines[key] = p
        return p
    }

    // MARK: - RIFE fallback capture and pixel-buffer presentation

    private func makeBuffer(width: Int, height: Int) -> CVPixelBuffer? {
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

    private func metalTexture(from pixelBuffer: CVPixelBuffer) -> (cv: CVMetalTexture, texture: MTLTexture)? {
        guard let cache else { return nil }
        let w = CVPixelBufferGetWidth(pixelBuffer)
        let h = CVPixelBufferGetHeight(pixelBuffer)
        var cvTexture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, pixelBuffer, nil, .bgra8Unorm, w, h, 0, &cvTexture)
        guard status == kCVReturnSuccess, let cv = cvTexture, let tex = CVMetalTextureGetTexture(cv) else { return nil }
        return (cv, tex)
    }

    /// Allocates a BGRA pixel buffer and its CVPixelBuffer-backed Metal texture for a capture.
    func beginCapture(width: Int, height: Int) -> (buffer: CVPixelBuffer, cvTexture: CVMetalTexture, texture: MTLTexture)? {
        guard let pb = makeBuffer(width: width, height: height), let pair = metalTexture(from: pb) else { return nil }
        return (pb, pair.cv, pair.texture)
    }

    /// Encodes a scaled full-screen copy of `source` into `target` (the CVPixelBuffer texture).
    func encodeCapture(source: MTLTexture, target: MTLTexture, commandBuffer: MTLCommandBuffer) -> Bool {
        guard let pipe = pipeline(format: target.pixelFormat) else { return false }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        enc.label = "FrameGenCapture"
        enc.setRenderPipelineState(pipe)
        enc.setFragmentTexture(source, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        return true
    }

    // MARK: - Presentation

    private func present(texture: MTLTexture, keepAlive: AnyObject?, in view: MTKView) -> Bool {
        guard let queue, let drawable = view.currentDrawable else { return false }
        let format = drawable.texture.pixelFormat
        guard let pipe = pipeline(format: format), let commandBuffer = queue.makeCommandBuffer() else { return false }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        enc.label = "FrameGenPresent"
        enc.setRenderPipelineState(pipe)
        enc.setFragmentTexture(texture, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        if let keepAlive {
            commandBuffer.addCompletedHandler { _ in _ = keepAlive }
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()
        return true
    }

    /// Presents a generated BGRA pixel buffer into the view's next drawable. Returns false when
    /// no drawable or pipeline is available so the caller can fall back to a normal render.
    func present(pixelBuffer: CVPixelBuffer, in view: MTKView) -> Bool {
        guard let pair = metalTexture(from: pixelBuffer) else { return false }
        return present(texture: pair.texture, keepAlive: pair.cv, in: view)
    }

    /// Presents a generated Metal texture (the MetalFX interpolator output) into the next drawable.
    func present(texture: MTLTexture, in view: MTKView) -> Bool {
        present(texture: texture, keepAlive: nil, in: view)
    }

    // MARK: - MetalFX frame interpolator

    func resetGenerationState() {
        #if os(iOS) && !targetEnvironment(simulator) && compiler(>=6.2)
        pendingGenerated = nil
        hasHistory = false
        colorSlot = 0
        outputSlot = 0
        needsHistoryReset = true
        lastInputTime = 0
        #endif
    }

    /// Drops a MetalFX interpolated frame that is no longer going to be presented.
    func discardPendingGeneration() {
        #if os(iOS) && !targetEnvironment(simulator) && compiler(>=6.2)
        pendingGenerated = nil
        #endif
    }

    /// Drops the not-yet-presented MetalFX output texture (for example after a pacing timeout).
    func discardPendingGeneratedTexture() {
        #if os(iOS) && !targetEnvironment(simulator) && compiler(>=6.2)
        pendingGenerated = nil
        #endif
    }

    #if os(iOS) && !targetEnvironment(simulator) && compiler(>=6.2)
    /// Encodes MetalFX frame interpolation for the current rendered frame into the renderer's
    /// command buffer. The current colour is copied into a ping-pong history texture, then the
    /// interpolator reads the previous and current history frames plus depth and motion vectors
    /// and writes the in-between frame into a rotating output texture. The output is signalled
    /// with a shared event so the next display tick only presents it after the GPU finished.
    /// Returns true when an interpolated frame was encoded.
    @available(iOS 26.0, *)
    @discardableResult
    func encodeMetalFXFrame(inputs: NeuralFrameGenInputs, commandBuffer: MTLCommandBuffer, generate: Bool, token: Int) -> Bool {
        guard let motion = inputs.motion,
              inputs.depth.width > 0, inputs.depth.height > 0,
              inputs.color.width > 0, inputs.color.height > 0 else { return false }
        let outputW = inputs.width > 0 ? inputs.width : inputs.color.width
        let outputH = inputs.height > 0 ? inputs.height : inputs.color.height
        let config = InterpConfig(
            inputWidth: inputs.color.width, inputHeight: inputs.color.height,
            outputWidth: outputW, outputHeight: outputH,
            colorFormat: inputs.color.pixelFormat,
            depthFormat: inputs.depth.pixelFormat,
            motionFormat: motion.pixelFormat)
        if interpConfig != config || interpolator == nil || colorTextures.count < 2 || outputTextures.isEmpty {
            guard configureInterpolator(config) else { return false }
        }
        guard let interp = interpolator as? MTLFXFrameInterpolator, colorTextures.count >= 2, !outputTextures.isEmpty else { return false }

        let now = CACurrentMediaTime()
        if lastInputTime > 0 && now - lastInputTime > 0.5 {
            hasHistory = false
            needsHistoryReset = true
        }
        lastInputTime = now

        let current = colorTextures[colorSlot]
        let previous = colorTextures[colorSlot ^ 1]
        guard let blit = commandBuffer.makeBlitCommandEncoder() else { return false }
        blit.copy(from: inputs.color, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: min(inputs.color.width, current.width), height: min(inputs.color.height, current.height), depth: 1),
                  to: current, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()

        var generated = false
        if generate, hasHistory {
            let output = outputTextures[outputSlot]
            interp.colorTexture = current
            interp.prevColorTexture = previous
            interp.depthTexture = inputs.depth
            interp.motionTexture = motion
            interp.outputTexture = output
            #if compiler(>=6.3)
            if #available(iOS 27.0, *) {
                interp.worldToViewMatrix = simd_float4x4(columns: (inputs.viewMatrix.c0, inputs.viewMatrix.c1,
                                                                   inputs.viewMatrix.c2, inputs.viewMatrix.c3))
                interp.viewToClipMatrix = simd_float4x4(columns: (inputs.projectionMatrix.c0, inputs.projectionMatrix.c1,
                                                                  inputs.projectionMatrix.c2, inputs.projectionMatrix.c3))
            }
            #endif
            interp.fieldOfView = inputs.fieldOfViewDegrees
            interp.aspectRatio = Float(config.outputWidth) / Float(config.outputHeight)
            interp.nearPlane = max(inputs.nearPlane, 0.001)
            interp.farPlane = max(inputs.farPlane, inputs.nearPlane + 0.001)
            interp.deltaTime = min(max(inputs.deltaTime, 1.0 / 240.0), 0.1)
            interp.isDepthReversed = false
            // The motion kernel writes (current - previous) in input pixels. With scale 1.0
            // MetalFX expects the vector pointing to the pixel's previous-frame location.
            interp.motionVectorScaleX = -1.0
            interp.motionVectorScaleY = -1.0
            interp.jitterOffsetX = 0
            interp.jitterOffsetY = 0
            interp.isUITextureComposited = false
            interp.shouldResetHistory = needsHistoryReset
            interp.encode(commandBuffer: commandBuffer)
            needsHistoryReset = false
            if let event = sharedEvent {
                eventCounter &+= 1
                commandBuffer.encodeSignalEvent(event, value: eventCounter)
                pendingGenerated = (output, eventCounter, now, token)
            }
            outputSlot = (outputSlot + 1) % outputTextures.count
            generated = true
        }
        if !generated {
            pendingGenerated = nil
            // No encode call this render (cadence skip or first frame): the next call cannot
            // rely on the interpolator's previous-call colour, so reset its internal history.
            needsHistoryReset = true
        }
        colorSlot ^= 1
        hasHistory = true
        return generated
    }

    /// Main thread: returns the MetalFX output texture for `token` once the GPU signalled it
    /// finished and it is still fresh enough to present between the rendered frames it came from.
    func takeReadyMetalFXTexture(token: Int, maxAge: CFTimeInterval = 0.35) -> MTLTexture? {
        guard let pending = pendingGenerated, pending.token == token else { return nil }
        if CACurrentMediaTime() - pending.time > maxAge {
            pendingGenerated = nil
            return nil
        }
        if let event = sharedEvent, event.signaledValue < pending.event { return nil }
        pendingGenerated = nil
        return pending.texture
    }

    @available(iOS 26.0, *)
    private func configureInterpolator(_ config: InterpConfig) -> Bool {
        let desc = MTLFXFrameInterpolatorDescriptor()
        desc.inputWidth = config.inputWidth
        desc.inputHeight = config.inputHeight
        desc.outputWidth = config.outputWidth
        desc.outputHeight = config.outputHeight
        desc.colorTextureFormat = config.colorFormat
        desc.outputTextureFormat = config.colorFormat
        desc.depthTextureFormat = config.depthFormat
        desc.motionTextureFormat = config.motionFormat
        desc.uiTextureFormat = config.colorFormat
        guard let interp = desc.makeFrameInterpolator(device: device) else {
            interpolator = nil
            interpConfig = nil
            colorTextures = []
            outputTextures = []
            return false
        }
        let colorUsage = MTLTextureUsage(rawValue: interp.colorTextureUsage.rawValue |
            MTLTextureUsage.shaderRead.rawValue | MTLTextureUsage.shaderWrite.rawValue)
        let outputUsage = MTLTextureUsage(rawValue: interp.outputTextureUsage.rawValue |
            MTLTextureUsage.shaderRead.rawValue | MTLTextureUsage.shaderWrite.rawValue)

        func makeTexture(_ label: String, _ usage: MTLTextureUsage, width: Int, height: Int) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: config.colorFormat,
                                                             width: width,
                                                             height: height,
                                                             mipmapped: false)
            d.usage = usage
            d.storageMode = .private
            let t = device.makeTexture(descriptor: d)
            t?.label = label
            return t
        }
        guard let h0 = makeTexture("FrameGenColor0", colorUsage, width: config.inputWidth, height: config.inputHeight),
              let h1 = makeTexture("FrameGenColor1", colorUsage, width: config.inputWidth, height: config.inputHeight),
              let o0 = makeTexture("FrameGenOut0", outputUsage, width: config.outputWidth, height: config.outputHeight),
              let o1 = makeTexture("FrameGenOut1", outputUsage, width: config.outputWidth, height: config.outputHeight),
              let o2 = makeTexture("FrameGenOut2", outputUsage, width: config.outputWidth, height: config.outputHeight) else { return false }
        interpolator = interp as AnyObject
        interpConfig = config
        colorTextures = [h0, h1]
        outputTextures = [o0, o1, o2]
        colorSlot = 0
        outputSlot = 0
        hasHistory = false
        needsHistoryReset = true
        pendingGenerated = nil
        return true
    }
    #endif
}

/// GameEngine display tick action for frame generation.
enum NeuralFrameTick {
    /// Render the next frame and present it directly (frame generation inactive, nothing held).
    case renderPresented
    /// Render the next frame off-screen and hold it as the deferred real frame; if it asked
    /// for an interpolated frame, that is presented first on a later tick, then the real one.
    case renderDeferred
    /// A frame was presented this tick (interpolated or held-back real), or we are waiting on
    /// the interpolator: do not render this tick.
    case done
}

extension NeuralRenderingEngine {
    /// Renderer hook: called before commit with the exact final frame and its neural inputs.
    /// MetalFX interpolates on this command buffer; the RIFE fallback copies the frame into a
    /// small CVPixelBuffer at the model resolution and submits inference once the GPU finishes.
    ///
    /// When a rendered frame should be followed by an interpolated one, the engine holds the next
    /// 3D render until that frame has been presented (bounded by a few display ticks, see
    /// `shouldHoldRender`). That keeps the generated frame in order between the two rendered
    /// frames it was computed from instead of letting it replace a newer image, which read as
    /// rapid flicker.
    func neuralFrameGenInputs(_ inputs: NeuralFrameGenInputs, commandBuffer: MTLCommandBuffer) {
        let s = settingsModel.settings
        let enabled = s.frameGeneration && s.frameGenIntensity > 0 &&
            (lastPresentedDecision?.useFrameGen ?? false) && !frameGenConfiguring
        guard enabled else {
            if frameGen.activeBackend == .rife { recentCaptures.removeAll() }
            awaitingGeneration = false
            awaitingToken = 0
            return
        }
        let intensity = min(max(s.frameGenIntensity, 0), 100)
        switch frameGen.activeBackend {
        case .metalFX:
            #if os(iOS) && !targetEnvironment(simulator) && compiler(>=6.2)
            if #available(iOS 26.0, *) {
                let generate = frameGen.shouldGenerate(intensity: intensity)
                nextGenerationToken &+= 1
                let token = nextGenerationToken
                if framePresentation.encodeMetalFXFrame(inputs: inputs, commandBuffer: commandBuffer,
                                                        generate: generate, token: token) {
                    frameGen.noteGeneratedFrameSubmitted()
                    awaitingGeneration = true
                    awaitingToken = token
                    awaitingSince = CACurrentMediaTime()
                    // The interpolated frame is written on this command buffer, so waiting for it is
                    // waiting for this frame's own GPU work plus a small margin.
                    awaitingTimeout = 0.25
                } else {
                    awaitingGeneration = false
                    awaitingToken = 0
                }
            }
            #endif
        case .rife:
            guard let size = frameGen.activeModelSize,
                  let capture = framePresentation.beginCapture(width: size.w, height: size.h),
                  framePresentation.encodeCapture(source: inputs.color, target: capture.texture, commandBuffer: commandBuffer) else {
                recentCaptures.removeAll()
                awaitingGeneration = false
                awaitingToken = 0
                return
            }
            var token = 0
            if !frameGen.isPending && frameGen.shouldGenerate(intensity: intensity) {
                nextGenerationToken &+= 1
                token = nextGenerationToken
                awaitingGeneration = true
                awaitingToken = token
                awaitingSince = CACurrentMediaTime()
                // Wait for the GPU to finish this frame's capture before RIFE inference starts.
                awaitingTimeout = 0.2
            } else {
                awaitingGeneration = false
                awaitingToken = 0
            }
            let buffer = capture.buffer
            let cvRef = capture.cvTexture
            commandBuffer.addCompletedHandler { [weak self] _ in
                _ = cvRef
                DispatchQueue.main.async {
                    self?.captureFinished(buffer, token: token)
                }
            }
        default:
            awaitingGeneration = false
            awaitingToken = 0
            break
        }
    }

    /// Main thread: stores the completed capture and submits the previous/current pair to RIFE
    /// when the cadence policy asked for a generated frame on this one.
    private func captureFinished(_ buffer: CVPixelBuffer, token: Int) {
        let s = settingsModel.settings
        guard s.frameGeneration, s.frameGenIntensity > 0, frameGen.activeBackend == .rife else {
            recentCaptures.removeAll()
            awaitingGeneration = false
            return
        }
        let now = CACurrentMediaTime()
        if now - lastCaptureTime > 0.5 { recentCaptures.removeAll() }
        lastCaptureTime = now
        recentCaptures.append(buffer)
        if recentCaptures.count > 2 { recentCaptures.removeFirst(recentCaptures.count - 2) }
        guard token != 0, awaitingGeneration, token == awaitingToken else { return }
        guard !frameGen.isPending, recentCaptures.count >= 2 else {
            // Nothing to interpolate against (first frame, gap, pending inference): let the
            // renderer carry on instead of holding the screen.
            awaitingGeneration = false
            return
        }
        let previous = recentCaptures[recentCaptures.count - 2]
        let current = recentCaptures[recentCaptures.count - 1]
        let intensity = min(max(s.frameGenIntensity, 0), 100)
        // Inference wait: a few display ticks, short enough that a slow model never stalls the
        // screen for long, long enough for the fast model to finish.
        awaitingSince = now
        awaitingTimeout = max(0.08, min(displayInterval * 10.0, 0.25))
        frameGen.submit(previous: previous, current: current, intensity: intensity, token: token)
    }

    /// One display tick of the frame-generation presenter. Presents at most one frame and keeps
    /// rendered frames in order: a rendered frame N is held back while the interpolated frame
    /// between the previous rendered frame and N is produced; the interpolated frame is shown
    /// first, then N. This prevents the picture from jumping back to an older in-between frame
    /// (which read as rapid flashing).
    func frameGenTick(in view: MTKView, now: CFTimeInterval, renderer: Renderer) -> NeuralFrameTick {
        let s = settingsModel.settings
        let active = s.frameGeneration && s.frameGenIntensity > 0 && frameGen.activeBackend != .none &&
            !frameGenConfiguring && !requiresFrameGenReconfigure
        if !active {
            awaitingGeneration = false
            awaitingToken = 0
            frameGen.discardGeneratedFrame()
            framePresentation.discardPendingGeneration()
            if let deferred = deferredFrame {
                if renderer.present(texture: deferred, in: view) { deferredFrame = nil }
                return .done
            }
            return .renderPresented
        }
        guard let deferred = deferredFrame else { return .renderDeferred }

        if awaitingGeneration {
            switch frameGen.activeBackend {
            case .metalFX:
                #if os(iOS) && !targetEnvironment(simulator) && compiler(>=6.2)
                if #available(iOS 26.0, *) {
                    if let generated = framePresentation.takeReadyMetalFXTexture(token: awaitingToken, maxAge: 0.35) {
                        if framePresentation.present(texture: generated, in: view) {
                            frameGen.noteGeneratedFrameDisplayed()
                            awaitingGeneration = false
                            awaitingToken = 0
                            return .done
                        }
                        // Ready but no drawable this tick: drop it and show the real frame.
                        awaitingGeneration = false
                        awaitingToken = 0
                    }
                }
                #endif
                break
            case .rife:
                if let generated = frameGen.peekGeneratedFrame(token: awaitingToken, maxAge: 0.35) {
                    if framePresentation.present(pixelBuffer: generated, in: view) {
                        frameGen.consumeGeneratedFrame(token: awaitingToken)
                        frameGen.noteGeneratedFrameDisplayed()
                        awaitingGeneration = false
                        awaitingToken = 0
                        return .done
                    }
                    frameGen.discardGeneratedFrame()
                    awaitingGeneration = false
                    awaitingToken = 0
                }
            default:
                awaitingGeneration = false
                awaitingToken = 0
            }
            if awaitingGeneration {
                if now - awaitingSince <= awaitingTimeout { return .done }
                // The interpolator did not deliver in time: drop it and show the real frame.
                awaitingGeneration = false
                awaitingToken = 0
                frameGen.discardGeneratedFrame()
                framePresentation.discardPendingGeneration()
            }
        }

        // Show the held-back real frame; the next 3D frame is rendered off-screen in the same
        // tick (ordered behind this copy on the renderer's queue).
        if renderer.present(texture: deferred, in: view) {
            deferredFrame = nil
            return .renderDeferred
        }
        return .done
    }

    /// Drops any pending frame-generation request (pause, settings change).
    func cancelPendingGeneration() {
        awaitingGeneration = false
        awaitingToken = 0
        deferredFrame = nil
        frameGen.discardGeneratedFrame()
        framePresentation.discardPendingGeneration()
    }

    /// GameEngine display tick: records display-link presentation timing for the overlay.
    func noteDisplayTick(_ time: CFTimeInterval) {
        if lastDisplayTick > 0 {
            let dt = time - lastDisplayTick
            if dt > 0.001 && dt < 0.1 { displayInterval = displayInterval * 0.9 + dt * 0.1 }
        }
        lastDisplayTick = time
        monitor.presentedTick(time)
    }
}
