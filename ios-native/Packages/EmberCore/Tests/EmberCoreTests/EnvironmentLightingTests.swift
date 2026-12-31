import XCTest
@testable import EmberCore

final class EnvironmentTests: XCTestCase {
    func testSunIsUpAtNoonAndDownAtMidnight() {
        XCTAssertGreaterThan(EnvironmentModel.sunDirection(hours: 12).y, 0.6)
        XCTAssertLessThan(EnvironmentModel.sunDirection(hours: 0).y, -0.6)
        XCTAssertEqual(length(EnvironmentModel.sunDirection(hours: 9.5)), 1, accuracy: 1e-4)
    }

    func testNightFactorAndLightSwitchToMoon() {
        let noon = EnvironmentClock(hours: 12).state
        let midnight = EnvironmentClock(hours: 0.5).state
        XCTAssertLessThan(noon.night, 0.01)
        XCTAssertGreaterThan(midnight.night, 0.99)
        XCTAssertGreaterThan(noon.lightIntensity, midnight.lightIntensity * 5)
        XCTAssertGreaterThan(midnight.lightDirection.y, 0.1)
        XCTAssertGreaterThan(midnight.exposureBias, noon.exposureBias)
    }

    func testClockWrapsAndAdvances() {
        var c = EnvironmentClock(hours: 23.9, minutesPerSecond: 60)
        for _ in 0..<12 { c.step(dt: 0.1) } // 1.2 s at 60 game min/s = 1.2 h, wraps past midnight
        XCTAssertEqual(c.hours, 1.1, accuracy: 0.001)
        c.setHours(25)
        XCTAssertEqual(c.hours, 1, accuracy: 1e-5)
    }

    func testRainWetsSurfacesAndTheyDryAfterwards() {
        var c = EnvironmentClock(hours: 12, weather: .clear)
        XCTAssertEqual(c.state.wetness, 0)
        c.setWeather(.rain)
        for _ in 0..<600 { c.step(dt: 0.1) }
        XCTAssertGreaterThan(c.state.rain, 0.5)
        XCTAssertGreaterThan(c.state.wetness, 0.9)
        XCTAssertGreaterThan(c.state.puddles, 0.4)
        let wet = c.state.wetness
        c.setWeather(.clear)
        for _ in 0..<600 { c.step(dt: 0.1) }
        XCTAssertLessThan(c.state.wetness, wet)
        XCTAssertLessThan(c.state.rain, 0.05)
    }

    func testStormProducesLightning() {
        var c = EnvironmentClock(hours: 22, weather: .storm)
        var maxFlash: Float = 0
        for _ in 0..<400 { c.step(dt: 0.1); maxFlash = max(maxFlash, c.state.lightning) }
        XCTAssertGreaterThan(maxFlash, 0.5)
    }

    func testFogPresetIsDensest() {
        let fog = EnvironmentClock(hours: 12, weather: .fog).state.fogDensity
        for w in WeatherKind.allCases where w != .fog {
            XCTAssertLessThan(EnvironmentClock(hours: 12, weather: w).state.fogDensity, fog)
        }
    }

    func testGradingLUTIdentityishAndInRange() {
        let p = ColorGrading.params(for: EnvironmentClock(hours: 12).state)
        let lut = ColorGrading.makeLUT(size: 8, params: p)
        XCTAssertEqual(lut.count, 8 * 8 * 8 * 4)
        XCTAssertTrue(lut.allSatisfy { $0 >= 0 && $0 <= 1 })
        // Mid grey stays roughly grey at noon.
        let g = ColorGrading.apply(Vec3(0.5, 0.5, 0.5), p)
        XCTAssertEqual(g.x, 0.5, accuracy: 0.08)
        XCTAssertEqual(g.y, 0.5, accuracy: 0.08)
    }
}

final class LightingTests: XCTestCase {
    func testLightGridAssignsLightsToCells() {
        var grid = LightGrid(cellsPerSide: 16, cellSize: 10, maxPerCell: 4)
        let lights = [
            LocalLight(position: Vec3(5, 5, 5), radius: 8, color: Vec3(1, 1, 1), intensity: 10),
            LocalLight(position: Vec3(500, 5, 5), radius: 8, color: Vec3(1, 1, 1), intensity: 10), // off grid
        ]
        grid.build(lights: lights, center: Vec3(0, 0, 0), maxLights: 64)
        XCTAssertEqual(grid.lights.count, 1)
        XCTAssertEqual(grid.lightsAt(x: 5, z: 5), [0])
        XCTAssertEqual(grid.lightsAt(x: 11, z: 5), [0])
        XCTAssertTrue(grid.lightsAt(x: 40, z: 40).isEmpty)
    }

    func testLightGridCapsPerCellAndPrefersNearLights() {
        var grid = LightGrid(cellsPerSide: 8, cellSize: 10, maxPerCell: 2)
        var lights: [LocalLight] = []
        for i in 0..<6 { lights.append(LocalLight(position: Vec3(Float(i), 1, 0), radius: 3, color: Vec3(1, 1, 1), intensity: 1)) }
        grid.build(lights: lights, center: Vec3(0, 0, 0), maxLights: 3)
        XCTAssertEqual(grid.lights.count, 3)
        XCTAssertEqual(grid.lights[0].position.x, 0)
        XCTAssertLessThanOrEqual(grid.lightsAt(x: 1, z: 0).count, 2)
    }

    func testFrustumCullsBehindCamera() {
        let view = Mat4.lookAt(eye: Vec3(0, 2, 0), target: Vec3(0, 2, -10), up: Vec3(0, 1, 0))
        let proj = Mat4.perspective(fovYRadians: 1.0, aspect: 1.5, near: 0.1, far: 500)
        let f = Frustum(viewProjection: proj * view)
        XCTAssertTrue(f.intersects(AABB(lo: Vec3(-1, 0, -21), hi: Vec3(1, 4, -19))))
        XCTAssertFalse(f.intersects(AABB(lo: Vec3(-1, 0, 19), hi: Vec3(1, 4, 21))))
        XCTAssertFalse(f.intersects(AABB(lo: Vec3(-1, 0, -900), hi: Vec3(1, 4, -800))))
        XCTAssertTrue(f.intersects(center: Vec3(0, 2, -50), radius: 1))
    }

    func testLODSelect() {
        let box = AABB(lo: Vec3(100, 0, 0), hi: Vec3(110, 10, 10))
        XCTAssertEqual(LODSelect.level(camera: Vec3(0, 0, 0), box: box, switchDistance: 50), 1)
        XCTAssertEqual(LODSelect.level(camera: Vec3(95, 0, 5), box: box, switchDistance: 50), 0)
        XCTAssertEqual(LODSelect.distance(Vec3(105, 5, 5), box), 0)
    }

    func testCascadeSplitsIncreaseAndCascadesContainCamera() {
        let s = ShadowCascades.splits(near: 0.1, far: 300, count: 3)
        XCTAssertEqual(s.count, 3)
        XCTAssertLessThan(s[0], s[1]); XCTAssertLessThan(s[1], s[2])
        XCTAssertEqual(s[2], 300, accuracy: 0.01)
        let c = ShadowCascades.fit(eye: Vec3(10, 2, 10), forward: Vec3(0, 0, -1), right: Vec3(1, 0, 0), up: Vec3(0, 1, 0),
                                   tanHalfX: 0.8, tanHalfY: 0.5, lightDirection: normalize(Vec3(-0.6, 0.5, -0.4)),
                                   near: 0.1, splits: s, resolution: 2048)
        XCTAssertEqual(c.count, 3)
        for cascade in c {
            let p = cascade.viewProjection * Vec4(10, 2, 10 - min(5, cascade.splitFar * 0.5), 1)
            XCTAssertLessThanOrEqual(abs(p.x / p.w), 1.001)
            XCTAssertLessThanOrEqual(abs(p.y / p.w), 1.001)
            XCTAssertGreaterThanOrEqual(p.z / p.w, 0)
            XCTAssertLessThanOrEqual(p.z / p.w, 1)
        }
        XCTAssertLessThan(c[0].texelWorld, c[2].texelWorld)
    }

    func testSimplifierReducesTrianglesAndKeepsBounds() {
        var b = GeometryBuilder()
        b.addCylinder(center: Vec3(0, 0, 0), radiusBottom: 1, radiusTop: 1, height: 2, segments: 32)
        let mesh = b.mesh
        let low = MeshSimplifier.simplify(mesh, cellSize: 0.5)
        XCTAssertLessThan(low.indices.count, mesh.indices.count)
        XCTAssertGreaterThan(low.indices.count, 0)
        XCTAssertEqual(low.indices.count % 3, 0)
        XCTAssertTrue(low.indices.allSatisfy { Int($0) < low.vertices.count })
        let hi = MeshSimplifier.bounds(mesh)!, lo = MeshSimplifier.bounds(low)!
        XCTAssertEqual(hi.hi.y, lo.hi.y, accuracy: 0.6)
        XCTAssertEqual(hi.lo.y, lo.lo.y, accuracy: 0.6)
    }
}
