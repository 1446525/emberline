// Fixed city model for Port Caligo (milestone 2).
// The layout data lives in FixedCityData.swift as literal tables: nothing here is random
// or procedural. This file gives the data its types, builds the collider list and answers
// spatial queries for gameplay (roads, water, districts, walk loops).
import Foundation
import EmberCore

public enum FacadeStyle: String, CaseIterable, Hashable {
    case brickRed, brickDark, brownstone, stucco, stuccoBlue, stuccoCoral, concrete, decoStone
    case glassDark, glassBlue, metal, houseBlue, houseSage, houseCream, houseRose, adobe
}

public enum RoofKind: String, Hashable {
    case flat, tile, metal
}

public enum District: String, CaseIterable, Hashable {
    case downtown, midtown, marisol, harbor, foundry, vesper, northgate, heights
}

public func districtLabel(_ d: District) -> String {
    switch d {
    case .downtown: return "Downtown Caligo"
    case .midtown: return "Midtown"
    case .marisol: return "Little Marisol"
    case .harbor: return "Harbor District"
    case .foundry: return "Foundry Row"
    case .vesper: return "Vesper Hills"
    case .northgate: return "Northgate"
    case .heights: return "Caligo Heights"
    }
}

public enum RoadKind: String, Hashable {
    case loop, avenue, street, roundabout
}

public struct RoadDef: Equatable {
    public let name: String
    public let kind: RoadKind
    public let halfWidth: Float
    public let lanes: Int
    public let closed: Bool
    public let points: [Vec2]

    public init(name: String, kind: RoadKind, halfWidth: Float, lanes: Int, closed: Bool, points: [Vec2]) {
        self.name = name
        self.kind = kind
        self.halfWidth = halfWidth
        self.lanes = lanes
        self.closed = closed
        self.points = points
    }
}

public struct BuildingDef: Equatable {
    public let name: String
    public let x: Float
    public let z: Float
    /// Rotation about +Y. The shopfront and entrance face local +Z.
    public let yaw: Float
    public let w: Float
    public let d: Float
    public let floors: Int
    public let height: Float
    public let style: FacadeStyle
    public let roof: RoofKind
    public let shopfront: Bool
    public let landmark: Bool
    public let district: District

    public init(name: String, x: Float, z: Float, yaw: Float, w: Float, d: Float, floors: Int, height: Float,
                style: FacadeStyle, roof: RoofKind, shopfront: Bool, landmark: Bool, district: District) {
        self.name = name; self.x = x; self.z = z; self.yaw = yaw; self.w = w; self.d = d
        self.floors = floors; self.height = height; self.style = style; self.roof = roof
        self.shopfront = shopfront; self.landmark = landmark; self.district = district
    }

    public var collider: OBB {
        OBB(x: x, z: z, halfW: w * 0.5, halfD: d * 0.5, yaw: yaw, y0: 0, height: height)
    }
}

public enum PropKind: String, Hashable {
    case tree, lamp, bench, hydrant, container, fountain
}

public struct PropDef: Equatable {
    public let kind: PropKind
    public let x: Float
    public let z: Float
    public let yaw: Float
    public let scale: Float

    public init(kind: PropKind, x: Float, z: Float, yaw: Float, scale: Float) {
        self.kind = kind; self.x = x; self.z = z; self.yaw = yaw; self.scale = scale
    }
}

public struct ParkingSlot: Equatable {
    public let x: Float
    public let z: Float
    public let yaw: Float
    /// Index into `VehicleCatalog.all` (0..<36).
    public let vehicle: Int
    public let color: Int

    public init(x: Float, z: Float, yaw: Float, vehicle: Int, color: Int) {
        self.x = x; self.z = z; self.yaw = yaw; self.vehicle = vehicle; self.color = color
    }
}

public struct WalkLoop: Equatable {
    public let points: [Vec2]
    public init(points: [Vec2]) { self.points = points }
}

/// A road centreline segment prepared for fast distance queries.
public struct RoadSegment: Equatable {
    public let roadIndex: Int
    public let ax: Float
    public let az: Float
    public let bx: Float
    public let bz: Float
    public let halfWidth: Float
    public let minX: Float
    public let maxX: Float
    public let minZ: Float
    public let maxZ: Float
}

public struct CityModel {
    public var buildings: [BuildingDef]
    public var roads: [RoadDef]
    public var props: [PropDef]
    public var parking: [ParkingSlot]
    public var walkLoops: [WalkLoop]
    public var colliders: [OBB]
    public var roadSegments: [RoadSegment]
    public var spawn: Vec3
    public let minX: Float = FixedCityConfig.minX
    public let maxX: Float = FixedCityConfig.maxX
    public let minZ: Float = FixedCityConfig.minZ
    public let maxZ: Float = FixedCityConfig.maxZ

    public func building(named name: String) -> BuildingDef? {
        buildings.first { $0.name == name }
    }
}

public func inHarborWater(_ x: Float, _ z: Float) -> Bool {
    x >= FixedCityConfig.waterMinX && x <= FixedCityConfig.waterMaxX
        && z >= FixedCityConfig.waterMinZ && z <= FixedCityConfig.waterMaxZ
}

public func inCityBounds(_ x: Float, _ z: Float) -> Bool {
    x >= FixedCityConfig.minX && x <= FixedCityConfig.maxX && z >= FixedCityConfig.minZ && z <= FixedCityConfig.maxZ
}

/// District from a position: the nearest building's district, or a geometric guess in open areas.
public func cityDistrict(_ x: Float, _ z: Float) -> District {
    let dx = x - FixedCityConfig.roundaboutX, dz = z - FixedCityConfig.roundaboutZ
    let e = (dx * dx) / (165 * 165) + (dz * dz) / (150 * 150)
    if e < 1.0 { return .downtown }
    if z > 160 && x < 20 { return .harbor }
    if x < -130 && z > 30 && z <= 160 { return .foundry }
    if x > 70 && z < -40 { return .heights }
    if z < -110 && x < 30 { return .northgate }
    if e < 1.75 { return .midtown }
    return .marisol
}

public func districtAtPoint(_ model: CityModel, _ x: Float, _ z: Float) -> String {
    if inHarborWater(x, z) { return "Caligo Bay" }
    if !inCityBounds(x, z) { return "Port Caligo Outskirts" }
    var best: BuildingDef?
    var bestD: Float = 90 * 90
    for b in model.buildings {
        let dx = b.x - x, dz = b.z - z
        let d2 = dx * dx + dz * dz
        if d2 < bestD { bestD = d2; best = b }
    }
    return districtLabel(best?.district ?? cityDistrict(x, z))
}

public enum FixedCity {
    /// Builds the fixed city model from the literal tables. Deterministic, always the same size.
    public static func build() -> CityModel {
        var colliders: [OBB] = []
        colliders.reserveCapacity(fixedBuildings.count + 40)
        for b in fixedBuildings {
            colliders.append(b.collider)
            if b.landmark && b.name == "Caligo Spire" {
                // Wider podium at the foot of the tower.
                colliders.append(OBB(x: b.x, z: b.z, w: b.w + 8, d: b.d + 8, yaw: b.yaw, y0: 0, height: 8))
            }
        }
        for p in fixedProps {
            switch p.kind {
            case .container:
                let along = p.yaw
                colliders.append(OBB(x: p.x, z: p.z, w: 6.1 * p.scale, d: 2.45 * p.scale, yaw: along, y0: 0, height: 2.6))
            case .bench:
                colliders.append(OBB(x: p.x, z: p.z, w: 1.9, d: 0.65, yaw: p.yaw, y0: 0, height: 0.9))
            case .fountain:
                colliders.append(OBB(x: p.x, z: p.z, w: 4.4 * p.scale, d: 4.4 * p.scale, yaw: 0, y0: 0, height: 1.6))
            case .tree, .lamp, .hydrant:
                break
            }
        }

        var segments: [RoadSegment] = []
        for (ri, road) in fixedRoads.enumerated() {
            let n = road.points.count
            let count = road.closed ? n : n - 1
            for i in 0..<count {
                let a = road.points[i], b = road.points[(i + 1) % n]
                segments.append(RoadSegment(
                    roadIndex: ri, ax: a.x, az: a.y, bx: b.x, bz: b.y, halfWidth: road.halfWidth,
                    minX: min(a.x, b.x) - road.halfWidth, maxX: max(a.x, b.x) + road.halfWidth,
                    minZ: min(a.y, b.y) - road.halfWidth, maxZ: max(a.y, b.y) + road.halfWidth
                ))
            }
        }

        return CityModel(
            buildings: fixedBuildings, roads: fixedRoads, props: fixedProps, parking: fixedParkingSlots,
            walkLoops: fixedWalkLoops, colliders: colliders, roadSegments: segments,
            spawn: Vec3(FixedCityConfig.spawn.x, 0, FixedCityConfig.spawn.z)
        )
    }
}

// MARK: - Road queries

public extension CityModel {
    /// Distance from the road centre line in metres (ignores the road width).
    func distanceToCenterline(_ x: Float, _ z: Float) -> (distance: Float, roadIndex: Int) {
        var best = Float.greatestFiniteMagnitude
        var idx = -1
        for s in roadSegments {
            if x < s.minX - 60 || x > s.maxX + 60 || z < s.minZ - 60 || z > s.maxZ + 60 { continue }
            let dx = s.bx - s.ax, dz = s.bz - s.az
            let l2 = dx * dx + dz * dz
            var t: Float = 0
            if l2 > 1e-6 { t = clamp(((x - s.ax) * dx + (z - s.az) * dz) / l2, 0, 1) }
            let px = s.ax + dx * t, pz = s.az + dz * t
            let d = ((x - px) * (x - px) + (z - pz) * (z - pz)).squareRoot()
            if d < best { best = d; idx = s.roadIndex }
        }
        return (best, idx)
    }

    /// Signed distance to the nearest road edge: positive on the pavement/blocks, negative on asphalt.
    func roadEdgeDistance(_ x: Float, _ z: Float) -> Float {
        var best = Float.greatestFiniteMagnitude
        for s in roadSegments {
            if x < s.minX - 2 || x > s.maxX + 2 || z < s.minZ - 2 || z > s.maxZ + 2 { continue }
            let dx = s.bx - s.ax, dz = s.bz - s.az
            let l2 = dx * dx + dz * dz
            var t: Float = 0
            if l2 > 1e-6 { t = clamp(((x - s.ax) * dx + (z - s.az) * dz) / l2, 0, 1) }
            let px = s.ax + dx * t, pz = s.az + dz * t
            let d = ((x - px) * (x - px) + (z - pz) * (z - pz)).squareRoot() - s.halfWidth
            if d < best { best = d }
        }
        return best
    }

    func isOnRoad(_ x: Float, _ z: Float) -> Bool {
        roadEdgeDistance(x, z) <= 0
    }

    func road(at x: Float, _ z: Float) -> RoadDef? {
        let c = distanceToCenterline(x, z)
        guard c.roadIndex >= 0 else { return nil }
        return roads[c.roadIndex].halfWidth >= c.distance ? roads[c.roadIndex] : nil
    }

    /// Surface grip factor for vehicles: 1 on asphalt, lower on pavement, grass and the quay.
    func surfaceGrip(_ x: Float, _ z: Float) -> Float {
        roadEdgeDistance(x, z) <= 0.3 ? 1.0 : 0.80
    }

    func nearestCollider(to x: Float, _ z: Float, maxDistance: Float = .greatestFiniteMagnitude) -> (collider: OBB, distance: Float)? {
        var best: OBB?
        var bestD = maxDistance
        for c in colliders {
            let dx = c.x - x, dz = c.z - z
            let d = max(0, ((dx * dx + dz * dz).squareRoot() - max(c.halfW, c.halfD)))
            if d < bestD { bestD = d; best = c }
        }
        return best.map { ($0, bestD) }
    }
}
