// Plain data model of the generated city. The world package produces it; the
// renderer and the game rules read it. No rendering types appear here.
import Foundation
import EmberCore

public enum FacadeStyle: String, CaseIterable, Hashable {
    case brickRed, brickDark, brownstone, stucco, stuccoBlue, stuccoCoral, concrete, decoStone
    case glassDark, glassBlue, metal, houseBlue, houseSage, houseCream, houseRose, adobe

    /// Maps the web style names (src/world/city.ts) onto native facade recipes.
    public init(web name: String?) {
        switch name {
        case "brick_red": self = .brickRed
        case "brick_dark": self = .brickDark
        case "brownstone": self = .brownstone
        case "stucco": self = .stucco
        case "stucco_blue": self = .stuccoBlue
        case "stucco_coral": self = .stuccoCoral
        case "concrete": self = .concrete
        case "deco_stone": self = .decoStone
        case "glass_dark": self = .glassDark
        case "glass_blue": self = .glassBlue
        case "metal": self = .metal
        case "house_blue": self = .houseBlue
        case "house_sage": self = .houseSage
        case "house_cream": self = .houseCream
        case "house_rose": self = .houseRose
        case "adobe": self = .adobe
        default: self = .brickRed
        }
    }
}

public enum RoofKind: Hashable {
    case flat, tile, metal
}

public enum LotKind: Hashable {
    case plaza, lawn, lotAsphalt, concrete, none
}

public struct BuildingSpec: Equatable {
    public var x: Float
    public var z: Float
    public var w: Float
    public var d: Float
    public var height: Float
    public var style: FacadeStyle
    public var roof: RoofKind
    public var podium: Bool

    public init(x: Float, z: Float, w: Float, d: Float, height: Float, style: FacadeStyle, roof: RoofKind = .flat, podium: Bool = false) {
        self.x = x
        self.z = z
        self.w = w
        self.d = d
        self.height = height
        self.style = style
        self.roof = roof
        self.podium = podium
    }
}

/// Axis-aligned road surface piece.
public struct RoadStrip: Equatable {
    public var minX: Float
    public var maxX: Float
    public var minZ: Float
    public var maxZ: Float

    public init(minX: Float, maxX: Float, minZ: Float, maxZ: Float) {
        self.minX = minX
        self.maxX = maxX
        self.minZ = minZ
        self.maxZ = maxZ
    }
}

public struct BlockSurface: Equatable {
    public var i: Int
    public var j: Int
    public var bounds: BlockBounds
    public var district: District
    public var lotKind: LotKind
    public var lotInset: Float
}

public struct ContainerSpec: Equatable {
    public var x: Float
    public var z: Float
    public var w: Float
    public var d: Float
    public var y0: Float
    public var height: Float
    public var colorIndex: Int
}

public struct CityModel {
    public var buildings: [BuildingSpec]
    public var roads: [RoadStrip]
    public var blocks: [BlockSurface]
    public var containers: [ContainerSpec]
    public var colliders: [AABB]
    public var specialSites: [SpecialSite]
    public var spawn: Vec3
}
