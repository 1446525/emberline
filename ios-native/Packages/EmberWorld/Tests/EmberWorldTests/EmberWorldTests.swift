import XCTest
import EmberCore
@testable import EmberWorld

final class EmberWorldTests: XCTestCase {
    private func corners(_ c: OBB) -> [Vec2] {
        [c.toWorldXZ(-c.halfW, -c.halfD), c.toWorldXZ(c.halfW, -c.halfD), c.toWorldXZ(c.halfW, c.halfD), c.toWorldXZ(-c.halfW, c.halfD)]
    }

    private func obbOverlap(_ a: OBB, _ b: OBB, gap: Float = 0) -> Bool {
        let ca = corners(a), cb = corners(b)
        for o in [a, b] {
            for axisYaw in [o.yaw, o.yaw + Float.pi / 2] {
                let ax = fcos(axisYaw), az = -fsin(axisYaw)
                let pa = ca.map { $0.x * ax + $0.y * az }
                let pb = cb.map { $0.x * ax + $0.y * az }
                if pa.max()! + gap < pb.min()! || pb.max()! + gap < pa.min()! { return false }
            }
        }
        return true
    }

    func testFixedCitySizeAndCounts() {
        let city = FixedCity.build()
        // The city has a set size and a fixed set of hand-authored entries.
        XCTAssertEqual(FixedCityConfig.minX, -470)
        XCTAssertEqual(FixedCityConfig.maxX, 470)
        XCTAssertEqual(FixedCityConfig.minZ, -310)
        XCTAssertEqual(FixedCityConfig.maxZ, 340)
        XCTAssertEqual(city.buildings.count, 190)
        XCTAssertGreaterThan(city.buildings.count, 180)
        XCTAssertEqual(Set(city.buildings.map { $0.name }).count, 190)
        XCTAssertEqual(city.roads.count, 16)
        XCTAssertGreaterThan(city.props.count, 150)
        XCTAssertGreaterThanOrEqual(city.parking.count, 45)
        XCTAssertEqual(city.walkLoops.count, 14)
        // Building twice gives the same city: nothing is random.
        let again = FixedCity.build()
        XCTAssertEqual(city.buildings, again.buildings)
        XCTAssertEqual(city.roads, again.roads)
        XCTAssertEqual(city.props, again.props)
    }

    func testRoadNetworkIsMoreThanAGrid() {
        let city = FixedCity.build()
        let names = Set(city.roads.map { $0.name })
        XCTAssertTrue(names.contains("Caligo Loop"))
        XCTAssertTrue(names.contains("Caligo Roundabout"))
        XCTAssertTrue(names.contains("Ember Avenue"))
        // The loop is a closed, rounded ring road.
        let loop = city.roads.first { $0.name == "Caligo Loop" }!
        XCTAssertTrue(loop.closed)
        XCTAssertEqual(loop.lanes, 4)
        XCTAssertGreaterThan(loop.points.count, 20)
        // The roundabout is circular.
        let ra = city.roads.first { $0.name == "Caligo Roundabout" }!
        XCTAssertTrue(ra.closed)
        for p in ra.points {
            let r = ((p.x - FixedCityConfig.roundaboutX) * (p.x - FixedCityConfig.roundaboutX) + (p.y - FixedCityConfig.roundaboutZ) * (p.y - FixedCityConfig.roundaboutZ)).squareRoot()
            XCTAssertEqual(r, 17.75, accuracy: 0.05)
        }
        // Ember Avenue is a diagonal: its direction turns about 39 degrees.
        let ember = city.roads.first { $0.name == "Ember Avenue" }!
        let a = ember.points.first!, b = ember.points.last!
        XCTAssertLessThan(abs(b.x - a.x), abs(b.y - a.y) * 1.3)
        XCTAssertGreaterThan(abs(b.x - a.x), 400)
        // Query helpers agree with the geometry.
        XCTAssertTrue(city.isOnRoad(FixedCityConfig.roundaboutX + 17.75, FixedCityConfig.roundaboutZ))
        XCTAssertTrue(city.isOnRoad(0, 100))
        XCTAssertFalse(city.isOnRoad(30, 100))
        XCTAssertNotNil(city.road(at: 0, 100))
        XCTAssertEqual(city.road(at: 0, 100)?.name, "Marisol Avenue")
        XCTAssertGreaterThan(city.roadEdgeDistance(30, 100), 10)
    }

    func testBuildingsSitClearOfRoadsAndEachOther() {
        let city = FixedCity.build()
        for b in city.buildings {
            XCTAssertGreaterThan(b.height, 3, b.name)
            XCTAssertGreaterThan(b.floors, 0, b.name)
            let c = b.collider
            for p in corners(c) {
                XCTAssertGreaterThanOrEqual(p.x, FixedCityConfig.minX, b.name)
                XCTAssertLessThanOrEqual(p.x, FixedCityConfig.maxX, b.name)
                XCTAssertGreaterThanOrEqual(p.y, FixedCityConfig.minZ, b.name)
                XCTAssertLessThanOrEqual(p.y, FixedCityConfig.maxZ, b.name)
                XCTAssertFalse(inHarborWater(p.x, p.y), b.name)
                // At least the 4 m pavement between the facade and the road edge.
                XCTAssertGreaterThanOrEqual(city.roadEdgeDistance(p.x, p.y), FixedCityConfig.sidewalk - 0.2, b.name)
            }
            XCTAssertGreaterThanOrEqual(c.rayEntry(from: Vec3(b.x, 2, b.z), to: Vec3(b.x, 2, b.z + 0.5)) ?? 0, 0, b.name)
        }
        // No two buildings overlap (SAT on every pair inside a 70 m window).
        for i in 0..<city.buildings.count {
            for j in (i + 1)..<city.buildings.count {
                let a = city.buildings[i], b = city.buildings[j]
                if abs(a.x - b.x) > 70 || abs(a.z - b.z) > 70 { continue }
                XCTAssertFalse(obbOverlap(a.collider, b.collider, gap: -0.05), "\(a.name) overlaps \(b.name)")
            }
        }
    }

    func testLandmarksAndDetailSpread() {
        let city = FixedCity.build()
        let names = Set(city.buildings.map { $0.name })
        for landmark in ["Caligo Spire", "Calloway Auto", "Harborlight Diner", "Rhea's Apartment", "Caligo PD 3rd Precinct", "Ironworks Armory"] {
            XCTAssertTrue(names.contains(landmark), landmark)
        }
        XCTAssertEqual(city.buildings.first { $0.name == "Caligo Spire" }?.height, 196)
        XCTAssertEqual(city.buildings.map { $0.height }.max(), 196)
        XCTAssertGreaterThan(city.buildings.filter { $0.height > 60 }.count, 20)
        XCTAssertGreaterThan(Set(city.buildings.map { $0.style }).count, 12)
        XCTAssertGreaterThan(Set(city.buildings.map { $0.district }).count, 5)
        XCTAssertGreaterThan(city.buildings.filter { $0.shopfront }.count, 80)
        // Buildings are not all axis aligned: the ones along Ember Avenue and the loop are rotated.
        XCTAssertGreaterThan(city.buildings.filter { abs($0.yaw) > 0.05 }.count, 30)
    }

    func testParkingSlotsAndSpawn() {
        let city = FixedCity.build()
        var nearSpawn = 0
        for slot in city.parking {
            XCTAssertTrue((0..<36).contains(slot.vehicle))
            let p = Vec3(slot.x, 0, slot.z)
            XCTAssertLessThanOrEqual(city.roadEdgeDistance(p.x, p.z), 0.6, "slot \(slot.x),\(slot.z) not on a road")
            for c in city.colliders {
                // Cars are 2 m wide, 5 m long: check a small cross around the slot.
                for off in [Vec2(0, 0), Vec2(2.2, 0), Vec2(-2.2, 0)] {
                    let c2 = fcos(slot.yaw), s2 = fsin(slot.yaw)
                    let px = slot.x + off.x * c2, pz = slot.z - off.x * s2
                    XCTAssertFalse(c.contains(x: px, z: pz, margin: 0.15), "parking slot \(slot.x),\(slot.z) inside a collider")
                }
            }
            if ((slot.x - city.spawn.x) * (slot.x - city.spawn.x) + (slot.z - city.spawn.z) * (slot.z - city.spawn.z)).squareRoot() < 15 { nearSpawn += 1 }
            _ = p
        }
        XCTAssertGreaterThanOrEqual(nearSpawn, 1, "a parked car should wait next to the spawn point")

        // Spawn: on the Marisol Avenue sidewalk, clear of colliders, dry land.
        let s = city.spawn
        XCTAssertEqual(s.x, FixedCityConfig.spawn.x, accuracy: 0.001)
        XCTAssertFalse(inHarborWater(s.x, s.z))
        XCTAssertGreaterThan(city.roadEdgeDistance(s.x, s.z), 3.5)
        for c in city.colliders { XCTAssertFalse(c.contains(x: s.x, z: s.z, margin: 0.6)) }
    }

    func testWalkLoopsStayOutOfBuildings() {
        let city = FixedCity.build()
        var total = 0
        for (li, loop) in city.walkLoops.enumerated() {
            XCTAssertGreaterThanOrEqual(loop.points.count, 4, "loop \(li)")
            for p in loop.points {
                total += 1
                XCTAssertFalse(inHarborWater(p.x, p.y), "loop \(li) point in water")
                for c in city.colliders where c.height > 2.2 {
                    XCTAssertFalse(c.contains(x: p.x, z: p.y, margin: 0.5), "loop \(li) at (\(p.x), \(p.y)) clips a collider")
                }
            }
        }
        XCTAssertGreaterThan(total, 50)
    }

    func testPropsArePlacedSensibly() {
        let city = FixedCity.build()
        let trees = city.props.filter { $0.kind == .tree }
        let lamps = city.props.filter { $0.kind == .lamp }
        XCTAssertGreaterThan(trees.count, 25)
        XCTAssertGreaterThan(lamps.count, 40)
        XCTAssertGreaterThanOrEqual(city.props.filter { $0.kind == .container }.count, 5)
        for p in city.props {
            XCTAssertTrue(inCityBounds(p.x, p.z), "\(p.kind) outside city at \(p.x),\(p.z)")
            if p.kind == .container { XCTAssertFalse(inHarborWater(p.x, p.z)) }
            if p.kind == .lamp {
                XCTAssertLessThan(abs(city.roadEdgeDistance(p.x, p.z)), 2.0, "lamp should stand at the kerb")
            }
        }
    }

    func testDistrictsAndWater() {
        XCTAssertTrue(inHarborWater(-300, 300))
        XCTAssertFalse(inHarborWater(-300, 250))
        XCTAssertFalse(inHarborWater(100, 300))
        XCTAssertTrue(inCityBounds(0, 0))
        XCTAssertFalse(inCityBounds(600, 0))
        let city = FixedCity.build()
        XCTAssertEqual(cityDistrict(0, -10), .downtown)
        XCTAssertEqual(districtAtPoint(city, -6000, 9000), "Port Caligo Outskirts")
        XCTAssertEqual(districtAtPoint(city, -300, 300), "Caligo Bay")
        XCTAssertTrue(districtAtPoint(city, 10, 84).contains("Marisol") || districtAtPoint(city, 10, 84).contains("Caligo"))
    }

    func testOrientedBoxCollisionHelpers() {
        let box = OBB(x: 0, z: 0, w: 4, d: 2, yaw: Float.pi / 2, height: 10)
        // Rotated 90 degrees: 4 wide becomes 4 deep along Z.
        XCTAssertTrue(box.contains(x: 0, z: 1.8))
        XCTAssertFalse(box.contains(x: 1.8, z: 0))
        // At yaw 90 degrees local halfW (2) runs along world Z and local halfD (1) along world X.
        let pushed = box.pushCircle(x: 0.2, z: 0, radius: 0.4)
        XCTAssertTrue(pushed.hit)
        XCTAssertEqual(pushed.x, 1.0 + 0.4, accuracy: 0.001)
        XCTAssertEqual(pushed.z, 0, accuracy: 0.001)
        // Ray into a rotated box: enters at world x = 1, so t = (6 - 1) / 6.
        let hit = box.rayEntry(from: Vec3(6, 3, 0), to: Vec3(0, 3, 0))
        XCTAssertNotNil(hit)
        XCTAssertEqual(hit ?? 0, 5.0 / 6.0, accuracy: 0.001)
        XCTAssertNil(box.rayEntry(from: Vec3(6, 3, 4), to: Vec3(0, 3, 4)))
    }
}
