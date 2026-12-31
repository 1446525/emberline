// High-polygon gun models: six distinct weapons built from metal, polymer/wood and accent
// parts, using rounded receivers and grips, lathed barrels with muzzle bores, lathed
// cylinders, scopes and magazines, swept trigger guards and lofted stocks.
// Local frame: barrel along +Z, grip at the origin, +Y up.
import Foundation
import Metal
import EmberCore
import EmberGame

enum WeaponPart: Hashable {
    case metal, polymer, wood, accent
}

extension WeaponPart {
    func descriptor(textures: TextureLibrary) -> MaterialDescriptor {
        func detail(_ name: String, _ tint: SIMD3<Float>, roughness: Float, metallic: Float = 0, tiling: Float, normalStrength: Float = 1) -> MaterialDescriptor {
            let s = textures.detail(name)
            return MaterialDescriptor(albedo: s.albedo, normal: s.normal, emissive: nil, baseColor: SIMD4<Float>(tint.x, tint.y, tint.z, 1), roughness: roughness, metallic: metallic, hasAlbedo: s.hasAlbedo, hasNormal: s.hasNormal, emissiveStrength: 0, orm: s.orm, hasORM: s.hasORM, tiling: tiling, normalStrength: normalStrength)
        }
        switch self {
        case .metal:
            // Satin gunmetal: worn steel scan (scratches, wear) tinted dark blue-grey; full metalness from the ORM map.
            return detail("metal", SIMD3<Float>(0.115, 0.125, 0.145), roughness: 0.52, tiling: 3.0, normalStrength: 0.55)
        case .polymer:
            return detail("polymer", SIMD3<Float>(0.042, 0.045, 0.05), roughness: 0.85, metallic: 0.05, tiling: 4.0, normalStrength: 0.7)
        case .wood:
            // Polished rosewood grip / stock: full-colour scanned veneer.
            let s = textures.detail("gunwood")
            return MaterialDescriptor(albedo: s.albedo, normal: s.normal, emissive: nil, baseColor: SIMD4<Float>(1.1, 1.05, 1.0, 1), roughness: 1.0, metallic: 0, hasAlbedo: s.hasAlbedo, hasNormal: s.hasNormal, emissiveStrength: 0, orm: s.orm, hasORM: s.hasORM, tiling: 1.0, normalStrength: 0.8)
        case .accent:
            // Polished brass / gold accents.
            return detail("metal", SIMD3<Float>(0.72, 0.58, 0.26), roughness: 0.42, tiling: 4.0, normalStrength: 0.35)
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

    /// Rounded box with smooth fillets (receivers, slides, sights, pads), tessellated at 3x the
    /// base fillet count and 2x the face count for the high-poly pass.
    mutating func rounded(_ part: WeaponPart, x: Float, y: Float, z: Float, w: Float, h: Float, l: Float, radius: Float, fillet: Int = 2, face: Int = 1) {
        var g = builders[part] ?? GeometryBuilder()
        g.addRoundedBox(center: Vec3(x, y, z), size: Vec3(w, h, l), radius: radius, filletSegments: fillet * 3, faceSegments: face * 2)
        builders[part] = g
    }

    mutating func lathe(_ part: WeaponPart, x: Float, y: Float, z: Float, profile: [LathePoint], axis: CylinderAxis = .z, segments: Int = 24) {
        var g = builders[part] ?? GeometryBuilder()
        g.addLathe(center: Vec3(x, y, z), profile: profile, segments: segments * 3, axis: axis, profileSubdivisions: 5)
        builders[part] = g
    }

    mutating func capsule(_ part: WeaponPart, x: Float, y: Float, z: Float, radius: Float, height: Float, axis: CylinderAxis = .z, segments: Int = 12) {
        var g = builders[part] ?? GeometryBuilder()
        g.addCapsule(center: Vec3(x, y, z), radius: radius, height: height, segments: segments * 2, capRings: 10, axis: axis)
        builders[part] = g
    }

    /// Chamfered cylinder with closed, bevelled ends.
    mutating func tube(_ part: WeaponPart, x: Float, y: Float, z: Float, radius: Float, length: Float, axis: CylinderAxis = .z, segments: Int = 20) {
        let h = length * 0.5, b = min(radius * 0.35, h * 0.25)
        lathe(part, x: x, y: y, z: z, profile: [
            LathePoint(0, -h), LathePoint(radius - b * 0.6, -h), LathePoint(radius, -h + b),
            LathePoint(radius, h - b), LathePoint(radius - b * 0.6, h), LathePoint(0, h),
        ], axis: axis, segments: segments)
    }

    /// Swept round tube through a polyline (trigger guards, stock rails, gas tubes).
    mutating func tubePath(_ part: WeaponPart, points: [Vec3], radius: Float, segments: Int = 10, caps: Bool = true) {
        var g = builders[part] ?? GeometryBuilder()
        g.addTube(points: points, radius: radius, segments: segments * 2, caps: caps, pathSubdivisions: 5)
        builders[part] = g
    }

    /// Lathed barrel along +Z from `z0` with a slight muzzle taper and a bore at the front.
    mutating func barrel(_ part: WeaponPart, x: Float, y: Float, z0: Float, radius: Float, length: Float, bore: Float, segments: Int = 24) {
        let z1 = z0 + length
        lathe(part, x: x, y: y, z: 0, profile: [
            LathePoint(0, z0),
            LathePoint(radius, z0),
            LathePoint(radius, z0 + min(0.012, length * 0.2)),
            LathePoint(radius * 0.965, z1 - 0.005),
            LathePoint(radius * 0.94, z1),
            LathePoint(bore, z1),
            LathePoint(bore, z1 - min(0.02, length * 0.2)),
        ], axis: .z, segments: segments)
    }

    /// Loft along +Z (`LoftSection.y` = height centre, `.z` = Z position).
    mutating func loft(_ part: WeaponPart, _ sections: [LoftSection], segments: Int = 20) {
        var g = builders[part] ?? GeometryBuilder()
        g.addLoft(sections: sections, segments: segments * 3, subdivisions: 4)
        builders[part] = g
    }

    /// Vertical loft: `LoftSection.x` = X centre, `.y` = height, `.z` = Z centre;
    /// `halfWidth` spans X and `halfHeight` spans Z.
    mutating func verticalLoft(_ part: WeaponPart, _ sections: [LoftSection], segments: Int = 20) {
        var g = builders[part] ?? GeometryBuilder()
        var loft = GeometryBuilder()
        loft.addLoft(sections: sections.map { LoftSection(x: $0.x, y: -$0.z, z: $0.y, halfWidth: $0.halfWidth, halfHeight: $0.halfHeight, exponent: $0.exponent) }, segments: segments * 3, subdivisions: 4)
        g.append(loft.mesh, transform: Mat4.rotationX(-Float.pi * 0.5))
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

    /// Lofted grip block, raked backwards, shared by all weapons: rounded palm swell and a
    /// narrower base.
    private static func grip(_ p: inout WeaponParts, _ part: WeaponPart, topX: Float, topZ: Float, y0: Float, y1: Float, rake: Float, depth: Float, width: Float) {
        let secs: [LoftSection] = [
            LoftSection(y: y0, z: topZ + rake, halfWidth: width * 0.485, halfHeight: depth * 0.50, exponent: 3.0),
            LoftSection(y: y0 + (y1 - y0) * 0.14, z: topZ + rake * 0.97, halfWidth: width * 0.52, halfHeight: depth * 0.55, exponent: 3.2),
            LoftSection(y: y0 + (y1 - y0) * 0.55, z: topZ + rake * 0.45, halfWidth: width * 0.51, halfHeight: depth * 0.53, exponent: 3.2),
            LoftSection(y: y1, z: topZ, halfWidth: width * 0.50, halfHeight: depth * 0.50, exponent: 3.0),
        ]
        p.verticalLoft(part, secs, segments: 20)
    }

    private static func buildPistol(_ p: inout WeaponParts, revolver: Bool) {
        if !revolver {
            // Rounded slide and frame, lathed barrel with a bore, sights, swept trigger guard
            // and magazine base.
            p.rounded(.metal, x: 0, y: 0.082, z: 0.075, w: 0.034, h: 0.050, l: 0.215, radius: 0.008)
            p.rounded(.polymer, x: 0, y: 0.048, z: 0.055, w: 0.032, h: 0.036, l: 0.180, radius: 0.007)
            p.barrel(.metal, x: 0, y: 0.082, z0: 0.1625, radius: 0.011, length: 0.045, bore: 0.006)
            p.rounded(.metal, x: 0, y: 0.110, z: 0.165, w: 0.010, h: 0.012, l: 0.014, radius: 0.003)   // front sight
            p.rounded(.metal, x: 0, y: 0.110, z: -0.022, w: 0.026, h: 0.014, l: 0.016, radius: 0.003)  // rear sight
            p.tubePath(.polymer, points: [Vec3(0, 0.030, 0.026), Vec3(0, 0.016, 0.036), Vec3(0, 0.013, 0.060), Vec3(0, 0.016, 0.084), Vec3(0, 0.030, 0.094)], radius: 0.0045, segments: 8) // trigger guard
            p.rounded(.polymer, x: 0, y: 0.036, z: 0.036, w: 0.008, h: 0.030, l: 0.010, radius: 0.003)  // trigger
            p.rounded(.polymer, x: 0, y: -0.098, z: -0.052, w: 0.038, h: 0.014, l: 0.066, radius: 0.006) // magazine base
            // Slide serrations.
            for k in 0..<4 {
                p.rounded(.polymer, x: 0, y: 0.082, z: -0.020 - Float(k) * 0.012, w: 0.037, h: 0.044, l: 0.005, radius: 0.002)
            }
            grip(&p, .polymer, topX: 0.036, topZ: -0.012, y0: -0.092, y1: 0.030, rake: 0.042, depth: 0.056, width: 0.034)
            p.rounded(.accent, x: 0, y: -0.060, z: 0.002, w: 0.039, h: 0.022, l: 0.012, radius: 0.004) // grip badge
        } else {
            // Revolver: lathed barrel with a bore, fluted cylinder, rounded frame, hammer and
            // wooden grip.
            p.barrel(.metal, x: 0, y: 0.080, z0: 0.085, radius: 0.013, length: 0.170, bore: 0.007)
            p.rounded(.metal, x: 0, y: 0.100, z: 0.230, w: 0.008, h: 0.014, l: 0.012, radius: 0.003)   // front sight
            // Cylinder: lathed drum with bevelled edges and six flutes.
            p.lathe(.metal, x: 0, y: 0.078, z: 0.035, profile: [
                LathePoint(0, -0.038), LathePoint(0.030, -0.038), LathePoint(0.036, -0.031), LathePoint(0.036, 0.031),
                LathePoint(0.030, 0.038), LathePoint(0, 0.038),
            ], axis: .z, segments: 28)
            for k in 0..<6 {
                let a = Float(k) / 6 * Float.pi * 2
                p.capsule(.polymer, x: fcos(a) * 0.0345, y: 0.078 + fsin(a) * 0.0345, z: 0.035, radius: 0.0065, height: 0.044, axis: .z, segments: 10)
            }
            p.rounded(.metal, x: 0, y: 0.066, z: 0.030, w: 0.030, h: 0.050, l: 0.120, radius: 0.007)   // frame
            p.rounded(.metal, x: 0, y: 0.104, z: -0.050, w: 0.016, h: 0.036, l: 0.034, radius: 0.006)  // hammer
            p.tubePath(.polymer, points: [Vec3(0, 0.030, 0.002), Vec3(0, 0.012, 0.010), Vec3(0, 0.009, 0.035), Vec3(0, 0.012, 0.060), Vec3(0, 0.030, 0.070)], radius: 0.0045, segments: 8) // trigger guard
            p.rounded(.metal, x: 0, y: 0.036, z: 0.032, w: 0.008, h: 0.026, l: 0.010, radius: 0.003)    // trigger
            p.rounded(.accent, x: 0, y: 0.066, z: 0.060, w: 0.034, h: 0.056, l: 0.012, radius: 0.004)   // frame accent ring
            grip(&p, .wood, topX: 0.038, topZ: -0.040, y0: -0.100, y1: 0.030, rake: 0.058, depth: 0.062, width: 0.034)
            p.rounded(.accent, x: 0, y: -0.030, z: -0.012, w: 0.040, h: 0.018, l: 0.018, radius: 0.005)
        }
    }

    private static func buildSMG(_ p: inout WeaponParts) {
        // Rounded receiver and handguard.
        p.rounded(.metal, x: 0, y: 0.060, z: 0.030, w: 0.048, h: 0.072, l: 0.320, radius: 0.010)
        p.rounded(.polymer, x: 0, y: 0.020, z: 0.080, w: 0.046, h: 0.022, l: 0.200, radius: 0.007)
        p.barrel(.metal, x: 0, y: 0.064, z0: 0.170, radius: 0.013, length: 0.130, bore: 0.007)
        // Lathed barrel shroud with rolled ends and cooling ribs.
        p.lathe(.polymer, x: 0, y: 0.064, z: 0.215, profile: [
            LathePoint(0.013, -0.065), LathePoint(0.020, -0.065), LathePoint(0.025, -0.060), LathePoint(0.025, 0.048),
            LathePoint(0.022, 0.065), LathePoint(0.014, 0.065),
        ], axis: .z, segments: 24)
        for k in 0..<5 {
            p.rounded(.metal, x: 0, y: 0.064, z: 0.170 + Float(k) * 0.026, w: 0.054, h: 0.012, l: 0.010, radius: 0.004)
        }
        p.rounded(.metal, x: 0, y: 0.104, z: 0.120, w: 0.012, h: 0.018, l: 0.022, radius: 0.004)   // front sight
        p.rounded(.metal, x: 0, y: 0.104, z: -0.060, w: 0.034, h: 0.018, l: 0.040, radius: 0.005)  // rear sight
        // Raked lofts for the magazine and the vertical foregrip.
        p.verticalLoft(.polymer, [
            LoftSection(y: -0.190, z: 0.091, halfWidth: 0.014, halfHeight: 0.025, exponent: 3.0),
            LoftSection(y: -0.090, z: 0.083, halfWidth: 0.015, halfHeight: 0.0235, exponent: 3.2),
            LoftSection(y: 0.020, z: 0.075, halfWidth: 0.015, halfHeight: 0.023, exponent: 3.0),
        ], segments: 18)
        p.rounded(.metal, x: 0, y: -0.170, z: 0.093, w: 0.032, h: 0.012, l: 0.060, radius: 0.004)  // magazine base
        p.verticalLoft(.polymer, [
            LoftSection(y: -0.027, z: 0.162, halfWidth: 0.017, halfHeight: 0.022, exponent: 3.0),
            LoftSection(y: 0.018, z: 0.160, halfWidth: 0.019, halfHeight: 0.023, exponent: 3.2),
            LoftSection(y: 0.063, z: 0.158, halfWidth: 0.017, halfHeight: 0.020, exponent: 3.0),
        ], segments: 18)
        p.tubePath(.polymer, points: [Vec3(0, 0.016, -0.040), Vec3(0, 0.001, -0.030), Vec3(0, -0.002, -0.010), Vec3(0, 0.001, 0.010), Vec3(0, 0.016, 0.020)], radius: 0.0045, segments: 8) // trigger guard
        p.rounded(.metal, x: 0, y: 0.026, z: -0.016, w: 0.008, h: 0.030, l: 0.010, radius: 0.003)
        grip(&p, .polymer, topX: 0.034, topZ: -0.060, y0: -0.100, y1: 0.020, rake: 0.040, depth: 0.050, width: 0.032)
        // Folding stock: two round rails and a rounded butt plate.
        for sx in [-1.0, 1.0] as [Float] {
            p.tubePath(.metal, points: [Vec3(sx * 0.016, 0.060, -0.100), Vec3(sx * 0.016, 0.060, -0.270)], radius: 0.007, segments: 10)
        }
        p.rounded(.polymer, x: 0, y: 0.042, z: -0.268, w: 0.040, h: 0.108, l: 0.026, radius: 0.012)
        p.rounded(.accent, x: 0, y: 0.060, z: -0.120, w: 0.052, h: 0.030, l: 0.056, radius: 0.008) // receiver accent
    }

    private static func buildShotgun(_ p: inout WeaponParts) {
        // Long lathed barrel and magazine tube with bores and rounded ends.
        p.barrel(.metal, x: 0, y: 0.070, z0: 0.020, radius: 0.017, length: 0.560, bore: 0.012)
        p.lathe(.metal, x: 0, y: 0.036, z: 0.260, profile: [
            LathePoint(0, -0.230), LathePoint(0.011, -0.230), LathePoint(0.014, -0.224), LathePoint(0.014, 0.222),
            LathePoint(0.012, 0.230), LathePoint(0, 0.230),
        ], axis: .z, segments: 20)
        p.rounded(.metal, x: 0, y: 0.056, z: 0.010, w: 0.050, h: 0.080, l: 0.210, radius: 0.012)   // receiver
        p.rounded(.accent, x: 0, y: 0.090, z: 0.020, w: 0.052, h: 0.010, l: 0.120, radius: 0.004)  // engraved top rib
        p.capsule(.metal, x: 0, y: 0.093, z: 0.560, radius: 0.007, height: 0.004, axis: .y, segments: 10) // bead sight
        // Lofted wooden pump fore-end with ribs.
        p.loft(.wood, [
            LoftSection(y: 0.033, z: 0.125, halfWidth: 0.024, halfHeight: 0.026, exponent: 2.8),
            LoftSection(y: 0.033, z: 0.165, halfWidth: 0.028, halfHeight: 0.029, exponent: 3.0),
            LoftSection(y: 0.033, z: 0.265, halfWidth: 0.028, halfHeight: 0.029, exponent: 3.0),
            LoftSection(y: 0.033, z: 0.305, halfWidth: 0.024, halfHeight: 0.026, exponent: 2.8),
        ], segments: 22)
        for k in 0..<7 {
            p.rounded(.polymer, x: 0, y: 0.016, z: 0.140 + Float(k) * 0.025, w: 0.060, h: 0.010, l: 0.010, radius: 0.003)
        }
        p.tubePath(.polymer, points: [Vec3(0, 0.028, -0.040), Vec3(0, 0.010, -0.030), Vec3(0, 0.007, -0.008), Vec3(0, 0.010, 0.016), Vec3(0, 0.028, 0.026)], radius: 0.0045, segments: 8) // trigger guard
        p.rounded(.metal, x: 0, y: 0.030, z: -0.010, w: 0.008, h: 0.030, l: 0.010, radius: 0.003)
        grip(&p, .wood, topX: 0.038, topZ: -0.075, y0: -0.105, y1: 0.025, rake: 0.048, depth: 0.058, width: 0.036)
        // Full wooden stock sweeping back and down, lofted as one smooth piece.
        p.loft(.wood, [
            LoftSection(y: 0.030, z: -0.425, halfWidth: 0.023, halfHeight: 0.052, exponent: 3.2),
            LoftSection(y: 0.034, z: -0.385, halfWidth: 0.023, halfHeight: 0.055, exponent: 3.4),
            LoftSection(y: 0.040, z: -0.300, halfWidth: 0.021, halfHeight: 0.051, exponent: 3.4),
            LoftSection(y: 0.040, z: -0.210, halfWidth: 0.021, halfHeight: 0.046, exponent: 3.2),
            LoftSection(y: 0.040, z: -0.125, halfWidth: 0.024, halfHeight: 0.038, exponent: 3.0),
        ], segments: 22)
        p.rounded(.polymer, x: 0, y: -0.028, z: -0.420, w: 0.048, h: 0.110, l: 0.022, radius: 0.010) // recoil pad
    }

    private static func buildRifle(_ p: inout WeaponParts, carbine: Bool) {
        let barrelLen: Float = carbine ? 0.300 : 0.420
        let barrelZ: Float = carbine ? 0.360 : 0.430
        p.rounded(.metal, x: 0, y: 0.062, z: 0.040, w: 0.046, h: 0.078, l: 0.320, radius: 0.010) // receiver
        p.barrel(.metal, x: 0, y: 0.068, z0: barrelZ - barrelLen * 0.5, radius: 0.012, length: barrelLen, bore: 0.007)
        // Muzzle brake: lathed sleeve with chamfered ends and two dark ports.
        let mz = barrelZ + barrelLen * 0.5 + 0.03
        p.lathe(.metal, x: 0, y: 0.068, z: mz, profile: [
            LathePoint(0.008, -0.035), LathePoint(0.020, -0.035), LathePoint(0.020, -0.028), LathePoint(0.020, 0.026),
            LathePoint(0.018, 0.035), LathePoint(0.008, 0.035),
        ], axis: .z, segments: 24)
        for k in 0..<2 {
            p.rounded(.polymer, x: 0, y: 0.068, z: mz - 0.010 + Float(k) * 0.020, w: 0.042, h: 0.010, l: 0.011, radius: 0.003)
        }
        // Lofted polymer handguard with rail slots.
        let hgFront = barrelZ - barrelLen * 0.5 + 0.005
        let hgBack = hgFront - 0.210
        p.loft(.polymer, [
            LoftSection(y: 0.070, z: hgBack, halfWidth: 0.023, halfHeight: 0.025, exponent: 3.2),
            LoftSection(y: 0.070, z: hgBack + 0.03, halfWidth: 0.026, halfHeight: 0.028, exponent: 3.6),
            LoftSection(y: 0.070, z: hgFront - 0.03, halfWidth: 0.026, halfHeight: 0.028, exponent: 3.6),
            LoftSection(y: 0.070, z: hgFront, halfWidth: 0.023, halfHeight: 0.025, exponent: 3.2),
        ], segments: 24)
        for k in 0..<6 {
            p.rounded(.metal, x: 0, y: 0.070, z: barrelZ - barrelLen * 0.5 - 0.190 + Float(k) * 0.034, w: 0.056, h: 0.016, l: 0.014, radius: 0.004)
        }
        p.rounded(.metal, x: 0, y: 0.106, z: 0.060, w: 0.022, h: 0.014, l: 0.280, radius: 0.004)  // top rail
        // Lathed optic tube with a lens disc at the front.
        p.lathe(.metal, x: 0, y: 0.130, z: 0.120, profile: [
            LathePoint(0, -0.030), LathePoint(0.014, -0.030), LathePoint(0.017, -0.024), LathePoint(0.017, 0.024),
            LathePoint(0.014, 0.030), LathePoint(0, 0.030),
        ], axis: .z, segments: 24)
        p.lathe(.accent, x: 0, y: 0.130, z: 0.120, profile: [
            LathePoint(0, 0.0295), LathePoint(0.0125, 0.0295), LathePoint(0.0135, 0.0325), LathePoint(0, 0.0325),
        ], axis: .z, segments: 24)
        p.rounded(.metal, x: 0, y: 0.132, z: barrelZ - barrelLen * 0.5 - 0.06, w: 0.014, h: 0.036, l: 0.020, radius: 0.004) // front sight
        // Curved two-part magazine, lofted.
        p.verticalLoft(.polymer, [
            LoftSection(y: -0.185, z: 0.106, halfWidth: 0.015, halfHeight: 0.029, exponent: 3.0),
            LoftSection(y: -0.080, z: 0.088, halfWidth: 0.0155, halfHeight: 0.027, exponent: 3.2),
            LoftSection(y: 0.030, z: 0.070, halfWidth: 0.016, halfHeight: 0.025, exponent: 3.0),
        ], segments: 18)
        p.verticalLoft(.polymer, [
            LoftSection(y: -0.240, z: 0.131, halfWidth: 0.015, halfHeight: 0.028, exponent: 3.0),
            LoftSection(y: -0.170, z: 0.115, halfWidth: 0.0155, halfHeight: 0.027, exponent: 3.2),
        ], segments: 18)
        p.tubePath(.polymer, points: [Vec3(0, 0.026, -0.046), Vec3(0, 0.007, -0.036), Vec3(0, 0.004, -0.008), Vec3(0, 0.007, 0.020), Vec3(0, 0.026, 0.030)], radius: 0.0045, segments: 8) // trigger guard
        p.rounded(.metal, x: 0, y: 0.030, z: -0.012, w: 0.008, h: 0.030, l: 0.010, radius: 0.003)
        grip(&p, .polymer, topX: 0.034, topZ: -0.060, y0: -0.100, y1: 0.020, rake: 0.040, depth: 0.050, width: 0.032)
        // Buttstock.
        if carbine {
            p.rounded(.polymer, x: 0, y: 0.056, z: -0.205, w: 0.040, h: 0.092, l: 0.230, radius: 0.014)
            p.rounded(.polymer, x: 0, y: 0.050, z: -0.330, w: 0.044, h: 0.124, l: 0.030, radius: 0.012)
            p.tubePath(.metal, points: [Vec3(0, 0.088, -0.120), Vec3(0, 0.088, -0.320)], radius: 0.011, segments: 12)
        } else {
            p.loft(.polymer, [
                LoftSection(y: 0.046, z: -0.375, halfWidth: 0.022, halfHeight: 0.060, exponent: 3.2),
                LoftSection(y: 0.048, z: -0.340, halfWidth: 0.021, halfHeight: 0.062, exponent: 3.4),
                LoftSection(y: 0.050, z: -0.260, halfWidth: 0.020, halfHeight: 0.054, exponent: 3.4),
                LoftSection(y: 0.050, z: -0.170, halfWidth: 0.020, halfHeight: 0.046, exponent: 3.2),
                LoftSection(y: 0.048, z: -0.100, halfWidth: 0.021, halfHeight: 0.040, exponent: 3.0),
            ], segments: 22)
            p.rounded(.polymer, x: 0, y: 0.046, z: -0.382, w: 0.044, h: 0.128, l: 0.028, radius: 0.012)
        }
        // Bolt release / ejection port accent.
        p.rounded(.accent, x: 0.025, y: 0.070, z: 0.050, w: 0.008, h: 0.030, l: 0.075, radius: 0.004)
    }
}
