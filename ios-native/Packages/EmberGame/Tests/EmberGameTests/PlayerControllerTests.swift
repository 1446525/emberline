import XCTest
import EmberCore
import EmberWorld
@testable import EmberGame

final class PlayerControllerTests: XCTestCase {
    private let step: Float = 1.0 / 60.0

    private func run(_ player: PlayerController, _ seconds: Float, move: SIMD2<Float> = .zero, sprint: Bool = false, aiming: Bool = false, colliders: [OBB] = [], jumpOnStep: Int? = nil, dodgeOnStep: Int? = nil) {
        let steps = Int((seconds / step).rounded())
        for i in 0..<steps {
            player.update(input: PlayerInput(move: move, jump: i == jumpOnStep, sprint: sprint, dodge: i == dodgeOnStep, aiming: aiming), dt: step, colliders: colliders)
        }
    }

    func testWalkForwardAtYawZero() {
        let p = PlayerController(position: Vec3(0, 0, 0), yaw: 0)
        run(p, 1.0, move: SIMD2(0, 1))
        XCTAssertEqual(p.state.position.x, 0, accuracy: 0.01)
        // Short acceleration ramp (about 0.1 s), then constant walk speed.
        XCTAssertEqual(p.state.position.z, p.walkSpeed * 0.95, accuracy: 0.15)
        XCTAssertEqual(p.state.horizontalSpeed, p.walkSpeed, accuracy: 0.01)
        XCTAssertEqual(p.state.position.y, 0)
    }

    func testDiagonalIsNormalisedAndSprintIsFaster() {
        let walk = PlayerController(position: Vec3(0, 0, 0), yaw: 0)
        run(walk, 1.0, move: SIMD2(1, 1))
        let travelled = length(Vec3(walk.state.position.x, 0, walk.state.position.z))
        XCTAssertEqual(travelled, walk.walkSpeed * 0.95, accuracy: 0.18)

        let runP = PlayerController(position: Vec3(0, 0, 0), yaw: 0)
        run(runP, 1.0, move: SIMD2(0, 1), sprint: true)
        XCTAssertGreaterThan(runP.state.position.z, walk.state.position.z + 1.5)
        XCTAssertEqual(runP.state.horizontalSpeed, runP.sprintSpeed, accuracy: 0.05)
    }

    func testAimingSlowsMovement() {
        let p = PlayerController(position: Vec3(0, 0, 0), yaw: 0)
        run(p, 1.0, move: SIMD2(0, 1), aiming: true)
        XCTAssertEqual(p.state.horizontalSpeed, p.aimSpeed, accuracy: 0.05)
        XCTAssertTrue(p.state.aiming)
    }

    func testStrafingFollowsYaw() {
        // Facing -Z (yaw = pi): strafing right moves toward +X.
        let p = PlayerController(position: Vec3(0, 0, 0), yaw: Float.pi)
        run(p, 1.0, move: SIMD2(1, 0))
        XCTAssertEqual(p.state.position.x, p.walkSpeed * 0.95, accuracy: 0.15)
        XCTAssertEqual(p.state.position.z, 0, accuracy: 0.05)
    }

    func testDeceleratesToAStop() {
        let p = PlayerController(position: Vec3(0, 0, 0), yaw: 0)
        run(p, 1.0, move: SIMD2(0, 1))
        run(p, 0.5)
        XCTAssertEqual(p.state.horizontalSpeed, 0, accuracy: 0.01)
    }

    func testDodgeRollBurstAndRecovery() {
        let p = PlayerController(position: Vec3(0, 0, 0), yaw: 0)
        p.update(input: PlayerInput(move: SIMD2(0, 1), dodge: true), dt: step, colliders: [])
        XCTAssertGreaterThan(p.state.horizontalSpeed, p.sprintSpeed)
        XCTAssertGreaterThan(p.state.dodgeTimer, 0)
        run(p, 0.5, move: SIMD2(0, 1))
        XCTAssertEqual(p.state.dodgeTimer, 0)
        XCTAssertEqual(p.state.horizontalSpeed, p.walkSpeed, accuracy: 0.1)
    }

    func testLookClampsPitch() {
        let p = PlayerController(position: Vec3(0, 0, 0), yaw: 0)
        // A rightward drag (positive dx) turns the camera right: yaw decreases.
        p.addLook(dx: 100, dy: 0)
        XCTAssertEqual(p.state.yaw, -100 * p.lookSensitivity, accuracy: 0.0001)
        // Dragging up (negative dy) looks up (pitch increases); dragging down looks down.
        p.addLook(dx: 0, dy: -100000)
        XCTAssertEqual(p.state.pitch, p.maxPitch)
        p.addLook(dx: 0, dy: 100000)
        XCTAssertEqual(p.state.pitch, p.minPitch)
        // A scale of 2 doubles the look speed (used for the sensitivity setting).
        let q = PlayerController(position: Vec3(0, 0, 0), yaw: 0)
        q.addLook(dx: 50, dy: 0, scale: 2)
        XCTAssertEqual(q.state.yaw, -2 * 50 * q.lookSensitivity, accuracy: 0.0001)
    }

    func testJumpAndLand() {
        let p = PlayerController(position: Vec3(0, 0, 0), yaw: 0)
        p.update(input: PlayerInput(jump: true), dt: step, colliders: [])
        XCTAssertFalse(p.state.onGround)
        run(p, 0.2)
        XCTAssertGreaterThan(p.state.position.y, 0.3)
        XCTAssertFalse(p.state.onGround)
        run(p, 1.2)
        XCTAssertTrue(p.state.onGround)
        XCTAssertEqual(p.state.position.y, 0)
        // A second jump while airborne does nothing: height only falls after take-off.
        let q = PlayerController(position: Vec3(0, 0, 0), yaw: 0)
        q.update(input: PlayerInput(jump: true), dt: step, colliders: [])
        run(q, 0.1)
        let midY = q.state.position.y
        q.update(input: PlayerInput(jump: true), dt: step, colliders: [])
        XCTAssertLessThan(q.state.position.y, midY + q.jumpSpeed * step)
    }

    func testBuildingCollisionBlocksAndSlides() {
        // A 4 x 4 building footprint from z = 4 to z = 8, x = -2 to 2.
        let wall = OBB(x: 0, z: 6, w: 4, d: 4, height: 10)
        let p = PlayerController(position: Vec3(0, 0, 0), yaw: 0)
        run(p, 2.0, move: SIMD2(0, 1), colliders: [wall])
        XCTAssertEqual(p.state.position.z, 4 - p.radius, accuracy: 0.02)
        XCTAssertEqual(p.state.position.x, 0, accuracy: 0.02)

        // Pushing diagonally slides along the wall face instead of stopping dead.
        // At yaw 0 the player faces +Z, so stick-right moves toward -X.
        run(p, 0.5, move: SIMD2(1, 1), colliders: [wall])
        XCTAssertEqual(p.state.position.z, 4 - p.radius, accuracy: 0.02)
        XCTAssertLessThan(p.state.position.x, -1.2)
        XCTAssertGreaterThan(p.state.position.x, -0.5 * p.walkSpeed / Float(2).squareRoot() - 0.05)
    }

    func testRotatedBuildingBlocksAtAnyAngle() {
        // Same footprint rotated 45 degrees: the player slides off the angled face.
        let wall = OBB(x: 0, z: 6, w: 4, d: 4, yaw: Float.pi / 4, height: 10)
        let p = PlayerController(position: Vec3(0, 0, 0), yaw: 0)
        run(p, 3.5, move: SIMD2(0, 1), colliders: [wall])
        // With the faster ground speed the slide is longer: step along the face for 1.2 s
        // more (a 45 degree face moves the player sideways as much as forward) so the
        // sideways slide is clearly past the wall's centre line.
        run(p, 1.2, move: SIMD2(0, 1), colliders: [wall])
        XCTAssertFalse(wall.contains(x: p.state.position.x, z: p.state.position.z, margin: p.radius - 0.02))
        XCTAssertLessThan(p.state.position.x, -0.5)
    }

    func testHarborWaterBlocksWalking() {
        // The bay starts at x = -150 (z 278...430). Walk west from the quay at x = -140.
        let p = PlayerController(position: Vec3(-140, 0, 300), yaw: -Float.pi / 2)
        run(p, 3.0, move: SIMD2(0, 1))
        XCTAssertGreaterThanOrEqual(p.state.position.x, -150.001)
        XCTAssertEqual(p.state.position.x, -150, accuracy: 0.05)
        XCTAssertFalse(inHarborWater(p.state.position.x, p.state.position.z))
    }

    func testCameraStaysInFrontOfWalls() {
        let wall = OBB(x: 0, z: -2.5, w: 10, d: 1, height: 10)
        let p = PlayerController(position: Vec3(0, 0, 0), yaw: 0)
        p.state.pitch = 0
        let cam = p.camera(colliders: [wall])
        XCTAssertGreaterThan(cam.eye.z, -2.0)
        XCTAssertLessThan(cam.eye.z, 0)
        XCTAssertGreaterThan(distance(cam.eye, cam.target), 1.2)
        // Without the wall the camera sits at the full distance behind the player.
        let open = p.camera(colliders: [])
        XCTAssertEqual(distance(open.eye, open.target), p.cameraDistance, accuracy: 0.01)
        // Aiming pulls the camera closer and narrows the field of view.
        let aim = p.camera(colliders: [], aiming: true)
        XCTAssertEqual(distance(aim.eye, aim.target), p.aimCameraDistance, accuracy: 0.01)
        XCTAssertEqual(aim.fovYDegrees, p.aimFovYDegrees)
        XCTAssertLessThan(aim.fovYDegrees, open.fovYDegrees)
    }

    func testModelMatrixMatchesPositionAndYaw() {
        let p = PlayerController(position: Vec3(3, 0, -4), yaw: Float.pi / 2)
        let origin = p.modelMatrix.transformPoint(Vec3(0, 0, 0))
        XCTAssertEqual(origin.x, 3, accuracy: 0.001)
        XCTAssertEqual(origin.z, -4, accuracy: 0.001)
        // The model's forward (+Z) now points along +X.
        let fwd = p.modelMatrix.transformDirection(Vec3(0, 0, 1))
        XCTAssertEqual(fwd.x, 1, accuracy: 0.001)
        XCTAssertEqual(fwd.z, 0, accuracy: 0.001)
    }

    func testVehicleBodyBlocksAndSlides() {
        // A parked saloon (1.86 m wide, 4.65 m long) facing +Z, centred at z = 6 on open ground.
        let car = OBB(x: 0, z: 6, w: 1.86, d: 4.65, height: 1.42)
        let rear: Float = 6 - 4.65 * 0.5
        let twoSeconds = Int((Float(2.0) / step).rounded())
        let p = PlayerController(position: Vec3(0, 0, 0), yaw: 0)
        for _ in 0..<twoSeconds {
            p.update(input: PlayerInput(move: SIMD2(0, 1)), dt: step, colliders: [], vehicles: [car])
        }
        // The player stops against the rear bumper, one body radius from it.
        XCTAssertEqual(p.state.position.z, rear - p.radius, accuracy: 0.03)
        XCTAssertEqual(p.state.position.x, 0, accuracy: 0.02)
        XCTAssertEqual(p.state.horizontalSpeed, 0, accuracy: 0.05)
        // Diagonal input slides along the bumper instead of sticking.
        for _ in 0..<Int((Float(0.5) / step).rounded()) {
            p.update(input: PlayerInput(move: SIMD2(1, 1)), dt: step, colliders: [], vehicles: [car])
        }
        XCTAssertEqual(p.state.position.z, rear - p.radius, accuracy: 0.03)
        XCTAssertLessThan(p.state.position.x, -0.6)
        // Without the car the same walk continues past that point.
        let q = PlayerController(position: Vec3(0, 0, 0), yaw: 0)
        for _ in 0..<twoSeconds {
            q.update(input: PlayerInput(move: SIMD2(0, 1)), dt: step, colliders: [])
        }
        XCTAssertGreaterThan(q.state.position.z, rear + 1.0)
    }

    func testSpawnFromFixedCityIsWalkable() {
        let city = FixedCity.build()
        let p = PlayerController(position: city.spawn, yaw: FixedCityConfig.spawn.heading)
        run(p, 1.5, move: SIMD2(0, 1), colliders: city.colliders)
        // Walking north from spawn (yaw = pi) moves to smaller z along the Marisol Avenue sidewalk.
        XCTAssertLessThan(p.state.position.z, city.spawn.z - 4.0)
        XCTAssertEqual(p.state.position.x, city.spawn.x, accuracy: 0.25)
    }
}
