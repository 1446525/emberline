import XCTest
import EmberCore
import EmberWorld
@testable import EmberGame

final class PlayerControllerTests: XCTestCase {
    private let step: Float = 1.0 / 60.0

    private func run(_ player: PlayerController, _ seconds: Float, move: SIMD2<Float> = .zero, sprint: Bool = false, colliders: [AABB] = [], jumpOnStep: Int? = nil) {
        let steps = Int((seconds / step).rounded())
        for i in 0..<steps {
            player.update(input: PlayerInput(move: move, jump: i == jumpOnStep, sprint: sprint), dt: step, colliders: colliders)
        }
    }

    func testWalkForwardAtYawZero() {
        let p = PlayerController(position: Vec3(0, 0, 0), yaw: 0)
        run(p, 1.0, move: SIMD2(0, 1))
        XCTAssertEqual(p.state.position.x, 0, accuracy: 0.01)
        XCTAssertEqual(p.state.position.z, p.walkSpeed, accuracy: 0.05)
        XCTAssertEqual(p.state.horizontalSpeed, p.walkSpeed, accuracy: 0.01)
        XCTAssertEqual(p.state.position.y, 0)
    }

    func testDiagonalIsNormalisedAndSprintIsFaster() {
        let walk = PlayerController(position: Vec3(0, 0, 0), yaw: 0)
        run(walk, 1.0, move: SIMD2(1, 1))
        let travelled = length(Vec3(walk.state.position.x, 0, walk.state.position.z))
        XCTAssertEqual(travelled, walk.walkSpeed, accuracy: 0.08)

        let runP = PlayerController(position: Vec3(0, 0, 0), yaw: 0)
        run(runP, 1.0, move: SIMD2(0, 1), sprint: true)
        XCTAssertEqual(runP.state.position.z, runP.sprintSpeed, accuracy: 0.08)
        XCTAssertGreaterThan(runP.state.position.z, walk.state.position.z)
    }

    func testStrafingFollowsYaw() {
        // Facing -Z (yaw = pi): strafing right moves toward +X.
        let p = PlayerController(position: Vec3(0, 0, 0), yaw: Float.pi)
        run(p, 1.0, move: SIMD2(1, 0))
        XCTAssertEqual(p.state.position.x, p.walkSpeed, accuracy: 0.05)
        XCTAssertEqual(p.state.position.z, 0, accuracy: 0.05)
    }

    func testLookClampsPitch() {
        let p = PlayerController(position: Vec3(0, 0, 0), yaw: 0)
        p.addLook(dx: 100, dy: 0)
        XCTAssertEqual(p.state.yaw, 100 * p.lookSensitivity, accuracy: 0.0001)
        p.addLook(dx: 0, dy: -100000)
        XCTAssertEqual(p.state.pitch, p.maxPitch)
        p.addLook(dx: 0, dy: 100000)
        XCTAssertEqual(p.state.pitch, p.minPitch)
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
        let wall = AABB(x: 0, z: 6, w: 4, d: 4, h: 10)
        let p = PlayerController(position: Vec3(0, 0, 0), yaw: 0)
        run(p, 2.0, move: SIMD2(0, 1), colliders: [wall])
        XCTAssertEqual(p.state.position.z, 4 - p.radius, accuracy: 0.02)
        XCTAssertEqual(p.state.position.x, 0, accuracy: 0.02)

        // Pushing diagonally slides along the wall face instead of stopping dead.
        // At yaw 0 the player faces +Z, so stick-right moves toward -X.
        run(p, 0.5, move: SIMD2(1, 1), colliders: [wall])
        XCTAssertEqual(p.state.position.z, 4 - p.radius, accuracy: 0.02)
        XCTAssertLessThan(p.state.position.x, -1.0)
        XCTAssertEqual(p.state.position.x, -0.5 * p.walkSpeed / Float(2).squareRoot(), accuracy: 0.05)
    }

    func testHarborWaterBlocksWalking() {
        // (-1360, 3600) is on the avenue just east of the bay; west of x = -1372 is water.
        let p = PlayerController(position: Vec3(-1360, 0, 3600), yaw: -Float.pi / 2)
        run(p, 5.0, move: SIMD2(0, 1))
        XCTAssertGreaterThanOrEqual(p.state.position.x, -1372.001)
        XCTAssertLessThan(p.state.position.x, -1371.0)
        XCTAssertEqual(p.state.position.x, -1372, accuracy: 0.1)
    }

    func testCameraStaysInFrontOfWalls() {
        let wall = AABB(x: 0, z: -2.5, w: 10, d: 1, h: 10)
        let p = PlayerController(position: Vec3(0, 0, 0), yaw: 0)
        p.state.pitch = 0
        let cam = p.camera(colliders: [wall])
        XCTAssertGreaterThan(cam.eye.z, -2.0)
        XCTAssertLessThan(cam.eye.z, 0)
        XCTAssertGreaterThan(distance(cam.eye, cam.target), 1.2)
        // Without the wall the camera sits at the full distance behind the player.
        let open = p.camera(colliders: [])
        XCTAssertEqual(distance(open.eye, open.target), p.cameraDistance, accuracy: 0.01)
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

    func testSpawnFromGeneratedCityIsWalkable() {
        let city = CityGenerator.generate()
        let p = PlayerController(position: city.spawn, yaw: GameConfig.spawn.heading)
        run(p, 0.5, move: SIMD2(0, 1), colliders: city.colliders)
        // Walking north from spawn (yaw = pi) moves to smaller z along 12th Street.
        XCTAssertLessThan(p.state.position.z, city.spawn.z - 1.5)
        XCTAssertEqual(p.state.position.x, city.spawn.x, accuracy: 0.2)
    }
}
