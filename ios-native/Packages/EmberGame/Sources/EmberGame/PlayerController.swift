// On-foot player: movement, jumping, camera-relative steering, collision against
// building footprints and water, and the third-person camera.
// Ported from the walking half of src/game/game.ts (updateOnFoot / camera).
import Foundation
import EmberCore
import EmberWorld

public struct PlayerState: Equatable {
    public var position: Vec3
    /// Heading in radians. Forward = (sin yaw, 0, cos yaw).
    public var yaw: Float
    /// Positive pitch looks up. Clamped by the controller.
    public var pitch: Float
    public var velocityY: Float
    public var onGround: Bool
    public var horizontalSpeed: Float
}

public struct CameraState: Equatable {
    public var eye: Vec3
    public var target: Vec3
    public var yaw: Float
    public var pitch: Float
    public var fovYDegrees: Float
}

public final class PlayerController {
    public var state: PlayerState

    // Tuning. The walk/sprint/jump values match the web build (3.4 m/s walk is
    // raised slightly here until run cycles land; jump matches the feel).
    public var walkSpeed: Float = 4.4
    public var sprintSpeed: Float = 7.6
    public var jumpSpeed: Float = 5.5
    public var gravity: Float = 16.0
    public var radius: Float = 0.45
    public var lookSensitivity: Float = 0.0035
    public var cameraDistance: Float = 5.6
    public var cameraTargetHeight: Float = 1.65
    public var fovYDegrees: Float = 62
    public var minPitch: Float = -0.65
    public var maxPitch: Float = 0.85
    public var worldMargin: Float = 40

    public init(position: Vec3, yaw: Float) {
        self.state = PlayerState(position: position, yaw: yaw, pitch: 0.12, velocityY: 0, onGround: true, horizontalSpeed: 0)
    }

    /// Touch-drag look. dx/dy are in screen points (y grows downward on screen).
    public func addLook(dx: Float, dy: Float) {
        state.yaw += dx * lookSensitivity
        state.pitch = clamp(state.pitch - dy * lookSensitivity, minPitch, maxPitch)
    }

    public func update(input: PlayerInput, dt: Float, colliders: [AABB]) {
        // Camera-relative wish direction on the ground plane.
        let f = Vec3(fsin(state.yaw), 0, fcos(state.yaw))
        let r = Vec3(-f.z, 0, f.x)
        var wish = f * input.move.y + r * input.move.x
        let wl = length(wish)
        if wl > 1 { wish = wish / wl }
        let speed: Float = input.sprint ? sprintSpeed : walkSpeed
        let step = wish * (speed * dt)

        var target = state.position
        target.x += step.x
        target.z += step.z
        let resolved = resolveHorizontal(from: state.position, to: target, colliders: colliders)
        target.x = resolved.x
        target.z = resolved.z

        // Vertical motion. The city ground is flat at y = 0 for this milestone.
        if input.jump && state.onGround {
            state.velocityY = jumpSpeed
            state.onGround = false
        }
        if !state.onGround {
            state.velocityY -= gravity * dt
            target.y += state.velocityY * dt
            if target.y <= 0 {
                target.y = 0
                state.velocityY = 0
                state.onGround = true
            }
        } else {
            target.y = 0
        }

        state.position = target
        state.horizontalSpeed = wl > 0.01 ? speed * Swift.min(wl, 1) : 0
    }

    private func resolveHorizontal(from old: Vec3, to target: Vec3, colliders: [AABB]) -> (x: Float, z: Float) {
        let lim = WorldConfig.half - worldMargin
        var x = clamp(target.x, -lim, lim)
        var z = clamp(target.z, -lim, lim)

        // The bay is not walkable yet (swimming arrives with the water module).
        if inHarborWater(x, z) {
            if !inHarborWater(x, old.z) {
                z = old.z
            } else if !inHarborWater(old.x, z) {
                x = old.x
            } else {
                x = old.x
                z = old.z
            }
        }

        // Push the player out of building footprints (circle vs box, XZ plane).
        for _ in 0..<2 {
            for box in colliders {
                if box.hi.y <= 0.25 { continue }
                let loX = box.lo.x - radius
                let hiX = box.hi.x + radius
                let loZ = box.lo.z - radius
                let hiZ = box.hi.z + radius
                if x > loX && x < hiX && z > loZ && z < hiZ {
                    let dl = x - loX
                    let dr = hiX - x
                    let dn = z - loZ
                    let df = hiZ - z
                    let m = Swift.min(Swift.min(dl, dr), Swift.min(dn, df))
                    if m == dl { x = loX }
                    else if m == dr { x = hiX }
                    else if m == dn { z = loZ }
                    else { z = hiZ }
                }
            }
        }
        return (clamp(x, -lim, lim), clamp(z, -lim, lim))
    }

    /// Third-person camera with collision: it never sits inside a building.
    public func camera(colliders: [AABB]) -> CameraState {
        let target = state.position + Vec3(0, cameraTargetHeight, 0)
        let cp = fcos(state.pitch), sp = fsin(state.pitch)
        let forward = Vec3(fsin(state.yaw) * cp, sp, fcos(state.yaw) * cp)
        var dist = cameraDistance
        var blocked = false
        let desired = target - forward * cameraDistance
        for box in colliders {
            if let t = segmentAABB(origin: target, target: desired, box: box) {
                let d = t * cameraDistance
                if d < dist {
                    dist = d
                    blocked = true
                }
            }
        }
        // Only pull the camera in when something is in the way; in the open it
        // keeps the full orbit distance.
        if blocked {
            dist = Swift.max(1.3, dist - 0.3)
        }
        var eye = target - forward * dist
        eye.y = Swift.max(eye.y, 0.45)
        return CameraState(eye: eye, target: target, yaw: state.yaw, pitch: state.pitch, fovYDegrees: fovYDegrees)
    }

    /// Model matrix for the visible character (built facing +Z at the origin).
    public var modelMatrix: Mat4 {
        Mat4.translation(state.position) * Mat4.rotationY(state.yaw)
    }
}
