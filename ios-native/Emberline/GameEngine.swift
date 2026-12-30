import Foundation
import MetalKit
import QuartzCore
import EmberCore
import EmberWorld
import EmberGame
import EmberRender

/// Owns the game session: the generated city, the player controller, input and the
/// renderer. `draw(view:)` runs once per display tick on the main thread: it steps
/// the simulation at a fixed 60 Hz and renders one frame.
final class GameEngine {
    let hud = HudModel()
    let input = TouchInput()

    private let city: CityModel
    private let player: PlayerController
    private let renderer: Renderer?
    private var stepper = FixedStepper()
    private var lastTime: CFTimeInterval = 0
    private var startTime: CFTimeInterval = 0
    private var fpsFrames = 0
    private var fpsElapsed: CFTimeInterval = 0
    private var hudTimer: CFTimeInterval = 0

    init(device: MTLDevice, colorPixelFormat: MTLPixelFormat, sampleCount: Int) {
        let model = CityGenerator.generate()
        self.city = model
        self.player = PlayerController(position: model.spawn, yaw: GameConfig.spawn.heading)
        do {
            self.renderer = try Renderer(device: device, city: model, colorPixelFormat: colorPixelFormat, sampleCount: sampleCount)
        } catch {
            self.renderer = nil
            hud.errorMessage = "The Metal renderer could not start: \(error)"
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

        if hud.started && !hud.paused {
            if input.lookDelta.x != 0 || input.lookDelta.y != 0 {
                player.addLook(dx: input.lookDelta.x, dy: input.lookDelta.y)
                input.lookDelta = .zero
            }
            let move = input.move
            let sprint = input.sprintHeld
            stepper.advance(deltaTime: Float(dt)) { step in
                var frameInput = PlayerInput()
                frameInput.move = move
                frameInput.sprint = sprint
                frameInput.jump = self.input.jumpQueued
                self.input.jumpQueued = false
                self.player.update(input: frameInput, dt: step, colliders: self.city.colliders)
            }
            hudTimer += dt
            if hudTimer >= 0.4 {
                hudTimer = 0
                let p = player.state.position
                hud.location = districtAtPoint(p.x, p.z)
            }
        } else if !hud.started {
            // Slow pan around Rhea on 12th Street behind the title screen.
            player.state.yaw += Float(dt) * 0.10
        }

        guard let renderer else { return }
        renderer.draw(
            in: view,
            camera: player.camera(colliders: city.colliders),
            playerModel: player.modelMatrix,
            time: Float(now - startTime)
        )
    }

    /// Short status line for logs and the Simulator smoke test.
    var debugSummary: String {
        let p = player.state.position
        return String(
            format: "EMBERLINE native: started=%@ pos=(%.1f, %.1f, %.1f) fps=%d buildings=%d",
            hud.started ? "yes" : "no", p.x, p.y, p.z, hud.fps, city.buildings.count
        )
    }
}
