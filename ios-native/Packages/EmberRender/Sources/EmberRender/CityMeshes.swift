// Turns the fixed CityModel into merged static GPU meshes (one per material):
// ground, bay water, road ribbons with lane markings, zebra crossings, raised kerbs
// and pavements, 190 individual buildings with cornices / awnings / signs / setbacks /
// rooftop units, and street props (lamps, trees, benches, hydrants, containers, fountain).
import Foundation
import Metal
import EmberCore
import EmberWorld

enum SceneMaterial: Hashable {
    case ground, asphalt, sidewalk, curb, plaza, lawn, water
    case markingWhite, markingYellow, crosswalk
    case roofFlat, roofTile, roofMetal, trim, trimDark
    case storefront, door
    case awning(UInt8), sign(UInt8)
    case lampPole, lampGlow, treeTrunk, treeLeavesA, treeLeavesB, benchWood, hydrantRed
    case fountainStone, fountainWater
    case container(UInt8)
    case facade(FacadeStyle)
}

extension SceneMaterial {
    func descriptor(in textures: TextureLibrary) -> MaterialDescriptor {
        func surface(_ name: String, tint: SIMD4<Float> = SIMD4<Float>(1, 1, 1, 1), roughness: Float, metallic: Float = 0, tiling: Float = 1, normalStrength: Float = 1, aoStrength: Float = 1) -> MaterialDescriptor {
            let s = textures.surface(name)
            return MaterialDescriptor(albedo: s.albedo, normal: s.normal, emissive: nil, baseColor: tint, roughness: roughness, metallic: metallic, hasAlbedo: s.hasAlbedo, hasNormal: s.hasNormal, emissiveStrength: 0, orm: s.orm, hasORM: s.hasORM, tiling: tiling, normalStrength: normalStrength, aoStrength: aoStrength)
        }
        func detail(_ name: String, tint: SIMD4<Float>, roughness: Float, metallic: Float = 0, tiling: Float = 1, normalStrength: Float = 1) -> MaterialDescriptor {
            let s = textures.detail(name)
            return MaterialDescriptor(albedo: s.albedo, normal: s.normal, emissive: nil, baseColor: tint, roughness: roughness, metallic: metallic, hasAlbedo: s.hasAlbedo, hasNormal: s.hasNormal, emissiveStrength: 0, orm: s.orm, hasORM: s.hasORM, tiling: tiling, normalStrength: normalStrength)
        }
        func solid(_ r: Float, _ g: Float, _ b: Float, roughness: Float, metallic: Float = 0, emissive: Float = 0) -> MaterialDescriptor {
            MaterialDescriptor(albedo: textures.white, normal: nil, emissive: emissive > 0 ? textures.white : nil, baseColor: SIMD4<Float>(r, g, b, 1), roughness: roughness, metallic: metallic, hasAlbedo: false, hasNormal: false, emissiveStrength: emissive)
        }
        switch self {
        case .ground:
            // UVs are 1/20 m: tiling 8 makes the 2.51 m grass scan repeat every 2.5 m.
            return surface("ground", tint: SIMD4<Float>(0.90, 0.92, 0.84, 1), roughness: 1.0, tiling: 8.0)
        case .asphalt:
            // Damp street: the scanned asphalt roughness map (mean 0.77) is scaled to ~0.45
            // so the reflection pass still shows on the road.
            return surface("asphalt", tint: SIMD4<Float>(0.95, 0.95, 0.98, 1), roughness: 0.58, tiling: 3.0)
        case .sidewalk:
            return surface("sidewalk", roughness: 0.9, tiling: 2.2)
        case .curb:
            return surface("concrete", tint: SIMD4<Float>(0.86, 0.86, 0.84, 1), roughness: 1.0, tiling: 1.5)
        case .plaza:
            return surface("plaza", tint: SIMD4<Float>(0.96, 0.94, 0.90, 1), roughness: 0.9, tiling: 2.9)
        case .lawn:
            return surface("lawn", tint: SIMD4<Float>(0.95, 0.97, 0.90, 1), roughness: 1.0, tiling: 8.0)
        case .water:
            return solid(0.035, 0.105, 0.15, roughness: 0.07, metallic: 0.35)
        case .markingWhite:
            return solid(0.86, 0.86, 0.82, roughness: 0.5)
        case .markingYellow:
            return solid(0.88, 0.62, 0.08, roughness: 0.5)
        case .crosswalk:
            return solid(0.88, 0.88, 0.84, roughness: 0.55)
        case .roofFlat:
            return surface("concrete", tint: SIMD4<Float>(0.46, 0.47, 0.49, 1), roughness: 1.0, tiling: 3.0)
        case .roofTile:
            return surface("rooftile", roughness: 1.0, tiling: 5.0)
        case .roofMetal:
            return surface("roofmetal", roughness: 0.85, metallic: 0.15, tiling: 4.0, normalStrength: 0.8)
        case .trim:
            return surface("concrete", tint: SIMD4<Float>(0.94, 0.90, 0.82, 1), roughness: 1.0, tiling: 1.5)
        case .trimDark:
            return surface("concrete", tint: SIMD4<Float>(0.34, 0.33, 0.32, 1), roughness: 1.0, tiling: 1.5)
        case .storefront:
            return solid(0.04, 0.07, 0.10, roughness: 0.08, metallic: 0.2, emissive: 0.0)
        case .door:
            return surface("wood", tint: SIMD4<Float>(0.32, 0.20, 0.12, 1), roughness: 0.9, tiling: 1.0)
        case .awning(let i):
            let colors: [(Float, Float, Float)] = [(0.62, 0.10, 0.08), (0.08, 0.36, 0.22), (0.10, 0.24, 0.52), (0.82, 0.36, 0.08)]
            let c = colors[Int(i) % colors.count]
            // Canvas awnings: scanned cotton weave, tinted per awning, tiled for cloth scale.
            return detail("cotton", tint: SIMD4<Float>(c.0, c.1, c.2, 1), roughness: 1.0, tiling: 5.0, normalStrength: 1.5)
        case .sign(let i):
            let colors: [(Float, Float, Float)] = [(1.0, 0.72, 0.32), (0.45, 0.82, 1.0), (1.0, 0.32, 0.24)]
            let c = colors[Int(i) % colors.count]
            return MaterialDescriptor(albedo: textures.white, normal: nil, emissive: textures.white, baseColor: SIMD4<Float>(c.0 * 0.35, c.1 * 0.35, c.2 * 0.35, 1), roughness: 0.5, metallic: 0, hasAlbedo: false, hasNormal: false, emissiveStrength: 1.5, emissiveColor: SIMD4<Float>(c.0, c.1, c.2, 1))
        case .lampPole:
            return detail("metal", tint: SIMD4<Float>(0.13, 0.14, 0.155, 1), roughness: 0.7, tiling: 2.0)
        case .lampGlow:
            return solid(1.0, 0.82, 0.55, roughness: 0.4, emissive: 4.0)
        case .treeTrunk:
            return surface("bark", tint: SIMD4<Float>(0.82, 0.74, 0.64, 1), roughness: 1.0, tiling: 2.0)
        case .treeLeavesA:
            // Dense foliage clumps: leafy grass scan tiled over the canopy, tinted deep green.
            return surface("lawn", tint: SIMD4<Float>(0.52, 0.70, 0.42, 1), roughness: 1.0, tiling: 4.0, normalStrength: 1.2)
        case .treeLeavesB:
            return surface("lawn", tint: SIMD4<Float>(0.70, 0.84, 0.52, 1), roughness: 1.0, tiling: 4.0, normalStrength: 1.2)
        case .benchWood:
            return surface("wood", tint: SIMD4<Float>(0.92, 0.80, 0.64, 1), roughness: 1.0, tiling: 1.0)
        case .hydrantRed:
            return detail("paint", tint: SIMD4<Float>(0.72, 0.09, 0.07, 1), roughness: 0.75, tiling: 2.0, normalStrength: 0.7)
        case .fountainStone:
            return surface("concrete", tint: SIMD4<Float>(0.88, 0.85, 0.78, 1), roughness: 1.0, tiling: 1.5)
        case .fountainWater:
            return solid(0.10, 0.30, 0.42, roughness: 0.05, metallic: 0.3, emissive: 0.15)
        case .container(let i):
            let colors: [(Float, Float, Float)] = [(0.07, 0.20, 0.42), (0.46, 0.10, 0.08), (0.70, 0.30, 0.07), (0.05, 0.34, 0.36), (0.12, 0.32, 0.15)]
            let c = colors[Int(i) % colors.count]
            // Painted corrugated steel: scanned corrugated iron normal / roughness, tinted.
            return surface("roofmetal", tint: SIMD4<Float>(c.0, c.1, c.2, 1), roughness: 0.9, metallic: 0.2, tiling: 3.0, normalStrength: 0.7)
        case .facade(let style):
            let pair = textures.facade(style)
            let glass = style == .glassDark || style == .glassBlue
            return MaterialDescriptor(
                albedo: pair.albedo, normal: pair.normal, emissive: pair.emissive,
                baseColor: SIMD4<Float>(1, 1, 1, 1), roughness: glass ? 0.28 : 0.78, metallic: glass ? 0.25 : 0,
                hasAlbedo: true, hasNormal: pair.normal != nil, emissiveStrength: 1.6
            )
        }
    }
}

private struct LocalParts {
    var builders: [SceneMaterial: GeometryBuilder] = [:]

    mutating func add(_ material: SceneMaterial, _ body: (inout GeometryBuilder) -> Void) {
        var g = builders[material] ?? GeometryBuilder()
        body(&g)
        builders[material] = g
    }

    func append(to buckets: inout [SceneMaterial: GeometryBuilder], transform: Mat4) {
        for (mat, g) in builders where !g.isEmpty {
            var bucket = buckets[mat] ?? GeometryBuilder()
            bucket.append(g.mesh, transform: transform)
            buckets[mat] = bucket
        }
    }
}

enum WorldMeshBuilder {
    static func build(city: CityModel, device: MTLDevice) -> [(material: SceneMaterial, mesh: StaticMesh)] {
        var buckets: [SceneMaterial: GeometryBuilder] = [:]
        let RA = Vec2(FixedCityConfig.roundaboutX, FixedCityConfig.roundaboutZ)
        let raOut = FixedCityConfig.roundaboutOuter
        let raIn = FixedCityConfig.roundaboutInner

        // 1. Ground plate, bay water and paved city base.
        buckets[.ground, default: GeometryBuilder()].addHorizontalQuad(minX: -700, maxX: 700, minZ: -700, maxZ: 700, y: -0.07, uvScale: 1.0 / 20.0)
        buckets[.water, default: GeometryBuilder()].addHorizontalQuad(
            minX: FixedCityConfig.waterMinX - 260, maxX: 760, minZ: FixedCityConfig.waterMinZ - 4, maxZ: 760, y: 0.02, uvScale: 1.0 / 30.0
        )
        buckets[.plaza, default: GeometryBuilder()].addHorizontalQuad(
            minX: FixedCityConfig.minX - 20, maxX: FixedCityConfig.maxX + 20,
            minZ: FixedCityConfig.minZ - 20, maxZ: FixedCityConfig.maxZ + 20, y: 0.008, uvScale: 1.0 / 6.0
        )
        // A quay wall along the bay edge.
        buckets[.curb, default: GeometryBuilder()].addBox(
            minX: FixedCityConfig.waterMinX - 0.8, maxX: FixedCityConfig.waterMinX, minZ: FixedCityConfig.waterMinZ - 4,
            maxZ: FixedCityConfig.maxZ + 30, y0: -0.5, y1: 0.35
        )

        // 2. Roads, lane markings and zebra crossings.
        for road in city.roads {
            buckets[.asphalt, default: GeometryBuilder()].addRibbon(points: road.points, halfWidth: road.halfWidth, y: 0.035, uvScale: 1.0 / 9.0, closed: road.closed)
            if road.kind == .roundabout {
                var m = buckets[.markingWhite] ?? GeometryBuilder()
                let n = 28
                var dashPts: [Vec2] = []
                for i in 0..<n {
                    let a = Float(i) / Float(n) * Float.pi * 2
                    dashPts.append(Vec2(RA.x + fcos(a) * 17.75, RA.y + fsin(a) * 17.75))
                }
                addDashes(&m, points: dashPts, closed: true, offset: 0, halfWidth: 0.08, y: 0.055, dash: 2.6, gap: 3.2, skipRoundabout: nil)
                addSolidLine(&m, points: dashPts, closed: true, offset: 5.2, halfWidth: 0.09, y: 0.05, skipRoundabout: nil)
                addSolidLine(&m, points: dashPts, closed: true, offset: -5.6, halfWidth: 0.09, y: 0.05, skipRoundabout: nil)
                buckets[.markingWhite] = m
                continue
            }
            var mw = buckets[.markingWhite] ?? GeometryBuilder()
            var my = buckets[.markingYellow] ?? GeometryBuilder()
            let edge = road.halfWidth - 0.42
            addSolidLine(&mw, points: road.points, closed: road.closed, offset: edge, halfWidth: 0.09, y: 0.052, skipRoundabout: RA)
            addSolidLine(&mw, points: road.points, closed: road.closed, offset: -edge, halfWidth: 0.09, y: 0.052, skipRoundabout: RA)
            if road.lanes >= 4 {
                addSolidLine(&my, points: road.points, closed: road.closed, offset: 0.20, halfWidth: 0.075, y: 0.054, skipRoundabout: RA)
                addSolidLine(&my, points: road.points, closed: road.closed, offset: -0.20, halfWidth: 0.075, y: 0.054, skipRoundabout: RA)
                let lane = road.halfWidth * 0.5
                addDashes(&mw, points: road.points, closed: road.closed, offset: lane, halfWidth: 0.075, y: 0.054, dash: 2.8, gap: 4.4, skipRoundabout: RA)
                addDashes(&mw, points: road.points, closed: road.closed, offset: -lane, halfWidth: 0.075, y: 0.054, dash: 2.8, gap: 4.4, skipRoundabout: RA)
            } else {
                addDashes(&mw, points: road.points, closed: road.closed, offset: 0, halfWidth: 0.075, y: 0.054, dash: 2.8, gap: 4.4, skipRoundabout: RA)
            }
            buckets[.markingWhite] = mw
            buckets[.markingYellow] = my
        }
        var cw = buckets[.crosswalk] ?? GeometryBuilder()
        for cross in crosswalks {
            addCrosswalk(&cw, x: cross.x, z: cross.z, yaw: cross.yaw, halfWidth: cross.halfWidth)
        }
        buckets[.crosswalk] = cw

        // 3. Raised pavements / kerbs along every road, the roundabout island and its ring.
        for road in city.roads where road.kind != .roundabout {
            var sw = buckets[.sidewalk] ?? GeometryBuilder()
            sw.addCurb(points: road.points, halfWidth: road.halfWidth, side: 1, width: 4.0, y: 0.02, height: 0.13, uvScale: 1.0 / 4.0, closed: road.closed)
            sw.addCurb(points: road.points, halfWidth: road.halfWidth, side: -1, width: 4.0, y: 0.02, height: 0.13, uvScale: 1.0 / 4.0, closed: road.closed)
            buckets[.sidewalk] = sw
        }
        do {
            var ring: [Vec2] = []
            for i in 0..<36 {
                let a = Float(i) / 36 * Float.pi * 2
                ring.append(Vec2(RA.x + fcos(a) * (raOut + 2.2), RA.y + fsin(a) * (raOut + 2.2)))
            }
            var sw = buckets[.sidewalk] ?? GeometryBuilder()
            sw.addRibbon(points: ring, halfWidth: 2.2, y: 0.11, uvScale: 1.0 / 4.0, closed: true)
            buckets[.sidewalk] = sw
            var curb = buckets[.curb] ?? GeometryBuilder()
            curb.addCylinder(center: Vec3(RA.x, 0.11, RA.y), radiusBottom: raIn, radiusTop: raIn, height: 0.22, segments: 28, axis: .y, caps: true)
            buckets[.curb] = curb
            var lawn = buckets[.lawn] ?? GeometryBuilder()
            lawn.addCylinder(center: Vec3(RA.x, 0.19, RA.y), radiusBottom: raIn - 0.7, radiusTop: raIn - 0.7, height: 0.14, segments: 28, axis: .y, caps: true)
            buckets[.lawn] = lawn
        }

        // 4. Buildings.
        for b in city.buildings {
            var local = LocalParts()
            buildBuilding(b, into: &local)
            local.append(to: &buckets, transform: Mat4.transform(Vec3(b.x, 0, b.z), yaw: b.yaw))
        }

        // 5. Street props and containers.
        for p in city.props {
            var local = LocalParts()
            switch p.kind {
            case .lamp: buildLamp(&local)
            case .tree: buildTree(&local, scale: p.scale)
            case .bench: buildBench(&local)
            case .hydrant: buildHydrant(&local)
            case .container: buildContainer(&local, scale: p.scale)
            case .fountain: buildFountain(&local)
            }
            local.append(to: &buckets, transform: Mat4.transform(Vec3(p.x, 0, p.z), yaw: p.yaw))
        }

        var result: [(material: SceneMaterial, mesh: StaticMesh)] = []
        for (material, builder) in buckets {
            if let mesh = MeshFactory.makeMesh(builder, device: device) {
                result.append((material, mesh))
            }
        }
        result.sort { "\($0.material)".localizedStandardCompare("\($1.material)") == .orderedAscending }
        return result
    }

    // MARK: - Markings

    private struct Crossing { let x: Float; let z: Float; let yaw: Float; let halfWidth: Float }

    private static let crosswalks: [Crossing] = [
        // Around the roundabout.
        Crossing(x: 30, z: -10, yaw: Float.pi / 2, halfWidth: 9), Crossing(x: -30, z: -10, yaw: Float.pi / 2, halfWidth: 9),
        Crossing(x: 0, z: -40, yaw: 0, halfWidth: 9), Crossing(x: 0, z: 20, yaw: 0, halfWidth: 9),
        // Marisol Avenue junctions.
        Crossing(x: 0, z: 58, yaw: 0, halfWidth: 9), Crossing(x: 0, z: 82, yaw: 0, halfWidth: 9),
        Crossing(x: -13, z: 70, yaw: Float.pi / 2, halfWidth: 7), Crossing(x: 13, z: 70, yaw: Float.pi / 2, halfWidth: 7),
        Crossing(x: 0, z: -102, yaw: 0, halfWidth: 9), Crossing(x: 0, z: -78, yaw: 0, halfWidth: 9),
        Crossing(x: -12, z: -90, yaw: Float.pi / 2, halfWidth: 6), Crossing(x: 12, z: -90, yaw: Float.pi / 2, halfWidth: 6),
        Crossing(x: 0, z: -172, yaw: 0, halfWidth: 9), Crossing(x: 0, z: -148, yaw: 0, halfWidth: 9),
        Crossing(x: -12, z: -160, yaw: Float.pi / 2, halfWidth: 6), Crossing(x: 12, z: -160, yaw: Float.pi / 2, halfWidth: 6),
        // Grand Avenue junctions east of the roundabout.
        Crossing(x: 78, z: -10, yaw: Float.pi / 2, halfWidth: 9), Crossing(x: 102, z: -10, yaw: Float.pi / 2, halfWidth: 9),
        Crossing(x: 90, z: 2, yaw: 0, halfWidth: 6), Crossing(x: 90, z: -22, yaw: 0, halfWidth: 6),
        Crossing(x: 158, z: -10, yaw: Float.pi / 2, halfWidth: 9), Crossing(x: 182, z: -10, yaw: Float.pi / 2, halfWidth: 9),
        Crossing(x: 170, z: 2, yaw: 0, halfWidth: 6), Crossing(x: 170, z: -22, yaw: 0, halfWidth: 6),
        // Grand Avenue junctions west of the roundabout.
        Crossing(x: -128, z: -10, yaw: Float.pi / 2, halfWidth: 9), Crossing(x: -152, z: -10, yaw: Float.pi / 2, halfWidth: 9),
        Crossing(x: -140, z: 2, yaw: 0, halfWidth: 6), Crossing(x: -140, z: -22, yaw: 0, halfWidth: 6),
        Crossing(x: -208, z: -10, yaw: Float.pi / 2, halfWidth: 9), Crossing(x: -232, z: -10, yaw: Float.pi / 2, halfWidth: 9),
        Crossing(x: -220, z: 2, yaw: 0, halfWidth: 6), Crossing(x: -220, z: -22, yaw: 0, halfWidth: 6),
        Crossing(x: -288, z: -10, yaw: Float.pi / 2, halfWidth: 9), Crossing(x: -312, z: -10, yaw: Float.pi / 2, halfWidth: 9),
        // Caligo Street junctions.
        Crossing(x: 78, z: 70, yaw: Float.pi / 2, halfWidth: 7), Crossing(x: 102, z: 70, yaw: Float.pi / 2, halfWidth: 7),
        Crossing(x: 158, z: 70, yaw: Float.pi / 2, halfWidth: 7), Crossing(x: 182, z: 70, yaw: Float.pi / 2, halfWidth: 7),
        Crossing(x: -128, z: 70, yaw: Float.pi / 2, halfWidth: 7), Crossing(x: -152, z: 70, yaw: Float.pi / 2, halfWidth: 7),
        Crossing(x: -208, z: 70, yaw: Float.pi / 2, halfWidth: 7), Crossing(x: -232, z: 70, yaw: Float.pi / 2, halfWidth: 7),
        Crossing(x: -288, z: 70, yaw: Float.pi / 2, halfWidth: 7), Crossing(x: -312, z: 70, yaw: Float.pi / 2, halfWidth: 7),
        // Harborview Road junctions.
        Crossing(x: -128, z: -160, yaw: Float.pi / 2, halfWidth: 6), Crossing(x: -152, z: -160, yaw: Float.pi / 2, halfWidth: 6),
        Crossing(x: -208, z: -160, yaw: Float.pi / 2, halfWidth: 6), Crossing(x: -232, z: -160, yaw: Float.pi / 2, halfWidth: 6),
        Crossing(x: 78, z: -160, yaw: Float.pi / 2, halfWidth: 6), Crossing(x: 102, z: -160, yaw: Float.pi / 2, halfWidth: 6),
        Crossing(x: 158, z: -160, yaw: Float.pi / 2, halfWidth: 6), Crossing(x: 182, z: -160, yaw: Float.pi / 2, halfWidth: 6),
    ]

    private static func addCrosswalk(_ b: inout GeometryBuilder, x: Float, z: Float, yaw: Float, halfWidth: Float) {
        let c = fcos(yaw), s = fsin(yaw)
        // Local frame: Z = road direction (tangent), X = across the road.
        let depth: Float = 3.0
        let barW: Float = 0.62
        let gap: Float = 1.3
        let half = halfWidth - 0.9
        var xo = -half
        while xo + barW <= half {
            let p0 = Vec3(x + (xo - 0) * c + (-depth) * s, 0.058, z - (xo) * s + (-depth) * c)
            let p1 = Vec3(x + (xo + barW) * c + (-depth) * s, 0.058, z - (xo + barW) * s + (-depth) * c)
            let p2 = Vec3(x + (xo + barW) * c + depth * s, 0.058, z - (xo + barW) * s + depth * c)
            let p3 = Vec3(x + xo * c + depth * s, 0.058, z - xo * s + depth * c)
            // Winding: normal +Y.
            b.addQuad(p0, p3, p2, p1, normal: Vec3(0, 1, 0), tangent: Vec3(c, 0, -s),
                      uv0: Vec2(0, 0), uv1: Vec2(0, 1), uv2: Vec2(1, 1), uv3: Vec2(1, 0))
            xo += gap
        }
    }

    /// Adds one flat lane-marking quad for segment a -> b, shifted sideways by `offset`.
    private static func addLineQuad(_ b: inout GeometryBuilder, ax: Float, az: Float, bx: Float, bz: Float, offset: Float, halfWidth: Float, y: Float, extend: Float) {
        let dx = bx - ax, dz = bz - az
        let len = (dx * dx + dz * dz).squareRoot()
        guard len > 1e-4 else { return }
        let tx = dx / len, tz = dz / len
        let nx = -tz, nz = tx
        let sx = ax + nx * offset - tx * extend, sz = az + nz * offset - tz * extend
        let ex = bx + nx * offset + tx * extend, ez = bz + nz * offset + tz * extend
        let hx = nx * halfWidth, hz = nz * halfWidth
        let p0 = Vec3(sx - hx, y, sz - hz), p1 = Vec3(ex - hx, y, ez - hz)
        let p2 = Vec3(ex + hx, y, ez + hz), p3 = Vec3(sx + hx, y, sz + hz)
        b.addQuad(p0, p3, p2, p1, normal: Vec3(0, 1, 0), tangent: Vec3(tx, 0, tz),
                  uv0: Vec2(0, 0), uv1: Vec2(0, 1), uv2: Vec2(1, 1), uv3: Vec2(1, 0))
    }

    private static func nearRoundabout(_ px: Float, _ pz: Float, _ ra: Vec2?, _ radius: Float) -> Bool {
        guard let ra = ra else { return false }
        let dx = px - ra.x, dz = pz - ra.y
        return dx * dx + dz * dz < radius * radius
    }

    private static func addSolidLine(_ b: inout GeometryBuilder, points: [Vec2], closed: Bool, offset: Float, halfWidth: Float, y: Float, skipRoundabout: Vec2?) {
        let n = points.count
        let count = closed ? n : n - 1
        for i in 0..<count {
            let a = points[i], c = points[(i + 1) % n]
            let mx = (a.x + c.x) * 0.5, mz = (a.y + c.y) * 0.5
            if nearRoundabout(mx, mz, skipRoundabout, 29) { continue }
            addLineQuad(&b, ax: a.x, az: a.y, bx: c.x, bz: c.y, offset: offset, halfWidth: halfWidth, y: y, extend: 0.25)
        }
    }

    private static func addDashes(_ b: inout GeometryBuilder, points: [Vec2], closed: Bool, offset: Float, halfWidth: Float, y: Float, dash: Float, gap: Float, skipRoundabout: Vec2?) {
        let n = points.count
        let count = closed ? n : n - 1
        for i in 0..<count {
            let a = points[i], c = points[(i + 1) % n]
            let dx = c.x - a.x, dz = c.y - a.y
            let len = (dx * dx + dz * dz).squareRoot()
            guard len > 1e-4 else { continue }
            let tx = dx / len, tz = dz / len
            var d: Float = 1.0
            while d + dash <= len {
                let s = d, e = d + dash
                let ax = a.x + tx * s, az = a.y + tz * s
                let bx = a.x + tx * e, bz = a.y + tz * e
                d += dash + gap
                let mx = (ax + bx) * 0.5, mz = (az + bz) * 0.5
                if nearRoundabout(mx, mz, skipRoundabout, 29) { continue }
                addLineQuad(&b, ax: ax, az: az, bx: bx, bz: bz, offset: offset, halfWidth: halfWidth, y: y, extend: 0)
            }
        }
    }

    // MARK: - Buildings

    private static func buildBuilding(_ b: BuildingDef, into local: inout LocalParts) {
        let idx = b.name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % 97
        let facade = SceneMaterial.facade(b.style)
        let isHouse = b.style == .houseBlue || b.style == .houseSage || b.style == .houseCream || b.style == .houseRose
        let roofMat: SceneMaterial = b.roof == .tile ? .roofTile : (b.roof == .metal ? .roofMetal : .roofFlat)
        let h = b.height
        let w = b.w, d = b.d
        let isSpire = b.landmark && b.name == "Caligo Spire"

        // Tiers: (width, depth, y0, y1, roofStyle)
        var tiers: [(w: Float, d: Float, y0: Float, y1: Float)] = []
        if isSpire {
            tiers = [(w + 8, d + 8, 0, 7.5), (w, d, 7.5, h * 0.42), (w * 0.84, d * 0.84, h * 0.42, h * 0.72),
                     (w * 0.62, d * 0.62, h * 0.72, h * 0.94), (w * 0.36, d * 0.36, h * 0.94, h)]
        } else if h > 70 {
            tiers = [(w, d, 0, h * 0.52), (w * 0.84, d * 0.84, h * 0.52, h * 0.82), (w * 0.64, d * 0.64, h * 0.82, h)]
        } else if h > 34 {
            tiers = [(w, d, 0, h * 0.66), (w * 0.78, d * 0.78, h * 0.66, h)]
        } else {
            tiers = [(w, d, 0, h)]
        }

        let tileU: Float = 16, tileV: Float = 14
        for (ti, t) in tiers.enumerated() {
            let tw = t.w, td = t.d, height = t.y1 - t.y0
            let topTier = ti == tiers.count - 1
            // Facade walls.
            local.add(facade) { g in
                let vMax = height / tileV
                let base = t.y0 + 0.02
                g.addWall(center: Vec3(0, 0, -td * 0.5), right: Vec3(-1, 0, 0), normal: Vec3(0, 0, -1), width: tw, height: height, uMax: tw / tileU, vMax: vMax, baseY: base)
                g.addWall(center: Vec3(0, 0, td * 0.5), right: Vec3(1, 0, 0), normal: Vec3(0, 0, 1), width: tw, height: height, uMax: tw / tileU, vMax: vMax, baseY: base)
                g.addWall(center: Vec3(tw * 0.5, 0, 0), right: Vec3(0, 0, -1), normal: Vec3(1, 0, 0), width: td, height: height, uMax: td / tileU, vMax: vMax, baseY: base)
                g.addWall(center: Vec3(-tw * 0.5, 0, 0), right: Vec3(0, 0, 1), normal: Vec3(-1, 0, 0), width: td, height: height, uMax: td / tileU, vMax: vMax, baseY: base)
            }
            // String courses every 14 m of height (trim bands).
            if !isHouse || height > 14 {
                var cy = t.y0 + 14
                while cy < t.y1 - 1.0 {
                    local.add(.trim) { g in addBand(&g, w: tw, d: td, y0: cy - 0.18, y1: cy + 0.18, out: 0.12) }
                    cy += 14
                }
            }
            // Roof.
            if topTier {
                switch b.roof {
                case .tile:
                    local.add(.roofTile) { g in
                        let rise = min(3.4, td * 0.3)
                        g.addTaperedBox(center: Vec3(0, 0, 0), y0: t.y1, y1: t.y1 + rise, bottomX: tw + 1.4, bottomZ: td + 1.4, topX: tw * 0.3, topZ: 0.5)
                    }
                case .metal:
                    local.add(.roofMetal) { g in
                        g.addTaperedBox(center: Vec3(0, 0, 0), y0: t.y1, y1: t.y1 + min(1.6, td * 0.12), bottomX: tw + 0.8, bottomZ: td + 0.8, topX: tw * 0.86, topZ: td * 0.86)
                    }
                    local.add(.trimDark) { g in
                        // Rib lines across the roof.
                        var x = -tw * 0.4
                        while x <= tw * 0.4 {
                            g.addBox(minX: x - 0.06, maxX: x + 0.06, minZ: -td * 0.43, maxZ: td * 0.43, y0: t.y1 + 0.02, y1: t.y1 + min(1.6, td * 0.12))
                            x += tw * 0.16
                        }
                    }
                case .flat:
                    local.add(.roofFlat) { g in
                        g.addHorizontalQuad(minX: -tw * 0.5, maxX: tw * 0.5, minZ: -td * 0.5, maxZ: td * 0.5, y: t.y1 + 0.02, uvScale: 1.0 / 8.0)
                    }
                    // Parapet.
                    local.add(.trim) { g in
                        let ph: Float = 0.6, pt: Float = 0.34
                        g.addBox(minX: -tw * 0.5 - 0.1, maxX: tw * 0.5 + 0.1, minZ: td * 0.5 - pt, maxZ: td * 0.5 + 0.1, y0: t.y1, y1: t.y1 + ph)
                        g.addBox(minX: -tw * 0.5 - 0.1, maxX: tw * 0.5 + 0.1, minZ: -td * 0.5 - 0.1, maxZ: -td * 0.5 + pt, y0: t.y1, y1: t.y1 + ph)
                        g.addBox(minX: tw * 0.5 - pt, maxX: tw * 0.5 + 0.1, minZ: -td * 0.5, maxZ: td * 0.5, y0: t.y1, y1: t.y1 + ph)
                        g.addBox(minX: -tw * 0.5 - 0.1, maxX: -tw * 0.5 + pt, minZ: -td * 0.5, maxZ: td * 0.5, y0: t.y1, y1: t.y1 + ph)
                    }
                }
            } else {
                // Setback roof terrace: flat slab + parapet.
                local.add(.roofFlat) { g in
                    g.addHorizontalQuad(minX: -tw * 0.5, maxX: tw * 0.5, minZ: -td * 0.5, maxZ: td * 0.5, y: t.y1 + 0.02, uvScale: 1.0 / 8.0)
                }
                local.add(.trim) { g in addBand(&g, w: tw, d: td, y0: t.y1, y1: t.y1 + 0.55, out: 0.15) }
            }
            // Corner pilasters on the lowest tier of tall stone towers.
            if ti == 0 && !isHouse && h > 30 && b.roof == .flat {
                local.add(.trim) { g in
                    let px = tw * 0.5 - 0.3, pz = td * 0.5 - 0.3
                    for sx in [-1.0, 1.0] as [Float] {
                        for sz in [-1.0, 1.0] as [Float] {
                            g.addBox(minX: sx * px - 0.42, maxX: sx * px + 0.42, minZ: sz * pz - 0.42, maxZ: sz * pz + 0.42, y0: t.y0 + 0.9, y1: t.y1 - 0.3)
                        }
                    }
                }
            }
        }

        // Base plinth band (dark stone) around the ground floor.
        local.add(.trimDark) { g in addBand(&g, w: w, d: d, y0: 0.13, y1: isHouse ? 0.6 : 1.05, out: 0.09) }

        // Shopfront, awning, sign and entrance on the front (+Z) face.
        if b.shopfront && h >= 6.0 && !isSpire {
            let awn = SceneMaterial.awning(UInt8(idx % 4))
            let sign = SceneMaterial.sign(UInt8(idx % 3))
            let zf = d * 0.5
            local.add(.storefront) { g in
                g.addBox(minX: -w * 0.40, maxX: w * 0.40, minZ: zf - 0.04, maxZ: zf + 0.10, y0: 0.5, y1: 3.3)
            }
            local.add(.trim) { g in
                // Window mullions and the fascia above the shopfront.
                for k in [-2.0, -1.0, 0.0, 1.0, 2.0] as [Float] {
                    let x = k * (w * 0.19)
                    g.addBox(minX: x - 0.10, maxX: x + 0.10, minZ: zf + 0.08, maxZ: zf + 0.20, y0: 0.5, y1: 3.3)
                }
                g.addBox(minX: -w * 0.43, maxX: w * 0.43, minZ: zf, maxZ: zf + 0.22, y0: 3.3, y1: 3.52)
                g.addBox(minX: -w * 0.43, maxX: w * 0.43, minZ: zf, maxZ: zf + 0.22, y0: 0.36, y1: 0.52)
            }
            local.add(awn) { g in
                // Sloped fabric canopy and its hanging valance.
                g.addTaperedBox(center: Vec3(0, 0, zf + 0.85), y0: 3.0, y1: 3.42, bottomX: w * 0.9, bottomZ: 1.7, topX: w * 0.86, topZ: 0.2)
                g.addBox(minX: -w * 0.45, maxX: w * 0.45, minZ: zf + 1.58, maxZ: zf + 1.72, y0: 2.74, y1: 3.02)
            }
            local.add(sign) { g in
                g.addBox(minX: -w * 0.27, maxX: w * 0.27, minZ: zf + 0.02, maxZ: zf + 0.24, y0: 3.95, y1: 4.80)
            }
            local.add(.door) { g in
                g.addBox(minX: w * 0.22, maxX: w * 0.34, minZ: zf + 0.08, maxZ: zf + 0.20, y0: 0.16, y1: 2.85)
            }
        } else if !isSpire {
            // Plain entrance door and lamp.
            let zf = d * 0.5
            local.add(.door) { g in g.addBox(minX: -0.7, maxX: 0.7, minZ: zf - 0.04, maxZ: zf + 0.14, y0: 0.2, y1: 2.5) }
            local.add(.trim) { g in g.addBox(minX: -1.1, maxX: 1.1, minZ: zf - 0.04, maxZ: zf + 0.28, y0: 2.55, y1: 2.78) }
        }

        // Rooftop details on the top tier (flat roofs only).
        let top = tiers[tiers.count - 1]
        if b.roof == .flat {
            let rw = top.w, rd = top.d, ry = top.y1 + 0.02
            local.add(.trimDark) { g in
                // HVAC units / stair bulkhead.
                let ux = rw * 0.18
                let uz = rd * 0.14
                g.addBox(minX: -ux - 1.4, maxX: -ux + 1.4, minZ: -uz - 1.1, maxZ: -uz + 1.1, y0: ry, y1: ry + 1.5)
                g.addBox(minX: ux - 0.9, maxX: ux + 0.9, minZ: uz - 0.8, maxZ: uz + 0.8, y0: ry, y1: ry + 1.1)
                if idx % 2 == 0 {
                    g.addBox(minX: -0.7, maxX: 0.7, minZ: -rd * 0.3 - 0.7, maxZ: -rd * 0.3 + 0.7, y0: ry, y1: ry + 2.6)
                }
            }
            if idx % 3 == 0 && rd > 12 {
                local.add(.trim) { g in
                    // Rooftop water tank.
                    let tx = rw * 0.24, tz = -rd * 0.24
                    g.addCylinder(center: Vec3(tx, ry + 2.0, tz), radiusBottom: 1.15, radiusTop: 1.15, height: 2.4, segments: 12, axis: .y, caps: true)
                    g.addCylinder(center: Vec3(tx, ry + 3.35, tz), radiusBottom: 1.25, radiusTop: 0.2, height: 0.5, segments: 12, axis: .y, caps: true)
                }
            }
            if h > 55 {
                let mastTop = ry + (isSpire ? 26 : 9)
                local.add(.trimDark) { g in
                    g.addCylinder(center: Vec3(0, (ry + mastTop) * 0.5, 0), radiusBottom: 0.16, radiusTop: 0.05, height: mastTop - ry, segments: 6, axis: .y, caps: false)
                }
                local.add(.sign(2)) { g in
                    g.addBox(minX: -0.16, maxX: 0.16, minZ: -0.16, maxZ: 0.16, y0: mastTop - 0.3, y1: mastTop + 0.05)
                }
            }
        }
    }

    /// Thin band around a rectangle footprint, standing `out` metres proud of the wall.
    private static func addBand(_ g: inout GeometryBuilder, w: Float, d: Float, y0: Float, y1: Float, out: Float) {
        let hw = w * 0.5, hd = d * 0.5
        g.addBox(minX: -hw - out, maxX: hw + out, minZ: hd - 0.02, maxZ: hd + out, y0: y0, y1: y1)
        g.addBox(minX: -hw - out, maxX: hw + out, minZ: -hd - out, maxZ: -hd + 0.02, y0: y0, y1: y1)
        g.addBox(minX: hw - 0.02, maxX: hw + out, minZ: -hd, maxZ: hd, y0: y0, y1: y1)
        g.addBox(minX: -hw - out, maxX: -hw + 0.02, minZ: -hd, maxZ: hd, y0: y0, y1: y1)
    }

    // MARK: - Props

    private static func buildLamp(_ local: inout LocalParts) {
        local.add(.lampPole) { g in
            g.addCylinder(center: Vec3(0, 2.9, 0), radiusBottom: 0.11, radiusTop: 0.07, height: 5.8, segments: 8, axis: .y, caps: true)
            g.addBox(minX: -0.05, maxX: 0.05, minZ: 0, maxZ: 1.7, y0: 5.72, y1: 5.82)
            g.addBox(minX: -0.36, maxX: 0.36, minZ: 1.25, maxZ: 1.85, y0: 5.6, y1: 5.78)
        }
        local.add(.lampGlow) { g in
            g.addBox(minX: -0.30, maxX: 0.30, minZ: 1.32, maxZ: 1.78, y0: 5.5, y1: 5.62)
        }
    }

    private static func buildTree(_ local: inout LocalParts, scale: Float) {
        let s = scale
        local.add(.treeTrunk) { g in
            g.addCylinder(center: Vec3(0, 1.5 * s, 0), radiusBottom: 0.24 * s, radiusTop: 0.14 * s, height: 3.0 * s, segments: 8, axis: .y, caps: false)
            g.addCylinder(center: Vec3(0.3 * s, 3.1 * s, 0.1 * s), radiusBottom: 0.09 * s, radiusTop: 0.05 * s, height: 1.3 * s, segments: 6, axis: .y, caps: false)
        }
        local.add(.treeLeavesA) { g in
            g.addEllipsoid(center: Vec3(0, 4.9 * s, 0), radii: Vec3(1.9, 1.7, 1.9) * s, segments: 10, rings: 6)
            g.addEllipsoid(center: Vec3(1.1 * s, 4.0 * s, 0.4 * s), radii: Vec3(1.2, 1.0, 1.2) * s, segments: 8, rings: 5)
        }
        local.add(.treeLeavesB) { g in
            g.addEllipsoid(center: Vec3(-0.9 * s, 4.3 * s, -0.5 * s), radii: Vec3(1.5, 1.25, 1.4) * s, segments: 8, rings: 5)
            g.addEllipsoid(center: Vec3(0.2 * s, 5.9 * s, 0.3 * s), radii: Vec3(1.25, 1.1, 1.3) * s, segments: 8, rings: 5)
            g.addEllipsoid(center: Vec3(0.4 * s, 3.8 * s, -1.0 * s), radii: Vec3(1.1, 0.9, 1.1) * s, segments: 8, rings: 5)
        }
    }

    private static func buildBench(_ local: inout LocalParts) {
        local.add(.lampPole) { g in
            for x in [-0.85, 0.85] as [Float] {
                g.addBox(minX: x - 0.05, maxX: x + 0.05, minZ: -0.28, maxZ: 0.26, y0: 0.0, y1: 0.46)
                g.addBox(minX: x - 0.05, maxX: x + 0.05, minZ: -0.32, maxZ: -0.24, y0: 0.42, y1: 0.94)
            }
            g.addBox(minX: -0.9, maxX: 0.9, minZ: -0.3, maxZ: -0.22, y0: 0.72, y1: 0.78)
            g.addBox(minX: -0.9, maxX: 0.9, minZ: -0.3, maxZ: -0.22, y0: 0.86, y1: 0.92)
        }
        local.add(.benchWood) { g in
            for k in 0..<3 {
                let z = -0.22 + Float(k) * 0.16
                g.addBox(minX: -0.92, maxX: 0.92, minZ: z, maxZ: z + 0.13, y0: 0.46, y1: 0.51)
            }
            g.addBox(minX: -0.92, maxX: 0.92, minZ: -0.34, maxZ: -0.26, y0: 0.94, y1: 0.99)
        }
    }

    private static func buildHydrant(_ local: inout LocalParts) {
        local.add(.hydrantRed) { g in
            g.addCylinder(center: Vec3(0, 0.4, 0), radiusBottom: 0.14, radiusTop: 0.12, height: 0.8, segments: 10, axis: .y, caps: true)
            g.addCylinder(center: Vec3(0, 0.86, 0), radiusBottom: 0.16, radiusTop: 0.07, height: 0.16, segments: 10, axis: .y, caps: true)
            g.addCylinder(center: Vec3(0, 0.56, 0), radiusBottom: 0.06, radiusTop: 0.06, height: 0.44, segments: 8, axis: .x, caps: true)
            g.addCylinder(center: Vec3(0, 0.1, 0), radiusBottom: 0.2, radiusTop: 0.18, height: 0.2, segments: 10, axis: .y, caps: true)
        }
    }

    private static func buildContainer(_ local: inout LocalParts, scale: Float) {
        let mat = SceneMaterial.container(UInt8(abs(Int(scale * 100)) % 5))
        local.add(mat) { g in
            g.addBox(minX: -3.05, maxX: 3.05, minZ: -1.22, maxZ: 1.22, y0: 0.02, y1: 2.6)
        }
        local.add(.trimDark) { g in
            // Corner posts and door bars.
            for x in [-3.02, 3.02] as [Float] {
                for z in [-1.2, 1.2] as [Float] {
                    g.addBox(minX: x - 0.08, maxX: x + 0.08, minZ: z - 0.08, maxZ: z + 0.08, y0: 0.02, y1: 2.62)
                }
            }
            for x in [-0.5, 0.5] as [Float] {
                g.addBox(minX: x - 0.35, maxX: x + 0.35, minZ: 1.22, maxZ: 1.27, y0: 0.12, y1: 2.5)
            }
        }
    }

    private static func buildFountain(_ local: inout LocalParts) {
        local.add(.fountainStone) { g in
            g.addCylinder(center: Vec3(0, 0.55, 0), radiusBottom: 2.3, radiusTop: 2.3, height: 0.9, segments: 24, axis: .y, caps: true)
            g.addCylinder(center: Vec3(0, 0.32, 0), radiusBottom: 2.6, radiusTop: 2.6, height: 0.22, segments: 24, axis: .y, caps: true)
            g.addCylinder(center: Vec3(0, 1.45, 0), radiusBottom: 0.42, radiusTop: 0.32, height: 1.2, segments: 14, axis: .y, caps: true)
            g.addCylinder(center: Vec3(0, 2.15, 0), radiusBottom: 0.9, radiusTop: 1.1, height: 0.3, segments: 18, axis: .y, caps: true)
            g.addCylinder(center: Vec3(0, 2.7, 0), radiusBottom: 0.22, radiusTop: 0.14, height: 0.9, segments: 10, axis: .y, caps: true)
        }
        local.add(.fountainWater) { g in
            g.addCylinder(center: Vec3(0, 1.02, 0), radiusBottom: 2.1, radiusTop: 2.1, height: 0.04, segments: 24, axis: .y, caps: true)
            g.addCylinder(center: Vec3(0, 2.33, 0), radiusBottom: 0.95, radiusTop: 0.95, height: 0.04, segments: 18, axis: .y, caps: true)
            g.addCylinder(center: Vec3(0, 3.35, 0), radiusBottom: 0.10, radiusTop: 0.03, height: 0.7, segments: 8, axis: .y, caps: true)
        }
    }
}
