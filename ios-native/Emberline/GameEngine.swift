import Foundation
import MetalKit
import QuartzCore
import UIKit
import EmberCore
import EmberWorld
import EmberGame
import EmberRender

/// Owns the game session: the fixed city, vehicles, pedestrians, weapons, input and the
/// renderer. `draw(view:)` runs once per display tick on the main thread: it polls input,
/// steps the simulation at a fixed 60 Hz and renders one frame.
final class GameEngine {
    let hud = HudModel()
    let input = InputState()
    /// Short-lived hit marker value for the HUD (0...1).
    var hitFlash: Float = 0

    private let city: CityModel
    private let session: GameSession
    private let renderer: Renderer?
    private let controllerInput = ControllerInput()
    private var stepper = FixedStepper()
    private var lastTime: CFTimeInterval = 0
    private var startTime: CFTimeInterval = 0
    private var fpsFrames = 0
    private var fpsElapsed: CFTimeInterval = 0
    private var hudTimer: CFTimeInterval = 0
    private var pendingPressed: Set<PadButton> = []
    private var impactFlash: Float = 0
    private var logTimer: CFTimeInterval = 0

    // Frame generation state (interpolated in-between frames between real camera samples).
    private var frameGenRate = 0
    private var frameGenElapsed = 0
    private var frameGenSimStepped = false
    private var frameGenPrevCamera: CameraState?
    private var frameGenPrevSnapshot: SessionSnapshot?
    private var frameGenRealCamera: CameraState?
    private var frameGenRealSnapshot: SessionSnapshot?
    private var lastSimStepped = false

    init(device: MTLDevice, colorPixelFormat: MTLPixelFormat, sampleCount: Int) {
        let t0 = CACurrentMediaTime()
        let model = FixedCity.build()
        self.city = model
        self.session = GameSession(city: model, settings: ControlSettingsStore.load())
        let t1 = CACurrentMediaTime()
        do {
            self.renderer = try Renderer(device: device, city: model, colorPixelFormat: colorPixelFormat, sampleCount: sampleCount)
        } catch {
            self.renderer = nil
            hud.errorMessage = "The Metal renderer could not start: \(error)"
            NSLog("EMBERLINE native: renderer init FAILED: %@", "\(error)")
        }
        NSLog("EMBERLINE native: init city %.2fs renderer %.2fs", t1 - t0, CACurrentMediaTime() - t1)

        // Haptic feedback hooks (only when the Vibration setting is on).
        session.onShotFired = { [weak self] hit in
            guard let self, self.hud.settings.vibration else { return }
            if hit { self.hitFlash = 1 }
            UIImpactFeedbackGenerator(style: hit ? .medium : .light).impactOccurred()
        }
        session.onVehicleImpact = { [weak self] strength in
            guard let self, self.hud.settings.vibration else { return }
            self.impactFlash = 1
            UIImpactFeedbackGenerator(style: .heavy).impactOccurred(intensity: CGFloat(0.35 + 0.65 * clamp(strength, 0, 1)))
        }
        session.onEnterExitVehicle = { [weak self] in
            guard let self else { return }
            self.resetFrameGeneration()
            guard self.hud.settings.vibration else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }

        controllerInput.onOptions = { [weak self] in
            self?.togglePause()
        }

        // Test / automation hook: `-framegen <2...4>` turns frame generation on at launch.
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-framegen") {
            var s = hud.settings
            s.frameGeneration = true
            if i + 1 < args.count, let rate = Int(args[i + 1]) { s.frameGenRate = rate }
            hud.settings = s.clamped()
        }

        // Smoke test / automation: start straight into gameplay.
        if args.contains("-autostart") {
            startGame()
        }
    }

    func startGame() {
        guard !hud.started else { return }
        hud.started = true
        hud.paused = false
        lastTime = 0
        stepper.reset()
        resetFrameGeneration()
    }

    func togglePause() {
        guard hud.started else { return }
        hud.paused.toggle()
        resetFrameGeneration()
        if !hud.paused {
            lastTime = 0
            stepper.reset()
        }
    }

    /// Called from MTKView's draw callback on the main thread.
    func draw(view: MTKView) {
        let now = CACurrentMediaTime()
        if lastTime == 0 {
            lastTime = now
            startTime = now
        }
        let dt = min(max(now - lastTime, 0), 0.1)
        lastTime = now

        fpsFrames += 1
        fpsElapsed += dt
        if fpsElapsed >= 0.5 {
            hud.fps = Int((Double(fpsFrames) / fpsElapsed).rounded())
            fpsFrames = 0
            fpsElapsed = 0
        }

        // Periodic status line for the device log and the Simulator smoke test.
        logTimer += dt
        if logTimer >= 5 {
            logTimer = 0
            NSLog("%@", debugSummary)
        }

        // Controller -> shared input store; settings -> session.
        controllerInput.poll(into: input)
        let settings = hud.settings.clamped()
        if session.settings != settings { session.settings = settings }

        hitFlash = max(0, hitFlash - Float(dt) * 2.2)
        impactFlash = max(0, impactFlash - Float(dt) * 3)

        if hud.started && !hud.paused {
            let raw = input.consume(dt: Float(dt), settings: settings)
            pendingPressed.formUnion(raw.pressed)
            let frameMove = raw.move
            let frameLook = raw.look
            let frameR2 = raw.r2
            let frameL2 = raw.l2
            let frameHeld = raw.held
            var firstStep = true
            let simSteps = stepper.advance(deltaTime: Float(dt)) { step in
                var si = GameInput()
                si.move = frameMove
                si.look = firstStep ? frameLook : .zero
                si.r2 = frameR2
                si.l2 = frameL2
                si.held = frameHeld
                si.pressed = self.pendingPressed
                self.pendingPressed.removeAll()
                firstStep = false
                self.session.update(input: si, dt: step)
            }
            lastSimStepped = simSteps > 0
            hudTimer += dt
            if hudTimer >= 0.10 {
                hudTimer = 0
                hud.info = session.hud
            }
        } else if !hud.started {
            // Slow orbit around the player behind the title screen.
            session.player.state.yaw += Float(dt) * 0.08
            session.camera = session.player.camera(colliders: city.colliders, aiming: false)
            lastSimStepped = false
        } else {
            lastSimStepped = false
        }

        guard let renderer else { return }
        let liveCamera = session.camera
        let liveSnapshot = session.snapshot(cameraEye: liveCamera.eye)
        let renderRate = settings.frameGeneration ? min(max(settings.frameGenRate, 2), 4) : 1
        var renderCamera = liveCamera
        var renderSnapshot = liveSnapshot
        if hud.started && !hud.paused && renderRate > 1 {
            if frameGenRate != renderRate { resetFrameGeneration() }
            let frame = generatedFrame(liveCamera: liveCamera, liveSnapshot: liveSnapshot, rate: renderRate)
            renderCamera = frame.camera
            renderSnapshot = frame.snapshot
        } else if frameGenRate != 0 || frameGenRealCamera != nil {
            resetFrameGeneration()
        }
        renderer.draw(in: view, camera: renderCamera, time: Float(now - startTime), snapshot: renderSnapshot, aiUpscale4K: settings.aiUpscale4K)
        let status = renderer.upscaleStatus
        if hud.graphicsStatus != status { hud.graphicsStatus = status }
    }

    /// Short status line for logs and the Simulator smoke test.
    var debugSummary: String {
        let p = session.player.state.position
        let info = session.hud
        let genRate = hud.settings.frameGeneration ? min(max(hud.settings.frameGenRate, 2), 4) : 0
        return String(
            format: "EMBERLINE native: started=%@ pos=(%.1f, %.1f, %.1f) fps=%d buildings=%d vehicles=%d peds=%d mode=%@ weapon=%@ ammo=%d/%d district=%@ upscale=%@ framegen=%d",
            hud.started ? "yes" : "no", p.x, p.y, p.z, hud.fps, city.buildings.count, session.vehicles.count, session.peds.count,
            session.isOnFoot ? "foot" : "driving", info.weaponName, info.ammo, info.magazine, info.district,
            renderer?.upscaleStatus ?? "none", genRate
        )
    }

    // MARK: - Frame generation

    /// Clears the frame generation history (used on pause, resume, vehicle enter / exit and
    /// when the rate setting changes).
    private func resetFrameGeneration() {
        frameGenRate = 0
        frameGenElapsed = 0
        frameGenSimStepped = false
        frameGenPrevCamera = nil
        frameGenPrevSnapshot = nil
        frameGenRealCamera = nil
        frameGenRealSnapshot = nil
    }

    /// Frame generation: real camera/scene samples are captured every `rate` display ticks (or
    /// as soon as a simulation step has happened since the last capture). The frames in between
    /// are rendered at an interpolated camera and scene snapshot: for rate 2 the output cycles
    /// between a generated frame at phase 1/2 and the real sample, for rate N it cycles through
    /// phases 1/N ... N/N. The output lags the simulation by N-1 display ticks at most.
    private func generatedFrame(liveCamera: CameraState, liveSnapshot: SessionSnapshot, rate: Int) -> (camera: CameraState, snapshot: SessionSnapshot) {
        frameGenRate = rate
        frameGenElapsed += 1
        if lastSimStepped { frameGenSimStepped = true }

        if frameGenRealCamera == nil || (frameGenElapsed >= rate && frameGenSimStepped) {
            if let cur = frameGenRealCamera {
                frameGenPrevCamera = cur
                frameGenPrevSnapshot = frameGenRealSnapshot
            }
            frameGenRealCamera = liveCamera
            frameGenRealSnapshot = liveSnapshot
            frameGenElapsed = 0
            frameGenSimStepped = false
            if frameGenPrevCamera == nil {
                frameGenPrevCamera = liveCamera
                frameGenPrevSnapshot = liveSnapshot
            } else if let prev = frameGenPrevCamera, !camerasAreContinuous(prev, liveCamera) {
                // Camera cut: do not sweep through the scene during this interval.
                frameGenPrevCamera = liveCamera
                frameGenPrevSnapshot = liveSnapshot
            }
        }

        guard let realCamera = frameGenRealCamera, let realSnapshot = frameGenRealSnapshot,
              let prevCamera = frameGenPrevCamera, let prevSnapshot = frameGenPrevSnapshot else {
            return (liveCamera, liveSnapshot)
        }
        let phase = min(1, Float(frameGenElapsed + 1) / Float(rate))
        if phase >= 0.999 { return (realCamera, realSnapshot) }
        return (lerpCamera(prevCamera, realCamera, phase), lerpSnapshot(prevSnapshot, realSnapshot, phase))
    }

    private func camerasAreContinuous(_ a: CameraState, _ b: CameraState) -> Bool {
        if EmberCore.distance(a.eye, b.eye) > 8 || EmberCore.distance(a.target, b.target) > 8 { return false }
        if abs(a.fovYDegrees - b.fovYDegrees) > 15 { return false }
        let fa = EmberCore.normalize(a.target - a.eye)
        let fb = EmberCore.normalize(b.target - b.eye)
        return EmberCore.dot(fa, fb) > 0.5
    }

    private func lerpCamera(_ a: CameraState, _ b: CameraState, _ t: Float) -> CameraState {
        CameraState(
            eye: a.eye + (b.eye - a.eye) * t,
            target: a.target + (b.target - a.target) * t,
            yaw: a.yaw + (b.yaw - a.yaw) * t,
            pitch: a.pitch + (b.pitch - a.pitch) * t,
            fovYDegrees: a.fovYDegrees + (b.fovYDegrees - a.fovYDegrees) * t
        )
    }

    private func lerpMat4(_ a: Mat4, _ b: Mat4, _ t: Float) -> Mat4 {
        Mat4(
            a.c0 + (b.c0 - a.c0) * t,
            a.c1 + (b.c1 - a.c1) * t,
            a.c2 + (b.c2 - a.c2) * t,
            a.c3 + (b.c3 - a.c3) * t
        )
    }

    /// Interpolates the dynamic scene between two real frames (vehicle bodies, character
    /// roots and limbs, first-person weapon). Falls back to the current snapshot when the
    /// culled lists differ between the two frames.
    private func lerpSnapshot(_ a: SessionSnapshot, _ b: SessionSnapshot, _ t: Float) -> SessionSnapshot {
        guard a.vehicles.count == b.vehicles.count, a.characters.count == b.characters.count else { return b }
        var out = b
        for i in b.vehicles.indices where a.vehicles[i].specIndex == b.vehicles[i].specIndex {
            out.vehicles[i].model = lerpMat4(a.vehicles[i].model, b.vehicles[i].model, t)
        }
        for i in b.characters.indices where a.characters[i].bodyIndex == b.characters[i].bodyIndex {
            let ca = a.characters[i], cb = b.characters[i]
            out.characters[i].root = lerpMat4(ca.root, cb.root, t)
            if ca.parts.count == cb.parts.count {
                var parts: [PartDraw] = []
                parts.reserveCapacity(cb.parts.count)
                for j in cb.parts.indices where ca.parts[j].part == cb.parts[j].part && ca.parts[j].layer == cb.parts[j].layer {
                    parts.append(PartDraw(part: cb.parts[j].part, layer: cb.parts[j].layer, model: lerpMat4(ca.parts[j].model, cb.parts[j].model, t)))
                }
                if parts.count == cb.parts.count { out.characters[i].parts = parts }
            }
        }
        if let wa = a.weapon, let wb = b.weapon, wa.weaponIndex == wb.weaponIndex {
            var w = wb
            w.model = lerpMat4(wa.model, wb.model, t)
            out.weapon = w
        }
        return out
    }
}
