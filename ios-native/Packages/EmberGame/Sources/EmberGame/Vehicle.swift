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
    }

    public var modelMatrix: Mat4 {
        Mat4.translation(Vec3(x, y, z)) * Mat4.rotationY(heading)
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
        v.steer += (clamp(c.steer, -1, 1) - v.steer) * min(1, dt * 6.5)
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
                if impactSpeed > 2.5 {
                    v.impact = min(1, impactSpeed / 14)
                    v.health = max(0, v.health - impactSpeed * 0.9)
                }
            }
        }
        v.impact = max(0, v.impact - dt * 2.5)
    }

    /// Simple two-circle vehicle-vs-vehicle separation so parked cars can be nudged.
    public static func resolveVehicleCollisions(_ vehicles: inout [VehicleEntity], playerIndex: Int?) {
        let n = vehicles.count
        guard n > 1 else { return }
        for i in 0..<n {
            for j in (i + 1)..<n {
                let a = vehicles[i], b = vehicles[j]
                let reach = (a.spec.length + b.spec.length) * 0.5 + 0.6
                let dx = b.x - a.x, dz = b.z - a.z
                if abs(dx) > reach || abs(dz) > reach { continue }
                let d2 = dx * dx + dz * dz
                let minD = reach * 0.62
                if d2 > minD * minD || d2 < 1e-6 { continue }
                let d = d2.squareRoot()
                let nx = dx / d, nz = dz / d
                let overlap = (minD - d) * 0.5
                let aDriven = i == playerIndex, bDriven = j == playerIndex
                if aDriven {
                    vehicles[j].x += nx * overlap * 1.6
                    vehicles[j].z += nz * overlap * 1.6
                    vehicles[i].x -= nx * overlap * 0.4
                    vehicles[i].z -= nz * overlap * 0.4
                    let bv = vehicles[j]
                    vehicles[j].vx += nx * a.speed * 0.25 + (a.x - b.x) * 0
                    vehicles[j].vz += nz * a.speed * 0.25
                    _ = bv
                } else if bDriven {
                    vehicles[i].x -= nx * overlap * 1.6
                    vehicles[i].z -= nz * overlap * 1.6
                    vehicles[j].x += nx * overlap * 0.4
                    vehicles[j].z += nz * overlap * 0.4
                } else {
                    vehicles[i].x -= nx * overlap
                    vehicles[i].z -= nz * overlap
                    vehicles[j].x += nx * overlap
                    vehicles[j].z += nz * overlap
                }
            }
        }
    }
}
