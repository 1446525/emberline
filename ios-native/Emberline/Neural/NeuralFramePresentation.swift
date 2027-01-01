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
    private var pendingGenerated: [(texture: MTLTexture, event: UInt64, time: CFTimeInterval, token: Int)] = []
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
        pendingGenerated.removeAll()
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
        pendingGenerated.removeAll()
        #endif
    }

    /// Drops the not-yet-presented MetalFX output texture (for example after a pacing timeout).
    func discardPendingGeneratedTexture() {
        #if os(iOS) && !targetEnvironment(simulator) && compiler(>=6.2)
        pendingGenerated.removeAll()
        #endif
    }

    /// Drops the pending MetalFX output for one token.
    func discardPendingGeneration(token: Int) {
        #if os(iOS) && !targetEnvironment(simulator) && compiler(>=6.2)
        pendingGenerated.removeAll { $0.token == token }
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
                pendingGenerated.append((output, eventCounter, now, token))
            }
            outputSlot = (outputSlot + 1) % outputTextures.count
            generated = true
        }
        if !generated {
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
        guard let idx = pendingGenerated.firstIndex(where: { $0.token == token }) else { return nil }
        let pending = pendingGenerated[idx]
        if CACurrentMediaTime() - pending.time > maxAge {
            pendingGenerated.remove(at: idx)
            return nil
        }
        if let event = sharedEvent, event.signaledValue < pending.event { return nil }
        pendingGenerated.remove(at: idx)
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
        pendingGenerated.removeAll()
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
    /// Each rendered frame gets a token when an interpolated frame is requested for it. The token
    /// travels with the frame in `frameQueue`, so frames always present in order (interpolated
    /// frame, then its real frame) even while the GPU is already rendering further frames ahead.
    func neuralFrameGenInputs(_ inputs: NeuralFrameGenInputs, commandBuffer: MTLCommandBuffer) {
        let s = settingsModel.settings
        let enabled = s.frameGeneration && s.frameGenIntensity > 0 &&
            (lastPresentedDecision?.useFrameGen ?? false) && !frameGenConfiguring
        guard enabled else {
            if frameGen.activeBackend == .rife { recentCaptures.removeAll() }
            lastRenderToken = 0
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
                    lastRenderToken = token
                } else {
                    lastRenderToken = 0
                }
            } else {
                lastRenderToken = 0
            }
            #else
            lastRenderToken = 0
            #endif
        case .rife:
            guard let size = frameGen.activeModelSize,
                  let capture = framePresentation.beginCapture(width: size.w, height: size.h),
                  framePresentation.encodeCapture(source: inputs.color, target: capture.texture, commandBuffer: commandBuffer) else {
                recentCaptures.removeAll()
                lastRenderToken = 0
                return
            }
            var token = 0
            if !frameGen.isPending && frameGen.shouldGenerate(intensity: intensity) {
                nextGenerationToken &+= 1
                token = nextGenerationToken
            }
            lastRenderToken = token
            let buffer = capture.buffer
            let cvRef = capture.cvTexture
            commandBuffer.addCompletedHandler { [weak self] _ in
                _ = cvRef
                DispatchQueue.main.async {
                    self?.captureFinished(buffer, token: token)
                }
            }
        default:
            lastRenderToken = 0
        }
    }

    /// Main thread: stores the completed capture and submits the previous/current pair to RIFE
    /// when the cadence policy asked for a generated frame on this one.
    private func captureFinished(_ buffer: CVPixelBuffer, token: Int) {
        let s = settingsModel.settings
        guard s.frameGeneration, s.frameGenIntensity > 0, frameGen.activeBackend == .rife else {
            recentCaptures.removeAll()
            return
        }
        let now = CACurrentMediaTime()
        if now - lastCaptureTime > 0.5 { recentCaptures.removeAll() }
        lastCaptureTime = now
        recentCaptures.append(buffer)
        if recentCaptures.count > 2 { recentCaptures.removeFirst(recentCaptures.count - 2) }
        guard token != 0 else { return }
        guard !frameGen.isPending, recentCaptures.count >= 2 else {
            // First frame or the previous inference is still running: no interpolation for this
            // frame; its real frame will be shown directly.
            failedTokens.insert(token)
            return
        }
        let previous = recentCaptures[recentCaptures.count - 2]
        let current = recentCaptures[recentCaptures.count - 1]
        let intensity = min(max(s.frameGenIntensity, 0), 100)
        frameGen.submit(previous: previous, current: current, intensity: intensity, token: token)
        if !frameGen.isPending { failedTokens.insert(token) }
    }

    /// GameEngine: call before encoding an off-screen frame so its token starts clean. Returns
    /// the id the render's GPU-completion callback and queue entry use to pair up.
    @discardableResult
    func beginDeferredRender() -> Int {
        lastRenderToken = 0
        nextDeferredRenderID &+= 1
        lastDeferredRenderID = nextDeferredRenderID
        return lastDeferredRenderID
    }

    /// GPU completion callback (main thread): the frame's texture is complete and safe to read
    /// on the presentation queue.
    func markDeferredRenderComplete(_ renderID: Int) {
        if let idx = frameQueue.firstIndex(where: { $0.renderID == renderID }) {
            frameQueue[idx].ready = true
            frameQueue[idx].readyAt = CACurrentMediaTime()
        }
    }

    /// GameEngine: records the off-screen frame that was just encoded (in render order).
    func enqueueDeferredFrame(_ texture: MTLTexture, renderID: Int) {
        let token = lastRenderToken
        lastRenderToken = 0
        frameQueue.append(NeuralDeferredFrame(texture: texture, token: token, interpShown: false,
                                              ready: false, readyAt: 0, renderID: renderID,
                                              queuedAt: CACurrentMediaTime()))
        if frameQueue.count > 2 {
            // Should not happen (the engine only renders when there is room); keep the newest.
            frameQueue.removeFirst(frameQueue.count - 2)
        }
    }

    private enum InterpResult {
        case notReady
        case presented
        case failed
    }

    /// Tries to present the interpolated frame for `token` (RIFE or MetalFX).
    private func presentInterpolated(token: Int, in view: MTKView) -> InterpResult {
        switch frameGen.activeBackend {
        case .metalFX:
            #if os(iOS) && !targetEnvironment(simulator) && compiler(>=6.2)
            if #available(iOS 26.0, *) {
                guard let generated = framePresentation.takeReadyMetalFXTexture(token: token, maxAge: 0.5) else {
                    return .notReady
                }
                return framePresentation.present(texture: generated, in: view) ? .presented : .failed
            }
            #endif
            return .failed
        case .rife:
            guard let generated = frameGen.peekGeneratedFrame(token: token, maxAge: 0.5) else {
                return .notReady
            }
            if framePresentation.present(pixelBuffer: generated, in: view) {
                frameGen.consumeGeneratedFrame(token: token)
                return .presented
            }
            frameGen.discardGeneratedFrame(token: token)
            return .failed
        default:
            return .failed
        }
    }

    /// Drops everything pending for one token (frame dropped or timed out).
    private func dropInterpolated(token: Int) {
        failedTokens.remove(token)
        frameGen.discardGeneratedFrame(token: token)
        framePresentation.discardPendingGeneration(token: token)
    }

    /// One display tick of the frame-generation presenter. Presents at most one frame, strictly in
    /// order: for each rendered frame in `frameQueue`, its interpolated frame (when one is ready)
    /// is shown first, then the real frame. Frames are presented on the presentation queue (so a
    /// copy is never stuck behind an off-screen render) and only once their GPU render completed;
    /// the renderer keeps producing the next frame into its other output slot in the meantime.
    /// If an interpolation is not ready within a single display tick it is dropped and the real
    /// frame is shown, so frame generation never lowers the frame rate.
    func frameGenTick(in view: MTKView, now: CFTimeInterval, renderer: Renderer) -> NeuralFrameTick {
        let s = settingsModel.settings
        let active = s.frameGeneration && s.frameGenIntensity > 0 && frameGen.activeBackend != .none &&
            !frameGenConfiguring && !requiresFrameGenReconfigure
        if !active {
            lastRenderToken = 0
            failedTokens.removeAll()
            frameGen.discardGeneratedFrame()
            framePresentation.discardPendingGeneration()
            if !frameQueue.isEmpty {
                guard frameQueue[0].ready else { return .done }
                let head = frameQueue.removeFirst()
                if !framePresentation.present(texture: head.texture, in: view) {
                    frameQueue.insert(head, at: 0)
                }
                return .done
            }
            return .renderPresented
        }

        var presented = false
        if !frameQueue.isEmpty {
            // 1. Interpolated frame for the queue head, if requested and still expected.
            if frameQueue[0].token != 0 && !frameQueue[0].interpShown {
                let token = frameQueue[0].token
                if failedTokens.remove(token) != nil {
                    frameQueue[0].token = 0
                } else {
                    switch presentInterpolated(token: token, in: view) {
                    case .presented:
                        frameQueue[0].interpShown = true
                        frameGen.noteGeneratedFrameDisplayed()
                        presented = true
                    case .failed:
                        dropInterpolated(token: token)
                        frameQueue[0].token = 0
                    case .notReady:
                        // Give the interpolator at most one display tick after the real frame's
                        // render completed; then show the real frame without waiting further.
                        let grace = max(0.008, min(0.02, displayInterval * 1.25))
                        if frameQueue[0].ready && now - frameQueue[0].readyAt > grace {
                            dropInterpolated(token: token)
                            frameQueue[0].token = 0
                        }
                    }
                }
            }
            // 2. Real frame once no interpolation is waiting on it anymore and its GPU render is
            //    complete. Presented on the presentation queue (never blocked by renders).
            if !presented, !frameQueue.isEmpty {
                let head = frameQueue[0]
                if (head.token == 0 || head.interpShown), head.ready {
                    if framePresentation.present(texture: head.texture, in: view) {
                        frameQueue.removeFirst()
                        presented = true
                    }
                }
            }
        }

        // 3. Keep the GPU busy: render the next frame off-screen while there is room (2 frames
        //    ahead at most; the renderer cycles 3 output slots so a presented texture is never
        //    overwritten before its copy has been shown).
        if frameQueue.count < 2 {
            return .renderDeferred
        }
        return .done
    }

    /// Drops any pending frame-generation request (pause, settings change).
    func cancelPendingGeneration() {
        frameQueue.removeAll()
        lastRenderToken = 0
        failedTokens.removeAll()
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
