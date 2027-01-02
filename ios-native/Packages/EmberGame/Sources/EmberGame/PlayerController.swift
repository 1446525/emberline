// On-foot player: acceleration-based movement, jumping, dodge roll, aiming,
// camera-relative steering, collision against oriented building footprints and the bay,
// and the third-person camera (with an over-the-shoulder aim mode).
import Foundation
import EmberCore
import EmberWorld

public struct PlayerState: Equatable {
    public var position: Vec3
    /// Heading in radians. Forward = (sin yaw, 0, cos yaw).
    public var yaw: Float
    /// Positive pitch looks up. Clamped by the controller.
    public var pitch: Float
    public var velocityX: Float
    public var velocityZ: Float
    public var velocityY: Float
    public var onGround: Bool
    public var horizontalSpeed: Float
    public var dodgeTimer: Float
    public var dodgeX: Float
    public var dodgeZ: Float
    public var aiming: Bool
}

public struct CameraState: Equatable {
    public var eye: Vec3
    public var target: Vec3
    public var yaw: Float
    public var pitch: Float
    public var fovYDegrees: Float

    public init(eye: Vec3, target: Vec3, yaw: Float, pitch: Float, fovYDegrees: Float) {
        self.eye = eye
        self.target = target
        self.yaw = yaw
        self.pitch = pitch
        self.fovYDegrees = fovYDegrees
    }
}

public final class PlayerController {
    public var state: PlayerState

    // Tuning. Fast acceleration/deceleration for a tight, responsive feel.
    public var walkSpeed: Float = 4.2
    public var sprintSpeed: Float = 7.4
    public var aimSpeed: Float = 2.4
    public var groundAccel: Float = 55
    public var groundDecel: Float = 48
    public var airControl: Float = 9
    public var jumpSpeed: Float = 5.5
    public var gravity: Float = 16.0
    public var radius: Float = 0.42
    public var lookSensitivity: Float = 0.0034
    public var cameraDistance: Float = 5.6
    public var aimCameraDistance: Float = 3.1
    public var cameraTargetHeight: Float = 1.65
    public var fovYDegrees: Float = 62
    public var aimFovYDegrees: Float = 48
    public var minPitch: Float = -0.65
    public var maxPitch: Float = 0.85
    public var worldMargin: Float = 40
    public var dodgeSpeed: Float = 9.5
    public var dodgeDuration: Float = 0.34

    public init(position: Vec3, yaw: Float) {
        self.state = PlayerState(position: position, yaw: yaw, pitch: 0.12, velocityX: 0, velocityZ: 0, velocityY: 0,
                                 onGround: true, horizontalSpeed: 0, dodgeTimer: 0, dodgeX: 0, dodgeZ: 0, aiming: false)
    }

    /// Look input in "points" (see ControlSettings). Sensitivity is applied by the caller
    /// through `scale`; by default the raw PlayerController sensitivity is used.
    /// Positive dx looks right and positive dy looks down (same as a finger drag on a touch pad).
    public func addLook(dx: Float, dy: Float, scale: Float = 1) {
        // Forward is (sin yaw, 0, cos yaw), so increasing yaw turns the camera left in this
        // world (at yaw 0 the camera's right is -X). A rightward drag must decrease yaw.
        state.yaw -= dx * lookSensitivity * scale
        state.pitch = clamp(state.pitch - dy * lookSensitivity * scale, minPitch, maxPitch)
    }

    public func addLookRadians(yaw deltaYaw: Float, pitch deltaPitch: Float) {
        state.yaw += deltaYaw
        state.pitch = clamp(state.pitch + deltaPitch, minPitch, maxPitch)
    }

    /// `colliders` are the buildings and props; `vehicles` are the footprints of the cars near the
    /// player (oriented boxes in the XZ plane). Both block the player, so Rhea can not walk through a car.
    public func update(input: PlayerInput, dt: Float, colliders: [OBB], vehicles: [OBB] = []) {
        state.aiming = input.aiming
        // Camera-relative wish direction on the ground plane.
        let f = Vec3(fsin(state.yaw), 0, fcos(state.yaw))
        let r = Vec3(-f.z, 0, f.x)
        var wish = f * input.move.y + r * input.move.x
        let wl = length(wish)
        if wl > 1 { wish = wish / wl }
        let speed: Float = input.aiming ? aimSpeed : (input.sprint ? sprintSpeed : walkSpeed)

        // Dodge roll: a short burst along the stick direction (or facing) that overrides normal motion.
        if input.dodge && state.dodgeTimer <= 0 && state.onGround {
            state.dodgeTimer = dodgeDuration
            if wl > 0.1 {
                state.dodgeX = wish.x / wl
                state.dodgeZ = wish.z / wl
            } else {
                state.dodgeX = f.x
                state.dodgeZ = f.z
            }
            // The roll starts at full speed (no acceleration ramp).
            state.velocityX = state.dodgeX * dodgeSpeed
            state.velocityZ = state.dodgeZ * dodgeSpeed
        }

        let desiredVX: Float
        let desiredVZ: Float
        if state.dodgeTimer > 0 {
            state.dodgeTimer = max(0, state.dodgeTimer - dt)
            let k = 0.55 + 0.45 * (state.dodgeTimer / dodgeDuration)
            desiredVX = state.dodgeX * dodgeSpeed * k
            desiredVZ = state.dodgeZ * dodgeSpeed * k
        } else {
            desiredVX = wish.x * speed
            desiredVZ = wish.z * speed
        }

        // Accelerate toward the desired velocity (separate accel when pushing, decel when stopping).
        let accel = state.onGround ? (wl > 0.05 || state.dodgeTimer > 0 ? groundAccel : groundDecel) : airControl
        let maxDelta = accel * dt
        let dvx = desiredVX - state.velocityX
        let dvz = desiredVZ - state.velocityZ
        let dv = (dvx * dvx + dvz * dvz).squareRoot()
        if dv <= maxDelta || dv < 1e-5 {
            state.velocityX = desiredVX
            state.velocityZ = desiredVZ
        } else {
            state.velocityX += dvx / dv * maxDelta
            state.velocityZ += dvz / dv * maxDelta
        }

        var target = state.position
        target.x += state.velocityX * dt
        target.z += state.velocityZ * dt
        let resolved = resolveHorizontal(from: state.position, to: target, colliders: colliders, vehicles: vehicles)
        // If a wall cancelled part of the motion, remove that velocity component so we do not stick.
        if abs(resolved.x - target.x) > 1e-4 { state.velocityX = 0 }
        if abs(resolved.z - target.z) > 1e-4 { state.velocityZ = 0 }
        target.x = resolved.x
        target.z = resolved.z

        // Vertical motion. The city ground is flat at y = 0.
        if input.jump && state.onGround && state.dodgeTimer <= 0 {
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
        state.horizontalSpeed = (state.velocityX * state.velocityX + state.velocityZ * state.velocityZ).squareRoot()
    }

    private func resolveHorizontal(from old: Vec3, to target: Vec3, colliders: [OBB], vehicles: [OBB]) -> (x: Float, z: Float) {
        let limX0 = FixedCityConfig.minX + 8, limX1 = FixedCityConfig.maxX - 8
        let limZ0 = FixedCityConfig.minZ + 8, limZ1 = FixedCityConfig.maxZ - 8
        var x = clamp(target.x, limX0, limX1)
        var z = clamp(target.z, limZ0, limZ1)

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

        // Push the player out of oriented building footprints and car bodies (circle vs box, XZ plane).
        // The face with the smallest overlap is chosen, like OBB.pushCircle does: the X axis wins
        // only when its overlap is strictly smaller, so a hit exactly on a box corner (equal overlap
        // on both axes, e.g. walking straight into a 45-degree corner) always resolves on the Z axis.
        // That tie-break is fixed, so the slide direction is the same on every platform. Repeating
        // the pass lets a player squeezed between a wall and a car slide free.
        func pushOut(_ box: OBB) {
            let l = box.toLocalXZ(x, z)
            let loX = -box.halfW - radius, hiX = box.halfW + radius
            let loZ = -box.halfD - radius, hiZ = box.halfD + radius
            if l.x <= loX || l.x >= hiX || l.y <= loZ || l.y >= hiZ { return }
            let dl = l.x - loX, dr = hiX - l.x, dn = l.y - loZ, df = hiZ - l.y
            let mx = min(dl, dr), mz = min(dn, df)
            var lx = l.x, lz = l.y
            if mx < mz {
                lx = dl < dr ? loX : hiX
            } else {
                lz = dn < df ? loZ : hiZ
            }
            let w = box.toWorldXZ(lx, lz)
            x = w.x
            z = w.y
        }
        for _ in 0..<3 {
            for box in colliders {
                if box.top <= 0.25 { continue }
                pushOut(box)
            }
            for box in vehicles {
                pushOut(box)
            }
        }
        // A push from a car at the quay edge must not drop the player into the bay.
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
        return (clamp(x, limX0, limX1), clamp(z, limZ0, limZ1))
    }

    /// Third-person camera with collision: it never sits inside a building.
    /// While aiming it moves over the right shoulder and zooms in.
    public func camera(colliders: [OBB], aiming: Bool? = nil) -> CameraState {
        let isAiming = aiming ?? state.aiming
        let f = Vec3(fsin(state.yaw), 0, fcos(state.yaw))
        let right = Vec3(-f.z, 0, f.x)
        let shoulder = isAiming ? right * 0.62 : Vec3(0, 0, 0)
        let target = state.position + Vec3(0, cameraTargetHeight, 0) + shoulder
        let cp = fcos(state.pitch), sp = fsin(state.pitch)
        let forward = Vec3(fsin(state.yaw) * cp, sp, fcos(state.yaw) * cp)
        let wanted = isAiming ? aimCameraDistance : cameraDistance
        var dist = wanted
        var blocked = false
        let desired = target - forward * wanted
        for box in colliders {
            if let t = box.rayEntry(from: target, to: desired) {
                let d = t * wanted
                if d < dist {
                    dist = d
                    blocked = true
                }
            }
        }
        // Only pull the camera in when something is in the way; in the open it keeps the full
        // orbit distance. Never push it past the obstacle: the old fixed 1.3 m minimum put
        // the camera through a wall or car that was right behind the player.
        if blocked {
            dist = Swift.max(0.3, dist - 0.3)
        }
        // Keep the camera on the near side of the bay edge when the player stands by the water.
        var eye = target - forward * dist
        eye.y = Swift.max(eye.y, 0.45)
        return CameraState(eye: eye, target: target, yaw: state.yaw, pitch: state.pitch, fovYDegrees: isAiming ? aimFovYDegrees : fovYDegrees)
    }

    /// Model matrix for the visible character (built facing +Z at the origin).
    public var modelMatrix: Mat4 {
        Mat4.translation(state.position) * Mat4.rotationY(state.yaw)
    }
}
