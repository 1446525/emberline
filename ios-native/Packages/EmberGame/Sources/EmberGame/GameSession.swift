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

        // Pedestrians.
        for i in peds.indices {
            PedestrianSim.step(&peds[i], dt: dt, loops: city.walkLoops)
        }
        // Player character animation phase.
        let spd = player.state.horizontalSpeed
        playerPhase += dt * (1.8 + spd * 1.45)
    }

    private func updateOnFoot(input: GameInput, dt: Float) {
        // Look.
        let aiming = input.l2 > 0.35
        let lookScale = settings.lookSensitivity * (aiming ? settings.aimSensitivity : 1)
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
        player.update(input: pi, dt: dt, colliders: city.colliders)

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

        // Camera and nearest vehicle prompt.
        camera = player.camera(colliders: city.colliders, aiming: aiming)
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
            let wallDist = wallT * spec.range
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
                    peds[bestPed].down = true
                    peds[bestPed].downTimer = 9
                }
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

    private func updateDriving(index: Int, input: GameInput, dt: Float) {
        guard vehicles.indices.contains(index) else { mode = .onFoot; return }
        let v = vehicles[index]

        // Look around the car (orbit offset) and pitch.
        let lookScale = settings.lookSensitivity
        if input.look.x != 0 {
            orbitOffset += input.look.x * settings.touchLookScale * lookScale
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

    private func chaseCamera(for v: VehicleEntity) -> CameraState {
        let s = v.spec
        let target = Vec3(v.x, 1.25 + s.height * 0.35, v.z) + Vec3(v.forwardX, 0, v.forwardZ) * (s.length * 0.12)
        let yaw = v.heading + orbitOffset
        let cp = fcos(drivePitch), sp = fsin(drivePitch)
        let forward = Vec3(fsin(yaw) * cp, sp, fcos(yaw) * cp)
        let wanted = 6.4 + s.length * 0.42 + clamp(abs(v.speed) / s.topSpeed, 0, 1) * 1.4
        var dist = wanted
        let desired = target - forward * wanted
        for box in city.colliders {
            if let t = box.rayEntry(from: target, to: desired) {
                let d = t * wanted
                if d < dist { dist = d }
            }
        }
        if dist < wanted { dist = max(2.2, dist - 0.3) }
        var eye = target - forward * dist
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
        camera = player.camera(colliders: city.colliders, aiming: false)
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
            pose.down = ped.down
            let root = Mat4.translation(Vec3(ped.x, 0, ped.z)) * Mat4.rotationY(ped.heading)
            snap.characters.append(CharacterSnapshot(bodyIndex: ped.bodyIndex, root: root, parts: CharacterAnimator.parts(body: body, pose: pose)))
        }
        if isOnFoot {
            let pose = playerPose()
            let root = player.modelMatrix
            let body = characterBodies[0]
            snap.characters.append(CharacterSnapshot(bodyIndex: 0, root: root, parts: CharacterAnimator.parts(body: body, pose: pose)))
            let wm = CharacterAnimator.weaponMatrix(body: body, pose: pose, root: root)
            snap.weapon = WeaponSnapshot(weaponIndex: weapons.index, model: wm, muzzleFlash: weapons.muzzleFlash)
        }
        return snap
    }
}

private extension VehicleEntity {
    /// True when the car is standing still (HUD shows "P").
    var brakeLightsActive: Bool { abs(speed) < 0.4 && !isPlayerDriven }
}
