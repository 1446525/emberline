import XCTest
@testable import EmberCore

final class ReflectionTests: XCTestCase {
    private func camera(eye: Vec3, target: Vec3, fovDegrees: Float = 60, aspect: Float = 16.0 / 9.0) -> (forward: Vec3, viewProjection: Mat4) {
        let fov = fovDegrees * Float.pi / 180
        let view = Mat4.lookAt(eye: eye, target: target, up: Vec3(0, 1, 0))
        let proj = Mat4.perspective(fovYRadians: fov, aspect: aspect, near: 0.2, far: ReflectionTrace.farPlane)
        return (normalize(target - eye), proj * view)
    }

    func testReflectVector() {
        // A ray that comes down onto the floor reflects straight up.
        let up = ReflectionTrace.reflect(incoming: Vec3(0, -1, 0), normal: Vec3(0, 1, 0))
        XCTAssertEqual(up.x, 0, accuracy: 1e-6)
        XCTAssertEqual(up.y, 1, accuracy: 1e-6)
        XCTAssertEqual(up.z, 0, accuracy: 1e-6)
        // A ray that hits the ceiling from below reflects straight down.
        let down = ReflectionTrace.reflect(incoming: Vec3(0, 1, 0), normal: Vec3(0, -1, 0))
        XCTAssertEqual(down.y, -1, accuracy: 1e-6)
        // 45 degrees onto the floor keeps its horizontal part and flips the vertical part.
        let diag = ReflectionTrace.reflect(incoming: normalize(Vec3(1, -1, 0)), normal: Vec3(0, 1, 0))
        XCTAssertEqual(diag.x, Float(0.5).squareRoot(), accuracy: 1e-5)
        XCTAssertEqual(diag.y, Float(0.5).squareRoot(), accuracy: 1e-5)
        XCTAssertEqual(length(diag), 1, accuracy: 1e-5)
        // A ray along -X onto a wall facing +X reflects along +X.
        let wall = ReflectionTrace.reflect(incoming: Vec3(-1, 0, 0), normal: Vec3(1, 0, 0))
        XCTAssertEqual(wall.x, 1, accuracy: 1e-6)
        // A grazing ray mirrors its small normal component and keeps its direction along the surface.
        let grazing = ReflectionTrace.reflect(incoming: normalize(Vec3(0.02, -1, 0)), normal: Vec3(0, 1, 0))
        XCTAssertGreaterThan(grazing.y, 0.999)
        XCTAssertEqual(grazing.x, 0.02 / (1.0 + 0.0004).squareRoot(), accuracy: 1e-4)
        XCTAssertEqual(length(grazing), 1, accuracy: 1e-5)
    }

    func testOctahedralRoundTrip() {
        let dirs: [Vec3] = [
            Vec3(1, 0, 0), Vec3(-1, 0, 0), Vec3(0, 1, 0), Vec3(0, -1, 0), Vec3(0, 0, 1), Vec3(0, 0, -1),
            normalize(Vec3(1, 1, 1)), normalize(Vec3(-1, 1, -1)), normalize(Vec3(1, -1, -1)),
            normalize(Vec3(0.3, -0.8, 0.5)), normalize(Vec3(-0.2, 0.1, -0.97)), normalize(Vec3(0.01, 0.02, -0.999)),
        ]
        for d in dirs {
            let e = OctahedralNormal.encode(d)
            XCTAssertGreaterThanOrEqual(e.x, 0)
            XCTAssertLessThanOrEqual(e.x, 1)
            XCTAssertGreaterThanOrEqual(e.y, 0)
            XCTAssertLessThanOrEqual(e.y, 1)
            let back = OctahedralNormal.decode(e)
            XCTAssertLessThan(distance(back, d), 2e-3, "round trip failed for \(d)")
            XCTAssertEqual(length(back), 1, accuracy: 1e-5)
        }
        // Neutral packing decodes to +Z; the corner (1, 1) decodes to -Z.
        XCTAssertLessThan(distance(OctahedralNormal.decode(SIMD2<Float>(0.5, 0.5)), Vec3(0, 0, 1)), 1e-5)
        XCTAssertLessThan(distance(OctahedralNormal.decode(SIMD2<Float>(1, 1)), Vec3(0, 0, -1)), 1e-5)
    }

    func testProjection() {
        let eye = Vec3(0, 3, 10)
        let target = Vec3(0, 3, 0)
        let cam = camera(eye: eye, target: target, aspect: 1.5)
        let center = ReflectionTrace.project(target, eye: eye, forward: cam.forward, viewProjection: cam.viewProjection)
        XCTAssertNotNil(center)
        XCTAssertEqual(center?.u ?? -1, 0.5, accuracy: 1e-4)
        XCTAssertEqual(center?.v ?? -1, 0.5, accuracy: 1e-4)
        XCTAssertEqual(center?.viewZ ?? -1, 10, accuracy: 1e-4)
        // A point to the right of the view centre lands on the right half; a point above lands higher (smaller v).
        let rightPoint = ReflectionTrace.project(Vec3(2, 3, 0), eye: eye, forward: cam.forward, viewProjection: cam.viewProjection)
        XCTAssertGreaterThan(rightPoint?.u ?? 0, 0.55)
        XCTAssertEqual(rightPoint?.v ?? -1, 0.5, accuracy: 1e-4)
        let abovePoint = ReflectionTrace.project(Vec3(0, 4, 0), eye: eye, forward: cam.forward, viewProjection: cam.viewProjection)
        XCTAssertLessThan(abovePoint?.v ?? 1, 0.45)
        XCTAssertEqual(abovePoint?.u ?? -1, 0.5, accuracy: 1e-4)
        // A point behind the camera has no screen position.
        XCTAssertNil(ReflectionTrace.project(Vec3(0, 3, 15), eye: eye, forward: cam.forward, viewProjection: cam.viewProjection))
    }

    func testTraceHitsPlaneInFront() {
        let eye = Vec3(0, 1.7, 5)
        let cam = camera(eye: eye, target: Vec3(0, 1.7, 0))
        // A plane 8 m in front of the camera, facing the camera.
        let wallDepth: Float = 8
        let sample: (Float, Float) -> (depth: Float, normal: Vec3)? = { _, _ in
            (wallDepth / ReflectionTrace.farPlane, Vec3(0, 0, 1))
        }
        let hit = ReflectionTrace.trace(origin: Vec3(0, 0, 2), direction: Vec3(0, 0, -1), eye: eye, forward: cam.forward, viewProjection: cam.viewProjection, sample: sample)
        guard let h = hit else { return XCTFail("expected the reflection ray to hit the wall") }
        XCTAssertEqual(h.u, 0.5, accuracy: 0.02)
        // The origin is 1.7 m below the camera axis at 8 m: v is a little below the screen centre.
        let tanHalfY = Float(0.57735026)
        XCTAssertEqual(h.v, 0.5 + 0.5 * 1.7 / (8.0 * tanHalfY), accuracy: 0.02)
        // The origin is 3 m in front of the camera, the wall is at 8 m: the ray travels about 5 m.
        XCTAssertEqual(h.t, 5.0, accuracy: 0.15)
        XCTAssertGreaterThan(h.t, 4.9)
        XCTAssertLessThan(h.t, 5.0 + ReflectionTrace.thicknessBase + ReflectionTrace.thicknessScale * 9)
    }

    func testTraceAimedAtWallOffset() {
        let eye = Vec3(0, 1.7, 5)
        let cam = camera(eye: eye, target: Vec3(0, 1.7, 0))
        // A wall at 8 m with a vertical edge at x = 0: only the right half of the screen has depth.
        let sample: (Float, Float) -> (depth: Float, normal: Vec3)? = { u, _ in
            guard u > 0.5 else { return (1.0, Vec3(0, 0, 1)) }
            return (8 / ReflectionTrace.farPlane, Vec3(0, 0, 1))
        }
        // A ray going forward-right hits the wall on the right half of the screen.
        let dir = normalize(Vec3(0.35, 0.0, -1.0))
        let hit = ReflectionTrace.trace(origin: Vec3(0.0, 1.7, 2.5), direction: dir, eye: eye, forward: cam.forward, viewProjection: cam.viewProjection, sample: sample)
        guard let h = hit else { return XCTFail("expected a hit on the right half of the wall") }
        XCTAssertGreaterThan(h.u, 0.5)
        XCTAssertEqual(h.v, 0.5, accuracy: 0.05)
        // A ray going forward-left crosses empty space (the left half is sky) and leaves the screen.
        let miss = ReflectionTrace.trace(origin: Vec3(0.0, 1.7, 2.5), direction: normalize(Vec3(-0.35, 0.0, -1.0)), eye: eye, forward: cam.forward, viewProjection: cam.viewProjection, sample: sample)
        XCTAssertNil(miss)
    }

    func testTraceMissesSkyAndRejectsBackFaces() {
        let eye = Vec3(0, 1.7, 5)
        let cam = camera(eye: eye, target: Vec3(0, 1.7, 0))
        // Sky pixels hold depth 1.0 (the far plane): the ray passes through them.
        let sky: (Float, Float) -> (depth: Float, normal: Vec3)? = { _, _ in (1.0, Vec3(0, 0, 1)) }
        XCTAssertNil(ReflectionTrace.trace(origin: Vec3(0, 0, 2), direction: Vec3(0, 0, -1), eye: eye, forward: cam.forward, viewProjection: cam.viewProjection, sample: sky))
        // A surface facing away from the ray is not a valid reflection hit.
        let backFacing: (Float, Float) -> (depth: Float, normal: Vec3)? = { _, _ in (8 / ReflectionTrace.farPlane, Vec3(0, 0, -1)) }
        XCTAssertNil(ReflectionTrace.trace(origin: Vec3(0, 0, 2), direction: Vec3(0, 0, -1), eye: eye, forward: cam.forward, viewProjection: cam.viewProjection, sample: backFacing))
        // A surface seen from behind the camera (negative view depth) is never hit.
        let cam2 = camera(eye: Vec3(0, 1.7, 5), target: Vec3(0, 1.7, 0))
        let behind: (Float, Float) -> (depth: Float, normal: Vec3)? = { _, _ in (-2 / ReflectionTrace.farPlane, Vec3(0, 0, 1)) }
        XCTAssertNil(ReflectionTrace.trace(origin: Vec3(0, 0, 2), direction: Vec3(0, 0, -1), eye: eye, forward: cam2.forward, viewProjection: cam2.viewProjection, sample: behind))
    }

    func testTraceStopsOffScreenAndAtMaxDistance() {
        let eye = Vec3(0, 1.7, 5)
        let cam = camera(eye: eye, target: Vec3(0, 1.7, 0))
        let nearWall: (Float, Float) -> (depth: Float, normal: Vec3)? = { _, _ in (8 / ReflectionTrace.farPlane, Vec3(0, 0, 1)) }
        // A sideways ray leaves the screen before it can reach the wall.
        XCTAssertNil(ReflectionTrace.trace(origin: Vec3(0, 0, 2), direction: normalize(Vec3(1, 0.2, -0.03)), eye: eye, forward: cam.forward, viewProjection: cam.viewProjection, sample: nearWall))
        // A wall beyond the maximum distance is not reached with the default reach ...
        let farWall: (Float, Float) -> (depth: Float, normal: Vec3)? = { _, _ in (60 / ReflectionTrace.farPlane, Vec3(0, 0, 1)) }
        XCTAssertNil(ReflectionTrace.trace(origin: Vec3(0, 0, 2), direction: Vec3(0, 0, -1), eye: eye, forward: cam.forward, viewProjection: cam.viewProjection, sample: farWall))
        // ... but a longer reach and more steps do reach it.
        let hit = ReflectionTrace.trace(origin: Vec3(0, 0, 2), direction: Vec3(0, 0, -1), eye: eye, forward: cam.forward, viewProjection: cam.viewProjection, maxSteps: 44, maxDistance: 90, sample: farWall)
        guard let h = hit else { return XCTFail("expected the long ray to reach the far wall") }
        XCTAssertEqual(h.t, 57.0, accuracy: 0.9)
        XCTAssertEqual(h.u, 0.5, accuracy: 0.02)
    }
}
