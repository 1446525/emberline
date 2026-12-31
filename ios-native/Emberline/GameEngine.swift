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
    private let neural: NeuralRenderingEngine?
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
    private var lastPreferredFPS = 0
    private var simFPSFrames = 0
    private var simFPSElapsed: CFTimeInterval = 0
    private var simFPS = 60
    private var simTimeAccumulator: CFTimeInterval = 0

    func setMaxDisplayFPS(_ fps: Int) {
        neural?.maxDisplayFPS = max(60, fps)
    }

    init(device: MTLDevice, colorPixelFormat: MTLPixelFormat, sampleCount: Int) {
        let t0 = CACurrentMediaTime()
        let model = FixedCity.build()
        self.city = model
        self.session = GameSession(city: model, settings: ControlSettingsStore.load())
        let t1 = CACurrentMediaTime()
        do {
            let r = try Renderer(device: device, city: model, colorPixelFormat: colorPixelFormat, sampleCount: sampleCount)
            let n = NeuralRenderingEngine(device: device, settingsModel: hud.neural, modelDirectory: NeuralModelLocator.bundledDirectory())
            r.neuralHooks = n
            self.renderer = r
            self.neural = n
        } catch {
            self.renderer = nil
            self.neural = nil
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
            guard let self, self.hud.settings.vibration else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }

        controllerInput.onOptions = { [weak self] in
            self?.togglePause()
        }

        // Smoke test / automation: start straight into gameplay.
        if ProcessInfo.processInfo.arguments.contains("-autostart") {
            startGame()
        }
    }

    func startGame() {
        guard !hud.started else { return }
        hud.started = true
        hud.paused = false
        lastTime = 0
        simTimeAccumulator = 0
        stepper.reset()
        neural?.resetFrameGenerationHistory()
    }

    func togglePause() {
        guard hud.started else { return }
        hud.paused.toggle()
        neural?.resetFrameGenerationHistory()
        if !hud.paused {
            lastTime = 0
            simTimeAccumulator = 0
            stepper.reset()
        }
    }

    /// Called from MTKView's draw callback on the main thread.
    func draw(view: MTKView) {
        let targetFPS = min(max(hud.neural.settings.maxFPS, NeuralGraphicsSettings.minFPS), NeuralGraphicsSettings.maxAllowedFPS)
        let fgActive = hud.neural.settings.frameGeneration && hud.neural.settings.frameGenIntensity > 0
        let displayFPS = fgActive ? max(targetFPS, neural?.maxDisplayFPS ?? 120) : targetFPS
        if displayFPS != lastPreferredFPS {
            lastPreferredFPS = displayFPS
            view.preferredFramesPerSecond = displayFPS
        }

        let now = CACurrentMediaTime()
        if lastTime == 0 {
            lastTime = now
            startTime = now
        }
        let dt = min(max(now - lastTime, 0), 0.1)
        lastTime = now
        simTimeAccumulator += dt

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

        // Core ML frame generation: if an interpolated frame has been produced,
        // present it directly into the swapchain on this display tick.
        if fgActive, let neural, let renderer, neural.hasGeneratedFrameReady {
            if let genFrame = neural.takeGeneratedFrame() {
                if renderer.presentGeneratedFrame(in: view, pixelBuffer: genFrame) {
                    neural.noteGeneratedFramePresented()
                    neural.noteSimulationFPS(Double(simFPS))
                    let snap = neural.overlaySnapshot
                    if snap != hud.neuralOverlay { hud.neuralOverlay = snap }
                    return
                }
            }
        }

        let simDt = Float(simTimeAccumulator)
        simTimeAccumulator = 0

        if hud.started && !hud.paused {
            let raw = input.consume(dt: simDt, settings: settings)
            pendingPressed.formUnion(raw.pressed)
            let frameMove = raw.move
            let frameLook = raw.look
            let frameR2 = raw.r2
            let frameL2 = raw.l2
            let frameHeld = raw.held
            var firstStep = true
            let ticks: Int
            if targetFPS <= 60 {
                ticks = stepper.advance(deltaTime: simDt) { step in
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
            } else if simDt > 0 {
                // Step once per rendered frame above 60 Hz (up to 10000 Hz) and substep slow frames at <= 1/60 s.
                let count = max(1, min(stepper.maxTicksPerFrame, Int(ceil(Double(simDt) / (1.0 / 60.0)))))
                let step = simDt / Float(count)
                for _ in 0..<count {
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
                ticks = count
            } else {
                ticks = 0
            }
            simFPSFrames += ticks
            simFPSElapsed += Double(simDt)
            if simFPSElapsed >= 0.5 {
                simFPS = Int((Double(simFPSFrames) / simFPSElapsed).rounded())
                simFPSFrames = 0
                simFPSElapsed = 0
            }
            hudTimer += Double(simDt)
            if hudTimer >= 0.10 {
                hudTimer = 0
                hud.info = session.hud
            }
        } else if !hud.started {
            // Slow orbit around the player behind the title screen.
            session.player.state.yaw += simDt * 0.08
            session.camera = session.player.camera(colliders: city.colliders, aiming: false)
        }

        guard let renderer else { return }
        let cam = session.camera
        let snapshot = session.snapshot(cameraEye: cam.eye)
        renderer.draw(in: view, camera: cam, time: Float(now - startTime), snapshot: snapshot)
        // Publish the real overlay snapshot to the HUD at 4 Hz (the monitor itself throttles).
        if let neural {
            neural.noteSimulationFPS(Double(simFPS))
            let snap = neural.overlaySnapshot
            if snap != hud.neuralOverlay { hud.neuralOverlay = snap }
        }
    }

    /// Short status line for logs and the Simulator smoke test.
    var debugSummary: String {
        let p = session.player.state.position
        let info = session.hud
        return String(
            format: "EMBERLINE native: started=%@ pos=(%.1f, %.1f, %.1f) fps=%d buildings=%d vehicles=%d peds=%d mode=%@ weapon=%@ ammo=%d/%d district=%@",
            hud.started ? "yes" : "no", p.x, p.y, p.z, hud.fps, city.buildings.count, session.vehicles.count, session.peds.count,
            session.isOnFoot ? "foot" : "driving", info.weaponName, info.ammo, info.magazine, info.district
        )
    }
}
