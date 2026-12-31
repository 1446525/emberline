import XCTest
@testable import EmberGame
import EmberCore
import EmberWorld

final class TrafficTests: XCTestCase {
    func testRoutesSampleAlongRoads() {
        let city = FixedCity.build()
        let routes = TrafficRoutes(city: city)
        XCTAssertEqual(routes.routes.count, city.roads.count)
        for (i, r) in routes.routes.enumerated() where r.length > 0 {
            let start = routes.sample(road: i, s: 0).point
            XCTAssertEqual(start.x, city.roads[i].points[0].x, accuracy: 1e-3)
            let t = routes.sample(road: i, s: r.length * 0.37).tangent
            XCTAssertEqual((t.x * t.x + t.y * t.y).squareRoot(), 1, accuracy: 1e-3)
        }
    }

    func testLaneOffsetIsToTheRightOfTravel() {
        let city = FixedCity.build()
        let routes = TrafficRoutes(city: city)
        let a = TrafficAgent(road: 1, s: 50, direction: 1, laneOffset: 3, cruise: 10)
        let pose = routes.pose(a)
        let (p, t) = routes.sample(road: 1, s: 50)
        let d = Vec2(pose.x, pose.z) - p
        // Right of travel (fx, fz) is (-fz, fx).
        XCTAssertGreaterThan(d.x * -t.y + d.y * t.x, 2.9)
        XCTAssertEqual(fsin(pose.heading), t.x, accuracy: 1e-3)
    }

    func testCarsStopBehindObstacles() {
        let gap = TrafficAI.gapAhead(x: 0, z: 0, heading: 0, obstacles: [(0, 6, 0.5), (0, -6, 0.5), (8, 6, 0.5)], lookahead: 20)
        XCTAssertEqual(gap!, 5.5, accuracy: 1e-4)
        XCTAssertEqual(TrafficAI.targetSpeed(cruise: 12, gap: 3), 0)
        XCTAssertEqual(TrafficAI.targetSpeed(cruise: 12, gap: nil), 12)
        XCTAssertLessThan(TrafficAI.targetSpeed(cruise: 12, gap: 8), 12)
    }

    func testTrafficMovesAndStaysOnRoads() {
        let city = FixedCity.build()
        let s = GameSession(city: city)
        let indices = Array(s.traffic.keys)
        XCTAssertFalse(indices.isEmpty)
        let before = indices.map { (s.vehicles[$0].x, s.vehicles[$0].z) }
        for _ in 0..<180 { s.update(input: GameInput(), dt: 1.0 / 60.0) }
        var moved = 0
        for (k, i) in indices.enumerated() {
            let v = s.vehicles[i]
            if abs(v.x - before[k].0) + abs(v.z - before[k].1) > 1 { moved += 1 }
            XCTAssertTrue(v.x.isFinite && v.z.isFinite)
        }
        XCTAssertGreaterThan(moved, indices.count / 2)
        let snap = s.snapshot(cameraEye: s.camera.eye)
        XCTAssertTrue(snap.vehicles.contains { $0.speed > 1 && $0.wheelSpin != 0 })
    }

    func testEnteringTrafficCarRemovesAgent() {
        let city = FixedCity.build()
        let s = GameSession(city: city)
        let i = s.traffic.keys.sorted()[0]
        s.enterVehicle(i)
        XCTAssertNil(s.traffic[i])
        XCTAssertEqual(s.drivingIndex, i)
    }
}
