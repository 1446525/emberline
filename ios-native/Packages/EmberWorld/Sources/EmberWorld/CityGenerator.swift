// City generator: first native port of the layout rules in src/world/city.ts.
// Districts, road strips, block surfaces, buildings, containers and colliders are
// generated from the same hash seeds and size formulas as the web build, so the
// native city matches the map the QA scripts and missions already use.
import Foundation
import EmberCore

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

public func cityDistrict(_ x: Float, _ z: Float) -> District {
    if z > 3000 && x < -1300 { return .harbor }
    if x < -3000 && z > 1300 && z <= 3000 { return .foundry }
    if x < -3000 && z <= 1300 { return .vesper }
    if x < -700 && x >= -2800 && z < 1050 { return .northgate }
    let ex = (x + 2100) / 760
    let ez = (z - 1750) / 640
    let e = ex * ex + ez * ez
    if e < 1 { return .downtown }
    if e < 1.5 { return .midtown }
    if x > -1360 && z > 1000 && z <= 3100 { return .marisol }
    return .heights
}

public func districtAtPoint(_ x: Float, _ z: Float) -> String {
    if z < CityConfig.minZ {
        if z < -1150 && z > -1650 && x > 580 && x < 1220 { return "Pinehaven" }
        return "Pinehaven Countryside"
    }
    if x > CityConfig.maxX {
        let rx = x - 1900, rz = z - 1420
        if rx * rx + rz * rz < 520 * 520 { return "Rustwater" }
        let ax = x - 3340, az = z - 800
        if ax * ax + az * az < 420 * 420 { return "Rustwater Airstrip" }
        let fx = x - 3300, fz = z - 2540
        if fx * fx + fz * fz < 340 * 340 { return "Old Refinery" }
        return "Rustwater Desert"
    }
    return districtLabel(cityDistrict(x, z))
}

public enum CityGenerator {
    private struct Raw {
        var buildings: [BuildingSpec] = []
        var containers: [ContainerSpec] = []

        mutating func add(x: Float, z: Float, w: Float, d: Float, h: Float, style: FacadeStyle, roof: RoofKind = .flat, podium: Bool = false) {
            buildings.append(BuildingSpec(x: x, z: z, w: w, d: d, height: h, style: style, roof: roof, podium: podium))
        }

        mutating func container(x: Float, z: Float, w: Float, d: Float, y0: Float, h: Float, color: Int) {
            containers.append(ContainerSpec(x: x, z: z, w: w, d: d, y0: y0, height: h, colorIndex: color))
        }
    }

    public static func generate() -> CityModel {
        var roads: [RoadStrip] = []

        // Horizontal roads: along z line j, between x lines i and i+1.
        for j in 0...CityConfig.lines {
            let half = cityRoadHalf(j, axis: .z)
            let z = cityZLine(j)
            for i in 0..<CityConfig.lines {
                guard cityNodeExists(i, j), cityNodeExists(i + 1, j) else { continue }
                let xL = cityXLine(i), xR = cityXLine(i + 1)
                if inHarborWater((xL + xR) * 0.5, z) { continue }
                roads.append(RoadStrip(
                    minX: xL - cityRoadHalf(i, axis: .x),
                    maxX: xR + cityRoadHalf(i + 1, axis: .x),
                    minZ: z - half, maxZ: z + half
                ))
            }
        }

        // Vertical roads: along x line i, between z lines j and j+1.
        for i in 0...CityConfig.lines {
            let half = cityRoadHalf(i, axis: .x)
            let x = cityXLine(i)
            for j in 0..<CityConfig.lines {
                guard cityNodeExists(i, j), cityNodeExists(i, j + 1) else { continue }
                let zT = cityZLine(j), zB = cityZLine(j + 1)
                if inHarborWater(x, (zT + zB) * 0.5) { continue }
                roads.append(RoadStrip(
                    minX: x - half, maxX: x + half,
                    minZ: zT - cityRoadHalf(j, axis: .z),
                    maxZ: zB + cityRoadHalf(j + 1, axis: .z)
                ))
            }
        }

        var raw = Raw()
        var blocks: [BlockSurface] = []

        for i in 0..<CityConfig.lines {
            for j in 0..<CityConfig.lines {
                let b = blockBounds(i, j)
                if b.water { continue }
                let district = cityDistrict(b.cx, b.cz)
                // Lot surface per district (plaza, lawn or asphalt yard).
                let lot: (LotKind, Float)
                switch district {
                case .downtown, .midtown, .marisol, .heights: lot = (.plaza, 12)
                case .northgate, .vesper: lot = (.lawn, 8)
                case .harbor, .foundry: lot = (.lotAsphalt, 4)
                }
                blocks.append(BlockSurface(i: i, j: j, bounds: b, district: district, lotKind: lot.0, lotInset: lot.1))

                if let site = specialSiteAtBlock(i, j) {
                    raw.add(x: site.centerX, z: site.centerZ, w: site.width, d: site.depth, h: site.height,
                            style: site.facadeStyle, roof: .flat)
                    continue
                }
                buildBlock(&raw, b, district)
            }
        }

        // Colliders for buildings, tower podiums and containers.
        var colliders: [AABB] = []
        colliders.reserveCapacity(raw.buildings.count + raw.containers.count)
        for bld in raw.buildings {
            colliders.append(AABB(x: bld.x, z: bld.z, w: bld.w, d: bld.d, y0: 0, h: bld.height))
            if bld.podium {
                colliders.append(AABB(x: bld.x, z: bld.z, w: bld.w + 8, d: bld.d + 8, y0: 0, h: 8))
            }
        }
        for c in raw.containers {
            colliders.append(AABB(x: c.x, z: c.z, w: c.w, d: c.d, y0: c.y0, h: c.height))
        }

        return CityModel(
            buildings: raw.buildings, roads: roads, blocks: blocks, containers: raw.containers,
            colliders: colliders, specialSites: specialSites,
            spawn: Vec3(GameConfig.spawn.x, 0, GameConfig.spawn.z)
        )
    }

    // MARK: - Blocks

    private static func buildBlock(_ r: inout Raw, _ b: BlockBounds, _ district: District) {
        switch district {
        case .downtown: buildDowntown(&r, b)
        case .midtown: buildMidtown(&r, b)
        case .marisol: buildMarisol(&r, b)
        case .heights: buildHeights(&r, b)
        case .northgate: buildNorthgate(&r, b)
        case .vesper: buildVesper(&r, b)
        case .foundry: buildFoundry(&r, b)
        case .harbor: buildHarbor(&r, b)
        }
    }

    private static func buildDowntown(_ r: inout Raw, _ b: BlockBounds) {
        let lw = b.lotMaxX - b.lotMinX, ld = b.lotMaxZ - b.lotMinZ
        let i = b.i, j = b.j
        let r1 = hash2(i, j, 1101), r2 = hash2(i, j, 1102), r3 = hash2(i, j, 1103)
        let glassStyles: [FacadeStyle] = [.glassDark, .glassBlue, .decoStone, .glassDark, .glassBlue, .concrete]
        if r1 < 0.7 {
            let w = 56 + r2 * 22, d = 54 + r3 * 22
            let h = 88 + hash2(i, j, 1104) * 128
            let style = pick(glassStyles, hash2(i, j, 1105))
            r.add(x: b.cx, z: b.cz, w: w, d: d, h: h, style: style, podium: r2 > 0.35)
        } else {
            let w = 42 + r2 * 14, d = 44 + r3 * 14
            let h1 = 72 + hash2(i, j, 1110) * 80
            let h2 = 62 + hash2(i, j, 1111) * 85
            let st1 = pick(glassStyles, hash2(i, j, 1112))
            let st2 = pick(glassStyles, hash2(i, j, 1113))
            let ox = lw * 0.22, oz = ld * 0.2
            r.add(x: b.cx - ox, z: b.cz - oz, w: w, d: d, h: h1, style: st1)
            r.add(x: b.cx + ox, z: b.cz + oz, w: w, d: d, h: h2, style: st2, podium: r3 > 0.5)
        }
    }

    private static func buildMidtown(_ r: inout Raw, _ b: BlockBounds) {
        let lw = b.lotMaxX - b.lotMinX, ld = b.lotMaxZ - b.lotMinZ
        let i = b.i, j = b.j
        let r1 = hash2(i, j, 2101), r2 = hash2(i, j, 2102), r3 = hash2(i, j, 2103)
        let styles: [FacadeStyle] = [.concrete, .brickRed, .glassBlue, .decoStone, .brownstone, .concrete, .glassDark]
        if r1 < 0.16 {
            // Parking lot with a small kiosk.
            r.add(x: b.lotMaxX - 10, z: b.lotMinZ + 10, w: 8, d: 7, h: 3.4, style: .concrete)
            return
        }
        if r1 < 0.36 {
            let w = 46 + r2 * 16, d = 46 + r3 * 14
            let h = 58 + r1 * 90
            r.add(x: b.cx, z: b.cz, w: w, d: d, h: h, style: pick(styles, hash2(i, j, 2105)), podium: true)
            return
        }
        // Two mixed-use buildings with a small courtyard.
        let x1 = b.lotMinX + lw * 0.33, z1 = b.lotMinZ + ld * 0.25
        let x2 = b.lotMinX + lw * 0.68, z2 = b.lotMaxZ - ld * 0.25
        r.add(x: x1, z: z1, w: lw * 0.6, d: ld * 0.42, h: 17 + r2 * 34, style: pick(styles, hash2(i, j, 2110)))
        r.add(x: x2, z: z2, w: lw * 0.56, d: ld * 0.42, h: 15 + r3 * 31, style: pick(styles, hash2(i, j, 2111)))
    }

    private static func buildMarisol(_ r: inout Raw, _ b: BlockBounds) {
        let lw = b.lotMaxX - b.lotMinX, ld = b.lotMaxZ - b.lotMinZ
        let i = b.i, j = b.j
        let r1 = hash2(i, j, 3101), r2 = hash2(i, j, 3102), r3 = hash2(i, j, 3103)
        let styles: [FacadeStyle] = [.stucco, .stuccoBlue, .stuccoCoral, .brickRed, .brownstone, .stucco, .concrete]
        let hN = 11 + r1 * 11, hS = 11 + r2 * 12
        let split = r3 > 0.45
        let wN = split ? lw * 0.42 : lw * 0.76
        let xN = b.lotMinX + lw * 0.25
        let xS = b.lotMinX + lw * (split ? 0.68 : 0.62)
        let wS = split ? lw * 0.46 : lw * 0.66
        let dRow = ld * 0.34
        let zN = b.lotMinZ + dRow * 0.5, zS = b.lotMaxZ - dRow * 0.5
        r.add(x: xN, z: zN, w: wN, d: dRow, h: hN, style: pick(styles, hash2(i, j, 3110)))
        if split {
            r.add(x: b.lotMinX + lw * 0.8, z: zN, w: lw * 0.32, d: dRow, h: 10 + r3 * 10, style: .brickRed)
        }
        r.add(x: xS, z: zS, w: wS, d: dRow, h: hS, style: pick(styles, hash2(i, j, 3111)))
        let sideX = r1 > 0.5 ? b.lotMinX + lw * 0.86 : b.lotMinX + lw * 0.14
        r.add(x: sideX, z: b.cz, w: lw * 0.24, d: ld * 0.22, h: 9 + r2 * 8, style: pick(styles, hash2(i, j, 3113)))
    }

    private static func buildHeights(_ r: inout Raw, _ b: BlockBounds) {
        let lw = b.lotMaxX - b.lotMinX, ld = b.lotMaxZ - b.lotMinZ
        let i = b.i, j = b.j
        let r1 = hash2(i, j, 4101), r2 = hash2(i, j, 4102), r3 = hash2(i, j, 4103)
        if r1 < 0.2 {
            r.add(x: b.cx, z: b.cz, w: 44 + r2 * 10, d: 42 + r3 * 10, h: 62 + r1 * 160, style: .glassBlue, podium: true)
            return
        }
        let brickStyles: [FacadeStyle] = [.brickRed, .brownstone, .concrete, .brickRed, .brownstone, .decoStone]
        r.add(x: b.lotMinX + lw * 0.32, z: b.lotMinZ + ld * 0.25, w: lw * 0.58, d: ld * 0.42, h: 14 + r2 * 22, style: pick(brickStyles, r2))
        r.add(x: b.lotMinX + lw * 0.66, z: b.lotMaxZ - ld * 0.25, w: lw * 0.54, d: ld * 0.42, h: 14 + r3 * 20, style: pick(brickStyles, r3))
        r.add(x: b.lotMinX + lw * 0.86, z: b.cz, w: lw * 0.2, d: ld * 0.3, h: 11 + r1 * 12, style: pick(brickStyles, r1))
    }

    private static func buildNorthgate(_ r: inout Raw, _ b: BlockBounds) {
        let lw = b.lotMaxX - b.lotMinX, ld = b.lotMaxZ - b.lotMinZ
        let i = b.i, j = b.j
        let r1 = hash2(i, j, 5101)
        if r1 < 0.1 { return } // Neighbourhood pocket park: lawn only.
        if r1 < 0.24 {
            // Strip mall / small school block.
            r.add(x: b.cx, z: b.lotMinZ + ld * 0.27, w: lw * 0.74, d: ld * 0.4, h: 7.2, style: .brickRed)
            return
        }
        // Four suburban houses with lawns.
        let styles: [FacadeStyle] = [.houseBlue, .houseSage, .houseCream, .houseRose, .brickRed]
        for q in 0..<4 {
            let qx: Float = q % 2 == 0 ? 0.27 : 0.73
            let qz: Float = q < 2 ? 0.27 : 0.73
            let h4 = hash2(i * 4 + q, j, 5120)
            let h5 = hash2(i, j * 4 + q, 5121)
            let h6 = hash2(i * 7 + q, j * 5 + q, 5122)
            let x = b.lotMinX + lw * (qx + (h4 - 0.5) * 0.06)
            let z = b.lotMinZ + ld * (qz + (h5 - 0.5) * 0.06)
            let w = 11 + h4 * 4.2
            let d = 10.5 + h5 * 3.8
            let twoStory = h6 > 0.42
            let wallH: Float = twoStory ? 6.0 : 3.6
            let idx = (q + Int(h6 * 3) + q) % styles.count
            r.add(x: x, z: z, w: w, d: d, h: wallH, style: styles[idx], roof: .tile)
        }
    }

    private static func buildVesper(_ r: inout Raw, _ b: BlockBounds) {
        let lw = b.lotMaxX - b.lotMinX, ld = b.lotMaxZ - b.lotMinZ
        let i = b.i, j = b.j
        let r1 = hash2(i, j, 6101)
        let styles: [FacadeStyle] = [.stucco, .houseCream, .decoStone, .houseSage, .brownstone]
        let baseIdx = Int(r1 * 5)
        for k in 0..<2 {
            let h1 = hash2(i * 2 + k, j, 6110)
            let h2 = hash2(i, j * 2 + k, 6111)
            let x = b.lotMinX + lw * (k == 0 ? 0.3 : 0.72)
            let z = b.lotMinZ + ld * (k == 0 ? 0.32 : 0.7)
            let w = 18 + h1 * 6
            let d = 15 + h2 * 5
            let h: Float = 6.8 + (h1 > 0.45 ? 3.2 : 0)
            let idx = (k * 2 + baseIdx) % styles.count
            r.add(x: x, z: z, w: w, d: d, h: h, style: styles[idx], roof: .tile)
        }
    }

    private static func buildFoundry(_ r: inout Raw, _ b: BlockBounds) {
        let lw = b.lotMaxX - b.lotMinX, ld = b.lotMaxZ - b.lotMinZ
        let i = b.i, j = b.j
        let r1 = hash2(i, j, 7101), r2 = hash2(i, j, 7102), r3 = hash2(i, j, 7103)
        let styles: [FacadeStyle] = [.metal, .brickDark, .concrete, .brickDark, .metal]
        let w = lw * (0.56 + r1 * 0.1), d = ld * (0.5 + r2 * 0.12)
        let sx = b.lotMinX + lw * 0.36, sz = b.cz + (r3 - 0.5) * ld * 0.1
        r.add(x: sx, z: sz, w: w, d: d, h: 9 + r1 * 7, style: pick(styles, r2), roof: .metal)
        appendContainers(&r, b, count: 3, colorSeed: r1)
    }

    private static func buildHarbor(_ r: inout Raw, _ b: BlockBounds) {
        let lw = b.lotMaxX - b.lotMinX, ld = b.lotMaxZ - b.lotMinZ
        let i = b.i, j = b.j
        let r1 = hash2(i, j, 8101), r2 = hash2(i, j, 8102), r3 = hash2(i, j, 8103)
        let styles: [FacadeStyle] = [.metal, .brickRed, .brickDark, .concrete, .metal]
        let w = lw * 0.62, d = ld * 0.5
        let wx = b.lotMinX + lw * 0.35
        let wz = b.lotMinZ + ld * 0.32 + (r3 - 0.5) * 8
        r.add(x: wx, z: wz, w: w, d: d, h: 8 + r1 * 6, style: pick(styles, r2), roof: .metal)
        let stacks = 2 + (r3 > 0.5 ? 1 : 0)
        appendContainers(&r, b, count: stacks, colorSeed: r1)
    }

    /// Container stacks along the east edge of a harbor or foundry lot.
    private static func appendContainers(_ r: inout Raw, _ b: BlockBounds, count: Int, colorSeed: Float) {
        let i = b.i, j = b.j
        for s in 0..<count {
            let cx = b.lotMaxX - 9 - Float(s % 2) * 8
            let cz = b.lotMinZ + 14 + Float(s) * 18 + colorSeed * 5
            let levels = Swift.min(3, 1 + Int(hash2(i * 3 + s, j, 8110) * 3))
            for l in 0..<levels {
                let color = (s + l + Int(colorSeed * 5)) % 5
                let along = hash2(i + s, j + l, 8111) > 0.5
                let y0 = Float(l) * 2.6
                if along {
                    r.container(x: cx, z: cz, w: 6.1, d: 2.45, y0: y0, h: 2.58, color: color)
                } else {
                    r.container(x: cx, z: cz, w: 2.45, d: 6.1, y0: y0, h: 2.58, color: color)
                }
            }
        }
    }
}
