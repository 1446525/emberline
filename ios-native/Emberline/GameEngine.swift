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
    private let device: MTLDevice
    /// `-gpuCapture`: writes one frame to Documents/Emberline-frame.gputrace (frame 180).
    private let gpuCaptureRequested = ProcessInfo.processInfo.arguments.contains("-gpuCapture")
    private var renderedFrames = 0
    private var capturing = false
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
    /// Time of day and weather (drives sun/moon, sky, fog, wetness, street lights).
    private(set) var environment = EnvironmentClock(hours: 17.2, weather: .clear, minutesPerSecond: 2)

    func setTimeOfDay(_ hours: Float) { environment.setHours(hours) }
    func setTimeSpeed(minutesPerSecond: Float) { environment.minutesPerSecond = max(0, minutesPerSecond) }
    func setWeather(_ w: WeatherKind) { environment.setWeather(w, immediate: false) }

    /// Post-processing and feature toggles of the renderer.
    var renderSettings: RenderSettings {
        get { renderer?.settings ?? RenderSettings() }
        set { renderer?.settings = newValue }
    }

    func setMaxDisplayFPS(_ fps: Int) {
        neural?.maxDisplayFPS = max(60, fps)
    }

    init(device: MTLDevice, colorPixelFormat: MTLPixelFormat, sampleCount: Int) {
        self.device = device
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

        // Diagnostics: `-disableFX motionBlur,depthOfField,...` (or `all`) turns render features off.
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-disableFX"), i + 1 < args.count, let r = renderer {
            var fx = r.settings
            let names = Set(args[i + 1].split(separator: ",").map { String($0) })
            let all = names.contains("all")
            let map: [(String, WritableKeyPath<RenderSettings, Bool>)] = [
                ("motionBlur", \.motionBlur), ("depthOfField", \.depthOfField), ("lensFlare", \.lensFlare),
                ("filmGrain", \.filmGrain), ("chromaticAberration", \.chromaticAberration), ("colorGrading", \.colorGrading),
                ("autoExposure", \.autoExposure), ("rainOverlay", \.rainOverlay), ("contactShadows", \.contactShadows),
                ("parallax", \.parallax), ("probes", \.probes), ("gpuCulling", \.gpuCulling), ("volumetricLocal", \.volumetricLocal)
            ]
            for (name, key) in map where all || names.contains(name) { fx[keyPath: key] = false }
            r.settings = fx
            NSLog("EMBERLINE native: disabled render features: %@", args[i + 1])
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
        stepper.reset()
    }

    func togglePause() {
        guard hud.started else { return }
        hud.paused.toggle()
        if !hud.paused {
            lastTime = 0
            stepper.reset()
        }
    }

    /// Called from MTKView's draw callback on the main thread.
    func draw(view: MTKView) {
        let targetFPS = min(max(hud.neural.settings.maxFPS, NeuralGraphicsSettings.minFPS), NeuralGraphicsSettings.maxAllowedFPS)
        if targetFPS != lastPreferredFPS {
            lastPreferredFPS = targetFPS
            view.preferredFramesPerSecond = targetFPS
        }

        // Frame generation: the tick after a rendered frame presents the generated (or held)
        // frame instead of rendering. The simulation clock is not advanced, so the next
        // rendered frame carries the full elapsed time.
        if let renderer, renderer.hasPendingPresent {
            renderer.presentPending(in: view)
            fpsFrames += 1
            return
        }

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
            let ticks: Int
            if targetFPS <= 60 {
                ticks = stepper.advance(deltaTime: Float(dt)) { step in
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
            } else if dt > 0 {
                // Step once per rendered frame above 60 Hz (up to 10000 Hz) and substep slow frames at <= 1/60 s.
                let count = max(1, min(stepper.maxTicksPerFrame, Int(ceil(dt / (1.0 / 60.0)))))
                let step = Float(dt) / Float(count)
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
            simFPSElapsed += dt
            if simFPSElapsed >= 0.5 {
                simFPS = Int((Double(simFPSFrames) / simFPSElapsed).rounded())
                simFPSFrames = 0
                simFPSElapsed = 0
            }
            hudTimer += dt
            if hudTimer >= 0.10 {
                hudTimer = 0
                hud.info = session.hud
            }
        } else if !hud.started {
            // Slow orbit around the player behind the title screen.
            session.player.state.yaw += Float(dt) * 0.08
            session.camera = session.player.camera(colliders: city.colliders, aiming: false)
        }

        guard let renderer else { return }
        let cam = session.camera
        let snapshot = session.snapshot(cameraEye: cam.eye)
        environment.step(dt: Float(dt))
        renderedFrames += 1
        if gpuCaptureRequested && renderedFrames == 180 { beginGPUCapture() }
        defer { if capturing { MTLCaptureManager.shared().stopCapture(); capturing = false; NSLog("EMBERLINE native: GPU capture written") } }
        renderer.draw(in: view, camera: cam, time: Float(now - startTime), snapshot: snapshot, environment: environment.state)
        // Publish the real overlay snapshot to the HUD at 4 Hz (the monitor itself throttles).
        if let neural {
            neural.noteSimulationFPS(Double(simFPS))
            let snap = neural.overlaySnapshot
            if snap != hud.neuralOverlay { hud.neuralOverlay = snap }
        }
    }

    private func beginGPUCapture() {
        let manager = MTLCaptureManager.shared()
        guard manager.supportsDestination(.gpuTraceDocument),
              let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            NSLog("EMBERLINE native: GPU trace capture unsupported (set MetalCaptureEnabled)")
            return
        }
        let url = docs.appendingPathComponent("Emberline-frame.gputrace")
        try? FileManager.default.removeItem(at: url)
        let d = MTLCaptureDescriptor()
        d.captureObject = device
        d.destination = .gpuTraceDocument
        d.outputURL = url
        do {
            try manager.startCapture(with: d)
            capturing = true
        } catch {
            NSLog("EMBERLINE native: GPU capture failed: %@", "\(error)")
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
