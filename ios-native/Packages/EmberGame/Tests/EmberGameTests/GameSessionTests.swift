import XCTest
import EmberCore
import EmberWorld
@testable import EmberGame

final class GameSessionTests: XCTestCase {
    private let step: Float = 1.0 / 60.0

    private func stepInput(_ s: GameSession, _ input: GameInput, seconds: Float) {
        let n = Int((seconds / step).rounded())
        for i in 0..<n {
            var inp = input
            inp.pressed = i == 0 ? input.pressed : []
            s.update(input: inp, dt: step)
        }
    }

    func testVehicleCatalogueHas36DifferentVehicles() {
        let all = VehicleCatalog.all
        XCTAssertEqual(all.count, 36)
        XCTAssertEqual(all.count, VehicleCatalog.count)
        XCTAssertEqual(Set(all.map { $0.id }).count, 36)
        XCTAssertEqual(Set(all.map { $0.name }).count, 36)
        XCTAssertEqual(Set(all.map { $0.kind }).count, VehicleKind.allCases.count)
        XCTAssertGreaterThanOrEqual(Set(all.map { $0.kind }).count, 15)
        // Different specs: speed, mass, acceleration, grip and horsepower all vary widely.
        XCTAssertLessThan(all.map { $0.topSpeed }.min()!, 26)
        XCTAssertGreaterThan(all.map { $0.topSpeed }.max()!, 58)
        XCTAssertLessThan(all.map { $0.mass }.min()!, 300)
        XCTAssertGreaterThan(all.map { $0.mass }.max()!, 7000)
        XCTAssertLessThan(all.map { $0.accel }.min()!, 6)
        XCTAssertGreaterThan(all.map { $0.accel }.max()!, 16)
        XCTAssertGreaterThan(Set(all.map { $0.grip }).count, 10)
        XCTAssertGreaterThan(Set(all.map { $0.horsepower }).count, 20)
        // Every vehicle has at least one paint colour.
        for v in all { XCTAssertFalse(v.colors.isEmpty, v.id) }
        // Parking slots index the catalogue.
        let city = FixedCity.build()
        for slot in city.parking { XCTAssertTrue((0..<36).contains(slot.vehicle)) }
    }

    func testSixteenBodyModels() {
        XCTAssertEqual(characterBodies.count, 16)
        XCTAssertEqual(Set(characterBodies.map { $0.name }).count, 16)
        // Body models differ in height, build and proportions.
        XCTAssertLessThan(characterBodies.map { $0.height }.min()!, 1.62)
        XCTAssertGreaterThan(characterBodies.map { $0.height }.max()!, 1.84)
        XCTAssertLessThan(characterBodies.map { $0.bulk }.min()!, 0.95)
        XCTAssertGreaterThan(characterBodies.map { $0.bulk }.max()!, 1.25)
        XCTAssertGreaterThanOrEqual(Set(characterBodies.map { $0.hairStyle }).count, 6)
        XCTAssertGreaterThanOrEqual(Set(characterBodies.map { $0.legFraction }).count, 4)
        XCTAssertGreaterThanOrEqual(Set(characterBodies.map { $0.shoulders }).count, 10)
        XCTAssertEqual(characterBodies[0].name, "Rhea Calloway")
        // Rig parts: every body produces the full joint hierarchy, with the hands below the shoulders.
        for (i, body) in characterBodies.enumerated() {
            let parts = CharacterAnimator.parts(body: body, pose: RigPose())
            XCTAssertGreaterThanOrEqual(parts.count, 14, body.name)
            let head = parts.first { $0.part == .head && $0.layer == .skin }!
            let footL = parts.first { $0.part == .footL }!
            let headY = head.model.transformPoint(Vec3(0, 0, 0)).y
            let footY = footL.model.transformPoint(Vec3(0, 0, 0)).y
            XCTAssertEqual(headY - footY, body.height * 0.885, accuracy: 0.06, "body \(i)")
            XCTAssertTrue(parts.contains { $0.layer == .top })
            XCTAssertTrue(parts.contains { $0.layer == .pants })
            XCTAssertTrue(parts.contains { $0.layer == .shoes })
        }
        // Poses differ: walking swings the legs, aiming raises the right arm, down lies flat.
        let body = characterBodies[0]
        let idle = CharacterAnimator.parts(body: body, pose: RigPose())
        var walking = RigPose(); walking.phase = 1.2; walking.moveAmount = 1
        let walk = CharacterAnimator.parts(body: body, pose: walking)
        var aiming = RigPose(); aiming.aiming = true
        let aim = CharacterAnimator.parts(body: body, pose: aiming)
        let thighIdle = idle.first { $0.part == .thighL }!.model.transformPoint(Vec3(0, -0.4, 0))
        let thighWalk = walk.first { $0.part == .thighL }!.model.transformPoint(Vec3(0, -0.4, 0))
        XCTAssertGreaterThan(abs(thighWalk.z - thighIdle.z), 0.15)
        let armIdle = idle.first { $0.part == .forearmR && $0.layer == .top }!.model.transformPoint(Vec3(0, -0.25, 0))
        let armAim = aim.first { $0.part == .forearmR && $0.layer == .top }!.model.transformPoint(Vec3(0, -0.25, 0))
        XCTAssertGreaterThan(armAim.z, armIdle.z + 0.15)
        let weapon = CharacterAnimator.weaponMatrix(body: body, pose: aiming, root: Mat4.translation(Vec3(0, 0, 0)))
        XCTAssertGreaterThan(weapon.transformPoint(Vec3(0, 0, 0)).z, 0.2)
    }

    func testSessionSpawnsFleetAndCrowd() {
        let city = FixedCity.build()
        let s = GameSession(city: city)
        XCTAssertEqual(s.vehicles.count, city.parking.count)
        XCTAssertEqual(s.vehicles.count, 51)
        XCTAssertEqual(s.peds.count, 56)
        XCTAssertTrue(s.isOnFoot)
        XCTAssertEqual(s.player.state.position.x, city.spawn.x, accuracy: 0.01)
        // Pedestrians use the civilian bodies (1...15), walk fixed sidewalks and keep moving.
        XCTAssertTrue(s.peds.allSatisfy { (1..<16).contains($0.bodyIndex) })
        XCTAssertGreaterThanOrEqual(Set(s.peds.map { $0.bodyIndex }).count, 10)
        XCTAssertGreaterThanOrEqual(Set(s.peds.map { $0.loopIndex }).count, 10)
        let before = s.peds[0]
        var empty = GameInput()
        stepInput(s, empty, seconds: 1.0)
        let after = s.peds[0]
        XCTAssertGreaterThan(abs(after.x - before.x) + abs(after.z - before.z), 0.5)
        _ = empty
        // The snapshot contains the player rig and weapon, plus nearby pedestrians.
        let snap = s.snapshot(cameraEye: s.camera.eye)
        XCTAssertNotNil(snap.weapon)
        XCTAssertTrue(snap.characters.contains { $0.bodyIndex == 0 })
        XCTAssertGreaterThan(snap.characters.count, 1)
        XCTAssertGreaterThan(snap.vehicles.count, 0)
    }

    func testEnterDriveAndExitCar() {
        let city = FixedCity.build()
        let s = GameSession(city: city)
        // First update finds the parked car next to the spawn point.
        s.update(input: GameInput(), dt: step)
        guard let carIndex = s.nearestVehicle else { return XCTFail("no parked car near spawn") }
        XCTAssertLessThan(((s.vehicles[carIndex].x - s.player.state.position.x) * (s.vehicles[carIndex].x - s.player.state.position.x) + (s.vehicles[carIndex].z - s.player.state.position.z) * (s.vehicles[carIndex].z - s.player.state.position.z)).squareRoot(), 10)
        var enter = GameInput()
        enter.pressed = [.triangle]
        s.update(input: enter, dt: step)
        XCTAssertEqual(s.mode, .driving(carIndex))
        XCTAssertTrue(s.vehicles[carIndex].isPlayerDriven)

        // Move the car to the open middle of Marisol Avenue. The slot itself has a parked SUV
        // 9.5 m ahead, and cars are solid: driving straight from the slot would rear-end it.
        s.vehicles[carIndex].x = 0
        s.vehicles[carIndex].z = 20
        s.vehicles[carIndex].heading = 0
        s.vehicles[carIndex].vx = 0; s.vehicles[carIndex].vz = 0; s.vehicles[carIndex].speed = 0
        let startX = s.vehicles[carIndex].x, startZ = s.vehicles[carIndex].z
        let startHeading = s.vehicles[carIndex].heading

        // Throttle with R2: the car accelerates forward along its heading.
        var drive = GameInput()
        drive.r2 = 1
        stepInput(s, drive, seconds: 3.0)
        let v = s.vehicles[carIndex]
        XCTAssertGreaterThan(v.speed, 8)
        XCTAssertEqual(v.speedKmh, Int((v.speed * 3.6).rounded()))
        XCTAssertGreaterThan(v.speed, 0)
        XCTAssertGreaterThan((v.x - startX) * fsin(startHeading) + (v.z - startZ) * fcos(startHeading), 5)
        XCTAssertEqual(s.hud.speedKmh, v.speedKmh)
        XCTAssertFalse(s.hud.onFoot)
        XCTAssertEqual(s.hud.vehicleName, v.spec.name)
        // The chase camera sits behind the car and the player rig is not drawn while driving.
        let snap = s.snapshot(cameraEye: s.camera.eye)
        XCTAssertNil(snap.weapon)
        XCTAssertFalse(snap.characters.contains { $0.bodyIndex == 0 })
        XCTAssertTrue(snap.vehicles.contains { $0.isPlayerDriven })

        // Steering right turns the heading clockwise (heading decreases for a right turn).
        var steer = GameInput()
        steer.r2 = 1
        steer.move = SIMD2(1, 0)
        let h0 = s.vehicles[carIndex].heading
        stepInput(s, steer, seconds: 1.0)
        XCTAssertLessThan(s.vehicles[carIndex].heading, h0 - 0.05)

        // Brake to a stop, then exit with triangle.
        var brake = GameInput()
        brake.l2 = 1
        var slowest = Float.greatestFiniteMagnitude
        for i in 0..<180 {
            var b = brake
            if i == 0 { b.pressed = [] }
            s.update(input: b, dt: step)
            slowest = min(slowest, abs(s.vehicles[carIndex].speed))
        }
        // Braking brings the car to a full stop on the way to reversing.
        XCTAssertLessThan(slowest, 0.5)
        var exit = GameInput()
        exit.pressed = [.triangle]
        s.update(input: exit, dt: step)
        XCTAssertTrue(s.isOnFoot)
        XCTAssertFalse(s.vehicles[carIndex].isPlayerDriven)
        let pos = s.player.state.position
        for c in city.colliders { XCTAssertFalse(c.contains(x: pos.x, z: pos.z, margin: 0.3)) }
        XCTAssertFalse(inHarborWater(pos.x, pos.z))
    }

    func testVehicleHitsWallAndSlows() {
        let city = FixedCity.build()
        let wall = OBB(x: 0, z: 14, w: 12, d: 6, yaw: 0, height: 20)
        var car = VehicleEntity(id: 1, specIndex: 0, x: 0, z: 0, heading: 0)
        var c = VehicleControls()
        c.throttle = 1
        var maxImpact: Float = 0
        for _ in 0..<240 {
            VehiclePhysics.step(&car, controls: c, dt: step, city: city, colliders: [wall])
            maxImpact = max(maxImpact, car.impact)
        }
        // The car must stay on the near side of the wall (z <= 11 minus body radius).
        XCTAssertLessThan(car.z, 11.0 - 0.6)
        XCTAssertGreaterThan(car.health, 0)
        XCTAssertLessThan(car.health, 100)
        XCTAssertGreaterThan(maxImpact, 0.05)
        // Reverse with L2 moves it backwards.
        c = VehicleControls()
        c.brake = 1
        let zBefore = car.z
        for _ in 0..<120 { VehiclePhysics.step(&car, controls: c, dt: step, city: city, colliders: [wall]) }
        XCTAssertLessThan(car.speed, 0)
        XCTAssertLessThan(car.z, zBefore + 0.5)
    }

    func testVehicleSpecsChangePerformance() {
        let city = FixedCity.build()
        func topSpeedAfter(_ idx: Int, seconds: Float) -> Float {
            var car = VehicleEntity(id: 1, specIndex: idx, x: 0, z: 100, heading: 0) // on Marisol Ave, heading south
            car.x = 0
            var c = VehicleControls(); c.throttle = 1
            let n = Int((seconds / step).rounded())
            for _ in 0..<n { VehiclePhysics.step(&car, controls: c, dt: step, city: city, colliders: []) }
            return car.speed
        }
        let sportsIdx = VehicleCatalog.all.firstIndex { $0.id == "sports" }!
        let truckIdx = VehicleCatalog.all.firstIndex { $0.id == "truck" }!
        let sports = topSpeedAfter(sportsIdx, seconds: 3)
        let truck = topSpeedAfter(truckIdx, seconds: 3)
        XCTAssertGreaterThan(sports, truck * 1.8)
        // Off-road grip is lower than asphalt.
        XCTAssertLessThan(city.surfaceGrip(30, 100), city.surfaceGrip(0, 100))
    }

    func testWeaponsFireReloadSwitchAndHit() {
        let city = FixedCity.build()
        let s = GameSession(city: city)
        XCTAssertEqual(WeaponCatalog.all.count, 6)
        XCTAssertEqual(Set(WeaponCatalog.all.map { $0.kind }).count, 6)
        XCTAssertEqual(s.weapons.ammo[0], WeaponCatalog.all[0].magazine)

        // Semi-automatic: one press fires exactly one round.
        var fire = GameInput()
        fire.r2 = 1
        fire.pressed = [.r2]
        s.update(input: fire, dt: step)
        XCTAssertEqual(s.weapons.ammo[0], WeaponCatalog.all[0].magazine - 1)
        stepInput(s, fire, seconds: 1.0)
        XCTAssertEqual(s.weapons.ammo[0], WeaponCatalog.all[0].magazine - 1, "pistol is not automatic")

        // Reload refills the magazine after the reload time.
        var reload = GameInput()
        reload.pressed = [.square]
        s.update(input: reload, dt: step)
        XCTAssertTrue(s.weapons.isReloading)
        stepInput(s, GameInput(), seconds: 1.5)
        XCTAssertFalse(s.weapons.isReloading)
        XCTAssertEqual(s.weapons.ammo[0], WeaponCatalog.all[0].magazine)

        // R1 switches to the next weapon, D-pad left goes back.
        var sw = GameInput()
        sw.pressed = [.r1]
        s.update(input: sw, dt: step)
        XCTAssertEqual(s.weapons.index, 1)
        sw.pressed = [.dpadLeft]
        s.update(input: sw, dt: step)
        XCTAssertEqual(s.weapons.index, 0)
        XCTAssertEqual(s.hud.weaponName, WeaponCatalog.all[0].name)

        // Shoot a pedestrian placed straight ahead of the player.
        s.player.state.yaw = 0
        s.player.state.pitch = 0
        let origin = s.player.state.position
        s.peds[0].x = origin.x
        s.peds[0].z = origin.z + 6
        s.peds[0].speed = 0
        s.peds[0].down = false
        s.peds[0].health = 100
        s.weapons = WeaponRuntime()
        s.weapons.consumeShot()
        s.weapons.cooldown = 0
        for _ in 0..<5 {
            s.weapons.cooldown = 0
            var shot = GameInput()
            shot.r2 = 1
            shot.pressed = [.r2]
            s.update(input: shot, dt: step)
            // Keep the target in front after ped movement/camera recoil.
            s.player.state.pitch = 0
        }
        XCTAssertTrue(s.peds[0].down || s.peds[0].health < 100, "pistol shots should hit a pedestrian 6 m ahead")
        XCTAssertGreaterThan(s.hitMarker, 0)
    }

    func testPS5ButtonsDriveEveryAction() {
        let city = FixedCity.build()
        let s = GameSession(city: city)
        // ✕ jumps, ○ dodges, L1 sprints, L3 sprints.
        var jump = GameInput(); jump.pressed = [.cross]
        s.update(input: jump, dt: step)
        XCTAssertFalse(s.player.state.onGround)
        stepInput(s, GameInput(), seconds: 1.2)
        XCTAssertTrue(s.player.state.onGround)

        var dodge = GameInput(); dodge.pressed = [.circle]
        dodge.move = SIMD2(0, 1)
        s.update(input: dodge, dt: step)
        XCTAssertGreaterThan(s.player.state.dodgeTimer, 0)
        stepInput(s, GameInput(), seconds: 0.6)

        var sprint = GameInput(); sprint.move = SIMD2(0, 1); sprint.held = [.l1]
        let z0 = s.player.state.position.z
        stepInput(s, sprint, seconds: 0.6)
        XCTAssertEqual(s.player.state.horizontalSpeed, s.player.sprintSpeed, accuracy: 0.05)
        XCTAssertLessThan(s.player.state.position.z, z0 - 2.0)

        // L2 aims (slower, aiming flag on).
        var aim = GameInput(); aim.move = SIMD2(0, 1); aim.l2 = 1
        stepInput(s, aim, seconds: 0.5)
        XCTAssertTrue(s.player.state.aiming)
        XCTAssertEqual(s.player.state.horizontalSpeed, s.player.aimSpeed, accuracy: 0.05)
    }

    func testSensitivitySettings() {
        let city = FixedCity.build()
        func yawAfter(_ configure: (inout ControlSettings) -> Void, look: SIMD2<Float> = SIMD2(40, 0)) -> Float {
            let s = GameSession(city: city)
            configure(&s.settings)
            var inp = GameInput()
            inp.look = look
            s.update(input: inp, dt: step)
            // Return the turn relative to the spawn heading (the spawn faces north).
            return s.player.state.yaw - FixedCityConfig.spawn.heading
        }
        let base = yawAfter { _ in }
        let fast = yawAfter { $0.lookSensitivity = 2.0 }
        let slow = yawAfter { $0.lookSensitivity = 0.5 }
        XCTAssertLessThan(base, 0, "a rightward look must turn the camera right (yaw decreases)")
        XCTAssertEqual(fast, base * 2, accuracy: 0.0001)
        XCTAssertEqual(slow, base * 0.5, accuracy: 0.0001)

        // Aiming uses the separate aim sensitivity.
        func pitchAfter(_ configure: (inout ControlSettings) -> Void, aim: Bool) -> Float {
            let s = GameSession(city: city)
            s.player.state.pitch = 0
            configure(&s.settings)
            var inp = GameInput()
            inp.look = SIMD2(0, -40)
            inp.l2 = aim ? 1 : 0
            s.update(input: inp, dt: step)
            return s.player.state.pitch
        }
        let hipPitch = pitchAfter({ _ in }, aim: false)
        let aimPitch = pitchAfter({ $0.aimSensitivity = 0.5 }, aim: true)
        XCTAssertGreaterThan(hipPitch, 0, "an upward look (negative look.y) must look up (pitch increases)")
        XCTAssertEqual(aimPitch, hipPitch * 0.5, accuracy: 0.0001)
        let inverted = pitchAfter({ $0.invertY = true }, aim: false)
        XCTAssertEqual(inverted, -hipPitch, accuracy: 0.0001)

        // Driving: a rightward look turns the chase camera right (camera yaw decreases).
        func driveYawAfter(_ lookX: Float) -> Float {
            let s = GameSession(city: city)
            s.mode = .driving(0)
            s.vehicles[0].x = 0
            s.vehicles[0].z = 60
            s.vehicles[0].heading = 0
            var inp = GameInput()
            inp.look = SIMD2<Float>(lookX, 0)
            s.update(input: inp, dt: step)
            return s.camera.yaw - s.vehicles[0].heading
        }
        XCTAssertLessThan(driveYawAfter(40), -0.05, "rightward look must turn the driving camera right")
        XCTAssertGreaterThan(driveYawAfter(-40), 0.05)

        // The faster touch and stick defaults give a noticeable camera turn per swipe.
        var defaults = ControlSettings()
        XCTAssertGreaterThanOrEqual(defaults.touchLookScale, 0.0055)
        XCTAssertGreaterThanOrEqual(defaults.stickLookSpeed, 4.0)
        XCTAssertTrue(defaults.aiUpscale4K)
        XCTAssertFalse(defaults.frameGeneration)
        XCTAssertEqual(defaults.frameGenRate, 2)

        // Out-of-range values are clamped.
        var c = ControlSettings(); c.lookSensitivity = 99; c.aimSensitivity = 0; c.steerSensitivity = -3
        c.touchLookScale = 1; c.stickLookSpeed = 99; c.frameGenRate = 99
        let clamped = c.clamped()
        XCTAssertEqual(clamped.lookSensitivity, 3.0)
        XCTAssertEqual(clamped.aimSensitivity, 0.2)
        XCTAssertEqual(clamped.steerSensitivity, 0.4)
        XCTAssertEqual(clamped.touchLookScale, 0.02)
        XCTAssertEqual(clamped.stickLookSpeed, 8.0)
        XCTAssertEqual(clamped.frameGenRate, 4)
        c.frameGenRate = 0
        XCTAssertEqual(c.clamped().frameGenRate, 2)
        defaults.frameGeneration = true
        defaults.frameGenRate = 4
        defaults.aiUpscale4K = false
        // Settings (including the graphics/AI options) survive a JSON round trip.
        let data = try! JSONEncoder().encode(defaults)
        let decoded = try! JSONDecoder().decode(ControlSettings.self, from: data)
        XCTAssertEqual(decoded, defaults)
        let data2 = try! JSONEncoder().encode(clamped)
        let decoded2 = try! JSONDecoder().decode(ControlSettings.self, from: data2)
        XCTAssertEqual(decoded2, clamped)
    }

    func testSteerSensitivityWhenDriving() {
        let city = FixedCity.build()
        func headingDelta(_ steerSensitivity: Float) -> Float {
            let s = GameSession(city: city)
            s.settings.steerSensitivity = steerSensitivity
            s.mode = .driving(0)
            s.vehicles[0].x = 0
            s.vehicles[0].z = 60
            s.vehicles[0].heading = 0
            var inp = GameInput()
            inp.move = SIMD2(0.5, 0)
            inp.r2 = 1
            for _ in 0..<60 { s.update(input: inp, dt: step) }
            return s.vehicles[0].heading
        }
        let normal = headingDelta(1.0)
        let high = headingDelta(1.6)
        XCTAssertLessThan(normal, -0.02)
        XCTAssertLessThan(high, normal * 1.4)
        XCTAssertEqual(high, normal * 1.6, accuracy: 0.02)
    }

    func testPlayerCannotWalkThroughAParkedCar() {
        let city = FixedCity.build()
        let s = GameSession(city: city)
        // Car 0 sits in the middle of Marisol Avenue (x = 0); Rhea starts just behind its rear bumper.
        let spec = s.vehicles[0].spec
        s.vehicles[0].x = 0
        s.vehicles[0].z = 60
        s.vehicles[0].heading = 0
        s.vehicles[0].vx = 0; s.vehicles[0].vz = 0; s.vehicles[0].speed = 0
        let rear: Float = 60 - spec.length * 0.5
        s.player.state.position = Vec3(0, 0, rear - 1.6)
        s.player.state.yaw = 0
        var walk = GameInput()
        walk.move = SIMD2(0, 1)
        stepInput(s, walk, seconds: 2.0)
        let pos = s.player.state.position
        XCTAssertEqual(pos.z, rear - s.player.radius, accuracy: 0.05)
        XCTAssertEqual(pos.x, 0, accuracy: 0.05)
        XCTAssertEqual(s.player.state.horizontalSpeed, 0, accuracy: 0.1)
    }

    func testMovingCarKnocksPedestrianDown() {
        // A short custom walk loop on Marisol Avenue puts a pedestrian in the car's path.
        var city = FixedCity.build()
        city.walkLoops[0] = WalkLoop(points: [Vec2(0, 74), Vec2(0, 76)])
        let s = GameSession(city: city)
        // Pedestrians 0, 14, 28 and 42 share loop 0. Hold them still: #0 at (0, 74), the rest at (0, 76).
        for i in s.peds.indices where s.peds[i].loopIndex == 0 {
            s.peds[i].speed = 0
            s.peds[i].distance = i == 0 ? 0 : 2
        }
        let spec = s.vehicles[0].spec
        s.vehicles[0].x = 0
        s.vehicles[0].z = 66
        s.vehicles[0].heading = 0
        s.vehicles[0].vx = 0; s.vehicles[0].vz = 0; s.vehicles[0].speed = 0
        s.player.state.position = Vec3(0, 0, 66)
        s.enterVehicle(0)
        XCTAssertEqual(s.mode, .driving(0))
        var drive = GameInput()
        drive.r2 = 1
        var knockedAt = -1
        for i in 0..<180 {
            s.update(input: drive, dt: step)
            if s.peds[0].down { knockedAt = i; break }
        }
        XCTAssertGreaterThanOrEqual(knockedAt, 0, "driving into a pedestrian should knock them down")
        XCTAssertEqual(s.peds[0].health, 0)
        XCTAssertGreaterThan(s.peds[0].downTimer, 6.0)
        // The pedestrian was shoved out of the car footprint (width or length plus the 0.35 m margin).
        let v = s.vehicles[0]
        let dx = s.peds[0].x - v.x, dz = s.peds[0].z - v.z
        let lx = dx * v.rightX + dz * v.rightZ
        let lz = dx * v.forwardX + dz * v.forwardZ
        let outside = abs(lx) >= spec.width * 0.5 + 0.35 - 0.02 || abs(lz) >= spec.length * 0.5 + 0.35 - 0.02
        XCTAssertTrue(outside, "pedestrian should be pushed out of the car body")
        // The car keeps rolling after the hit, slowed by the body.
        XCTAssertGreaterThan(v.speed, 2.5)
    }

    func testVehicleCollisionFollowsCarFootprints() {
        // Two saloons parked side by side with 2.4 m between centres touch nothing: no false push.
        var side = [VehicleEntity(id: 1, specIndex: 0, x: 0, z: 0, heading: 0),
                    VehicleEntity(id: 2, specIndex: 0, x: 2.4, z: 0, heading: 0)]
        VehiclePhysics.resolveVehicleCollisions(&side, playerIndex: 0)
        XCTAssertEqual(side[0].x, 0, accuracy: 0.001)
        XCTAssertEqual(side[0].z, 0, accuracy: 0.001)
        XCTAssertEqual(side[1].x, 2.4, accuracy: 0.001)
        XCTAssertEqual(side[1].z, 0, accuracy: 0.001)
        // A driven saloon rear-ends a parked saloon 4 m ahead: both separate, the driven car bounces
        // back and both take damage, while the parked car stays at rest.
        var pair = [VehicleEntity(id: 1, specIndex: 0, x: 0, z: 0, heading: 0),
                    VehicleEntity(id: 2, specIndex: 0, x: 0, z: 4.0, heading: 0)]
        pair[0].vx = 0; pair[0].vz = 6; pair[0].speed = 6
        VehiclePhysics.resolveVehicleCollisions(&pair, playerIndex: 0)
        XCTAssertGreaterThan(pair[1].z - pair[0].z, 4.4)
        XCTAssertGreaterThan(pair[1].z, 4.0)
        XCTAssertLessThan(pair[0].z, 0)
        XCTAssertLessThan(pair[0].vz, 6)
        XCTAssertGreaterThan(pair[0].vz, 0)
        XCTAssertEqual(pair[0].speed, pair[0].vz, accuracy: 0.001)
        XCTAssertEqual(pair[1].vz, 0)
        XCTAssertEqual(pair[1].speed, 0)
        XCTAssertLessThan(pair[0].health, 100)
        XCTAssertLessThan(pair[1].health, 100)
    }

    func testBulletsStopAtCarsAndDamageThem() {
        let city = FixedCity.build()
        let s = GameSession(city: city)
        // Rhea on Marisol Avenue shoots straight ahead at a saloon 10 m away.
        s.player.state.position = Vec3(0, 0, 60)
        s.player.state.yaw = 0
        s.player.state.pitch = 0
        s.vehicles[0].x = 0
        s.vehicles[0].z = 70
        s.vehicles[0].heading = 0
        s.vehicles[0].health = 100
        s.weapons.cooldown = 0
        var shot = GameInput()
        shot.r2 = 1
        shot.pressed = [.r2]
        s.update(input: shot, dt: step)
        XCTAssertEqual(s.vehicles[0].health, 100 - 26 * 0.9, accuracy: 0.01)
        XCTAssertEqual(s.hitMarker, 0, accuracy: 0.0001, "a car is not a pedestrian hit")
    }

    func testVehicleBodyTiltsWithAccelerationBrakingAndCornering() {
        let city = FixedCity.build()
        // Open road, no colliders: Marisol Avenue at x = 0, heading south.
        var car = VehicleEntity(id: 1, specIndex: 0, x: 0, z: 60, heading: 0)
        var c = VehicleControls()
        c.throttle = 1
        var minPitch: Float = 0, maxPitch: Float = 0
        for _ in 0..<60 {
            VehiclePhysics.step(&car, controls: c, dt: step, city: city, colliders: [])
            minPitch = min(minPitch, car.pitch)
        }
        // Accelerating lifts the nose (negative pitch).
        XCTAssertLessThan(minPitch, -0.02)
        XCTAssertGreaterThan(car.speed, 5)
        // Braking dips the nose (positive pitch).
        c = VehicleControls()
        c.brake = 1
        for _ in 0..<18 {
            VehiclePhysics.step(&car, controls: c, dt: step, city: city, colliders: [])
            maxPitch = max(maxPitch, car.pitch)
        }
        XCTAssertGreaterThan(maxPitch, 0.02)
        // A hard right turn at speed leans the body outward (negative roll, right side up).
        c = VehicleControls()
        c.throttle = 1
        for _ in 0..<90 { VehiclePhysics.step(&car, controls: c, dt: step, city: city, colliders: []) }
        XCTAssertGreaterThan(car.speed, 9)
        c.steer = 1
        var minRoll: Float = 0
        for _ in 0..<36 {
            VehiclePhysics.step(&car, controls: c, dt: step, city: city, colliders: [])
            minRoll = min(minRoll, car.roll)
        }
        XCTAssertLessThan(minRoll, -0.015, "cornering should roll the body outward")
        XCTAssertLessThan(car.heading, -0.05, "steering right turns the car clockwise")
        // Let go: the springs settle the body back to level.
        for _ in 0..<240 { VehiclePhysics.step(&car, controls: VehicleControls(), dt: step, city: city, colliders: []) }
        XCTAssertEqual(car.roll, 0, accuracy: 0.01)
        XCTAssertEqual(car.pitch, 0, accuracy: 0.02)
        // The tilt is part of the model matrix the renderer draws (positive pitch = nose down).
        var m = VehicleEntity(id: 2, specIndex: 0, x: 0, z: 0, heading: 0)
        m.pitch = 0.2
        XCTAssertLessThan(m.modelMatrix.transformPoint(Vec3(0, 0, 1)).y, -0.15)
        m.pitch = 0
        m.roll = 0.2
        XCTAssertGreaterThan(m.modelMatrix.transformPoint(Vec3(1, 0, 0)).y, 0.15)
    }

    func testRagdollFliesBouncesAndSettles() {
        let loops = FixedCity.build().walkLoops
        var ped = Pedestrian(bodyIndex: 2, loopIndex: 0, distance: 0, direction: 1, speed: 1.2, x: 0, z: 0, heading: 0)
        PedestrianSim.knockDown(&ped, vx: 5, vy: 4, vz: 0, spinPitch: 6, spinRoll: -3)
        XCTAssertTrue(ped.down)
        XCTAssertEqual(ped.health, 0)
        XCTAssertEqual(ped.downTimer, 9)
        XCTAssertGreaterThan(ped.flail, 0.99)
        var peakY: Float = 0
        var bounced = false
        var lastVy = ped.vy
        for _ in 0..<30 {
            PedestrianSim.step(&ped, dt: step, loops: loops)
            peakY = max(peakY, ped.y)
            if lastVy < -0.5 && ped.vy > 0.2 { bounced = true }
            lastVy = ped.vy
            XCTAssertGreaterThanOrEqual(ped.y, 0)
        }
        XCTAssertGreaterThan(peakY, 0.25, "the body lifts off the pavement")
        XCTAssertTrue(bounced, "the body bounces once on the pavement")
        XCTAssertTrue(ped.down)
        // After 3 s the body rests on the ground, well clear of the start point, limbs slack.
        for _ in 0..<180 { PedestrianSim.step(&ped, dt: step, loops: loops) }
        XCTAssertEqual(ped.y, 0)
        XCTAssertEqual(ped.vx, 0)
        XCTAssertEqual(ped.vz, 0)
        XCTAssertEqual(ped.tumblePitch, 0, accuracy: 0.02)
        XCTAssertEqual(ped.tumbleRoll, 0, accuracy: 0.02)
        XCTAssertLessThan(ped.flail, 0.05)
        XCTAssertGreaterThan(ped.x, 1.5)
        XCTAssertTrue(ped.down, "the body lies still until the timer runs out")
        // The timer runs out: the body gets up with full health and no leftover motion.
        ped.downTimer = 0.05
        PedestrianSim.step(&ped, dt: 0.1, loops: loops)
        XCTAssertFalse(ped.down)
        XCTAssertEqual(ped.health, 100)
        XCTAssertEqual(ped.y, 0)
        XCTAssertEqual(ped.vx, 0)
        XCTAssertEqual(ped.flail, 0)
    }

    func testRagdollStopsAtBuildingsAndWater() {
        let loops = FixedCity.build().walkLoops
        // A body thrown at a wall bounces off it and never enters the wall.
        let wall = OBB(x: 4, z: 0, w: 1, d: 6, yaw: 0, height: 4)
        var ped = Pedestrian(bodyIndex: 5, loopIndex: 0, distance: 0, direction: 1, speed: 1.2, x: 0, z: 0, heading: 0)
        PedestrianSim.knockDown(&ped, vx: 12, vy: 2, vz: 0)
        var maxX: Float = -100
        for _ in 0..<180 {
            PedestrianSim.step(&ped, dt: step, loops: loops, colliders: [wall])
            maxX = max(maxX, ped.x)
            XCTAssertFalse(wall.contains(x: ped.x, z: ped.z, margin: 0.3), "the body must stay out of the wall")
        }
        XCTAssertLessThanOrEqual(maxX, 3.5 - PedestrianSim.ragdollRadius + 0.02)
        XCTAssertGreaterThan(maxX, 3.0, "the body reaches the wall before it bounces")
        XCTAssertLessThan(ped.x, 3.2, "the bounce carries the body back from the wall")
        XCTAssertEqual(ped.vx, 0)
        XCTAssertTrue(ped.down)
        // A body thrown toward the bay stops at the quay edge and never falls into the water.
        var wet = Pedestrian(bodyIndex: 6, loopIndex: 0, distance: 0, direction: 1, speed: 1.2, x: -145, z: 300, heading: 0)
        PedestrianSim.knockDown(&wet, vx: -30, vy: 2, vz: 0)
        var minX: Float = 0
        for _ in 0..<240 {
            PedestrianSim.step(&wet, dt: step, loops: loops)
            minX = min(minX, wet.x)
            XCTAssertFalse(inHarborWater(wet.x, wet.z), "a body never enters the bay")
        }
        XCTAssertGreaterThanOrEqual(wet.x, FixedCityConfig.waterMaxX - 0.001)
        XCTAssertLessThan(minX, -148, "the body slides to the quay edge")
        XCTAssertEqual(wet.vx, 0)
        XCTAssertEqual(wet.y, 0)
    }

    func testCarHitLaunchesPedestrianRagdoll() {
        var city = FixedCity.build()
        city.walkLoops[0] = WalkLoop(points: [Vec2(0, 74), Vec2(0, 76)])
        let s = GameSession(city: city)
        for i in s.peds.indices where s.peds[i].loopIndex == 0 {
            s.peds[i].speed = 0
            s.peds[i].distance = i == 0 ? 0 : 2
        }
        s.vehicles[0].x = 0
        s.vehicles[0].z = 66
        s.vehicles[0].heading = 0
        s.vehicles[0].vx = 0; s.vehicles[0].vz = 0; s.vehicles[0].speed = 0
        s.player.state.position = Vec3(0, 0, 66)
        s.enterVehicle(0)
        var drive = GameInput()
        drive.r2 = 1
        var hitFrame = -1
        for i in 0..<180 {
            s.update(input: drive, dt: step)
            if s.peds[0].down { hitFrame = i; break }
        }
        XCTAssertGreaterThanOrEqual(hitFrame, 0, "the car should knock the pedestrian down")
        let p = s.peds[0]
        // The body is launched forward, faster than the car, lifted off the road and tumbling.
        XCTAssertGreaterThan(p.vz, 3.0)
        XCTAssertGreaterThan(p.vy, 0.5)
        XCTAssertGreaterThan(abs(p.spinPitch) + abs(p.spinRoll), 1.0)
        XCTAssertGreaterThan(p.flail, 0.5)
        let zAtHit = p.z
        // A few frames later the body is in the air, well above the pavement.
        var peakY: Float = 0
        for _ in 0..<24 {
            s.update(input: drive, dt: step)
            peakY = max(peakY, s.peds[0].y)
        }
        XCTAssertGreaterThan(peakY, 0.2)
        // It lands, slides to rest and lies on the ground, pushed clear of the car.
        for _ in 0..<180 { s.update(input: GameInput(), dt: step) }
        let rest = s.peds[0]
        XCTAssertEqual(rest.y, 0, accuracy: 0.001)
        XCTAssertEqual(rest.vx, 0, accuracy: 0.001)
        XCTAssertEqual(rest.vz, 0, accuracy: 0.001)
        XCTAssertEqual(rest.tumblePitch, 0, accuracy: 0.02)
        XCTAssertEqual(rest.tumbleRoll, 0, accuracy: 0.02)
        XCTAssertTrue(rest.down)
        XCTAssertGreaterThan(rest.z, zAtHit + 1.0)
    }

    func testBulletKnockdownStartsRagdoll() {
        let city = FixedCity.build()
        let s = GameSession(city: city)
        s.player.state.yaw = 0
        s.player.state.pitch = 0
        let origin = s.player.state.position
        s.peds[0].x = origin.x
        s.peds[0].z = origin.z + 6
        s.peds[0].speed = 0
        s.peds[0].down = false
        s.peds[0].health = 1
        let z0 = s.peds[0].z
        var shot = GameInput()
        shot.r2 = 1
        shot.pressed = [.r2]
        s.update(input: shot, dt: step)
        let p = s.peds[0]
        XCTAssertTrue(p.down, "one pistol round should knock the pedestrian down")
        XCTAssertEqual(p.health, 0)
        // The body falls back along the shot, with a lift off the ground.
        XCTAssertGreaterThan(p.vz, 2.5)
        XCTAssertGreaterThan(p.vy, 1.0)
        XCTAssertGreaterThan(p.y, 0)
        XCTAssertGreaterThan(p.flail, 0.4)
        // The body lands behind its old spot and lies still there.
        for _ in 0..<120 { s.update(input: GameInput(), dt: step) }
        let rest = s.peds[0]
        XCTAssertEqual(rest.y, 0, accuracy: 0.001)
        XCTAssertEqual(rest.vz, 0, accuracy: 0.001)
        XCTAssertTrue(rest.down)
        XCTAssertGreaterThan(rest.z, z0 + 0.4)
        XCTAssertLessThan(rest.z, z0 + 3.0)
    }

    func testExitedMovingCarCoastsToAStop() {
        let city = FixedCity.build()
        let s = GameSession(city: city)
        s.vehicles[0].x = 0
        s.vehicles[0].z = 100
        s.vehicles[0].heading = 0
        s.vehicles[0].vx = 0; s.vehicles[0].vz = 0; s.vehicles[0].speed = 0
        s.player.state.position = Vec3(0, 0, 100)
        s.enterVehicle(0)
        var drive = GameInput()
        drive.r2 = 1
        for _ in 0..<90 { s.update(input: drive, dt: step) }
        let movingZ = s.vehicles[0].z
        XCTAssertGreaterThan(s.vehicles[0].speed, 5)
        var exit = GameInput()
        exit.pressed = [.triangle]
        s.update(input: exit, dt: step)
        XCTAssertTrue(s.isOnFoot)
        XCTAssertGreaterThan(s.vehicles[0].speed, 3, "the car keeps its speed when Rhea steps out")
        // The empty car coasts on with the handbrake on and stops by itself.
        for _ in 0..<360 { s.update(input: GameInput(), dt: step) }
        let v = s.vehicles[0]
        XCTAssertEqual(v.speed, 0, accuracy: 0.05)
        XCTAssertEqual(v.vx, 0, accuracy: 0.05)
        XCTAssertEqual(v.vz, 0, accuracy: 0.05)
        XCTAssertGreaterThan(v.z, movingZ + 1.0, "the car rolls on after the driver steps out")
        XCTAssertLessThan(v.z, movingZ + 40)
    }

    func testPedestrianDownAndRespawn() {
        var ped = Pedestrian(bodyIndex: 3, loopIndex: 0, distance: 0, direction: 1, speed: 1.2, x: 0, z: 0, heading: 0)
        let loops = FixedCity.build().walkLoops
        ped.down = true
        ped.downTimer = 0.5
        PedestrianSim.step(&ped, dt: 0.4, loops: loops)
        XCTAssertTrue(ped.down)
        PedestrianSim.step(&ped, dt: 0.2, loops: loops)
        XCTAssertFalse(ped.down)
        XCTAssertEqual(ped.health, 100)
        // Walking a full loop comes back to the start.
        let loop = loops[0]
        let total = PedestrianSim.loopLength(loop)
        let a = PedestrianSim.point(on: loop, distance: 5)
        let b = PedestrianSim.point(on: loop, distance: 5 + total)
        XCTAssertEqual(a.x, b.x, accuracy: 0.01)
        XCTAssertEqual(a.z, b.z, accuracy: 0.01)
    }
}
