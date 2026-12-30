import Foundation
import GameController
import EmberCore
import EmberGame

/// Reads a connected DualSense / DualShock / Xbox controller and maps it to the PS5 scheme:
/// left stick move / steer, right stick look, R2 fire / throttle, L2 aim / brake,
/// ✕ jump / handbrake, ○ dodge, □ reload, △ enter / exit vehicle, L1 sprint / siren,
/// R1 next weapon / handbrake, D-pad weapon cycle, L3 sprint, R3 recentre camera, Options pause.
final class ControllerInput {
    /// Called when the controller's Options button goes down.
    var onOptions: (() -> Void)?

    private var observers: [NSObjectProtocol] = []
    private var lastMenuDown = false

    init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { _ in })
        observers.append(center.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { _ in })
        // Start the wireless game controller service so controllers connect automatically.
        GCController.startWirelessControllerDiscovery(completionHandler: nil)
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    private static func activeGamepad() -> GCExtendedGamepad? {
        for controller in GCController.controllers() {
            if let pad = controller.extendedGamepad { return pad }
        }
        return nil
    }

    /// Polls the controller once per frame and writes into the shared input store.
    func poll(into input: InputState) {
        guard let p = ControllerInput.activeGamepad() else {
            input.padIdle()
            lastMenuDown = false
            return
        }

        input.padMove = SIMD2<Float>(Float(p.leftThumbstick.xAxis.value), Float(p.leftThumbstick.yAxis.value))
        input.padLook = SIMD2<Float>(Float(p.rightThumbstick.xAxis.value), Float(p.rightThumbstick.yAxis.value))

        input.padButton(.cross, down: p.buttonA.isPressed)
        input.padButton(.circle, down: p.buttonB.isPressed)
        input.padButton(.square, down: p.buttonX.isPressed)
        input.padButton(.triangle, down: p.buttonY.isPressed)
        input.padButton(.l1, down: p.leftShoulder.isPressed)
        input.padButton(.r1, down: p.rightShoulder.isPressed)
        input.padButton(.l3, down: p.leftThumbstickButton?.isPressed ?? false)
        input.padButton(.r3, down: p.rightThumbstickButton?.isPressed ?? false)
        input.padButton(.dpadUp, down: p.dpad.up.isPressed)
        input.padButton(.dpadDown, down: p.dpad.down.isPressed)
        input.padButton(.dpadLeft, down: p.dpad.left.isPressed)
        input.padButton(.dpadRight, down: p.dpad.right.isPressed)
        input.padTrigger(.l2, value: p.leftTrigger.value)
        input.padTrigger(.r2, value: p.rightTrigger.value)

        // Options: report the press edge to the app (pause / resume).
        let menuDown = p.buttonMenu.isPressed
        if menuDown && !lastMenuDown { onOptions?() }
        lastMenuDown = menuDown
        input.padButton(.options, down: menuDown)
    }
}
