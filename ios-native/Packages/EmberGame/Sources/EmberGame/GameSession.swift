// GameSession: the whole playable simulation behind the Metal renderer.
// Owns the player (on foot or driving), 51 parked vehicles, 56 pedestrians on fixed
// sidewalk loops, six weapons, the camera and the HUD data. It contains no Apple-only
// APIs, so every rule here is unit tested on Linux.
import Foundation
import EmberCore
import EmberWorld

public enum PlayerMode: Equatable {
    case onFoot
    case driving(Int)
}

public struct HudInfo: Equatable {
    public var district: String = "Port Caligo"
    public var onFoot: Bool = true
    public var vehicleName: String = ""
    public var vehicleClass: String = ""
    public var speedKmh: Int = 0
    public var gear: String = "P"
    public var weaponName: String = ""
    public var weaponClass: String = ""
    public var ammo: Int = 0
    public var magazine: Int = 0
    public var reloading: Bool = false
    public var aiming: Bool = false
    public var prompt: String? = nil
    public var health: Float = 100

    public init() {}
}

public struct VehicleSnapshot {
    public var specIndex: Int
    public var model: Mat4
    public var paint: SIMD3<Float>
    public var brakeLights: Bool
    public var emergency: Bool
    public var flash: Bool
    public var isPlayerDriven: Bool
}

public struct CharacterSnapshot {
    public var bodyIndex: Int
    public var root: Mat4
    public var parts: [PartDraw]
}

public struct WeaponSnapshot {
    public var weaponIndex: Int
    public var model: Mat4
    public var muzzleFlash: Float
}

public struct SessionSnapshot {
    public var vehicles: [VehicleSnapshot] = []
    public var characters: [CharacterSnapshot] = []
    public var weapon: WeaponSnapshot? = nil
}

public final class GameSession {
    public let city: CityModel
    public let player: PlayerController
    public var vehicles: [VehicleEntity]
    public var peds: [Pedestrian]
    public var settings: ControlSettings
    public var weapons = WeaponRuntime()
    public var camera: CameraState
    public var mode: PlayerMode = .onFoot
    public var time: Float = 0
    public var hitMarker: Float = 0
    public var nearestVehicle: Int? = nil
    public var onShotFired: ((Bool) -> Void)? = nil
    public var onVehicleImpact: ((Float) -> Void)? = nil
    public var onEnterExitVehicle: (() -> Void)? = nil

    private var orbitOffset: Float = 0
    private var drivePitch: Float = 0.16
    private var playerPhase: Float = 0
    private var rng = Mulberry32(seed: 90417)
    private var pedLoopLengths: [Float] = []

    public init(city: CityModel, settings: ControlSettings = .defaults) {
        self.city = city
        self.settings = settings.clamped()
        self.player = PlayerController(position: city.spawn, yaw: FixedCityConfig.spawn.heading)
        self.camera = CameraState(eye: city.spawn + Vec3(0, 3, 5), target: city.spawn, yaw: FixedCityConfig.spawn.heading, pitch: 0.12, fovYDegrees: 62)

        // Parked vehicles: one per fixed parking slot.
        var fleet: [VehicleEntity] = []
        fleet.reserveCapacity(city.parking.count)
        for (i, slot) in city.parking.enumerated() {
            fleet.append(VehicleEntity(id: i + 1, specIndex: slot.vehicle, colorIndex: slot.color, x: slot.x, z: slot.z, heading: slot.yaw))
        }
        self.vehicles = fleet

        // Pedestrians: 56 people spread over the 14 fixed sidewalk loops, bodies 1...15.
        self.pedLoopLengths = city.walkLoops.map { PedestrianSim.loopLength($0) }
        var people: [Pedestrian] = []
        let bodyCount = characterBodies.count
        for i in 0..<56 {
            let loopIndex = i % city.walkLoops.count
            let loop = city.walkLoops[loopIndex]
            let total = pedLoopLengths[loopIndex]
            let body = 1 + ((i * 7 + 3) % (bodyCount - 1))
            let dist = (Float(i) / Float(max(1, (56 / city.walkLoops.count))) * total + rng.range(0, 12)).truncatingRemainder(dividingBy: total)
            let dir = i % 2 == 0 ? 1 : -1
            let speed = rng.range(1.05, 1.55)
            let p = PedestrianSim.point(on: loop, distance: dist)
            people.append(Pedestrian(bodyIndex: body, loopIndex: loopIndex, distance: dist, direction: dir, speed: speed, x: p.x, z: p.z, heading: p.heading))
        }
        self.peds = people
        self.camera = player.camera(colliders: city.colliders, aiming: false)
    }

    // MARK: - Queries

    public var isOnFoot: Bool { mode == .onFoot }

    public var drivingIndex: Int? {
        if case .driving(let i) = mode { return i }
        return nil
    }

    public var hud: HudInfo {
        var h = HudInfo()
        let p = player.state.position
        h.district = districtAtPoint(city, p.x, p.z)
        h.onFoot = isOnFoot
        h.weaponName = weapons.spec.name
        h.weaponClass = weapons.spec.classLabel
        h.ammo = weapons.ammo[weapons.index]
        h.magazine = weapons.spec.magazine
        h.reloading = weapons.isReloading
        h.aiming = player.state.aiming
        if let di = drivingIndex, vehicles.indices.contains(di) {
            let v = vehicles[di]
            h.vehicleName = v.spec.name
            h.vehicleClass = v.spec.classLabel
            h.speedKmh = v.speedKmh
            h.gear = v.speed < -0.4 ? "R" : (abs(v.speed) < 0.4 && v.brakeLightsActive ? "P" : "D")
            h.health = v.health
            h.district = districtAtPoint(city, v.x, v.z)
        } else {
            h.prompt = nearestVehicle.flatMap { idx in
                vehicles.indices.contains(idx) ? "△  Drive the \(vehicles[idx].spec.name)" : nil
            }
        }
        return h
    }

    // MARK: - Update

    public func update(input: GameInput, dt: Float) {
        time += dt
        hitMarker = max(0, hitMarker - dt * 2)
        weapons.tick(dt: dt)

        switch mode {
        case .onFoot:
            updateOnFoot(input: input, dt: dt)
        case .driving(let index):
            updateDriving(index: index, input: input, dt: dt)
        }

        // Cars left rolling (stepped out at speed) coast to a stop with the handbrake on.
        coastFreeVehicles(dt: dt)

        // Pedestrians: walk the loops, or fly and settle as ragdolls when knocked down.
        for i in peds.indices {
            PedestrianSim.step(&peds[i], dt: dt, loops: city.walkLoops, colliders: city.colliders)
        }
        // Moving cars knock pedestrians down.
        checkVehiclePedHits()
        // Player character animation phase.
        let spd = player.state.horizontalSpeed
        playerPhase += dt * (1.8 + spd * 1.45)
    }

    private func updateOnFoot(input: GameInput, dt: Float) {
        // Look. One look point always equals `touchLookScale` radians (touch drag and right stick).
        let aiming = input.l2 > 0.35
        let baseLookScale = settings.touchLookScale / max(player.lookSensitivity, 0.0001)
        let lookScale = settings.lookSensitivity * (aiming ? settings.aimSensitivity : 1) * baseLookScale
        let dy = settings.invertY ? -input.look.y : input.look.y
        if input.look.x != 0 || dy != 0 {
            player.addLook(dx: input.look.x, dy: dy, scale: lookScale)
        }

        // Weapon switching and reload.
        if input.wasPressed(.r1) || input.wasPressed(.dpadRight) { weapons.next() }
        if input.wasPressed(.dpadLeft) { weapons.previous() }
        if input.wasPressed(.square) { weapons.startReload() }

        // Movement.
        let move = SIMD2<Float>(input.move.x, input.move.y)
        var pi = PlayerInput()
        pi.move = SIMD2<Float>(move.x, move.y)
        pi.sprint = input.isHeld(.l1) || input.isHeld(.l3)
        pi.jump = input.wasPressed(.cross)
        pi.dodge = input.wasPressed(.circle)
        pi.aiming = aiming
        // Nearby cars block the player like walls do (keep the list short: only cars within reach).
        let pp = player.state.position
        var vehicleBoxes: [OBB] = []
        for v in vehicles {
            let reach = v.spec.length * 0.6 + 2.5
            if abs(v.x - pp.x) > reach || abs(v.z - pp.z) > reach { continue }
            vehicleBoxes.append(vehicleBox(v))
        }
        player.update(input: pi, dt: dt, colliders: city.colliders, vehicles: vehicleBoxes)

        // Shoot (R2). Automatic weapons fire every interval while held; others need a new press
        // or separate taps. Hip fire is allowed while moving.
        let firing = input.r2 > 0.3
        if firing && weapons.cooldown <= 0 && !weapons.isReloading {
            let spec = weapons.spec
            if weapons.ammo[weapons.index] > 0 {
                if spec.automatic || input.wasPressed(.r2) {
                    fireShot(aiming: aiming)
                }
            } else if input.wasPressed(.r2) {
                weapons.startReload()
            }
        }

        // Camera and nearest vehicle prompt. Nearby cars also block the camera so it cannot
        // slide inside a parked car that is right behind the player.
        camera = player.camera(colliders: city.colliders + cameraObstacles(near: player.state.position, radius: 7), aiming: aiming)
        nearestVehicle = findNearestVehicle(to: player.state.position, maxDistance: 5.5)
        if input.wasPressed(.triangle), let idx = nearestVehicle {
            enterVehicle(idx)
        }
    }

    private func fireShot(aiming: Bool) {
        let spec = weapons.spec
        let yaw = player.state.yaw
        let pitch = player.state.pitch
        let origin = player.state.position + Vec3(0, 1.52, 0)
        let spread = aiming ? spec.aimSpread : spec.hipSpread
        var hitSomeone = false
        for _ in 0..<spec.pellets {
            let yawJ = yaw + rng.range(-spread, spread)
            let pitchJ = pitch + rng.range(-spread, spread)
            let cp = fcos(pitchJ)
            let dir = Vec3(fsin(yawJ) * cp, fsin(pitchJ), fcos(yawJ) * cp)
            let end = origin + dir * spec.range
            // Buildings block the shot.
            var wallT: Float = 1
            for box in city.colliders {
                if let t = box.rayEntry(from: origin, to: end) { wallT = min(wallT, t) }
            }
            // Cars block the shot too: the ray tests each car body as an oriented box.
            var blockT = wallT
            var bestVehicle = -1
            let reach = spec.range + 4
            for (i, v) in vehicles.enumerated() {
                let dx = v.x - origin.x, dz = v.z - origin.z
                if abs(dx) > reach || abs(dz) > reach { continue }
                // A little taller than the roof (like the web hit volume), so a level shot at
                // chest height still clips a low car instead of flying over the bonnet.
                let box = OBB(x: v.x, z: v.z, w: v.spec.width, d: v.spec.length, yaw: v.heading, y0: v.y, height: v.spec.height + 0.3)
                if let t = box.rayEntry(from: origin, to: end), t < blockT {
                    blockT = t
                    bestVehicle = i
                }
            }
            let wallDist = blockT * spec.range
            // Nearest pedestrian along the ray (capsule: 0.36 m radius in XZ, 0.2...1.75 m high).
            var bestT: Float = 1
            var bestPed = -1
            for (i, ped) in peds.enumerated() where !ped.down {
                let dx = ped.x - origin.x, dz = ped.z - origin.z
                let along = dx * dir.x + dz * dir.z
                if along <= 0 || along > wallDist || along > spec.range { continue }
                let perpX = dx - dir.x * along, perpZ = dz - dir.z * along
                let perp = (perpX * perpX + perpZ * perpZ).squareRoot()
                if perp > 0.42 { continue }
                let y = origin.y + dir.y * along
                if y < 0.1 || y > 1.9 { continue }
                let t = along / spec.range
                if t < bestT { bestT = t; bestPed = i }
            }
            if bestPed >= 0 {
                let dmg = spec.pellets > 1 ? spec.damage * (alongFalloff(bestT)) : spec.damage
                peds[bestPed].health -= dmg
                hitSomeone = true
                if peds[bestPed].health <= 0 {
                    // Bullet knockdown: the body falls back along the shot with a small lift and tumble.
                    PedestrianSim.knockDown(&peds[bestPed], vx: dir.x * 3.2, vy: 2.2, vz: dir.z * 3.2,
                                            spinPitch: rng.range(-5, 5), spinRoll: rng.range(-4, 4))
                }
            } else if bestVehicle >= 0 {
                // The pellet stopped on a car body: damage the car (shotgun pellets do less each).
                let dmg = spec.damage * (spec.pellets > 1 ? 0.6 : 0.9)
                vehicles[bestVehicle].health = max(0, vehicles[bestVehicle].health - dmg)
            }
        }
        weapons.consumeShot()
        // Camera kick (recoil) opposite the aim.
        player.state.pitch = clamp(player.state.pitch + spec.recoil * (aiming ? 0.75 : 1.0), player.minPitch, player.maxPitch)
        player.state.yaw += rng.range(-0.004, 0.004) * (aiming ? 0.5 : 1)
        if hitSomeone { hitMarker = 1 }
        onShotFired?(hitSomeone)
    }

    private func alongFalloff(_ t: Float) -> Float { clamp(1.2 - t * 0.9, 0.35, 1.0) }

    /// Oriented footprint of a car in the XZ plane (length along its heading).
    private func vehicleBox(_ v: VehicleEntity) -> OBB {
        OBB(x: v.x, z: v.z, w: v.spec.width, d: v.spec.length, yaw: v.heading, y0: v.y, height: v.spec.height)
    }

    /// A moving car that reaches a pedestrian knocks them down and shoves them clear of the body.
    /// Pedestrians get up again after 9 s, the same rule as a bullet knockdown.
    private func checkVehiclePedHits() {
        for i in vehicles.indices {
            let v = vehicles[i]
            let speed = abs(v.speed)
            guard speed > 2.5, v.vx != 0 || v.vz != 0 else { continue }
            let s = v.spec
            let hw = s.width * 0.5 + 0.35
            let hl = s.length * 0.5 + 0.35
            let reach = hl + hw
            let fx = v.forwardX, fz = v.forwardZ, rx = v.rightX, rz = v.rightZ
            var hits = 0
            for pi in peds.indices {
                let ped = peds[pi]
                guard !ped.down else { continue }
                let dx = ped.x - v.x, dz = ped.z - v.z
                if abs(dx) > reach || abs(dz) > reach { continue }
                let lx = dx * rx + dz * rz
                let lz = dx * fx + dz * fz
                guard abs(lx) < hw, abs(lz) < hl else { continue }
                // Push the pedestrian out through the nearest edge of the footprint: nx / nz is the
                // shove direction used for both the position and the launch velocity.
                let penX = hw - abs(lx), penZ = hl - abs(lz)
                var nx: Float, nz: Float
                if penX < penZ {
                    let side: Float = lx >= 0 ? 1 : -1
                    nx = rx * side; nz = rz * side
                    peds[pi].x += nx * (penX + 0.25)
                    peds[pi].z += nz * (penX + 0.25)
                } else {
                    let side: Float = lz >= 0 ? 1 : -1
                    nx = fx * side; nz = fz * side
                    peds[pi].x += nx * (penZ + 0.25)
                    peds[pi].z += nz * (penZ + 0.25)
                }
                // Ragdoll launch: the body takes most of the car velocity plus a shove out of the
                // body, lifts off the road and tumbles away from the car.
                let shove = 1.4 + speed * 0.22
                let lift = clamp(1.6 + speed * 0.2, 1.6, 5.5)
                let sideSign: Float = lx >= 0 ? -1 : 1
                let frontSign: Float = lz >= 0 ? -1 : 1
                PedestrianSim.knockDown(&peds[pi], vx: v.vx * 0.9 + nx * shove, vy: lift, vz: v.vz * 0.9 + nz * shove,
                                        spinPitch: frontSign * min(10, 3 + speed * 0.45),
                                        spinRoll: sideSign * min(10, 2 + speed * 0.35))
                hits += 1
            }
            guard hits > 0 else { continue }
            // Each body costs some speed; the impact sets off the HUD flash and haptic.
            let loss: Float = min(0.16, 0.035 * Float(hits))
            vehicles[i].vx *= 1 - loss
            vehicles[i].vz *= 1 - loss
            vehicles[i].speed *= 1 - loss
            vehicles[i].impact = max(vehicles[i].impact, min(1, speed / 14))
            if drivingIndex == i { onVehicleImpact?(vehicles[i].impact) }
        }
    }

    private func updateDriving(index: Int, input: GameInput, dt: Float) {
        guard vehicles.indices.contains(index) else { mode = .onFoot; return }
        let v = vehicles[index]

        // Look around the car (orbit offset) and pitch. A rightward drag / right stick turns
        // the view right, which decreases the camera yaw.
        let lookScale = settings.lookSensitivity
        if input.look.x != 0 {
            orbitOffset -= input.look.x * settings.touchLookScale * lookScale
            orbitOffset = clamp(orbitOffset, -2.9, 2.9)
        }
        let dy = settings.invertY ? -input.look.y : input.look.y
        if dy != 0 {
            drivePitch = clamp(drivePitch - dy * settings.touchLookScale * lookScale, -0.32, 0.62)
        }
        if settings.autoRecenterCamera && abs(v.speed) > 4 && input.look.x == 0 {
            orbitOffset -= clamp(orbitOffset, -2.2, 2.2) * min(1, dt * 1.8)
        }

        // Controls: R2 throttle, L2 brake / reverse, left stick steer, R1 handbrake, L1 horn / siren.
        var c = VehicleControls()
        c.throttle = clamp(input.r2, 0, 1)
        c.brake = clamp(input.l2, 0, 1)
        c.steer = clamp(input.move.x * settings.steerSensitivity, -1, 1)
        c.handbrake = input.isHeld(.r1) || input.wasPressed(.cross)
        if input.wasPressed(.l1), v.spec.isEmergency {
            vehicles[index].sirenOn.toggle()
        }
        let beforeImpact = v.impact
        VehiclePhysics.step(&vehicles[index], controls: c, dt: dt, city: city, colliders: city.colliders)
        VehiclePhysics.resolveVehicleCollisions(&vehicles, playerIndex: index)
        let after = vehicles[index]
        if after.impact > beforeImpact + 0.05 {
            onVehicleImpact?(after.impact)
        }

        // Exit.
        if input.wasPressed(.triangle) {
            exitVehicle(index)
            return
        }
        if input.wasPressed(.r3) {
            orbitOffset = 0
            drivePitch = 0.16
        }
        camera = chaseCamera(for: vehicles[index])
    }

    /// Cars without a driver that still move (left at speed) keep rolling with the handbrake on
    /// until they stop, and can still knock pedestrians down on the way.
    private func coastFreeVehicles(dt: Float) {
        var anyMoving = false
        for i in vehicles.indices where drivingIndex != i {
            let v = vehicles[i]
            guard abs(v.vx) > 0.02 || abs(v.vz) > 0.02 || abs(v.speed) > 0.02 else { continue }
            var c = VehicleControls()
            c.handbrake = true
            VehiclePhysics.step(&vehicles[i], controls: c, dt: dt, city: city, colliders: city.colliders)
            anyMoving = true
        }
        if anyMoving {
            VehiclePhysics.resolveVehicleCollisions(&vehicles, playerIndex: nil)
        }
    }

    /// Vehicle footprints near a point, used as extra camera collision boxes.
    private func cameraObstacles(near p: Vec3, radius: Float) -> [OBB] {
        var boxes: [OBB] = []
        for v in vehicles {
            let reach = v.spec.length * 0.6 + radius
            if abs(v.x - p.x) > reach || abs(v.z - p.z) > reach { continue }
            boxes.append(vehicleBox(v))
        }
        return boxes
    }

    private func chaseCamera(for v: VehicleEntity) -> CameraState {
        let s = v.spec
        let target = Vec3(v.x, 1.25 + s.height * 0.35, v.z) + Vec3(v.forwardX, 0, v.forwardZ) * (s.length * 0.12)
        let yaw = v.heading + orbitOffset
        let cp = fcos(drivePitch), sp = fsin(drivePitch)
        let forward = Vec3(fsin(yaw) * cp, sp, fcos(yaw) * cp)
        let wanted = 6.4 + s.length * 0.42 + clamp(abs(v.speed) / s.topSpeed, 0, 1) * 1.4
        var blockedDist = wanted
        let desired = target - forward * wanted
        for box in city.colliders {
            if let t = box.rayEntry(from: target, to: desired) {
                let d = t * wanted
                if d < blockedDist { blockedDist = d }
            }
        }
        // Other cars also stop the camera from sliding through them.
        for (i, other) in vehicles.enumerated() where i != drivingIndex {
            let reach = other.spec.length * 0.5 + wanted + 1.0
            if abs(other.x - target.x) > reach || abs(other.z - target.z) > reach { continue }
            if let t = vehicleBox(other).rayEntry(from: target, to: desired) {
                let d = t * wanted
                if d < blockedDist { blockedDist = d }
            }
        }
        // Keep the camera outside the car body. When a wall is closer than the car's own rear,
        // the chase view is impossible: sit just behind the car and lift the camera above the
        // roof instead of dropping it inside the car body (which let the view clip through the
        // car and the wall).
        let minOutside = s.length * 0.5 + 0.8
        var eye: Vec3
        if blockedDist < wanted {
            let d = max(0.6, blockedDist - 0.3)
            eye = target - forward * d
            if d < minOutside {
                eye.y = max(eye.y, s.height + 1.0)
            }
        } else {
            eye = desired
        }
        eye.y = max(eye.y, 0.5)
        let speedFrac = clamp(abs(v.speed) / s.topSpeed, 0, 1)
        return CameraState(eye: eye, target: target, yaw: yaw, pitch: drivePitch, fovYDegrees: 64 + speedFrac * 12)
    }

    // MARK: - Vehicles

    public func findNearestVehicle(to p: Vec3, maxDistance: Float) -> Int? {
        var best: Int? = nil
        var bestD = maxDistance
        for (i, v) in vehicles.enumerated() {
            let s = v.spec
            let dx = v.x - p.x, dz = v.z - p.z
            let d = max(0.4, (dx * dx + dz * dz).squareRoot() - max(s.halfWidth, s.halfLength * 0.55))
            if d < bestD { bestD = d; best = i }
        }
        return best
    }

    public func enterVehicle(_ index: Int) {
        guard vehicles.indices.contains(index), isOnFoot else { return }
        vehicles[index].isPlayerDriven = true
        vehicles[index].sirenOn = vehicles[index].spec.isEmergency
        mode = .driving(index)
        nearestVehicle = nil
        orbitOffset = 0
        drivePitch = 0.16
        player.state.velocityX = 0
        player.state.velocityZ = 0
        onEnterExitVehicle?()
    }

    public func exitVehicle(_ index: Int) {
        guard vehicles.indices.contains(index) else { return }
        let v = vehicles[index]
        // Step out of the driver door, then push clear of walls and water.
        var pos = v.driverDoorPoint()
        var x = pos.x, z = pos.y
        if inHarborWater(x, z) || x < FixedCityConfig.minX + 8 || x > FixedCityConfig.maxX - 8 || z < FixedCityConfig.minZ + 8 || z > FixedCityConfig.maxZ - 8 {
            let rx = v.rightX, rz = v.rightZ
            let off = v.spec.width * 0.5 + 0.85
            x = v.x + rx * off
            z = v.z + rz * off
            pos = Vec2(x, z)
        }
        for _ in 0..<3 {
            for box in city.colliders where box.top > 0.3 {
                let res = box.pushCircle(x: x, z: z, radius: player.radius + 0.05)
                if res.hit { x = res.x; z = res.z }
            }
            // Step clear of any other car that is parked right beside the door.
            for (i, other) in vehicles.enumerated() where i != index {
                let res = vehicleBox(other).pushCircle(x: x, z: z, radius: player.radius + 0.05)
                if res.hit { x = res.x; z = res.z }
            }
        }
        vehicles[index].isPlayerDriven = false
        vehicles[index].sirenOn = false
        mode = .onFoot
        player.state.position = Vec3(x, 0, z)
        player.state.velocityX = 0
        player.state.velocityZ = 0
        player.state.velocityY = 0
        player.state.onGround = true
        player.state.yaw = v.heading
        player.state.pitch = 0.12
        player.state.dodgeTimer = 0
        player.state.aiming = false
        camera = player.camera(colliders: city.colliders + cameraObstacles(near: player.state.position, radius: 7), aiming: false)
        onEnterExitVehicle?()
    }

    // MARK: - Rendering snapshot

    public func playerPose() -> RigPose {
        var pose = RigPose()
        pose.phase = playerPhase
        pose.moveAmount = clamp(player.state.horizontalSpeed / player.sprintSpeed, 0, 1) * 0.95
        pose.aiming = player.state.aiming
        pose.aimPitch = player.state.pitch
        pose.recoil = weapons.recoil
        return pose
    }

    public func snapshot(cameraEye: Vec3) -> SessionSnapshot {
        var snap = SessionSnapshot()
        let cull2 = Float(300 * 300)

        // Vehicles near the camera (the driven one is always included).
        for (i, v) in vehicles.enumerated() {
            let driven = drivingIndex == i
            let dx = v.x - cameraEye.x, dz = v.z - cameraEye.z
            if !driven && dx * dx + dz * dz > cull2 { continue }
            let emergency = v.spec.isEmergency
            snap.vehicles.append(VehicleSnapshot(
                specIndex: v.specIndex, model: v.modelMatrix, paint: v.paint,
                brakeLights: v.braking, emergency: emergency,
                flash: emergency && v.sirenOn && fsin(time * 11) > 0,
                isPlayerDriven: driven
            ))
        }

        // Characters near the camera.
        let pedCull2 = Float(95 * 95)
        for ped in peds {
            let dx = ped.x - cameraEye.x, dz = ped.z - cameraEye.z
            if dx * dx + dz * dz > pedCull2 { continue }
            let body = characterBody(ped.bodyIndex)
            var pose = RigPose()
            pose.phase = ped.phase
            pose.moveAmount = ped.down ? 0 : clamp(0.35 + (ped.speed - 0.9) * 0.5, 0.3, 0.8)
            let root = Mat4.transform(Vec3(ped.x, ped.y, ped.z), yaw: ped.heading, pitch: ped.tumblePitch, roll: ped.tumbleRoll)
            pose.down = ped.down
            pose.ragdoll = ped.down ? ped.flail : 0
            snap.characters.append(CharacterSnapshot(bodyIndex: ped.bodyIndex, root: root, parts: CharacterAnimator.parts(body: body, pose: pose)))
        }
        if isOnFoot {
            // When the third-person camera is squeezed right up to the player's head (wall or
            // car behind), hide the player's own model so the view never shows the inside of
            // the character.
            let head = player.state.position + Vec3(0, player.cameraTargetHeight, 0)
            if distance(cameraEye, head) > 0.95 {
                let pose = playerPose()
                let root = player.modelMatrix
                let body = characterBodies[0]
                snap.characters.append(CharacterSnapshot(bodyIndex: 0, root: root, parts: CharacterAnimator.parts(body: body, pose: pose)))
                let wm = CharacterAnimator.weaponMatrix(body: body, pose: pose, root: root)
                snap.weapon = WeaponSnapshot(weaponIndex: weapons.index, model: wm, muzzleFlash: weapons.muzzleFlash)
            }
        }
        return snap
    }
}

private extension VehicleEntity {
    /// True when the car is standing still (HUD shows "P").
    var brakeLightsActive: Bool { abs(speed) < 0.4 && !isPlayerDriven }
}
