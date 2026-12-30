// Gun models: six distinct weapons built from metal, polymer/wood and accent parts.
// Local frame: barrel along +Z, grip at the origin, +Y up.
import Foundation
import Metal
import EmberCore
import EmberGame

enum WeaponPart: Hashable {
    case metal, polymer, wood, accent
}

extension WeaponPart {
    func descriptor(white: MTLTexture) -> MaterialDescriptor {
        switch self {
        case .metal:
            return MaterialDescriptor(albedo: white, normal: nil, emissive: nil, baseColor: SIMD4<Float>(0.085, 0.095, 0.11, 1), roughness: 0.28, metallic: 0.9, hasAlbedo: false, hasNormal: false, emissiveStrength: 0)
        case .polymer:
            return MaterialDescriptor(albedo: white, normal: nil, emissive: nil, baseColor: SIMD4<Float>(0.028, 0.03, 0.034, 1), roughness: 0.66, metallic: 0.05, hasAlbedo: false, hasNormal: false, emissiveStrength: 0)
        case .wood:
            return MaterialDescriptor(albedo: white, normal: nil, emissive: nil, baseColor: SIMD4<Float>(0.26, 0.12, 0.05, 1), roughness: 0.55, metallic: 0, hasAlbedo: false, hasNormal: false, emissiveStrength: 0)
        case .accent:
            return MaterialDescriptor(albedo: white, normal: nil, emissive: nil, baseColor: SIMD4<Float>(0.62, 0.50, 0.22, 1), roughness: 0.26, metallic: 0.95, hasAlbedo: false, hasNormal: false, emissiveStrength: 0)
        }
    }
}

private struct WeaponParts {
    var builders: [WeaponPart: GeometryBuilder] = [:]

    mutating func add(_ part: WeaponPart, _ body: (inout GeometryBuilder) -> Void) {
        var g = builders[part] ?? GeometryBuilder()
        body(&g)
        builders[part] = g
    }

    mutating func box(_ part: WeaponPart, x: Float, y: Float, z: Float, w: Float, h: Float, l: Float) {
        var g = builders[part] ?? GeometryBuilder()
        g.addBox(minX: x - w * 0.5, maxX: x + w * 0.5, minZ: z - l * 0.5, maxZ: z + l * 0.5, y0: y - h * 0.5, y1: y + h * 0.5)
        builders[part] = g
    }

    mutating func tube(_ part: WeaponPart, x: Float, y: Float, z: Float, radius: Float, length: Float, axis: CylinderAxis = .z, segments: Int = 12) {
        var g = builders[part] ?? GeometryBuilder()
        g.addCylinder(center: Vec3(x, y, z), radiusBottom: radius, radiusTop: radius, height: length, segments: segments, axis: axis, caps: true)
        builders[part] = g
    }
}

enum WeaponMeshBuilder {
    static func build(weaponIndex: Int, device: MTLDevice) -> [(part: WeaponPart, mesh: StaticMesh)] {
        var p = WeaponParts()
        let kind = WeaponCatalog.all[clampedIndex(weaponIndex)].kind
        switch kind {
        case .pistol: buildPistol(&p, revolver: false)
        case .revolver: buildPistol(&p, revolver: true)
        case .smg: buildSMG(&p)
        case .shotgun: buildShotgun(&p)
        case .rifle: buildRifle(&p, carbine: false)
        case .carbine: buildRifle(&p, carbine: true)
        }
        var result: [(part: WeaponPart, mesh: StaticMesh)] = []
        for (part, builder) in p.builders {
            if let mesh = MeshFactory.makeMesh(builder.mesh, device: device) {
                result.append((part, mesh))
            }
        }
        return result
    }

    private static func clampedIndex(_ i: Int) -> Int {
        let n = WeaponCatalog.count
        return ((i % n) + n) % n
    }

    /// Grip block, raked backwards, shared by all weapons.
    private static func grip(_ p: inout WeaponParts, _ part: WeaponPart, topX: Float, topZ: Float, y0: Float, y1: Float, rake: Float, depth: Float, width: Float) {
        p.add(part) { g in
            g.addTaperedBox(center: Vec3(0, 0, topZ), y0: y0, y1: y1, bottomX: width * 1.04, bottomZ: depth * 1.10, topX: width, topZ: depth, topOffsetZ: rake)
        }
    }

    private static func buildPistol(_ p: inout WeaponParts, revolver: Bool) {
        if !revolver {
            // Slide, frame, barrel, sights, trigger guard and magazine base.
            p.box(.metal, x: 0, y: 0.082, z: 0.075, w: 0.034, h: 0.050, l: 0.215)
            p.box(.polymer, x: 0, y: 0.048, z: 0.055, w: 0.032, h: 0.036, l: 0.180)
            p.tube(.metal, x: 0, y: 0.082, z: 0.185, radius: 0.011, length: 0.045)
            p.box(.metal, x: 0, y: 0.110, z: 0.165, w: 0.010, h: 0.012, l: 0.014)   // front sight
            p.box(.metal, x: 0, y: 0.110, z: -0.022, w: 0.026, h: 0.014, l: 0.016)   // rear sight
            p.box(.polymer, x: 0, y: 0.024, z: 0.060, w: 0.020, h: 0.010, l: 0.070)  // trigger guard
            p.box(.polymer, x: 0, y: 0.040, z: 0.030, w: 0.008, h: 0.028, l: 0.010)  // trigger
            p.box(.polymer, x: 0, y: -0.098, z: -0.052, w: 0.038, h: 0.014, l: 0.066) // magazine base
            // Slide serrations.
            for k in 0..<4 {
                p.box(.polymer, x: 0, y: 0.082, z: -0.020 - Float(k) * 0.012, w: 0.037, h: 0.044, l: 0.005)
            }
            grip(&p, .polymer, topX: 0.036, topZ: -0.012, y0: -0.092, y1: 0.030, rake: 0.042, depth: 0.056, width: 0.034)
            p.box(.accent, x: 0, y: -0.060, z: 0.002, w: 0.039, h: 0.022, l: 0.012) // grip badge
        } else {
            // Revolver: long barrel, fluted cylinder, hammer and wooden grip.
            p.tube(.metal, x: 0, y: 0.080, z: 0.170, radius: 0.013, length: 0.170)
            p.box(.metal, x: 0, y: 0.100, z: 0.230, w: 0.008, h: 0.014, l: 0.012)   // front sight
            p.tube(.metal, x: 0, y: 0.078, z: 0.035, radius: 0.036, length: 0.076, segments: 14) // cylinder
            for k in 0..<6 {
                let a = Float(k) / 6 * Float.pi * 2
                p.box(.polymer, x: fcos(a) * 0.034, y: 0.078 + fsin(a) * 0.034, z: 0.035, w: 0.010, h: 0.010, l: 0.062)
            }
            p.box(.metal, x: 0, y: 0.066, z: 0.030, w: 0.030, h: 0.050, l: 0.120)   // frame
            p.box(.metal, x: 0, y: 0.104, z: -0.050, w: 0.016, h: 0.036, l: 0.034)  // hammer
            p.box(.polymer, x: 0, y: 0.022, z: 0.035, w: 0.018, h: 0.010, l: 0.070) // trigger guard
            p.box(.metal, x: 0, y: 0.036, z: 0.030, w: 0.008, h: 0.026, l: 0.010)
            p.box(.accent, x: 0, y: 0.066, z: 0.060, w: 0.034, h: 0.056, l: 0.012)  // frame accent ring
            grip(&p, .wood, topX: 0.038, topZ: -0.040, y0: -0.100, y1: 0.030, rake: 0.058, depth: 0.062, width: 0.034)
            p.box(.accent, x: 0, y: -0.030, z: -0.012, w: 0.040, h: 0.018, l: 0.018)
        }
    }

    private static func buildSMG(_ p: inout WeaponParts) {
        p.box(.metal, x: 0, y: 0.060, z: 0.030, w: 0.048, h: 0.072, l: 0.320)      // receiver
        p.box(.polymer, x: 0, y: 0.020, z: 0.080, w: 0.046, h: 0.022, l: 0.200)    // lower handguard
        p.tube(.metal, x: 0, y: 0.064, z: 0.235, radius: 0.013, length: 0.130)     // barrel
        p.tube(.polymer, x: 0, y: 0.064, z: 0.215, radius: 0.024, length: 0.130, segments: 10) // barrel shroud
        for k in 0..<5 {
            p.box(.metal, x: 0, y: 0.064, z: 0.170 + Float(k) * 0.026, w: 0.054, h: 0.012, l: 0.010)
        }
        p.box(.metal, x: 0, y: 0.104, z: 0.120, w: 0.012, h: 0.018, l: 0.022)      // front sight
        p.box(.metal, x: 0, y: 0.104, z: -0.060, w: 0.034, h: 0.018, l: 0.040)     // rear sight
        // Magazine, trigger guard, foregrip.
        p.add(.polymer) { g in
            g.addTaperedBox(center: Vec3(0, 0, 0.075), y0: -0.190, y1: 0.020, bottomX: 0.028, bottomZ: 0.050, topX: 0.030, topZ: 0.046, topOffsetZ: 0.016)
        }
        p.box(.metal, x: 0, y: -0.170, z: 0.095, w: 0.032, h: 0.012, l: 0.060)     // magazine base
        p.box(.polymer, x: 0, y: 0.018, z: 0.160, w: 0.030, h: 0.090, l: 0.040)    // vertical foregrip
        p.box(.polymer, x: 0, y: 0.006, z: -0.012, w: 0.022, h: 0.010, l: 0.076)   // trigger guard
        p.box(.metal, x: 0, y: 0.028, z: -0.020, w: 0.008, h: 0.030, l: 0.010)
        grip(&p, .polymer, topX: 0.034, topZ: -0.060, y0: -0.100, y1: 0.020, rake: 0.040, depth: 0.050, width: 0.032)
        // Folding stock: two rails and a butt plate.
        for sx in [-1.0, 1.0] as [Float] {
            p.box(.metal, x: sx * 0.016, y: 0.060, z: -0.185, w: 0.010, h: 0.014, l: 0.170)
        }
        p.box(.polymer, x: 0, y: 0.042, z: -0.268, w: 0.040, h: 0.108, l: 0.026)
        p.box(.accent, x: 0, y: 0.060, z: -0.120, w: 0.052, h: 0.030, l: 0.056)    // receiver accent
    }

    private static func buildShotgun(_ p: inout WeaponParts) {
        p.tube(.metal, x: 0, y: 0.070, z: 0.300, radius: 0.017, length: 0.560, segments: 12) // barrel
        p.tube(.metal, x: 0, y: 0.036, z: 0.260, radius: 0.014, length: 0.460, segments: 10) // magazine tube
        p.box(.metal, x: 0, y: 0.056, z: 0.010, w: 0.050, h: 0.080, l: 0.210)      // receiver
        p.box(.accent, x: 0, y: 0.090, z: 0.020, w: 0.052, h: 0.010, l: 0.120)     // engraved top rib
        p.box(.metal, x: 0, y: 0.090, z: 0.560, w: 0.012, h: 0.014, l: 0.018)      // bead sight
        // Wooden pump fore-end with ribs.
        p.add(.wood) { g in
            g.addTaperedBox(center: Vec3(0, 0, 0.215), y0: 0.004, y1: 0.062, bottomX: 0.056, bottomZ: 0.190, topX: 0.050, topZ: 0.170)
        }
        for k in 0..<7 {
            p.box(.polymer, x: 0, y: 0.016, z: 0.140 + Float(k) * 0.025, w: 0.060, h: 0.010, l: 0.010)
        }
        p.box(.polymer, x: 0, y: 0.010, z: -0.008, w: 0.022, h: 0.010, l: 0.070)   // trigger guard
        p.box(.metal, x: 0, y: 0.034, z: -0.016, w: 0.008, h: 0.030, l: 0.010)
        grip(&p, .wood, topX: 0.038, topZ: -0.075, y0: -0.105, y1: 0.025, rake: 0.048, depth: 0.058, width: 0.036)
        // Full wooden stock sweeping back and down.
        p.add(.wood) { g in
            g.addTaperedBox(center: Vec3(0, 0, -0.275), y0: -0.020, y1: 0.086, bottomX: 0.046, bottomZ: 0.300, topX: 0.040, topZ: 0.240, topOffsetZ: 0.055)
        }
        p.box(.polymer, x: 0, y: -0.028, z: -0.420, w: 0.048, h: 0.110, l: 0.022)  // recoil pad
    }

    private static func buildRifle(_ p: inout WeaponParts, carbine: Bool) {
        let barrelLen: Float = carbine ? 0.300 : 0.420
        let barrelZ: Float = carbine ? 0.360 : 0.430
        p.box(.metal, x: 0, y: 0.062, z: 0.040, w: 0.046, h: 0.078, l: 0.320)      // receiver
        p.tube(.metal, x: 0, y: 0.068, z: barrelZ, radius: 0.012, length: barrelLen, segments: 10)
        p.tube(.metal, x: 0, y: 0.062, z: barrelZ + barrelLen * 0.5 + 0.03, radius: 0.020, length: 0.070, segments: 10) // muzzle brake
        p.box(.polymer, x: 0, y: 0.070, z: barrelZ - barrelLen * 0.5 - 0.105, w: 0.052, h: 0.056, l: 0.210) // handguard
        for k in 0..<6 {
            p.box(.metal, x: 0, y: 0.070, z: barrelZ - barrelLen * 0.5 - 0.190 + Float(k) * 0.034, w: 0.056, h: 0.016, l: 0.014) // rail slots
        }
        p.box(.metal, x: 0, y: 0.106, z: 0.060, w: 0.022, h: 0.014, l: 0.280)      // top rail
        p.box(.metal, x: 0, y: 0.130, z: 0.120, w: 0.030, h: 0.036, l: 0.060)      // optic
        p.box(.accent, x: 0, y: 0.130, z: 0.152, w: 0.024, h: 0.028, l: 0.006)     // lens
        p.box(.metal, x: 0, y: 0.132, z: barrelZ - barrelLen * 0.5 - 0.06, w: 0.014, h: 0.036, l: 0.020) // front sight
        // Curved magazine and trigger group.
        p.add(.polymer) { g in
            g.addTaperedBox(center: Vec3(0, 0, 0.070), y0: -0.185, y1: 0.030, bottomX: 0.030, bottomZ: 0.058, topX: 0.032, topZ: 0.050, topOffsetZ: 0.036)
            g.addTaperedBox(center: Vec3(0, 0, 0.115), y0: -0.240, y1: -0.170, bottomX: 0.030, bottomZ: 0.056, topX: 0.031, topZ: 0.054, topOffsetZ: 0.016)
        }
        p.box(.polymer, x: 0, y: 0.010, z: -0.008, w: 0.022, h: 0.010, l: 0.080)
        p.box(.metal, x: 0, y: 0.032, z: -0.016, w: 0.008, h: 0.030, l: 0.010)
        grip(&p, .polymer, topX: 0.034, topZ: -0.060, y0: -0.100, y1: 0.020, rake: 0.040, depth: 0.050, width: 0.032)
        // Buttstock.
        if carbine {
            p.box(.polymer, x: 0, y: 0.056, z: -0.205, w: 0.040, h: 0.092, l: 0.230)
            p.box(.polymer, x: 0, y: 0.050, z: -0.330, w: 0.044, h: 0.124, l: 0.030)
            p.box(.metal, x: 0, y: 0.086, z: -0.220, w: 0.024, h: 0.022, l: 0.200)
        } else {
            p.add(.polymer) { g in
                g.addTaperedBox(center: Vec3(0, 0, -0.235), y0: 0.004, y1: 0.092, bottomX: 0.040, bottomZ: 0.270, topX: 0.038, topZ: 0.250, topOffsetZ: 0.020)
            }
            p.box(.polymer, x: 0, y: 0.046, z: -0.382, w: 0.044, h: 0.128, l: 0.028)
        }
        // Bolt release / ejection port accent.
        p.box(.accent, x: 0.025, y: 0.070, z: 0.050, w: 0.008, h: 0.030, l: 0.075)
    }
}
