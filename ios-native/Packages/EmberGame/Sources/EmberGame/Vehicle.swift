// Arcade-sim vehicle physics: throttle / brake / reverse, speed sensitive steering,
// lateral slip and handbrake drift, surface grip, wall collision with oriented boxes,
// and the chase camera helpers. Ported from the web build and tuned for touch/gamepad.
import Foundation
import EmberCore
import EmberWorld

public struct VehicleControls: Equatable {
    /// 0...1
    public var throttle: Float
    /// 0...1 (brakes while moving forward, reverses when stopped or moving backward)
    public var brake: Float
    /// -1...1, positive = right
    public var steer: Float
    public var handbrake: Bool

    public init(throttle: Float = 0, brake: Float = 0, steer: Float = 0, handbrake: Bool = false) {
        self.throttle = throttle
        self.brake = brake
        self.steer = steer
        self.handbrake = handbrake
    }
}

public struct VehicleEntity: Equatable {
    public let id: Int
    public let specIndex: Int
    public var paint: SIMD3<Float>
    public var x: Float
    public var y: Float
    public var z: Float
    /// Heading in radians; forward = (sin heading, 0, cos heading).
    public var heading: Float
    /// Forward speed (m/s, negative = reversing).
    public var speed: Float
    /// World velocity.
    public var vx: Float
    public var vz: Float
    /// Smoothed steering input (-1...1).
    public var steer: Float
    public var health: Float
    public var isPlayerDriven: Bool
    public var braking: Bool
    public var handbrake: Bool
    public var sirenOn: Bool
    /// Last time the vehicle hit something hard (for HUD flash and effects).
    public var impact: Float
    /// Body pitch from the suspension (radians): positive = nose down (braking), negative = nose up (throttle).
    public var pitch: Float
    /// Body roll from the suspension (radians): positive = left side up (left turn), negative = right side up.
    public var roll: Float
    /// Suspension spring rates (radians per second).
    public var pitchVel: Float
    public var rollVel: Float
    /// Accumulated wheel rotation (radians) for the renderer.
    public var wheelSpin: Float = 0
    /// Road grime 0...1 (builds up with distance driven).
    public var dirt: Float = 0

    public var spec: VehicleSpec { VehicleCatalog.all[specIndex] }
    public var forwardX: Float { fsin(heading) }
    public var forwardZ: Float { fcos(heading) }
    public var rightX: Float { -fcos(heading) }
    public var rightZ: Float { fsin(heading) }
    public var speedKmh: Int { Int((abs(speed) * 3.6).rounded()) }

    public init(id: Int, specIndex: Int, paint: SIMD3<Float>? = nil, colorIndex: Int = 0, x: Float, z: Float, heading: Float) {
        self.id = id
        self.specIndex = specIndex
        self.paint = paint ?? VehicleCatalog.paint(specIndex: specIndex, colorIndex: colorIndex)
        self.x = x
        self.y = 0
        self.z = z
        self.heading = heading
        self.speed = 0
        self.vx = 0
        self.vz = 0
        self.steer = 0
        self.health = VehicleCatalog.spec(specIndex).isEmergency ? 140 : 100
        self.isPlayerDriven = false
        self.braking = false
        self.handbrake = false
        self.sirenOn = false
        self.impact = 0
        self.pitch = 0
        self.roll = 0
        self.pitchVel = 0
        self.rollVel = 0
    }

    /// Body damage 0...1 derived from health.
    public var damage: Float {
        let maxHealth: Float = spec.isEmergency ? 140 : 100
        return clamp(1 - health / maxHealth, 0, 1)
    }

    public var modelMatrix: Mat4 {
        Mat4.transform(Vec3(x, y, z), yaw: heading, pitch: pitch, roll: roll)
    }

    /// World-space point at the driver door (left-hand drive: driver sits on the left of the car).
    public func driverDoorPoint() -> Vec2 {
        let rx = rightX, rz = rightZ
        let off = spec.width * 0.5 + 0.85
        return Vec2(x - rx * off, z - rz * off)
    }

    /// Three circles along the body used for wall collision.
    public func bodyCircles() -> [(x: Float, z: Float, r: Float)] {
        let s = spec
        let r = max(0.7, s.width * 0.5) * 0.92
        if s.kind == .moto { return [(x, z, r)] }
        let off = s.length * 0.3
        return [(x + forwardX * off, z + forwardZ * off, r), (x, z, r), (x - forwardX * off, z - forwardZ * off, r)]
    }
}

public enum VehiclePhysics {
    /// Advances one vehicle by `dt` seconds. `city` supplies the surface grip and water;
    /// `colliders` are the building / prop boxes.
    public static func step(_ v: inout VehicleEntity, controls c: VehicleControls, dt: Float, city: CityModel, colliders: [OBB]) {
        let s = v.spec
        let maxV = s.topSpeed
        var fx = v.forwardX, fz = v.forwardZ
        var rx = v.rightX, rz = v.rightZ
        var vf = v.vx * fx + v.vz * fz
        var vl = v.vx * rx + v.vz * rz
        // Forward speed at the start of the step, used for the weight transfer of the body.
        let vfStart = vf
        let grip = city.surfaceGrip(v.x, v.z)
        let offroad = grip < 0.9

        var a: Float = 0
        if c.throttle > 0.01 {
            if vf < -0.8 { a += s.brake * c.throttle * 0.9 }
            else { a += s.accel * c.throttle * (1 - clamp(vf / maxV, 0, 1) * 0.86) * (offroad ? 0.82 : 1) }
        }
        if c.brake > 0.01 {
            if vf > 0.7 { a -= s.brake * c.brake }
            else { a -= s.accel * 0.62 * c.brake * (1 - clamp(-vf / (maxV * 0.32), 0, 1)) }
        }
        if c.handbrake { a -= vf * 2.2 }
        // Rolling resistance when coasting.
        if c.throttle < 0.02 && c.brake < 0.02 { vf *= expf(-0.36 * dt) }
        vf += a * dt

        // Steering (positive input = right, which decreases heading).
        v.steer += (clamp(c.steer, -1, 1) - v.steer) * min(1, dt * 12.0)
        let speedFactor = clamp(abs(vf) / 5.0, 0, 1)
        let steerReduce = 1 / (1 + abs(vf) * 0.038)
        let drifting = c.handbrake && abs(vf) > 4.5
        var turn: Float = 0
        turn = -v.steer * s.steer * 1.3 * speedFactor * steerReduce * (vf < 0 ? -1 : 1)
        if drifting { turn *= 1.45 }
        let newH = v.heading + turn * dt
        fx = fsin(newH); fz = fcos(newH)
        rx = -fcos(newH); rz = fsin(newH)

        // Lateral slip: rotating the frame creates lateral velocity, grip removes it over time.
        vl += vf * turn * dt * 1.5
        let g = s.grip * (drifting ? 0.16 : 1) * (offroad ? 0.78 : 1) * (v.health <= 0 ? 0.35 : 1)
        vl *= expf(-g * dt)
        vl = clamp(vl, -28, 28)

        if abs(vf) > maxV { vf = (vf < 0 ? -1 : 1) * max(maxV, abs(vf) * expf(-2.2 * dt)) }
        if abs(vf) < 0.04 && c.throttle < 0.02 && c.brake < 0.02 { vf = 0 }

        v.heading = newH
        v.vx = fx * vf + rx * vl
        v.vz = fz * vf + rz * vl
        v.speed = vf
        v.braking = c.brake > 0.05 || c.handbrake
        v.handbrake = c.handbrake

        // Suspension: weight transfer tilts the body on its springs. Accelerating lifts the nose,
        // braking dips it, and cornering leans the body outward. Semi-implicit spring-damper.
        let longAccel = clamp((vf - vfStart) / max(dt, 0.0001), -14, 14)
        let latAccel = clamp(vf * turn, -18, 18)
        let targetPitch = clamp(-longAccel * 0.0045, -0.065, 0.065)
        let targetRoll = clamp(latAccel * 0.0045, -0.085, 0.085)
        let springK: Float = 120, springC: Float = 15
        v.pitchVel += ((targetPitch - v.pitch) * springK - v.pitchVel * springC) * dt
        v.pitch = clamp(v.pitch + v.pitchVel * dt, -0.12, 0.12)
        v.rollVel += ((targetRoll - v.roll) * springK - v.rollVel * springC) * dt
        v.roll = clamp(v.roll + v.rollVel * dt, -0.16, 0.16)

        // Position integration, clamped to the city limits.
        var nx = v.x + v.vx * dt
        var nz = v.z + v.vz * dt
        let limX0 = FixedCityConfig.minX + 10, limX1 = FixedCityConfig.maxX - 10
        let limZ0 = FixedCityConfig.minZ + 10, limZ1 = FixedCityConfig.maxZ - 10
        if nx < limX0 || nx > limX1 { nx = clamp(nx, limX0, limX1); v.vx *= -0.25; vf *= 0.4 }
        if nz < limZ0 || nz > limZ1 { nz = clamp(nz, limZ0, limZ1); v.vz *= -0.25; vf *= 0.4 }
        // The bay is not drivable: stop at the quay edge.
        if inHarborWater(nx, nz) {
            if !inHarborWater(nx, v.z) { nx = v.x; v.vx *= -0.2; vf *= 0.4 }
            if inHarborWater(nx, nz) { nz = v.z; v.vz *= -0.2; vf *= 0.4 }
        }
        v.x = nx
        v.z = nz
        v.y = 0

        // Static collision: circles along the body pushed out of oriented boxes.
        var pushX: Float = 0, pushZ: Float = 0
        var hit = false
        for circle in v.bodyCircles() {
            for box in colliders where box.top > 0.35 {
                let res = box.pushCircle(x: circle.x, z: circle.z, radius: circle.r)
                if res.hit {
                    pushX += res.x - circle.x
                    pushZ += res.z - circle.z
                    hit = true
                }
            }
        }
        if hit {
            v.x += pushX
            v.z += pushZ
            let pl = max(0.0001, (pushX * pushX + pushZ * pushZ).squareRoot())
            let pnx = pushX / pl, pnz = pushZ / pl
            let vn = v.vx * pnx + v.vz * pnz
            if vn < 0 {
                let impactSpeed = -vn
                v.vx -= pnx * vn * 1.2
                v.vz -= pnz * vn * 1.2
                v.vx *= 0.88
                v.vz *= 0.88
                v.speed = v.vx * fsin(v.heading) + v.vz * fcos(v.heading)
                // A hard hit rocks the body on its springs (nose dips).
                v.pitchVel += min(1.0, impactSpeed * 0.07)
                if impactSpeed > 2.5 {
                    v.impact = min(1, impactSpeed / 14)
                    v.health = max(0, v.health - impactSpeed * 0.9)
                }
            }
        }
        v.impact = max(0, v.impact - dt * 2.5)
        v.wheelSpin = (v.wheelSpin + v.speed * dt / max(0.2, v.spec.wheelRadius)).truncatingRemainder(dividingBy: 2 * Float.pi * 64)
        v.dirt = min(1, v.dirt + abs(v.speed) * dt * 0.00004)
    }

    /// Vehicle-vs-vehicle collision: each body is the same row of circles used against walls
    /// (three for cars, one for motorcycles), so two cars only touch when their bodies really
    /// overlap. Cars parked side by side do not push each other. The driven car bounces back and
    /// loses health on a hard hit; parked cars are nudged aside and stay at rest.
    public static func resolveVehicleCollisions(_ vehicles: inout [VehicleEntity], playerIndex: Int?) {
        let n = vehicles.count
        guard n > 1 else { return }
        for i in 0..<n {
            for j in (i + 1)..<n {
                let a = vehicles[i], b = vehicles[j]
                let reach = (a.spec.length + b.spec.length) * 0.5 + 1.0
                let dx = b.x - a.x, dz = b.z - a.z
                if abs(dx) > reach || abs(dz) > reach { continue }
                if dx * dx + dz * dz > reach * reach { continue }
                // Deepest overlap between a circle of car i and a circle of car j.
                var bestOverlap: Float = 0
                var nx: Float = 0, nz: Float = 0
                for pa in a.bodyCircles() {
                    for pb in b.bodyCircles() {
                        let ddx = pb.x - pa.x, ddz = pb.z - pa.z
                        let d = (ddx * ddx + ddz * ddz).squareRoot()
                        let overlap = pa.r + pb.r - d
                        guard overlap > bestOverlap else { continue }
                        bestOverlap = overlap
                        if d > 0.001 {
                            nx = ddx / d; nz = ddz / d
                        } else {
                            let l = max(0.001, (dx * dx + dz * dz).squareRoot())
                            nx = dx / l; nz = dz / l
                        }
                    }
                }
                guard bestOverlap > 0 else { continue }
                // Separate the bodies in proportion to their mass.
                let ma = max(1, a.spec.mass), mb = max(1, b.spec.mass)
                let wa = mb / (ma + mb), wb = ma / (ma + mb)
                let push = min(bestOverlap, 1.5)
                vehicles[i].x -= nx * push * wa
                vehicles[i].z -= nz * push * wa
                vehicles[j].x += nx * push * wb
                vehicles[j].z += nz * push * wb
                // Velocity impulse along the contact normal, only when the cars move toward each other.
                let rel = (b.vx - a.vx) * nx + (b.vz - a.vz) * nz
                guard rel < 0 else { continue }
                let e: Float = 0.22
                let imp = -(1 + e) * rel / (1 / ma + 1 / mb)
                var avx = a.vx - (imp / ma) * nx, avz = a.vz - (imp / ma) * nz
                var bvx = b.vx + (imp / mb) * nx, bvz = b.vz + (imp / mb) * nz
                // Parked cars do not roll in this build: only the driven car keeps the new velocity.
                if i != playerIndex { avx = 0; avz = 0 }
                if j != playerIndex { bvx = 0; bvz = 0 }
                vehicles[i].vx = avx; vehicles[i].vz = avz
                vehicles[j].vx = bvx; vehicles[j].vz = bvz
                vehicles[i].speed = avx * fsin(vehicles[i].heading) + avz * fcos(vehicles[i].heading)
                vehicles[j].speed = bvx * fsin(vehicles[j].heading) + bvz * fcos(vehicles[j].heading)
                let strength = -rel
                if strength > 4 {
                    let dmg = min(60, (strength - 4) * 1.15)
                    let impact = min(1, strength / 14)
                    vehicles[i].health = max(0, vehicles[i].health - (dmg * wa * 0.5 + dmg * 0.25))
                    vehicles[j].health = max(0, vehicles[j].health - (dmg * wb * 0.5 + dmg * 0.25))
                    vehicles[i].impact = max(vehicles[i].impact, impact)
                    vehicles[j].impact = max(vehicles[j].impact, impact)
                }
            }
        }
    }
}
