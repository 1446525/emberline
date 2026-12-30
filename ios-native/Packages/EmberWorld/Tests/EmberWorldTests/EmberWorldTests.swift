import XCTest
import EmberCore
@testable import EmberWorld

final class EmberWorldTests: XCTestCase {
    func testCityGridGeometry() {
        XCTAssertEqual(cityXLine(0), -4000)
        XCTAssertEqual(cityXLine(25), 400)
        XCTAssertEqual(cityZLine(0), -400)
        XCTAssertEqual(cityZLine(25), 4000)
        // Streets are 14 m wide, avenues 24 m, the two highways 28 m.
        XCTAssertEqual(cityRoadHalf(1, axis: .x), 7)
        XCTAssertEqual(cityRoadHalf(5, axis: .x), 12)
        XCTAssertEqual(cityRoadHalf(25, axis: .x), 14)
        XCTAssertEqual(cityRoadHalf(0, axis: .z), 14)
        XCTAssertEqual(cityRoadHalf(1, axis: .z), 7)
        XCTAssertEqual(cityRoadHalf(10, axis: .z), 12)
        XCTAssertTrue(isAvenueLine(10))
        XCTAssertFalse(isAvenueLine(11))
    }

    func testHarborWaterRemovesBlocksAndNodes() {
        XCTAssertTrue(inHarborWater(-3900, 3900))
        XCTAssertFalse(inHarborWater(-600, 1722))
        XCTAssertFalse(cityNodeExists(0, 25))
        XCTAssertTrue(cityNodeExists(15, 25)) // x = -1360 is east of the bay
        XCTAssertTrue(blockBounds(1, 23).water)
        XCTAssertTrue(blockBounds(14, 22).water)
        XCTAssertFalse(blockBounds(19, 12).water)
        XCTAssertFalse(blockBounds(15, 22).water)
        XCTAssertFalse(inCityBounds(500, 1722))
        XCTAssertTrue(inCityBounds(-600, 1722))
    }

    func testSpecialSitesSitOnTheirLots() {
        let safehouse = specialSites.first { $0.id == "safehouse" }!
        let b = blockBounds(19, 12)
        XCTAssertEqual(b.lotMinX, b.minX + sidewalkWidth)
        XCTAssertEqual(b.lotMaxX, b.maxX - sidewalkWidth)
        XCTAssertEqual(b.lotMinZ, b.minZ + sidewalkWidth)
        XCTAssertEqual(b.lotMaxZ, b.maxZ - sidewalkWidth)
        XCTAssertGreaterThanOrEqual(safehouse.minX, b.lotMinX - 0.01)
        XCTAssertLessThanOrEqual(safehouse.maxX, b.lotMaxX + 0.01)
        XCTAssertGreaterThanOrEqual(safehouse.minZ, b.lotMinZ - 0.01)
        XCTAssertLessThanOrEqual(safehouse.maxZ, b.lotMaxZ + 0.01)
        for site in specialSites where site.blockI >= 0 {
            let bb = blockBounds(site.blockI, site.blockJ)
            XCTAssertGreaterThanOrEqual(site.minX, bb.lotMinX - 0.01, site.id)
            XCTAssertLessThanOrEqual(site.maxX, bb.lotMaxX + 0.01, site.id)
            XCTAssertGreaterThanOrEqual(site.minZ, bb.lotMinZ - 0.01, site.id)
            XCTAssertLessThanOrEqual(site.maxZ, bb.lotMaxZ + 0.01, site.id)
            XCTAssertEqual(specialSiteAtBlock(site.blockI, site.blockJ)?.id, site.id)
        }
        XCTAssertEqual(specialSites.count, 7)
        XCTAssertEqual(specialSites.first { $0.id == "spire" }?.height, 278)
    }

    func testDistricts() {
        XCTAssertEqual(cityDistrict(-2100, 1750), .downtown)
        XCTAssertEqual(cityDistrict(-3500, 3200), .harbor)
        XCTAssertEqual(cityDistrict(-3500, 2000), .foundry)
        XCTAssertEqual(cityDistrict(-3500, 800), .vesper)
        XCTAssertEqual(cityDistrict(-600, 1722), .marisol)
        XCTAssertEqual(cityDistrict(-1500, 600), .northgate)
        XCTAssertEqual(districtLabel(.marisol), "Little Marisol")
        XCTAssertEqual(districtAtPoint(-600, 1722), "Little Marisol")
        XCTAssertEqual(districtAtPoint(900, -1400), "Pinehaven")
        XCTAssertEqual(districtAtPoint(1900, 1400), "Rustwater")
        XCTAssertEqual(districtAtPoint(3700, 3300), "Rustwater Desert")
    }

    func testGeneratedCity() {
        let city = CityGenerator.generate()
        XCTAssertGreaterThan(city.buildings.count, 600)
        XCTAssertFalse(city.roads.isEmpty)
        XCTAssertGreaterThan(city.blocks.count, 560)
        for b in city.blocks { XCTAssertFalse(b.bounds.water) }

        for b in city.buildings {
            XCTAssertGreaterThanOrEqual(b.x - b.w * 0.5, CityConfig.minX - 1)
            XCTAssertLessThanOrEqual(b.x + b.w * 0.5, CityConfig.maxX + 1)
            XCTAssertGreaterThanOrEqual(b.z - b.d * 0.5, CityConfig.minZ - 1)
            XCTAssertLessThanOrEqual(b.z + b.d * 0.5, CityConfig.maxZ + 1)
            XCTAssertGreaterThan(b.height, 3)
        }

        // Special sites are part of the city: the Caligo Spire is the tallest building.
        XCTAssertTrue(city.specialSites.contains { $0.id == "spire" })
        let tallest = city.buildings.map { $0.height }.max() ?? 0
        XCTAssertEqual(tallest, 278, accuracy: 0.01)

        // Containers exist in the harbor and foundry yards.
        XCTAssertGreaterThan(city.containers.count, 100)
        XCTAssertGreaterThanOrEqual(city.colliders.count, city.buildings.count + city.containers.count)

        // Roads carry the right widths: avenue strips are 24 m wide.
        XCTAssertTrue(city.roads.contains { abs(($0.maxX - $0.minX) - 24) < 0.01 })
        XCTAssertTrue(city.roads.contains { abs(($0.maxZ - $0.minZ) - 14) < 0.01 })

        // Spawn sits on 12th Street, clear of every collider and the bay.
        XCTAssertFalse(inHarborWater(GameConfig.spawn.x, GameConfig.spawn.z))
        for box in city.colliders {
            XCTAssertFalse(box.contains(x: GameConfig.spawn.x, z: GameConfig.spawn.z, margin: 0.6))
        }
        XCTAssertEqual(city.spawn, Vec3(GameConfig.spawn.x, 0, GameConfig.spawn.z))
    }
}
