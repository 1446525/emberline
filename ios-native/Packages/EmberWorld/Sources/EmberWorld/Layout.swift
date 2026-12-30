// City grid geometry, water checks and special sites.
// Port of src/world/layout.ts (same constants, same formulas, same sites).
import Foundation
import EmberCore

public enum GridAxis {
    case x
    case z
}

public func cityXLine(_ k: Int) -> Float {
    CityConfig.x0 + Float(k) * CityConfig.step
}

public func cityZLine(_ k: Int) -> Float {
    CityConfig.z0 + Float(k) * CityConfig.step
}

/// Half width of a city grid road. axis .x = road running north-south at an x line,
/// axis .z = road running east-west at a z line.
public func cityRoadHalf(_ k: Int, axis: GridAxis) -> Float {
    if axis == .x && k == CityConfig.lines { return CityConfig.highwayHalf }
    if axis == .z && k == 0 { return CityConfig.highwayHalf }
    if k % CityConfig.avenueEvery == 0 { return CityConfig.avenueHalf }
    return CityConfig.streetHalf
}

public func isAvenueLine(_ k: Int) -> Bool {
    k % CityConfig.avenueEvery == 0
}

public func inHarborWater(_ x: Float, _ z: Float) -> Bool {
    x >= HarborConfig.minX && x <= HarborConfig.maxX && z >= HarborConfig.minZ && z <= HarborConfig.maxZ
}

public func inCityBounds(_ x: Float, _ z: Float) -> Bool {
    x >= CityConfig.minX && x <= CityConfig.maxX && z >= CityConfig.minZ && z <= CityConfig.maxZ
}

public func cityNodeExists(_ i: Int, _ j: Int) -> Bool {
    if i < 0 || j < 0 || i > CityConfig.lines || j > CityConfig.lines { return false }
    let x = cityXLine(i)
    let z = cityZLine(j)
    // Nodes inside the bay water are removed. The quay boulevard at z = 3472 (j = 22) stays.
    if inHarborWater(x, z) { return false }
    if inHarborWater(x - 14, z) && inHarborWater(x + 14, z) { return false }
    return true
}

public let sidewalkWidth: Float = 5

public struct BlockBounds: Equatable {
    public let i: Int
    public let j: Int
    public let cx: Float
    public let cz: Float
    public let minX: Float
    public let maxX: Float
    public let minZ: Float
    public let maxZ: Float
    public let lotMinX: Float
    public let lotMaxX: Float
    public let lotMinZ: Float
    public let lotMaxZ: Float
    public let water: Bool
}

public func blockBounds(_ i: Int, _ j: Int) -> BlockBounds {
    let xl = cityXLine(i)
    let xr = cityXLine(i + 1)
    let zt = cityZLine(j)
    let zb = cityZLine(j + 1)
    let minX = xl + cityRoadHalf(i, axis: .x)
    let maxX = xr - cityRoadHalf(i + 1, axis: .x)
    let minZ = zt + cityRoadHalf(j, axis: .z)
    let maxZ = zb - cityRoadHalf(j + 1, axis: .z)
    let cx = (minX + maxX) * 0.5
    let cz = (minZ + maxZ) * 0.5
    return BlockBounds(
        i: i, j: j, cx: cx, cz: cz, minX: minX, maxX: maxX, minZ: minZ, maxZ: maxZ,
        lotMinX: minX + sidewalkWidth, lotMaxX: maxX - sidewalkWidth,
        lotMinZ: minZ + sidewalkWidth, lotMaxZ: maxZ - sidewalkWidth,
        water: inHarborWater(cx, cz)
    )
}

public func clampToWorld(_ x: Float, _ z: Float, margin: Float = 40) -> (x: Float, z: Float) {
    let lim = WorldConfig.half - margin
    return (clamp(x, -lim, lim), clamp(z, -lim, lim))
}

// MARK: - Special sites (landmarks and enterable buildings)

public enum SpecialSiteKind: String {
    case safehouse, armory, diner, garage, precinct, tower
}

public struct SpecialSite: Equatable {
    public let id: String
    public let blockI: Int
    public let blockJ: Int
    public let name: String
    public let kind: SpecialSiteKind
    public let minX: Float
    public let maxX: Float
    public let minZ: Float
    public let maxZ: Float
    public let height: Float
    public let doorX: Float
    public let doorZ: Float
    public let doorNX: Float
    public let doorNZ: Float
    public let exitX: Float
    public let exitZ: Float
    public let interiorId: String?
    public let signColor: String?
    public let styleName: String?

    public var facadeStyle: FacadeStyle { FacadeStyle(web: styleName) }

    public var centerX: Float { (minX + maxX) * 0.5 }
    public var centerZ: Float { (minZ + maxZ) * 0.5 }
    public var width: Float { maxX - minX }
    public var depth: Float { maxZ - minZ }
}

private func makeSite(_ id: String, _ i: Int, _ j: Int, _ name: String, _ kind: SpecialSiteKind,
                      _ fx0: Float, _ fx1: Float, _ fz0: Float, _ fz1: Float, _ height: Float,
                      _ doorSide: String, _ doorOffset: Float,
                      _ interiorId: String?, _ signColor: String?, _ style: String?) -> SpecialSite {
    let b = blockBounds(i, j)
    let lw = b.lotMaxX - b.lotMinX
    let ld = b.lotMaxZ - b.lotMinZ
    let minX = b.lotMinX + fx0 * lw
    let maxX = b.lotMinX + fx1 * lw
    let minZ = b.lotMinZ + fz0 * ld
    let maxZ = b.lotMinZ + fz1 * ld
    var doorX = (minX + maxX) * 0.5
    var doorZ = minZ
    var doorNX: Float = 0
    var doorNZ: Float = -1
    switch doorSide {
    case "n":
        doorZ = minZ; doorNX = 0; doorNZ = -1; doorX = minX + doorOffset * (maxX - minX)
    case "s":
        doorZ = maxZ; doorNX = 0; doorNZ = 1; doorX = minX + doorOffset * (maxX - minX)
    case "e":
        doorX = maxX; doorNX = 1; doorNZ = 0; doorZ = minZ + doorOffset * (maxZ - minZ)
    default:
        doorX = minX; doorNX = -1; doorNZ = 0; doorZ = minZ + doorOffset * (maxZ - minZ)
    }
    return SpecialSite(
        id: id, blockI: i, blockJ: j, name: name, kind: kind,
        minX: minX, maxX: maxX, minZ: minZ, maxZ: maxZ, height: height,
        doorX: doorX, doorZ: doorZ, doorNX: doorNX, doorNZ: doorNZ,
        exitX: doorX + doorNX * 2.2, exitZ: doorZ + doorNZ * 2.2,
        interiorId: interiorId, signColor: signColor, styleName: style
    )
}

public let specialSites: [SpecialSite] = [
    // Rhea's apartment, Little Marisol, block (19,12) west side, door faces the north street.
    makeSite("safehouse", 19, 12, "Rhea's Apartment", .safehouse, 0.05, 0.5, 0.06, 0.52, 13.5, "n", 0.45, "safehouse", "#ff9d3c", "brownstone"),
    // Ironworks Armory, block north of the apartment, door faces north.
    makeSite("armory", 19, 11, "Ironworks Armory", .armory, 0.06, 0.56, 0.06, 0.5, 12.5, "n", 0.5, "armory", "#ffb347", "brick_red"),
    // Harborlight Diner on the harbor waterfront, door faces south toward Docklands Blvd.
    makeSite("dinerHarbor", 7, 21, "Harborlight Diner", .diner, 0.16, 0.66, 0.38, 0.97, 8.5, "s", 0.5, "dinerHarbor", "#ffcf6b", "stucco"),
    // Calloway Auto, block (20,12).
    makeSite("garage", 20, 12, "Calloway Auto", .garage, 0.08, 0.86, 0.1, 0.62, 10.5, "n", 0.22, "garage", "#4bd6c8", "metal"),
    // Caligo PD 3rd Precinct, block (14,8).
    makeSite("precinct", 14, 8, "Caligo PD — 3rd Precinct", .precinct, 0.1, 0.8, 0.08, 0.6, 16.5, "n", 0.5, "precinct", "#7bd3ff", "deco_stone"),
    // Caligo Spire landmark tower, block (10,12), door faces north toward Ember Avenue.
    makeSite("spire", 10, 12, "Caligo Spire", .tower, 0.2, 0.8, 0.16, 0.8, 278, "n", 0.5, nil, "#ffb347", "glass_dark"),
    // Rustwater Diner in the desert town (computed by hand; not a city block).
    SpecialSite(
        id: "dinerRustwater", blockI: -1, blockJ: -1, name: "Rustwater Diner", kind: .diner,
        minX: 1848, maxX: 1912, minZ: 1256, maxZ: 1310, height: 5.4,
        doorX: 1884, doorZ: 1310, doorNX: 0.2, doorNZ: 0.98,
        exitX: 1885, exitZ: 1313.5, interiorId: "dinerRustwater", signColor: "#ff8a3c", styleName: "adobe"
    ),
]

public func specialSiteAtBlock(_ i: Int, _ j: Int) -> SpecialSite? {
    specialSites.first { $0.blockI == i && $0.blockJ == j }
}
