// Procedural high-polygon vehicle body meshes: one model per catalogue entry, built from
// lofted hulls, rounded boxes, torus tires with lathed rims, lathed lenses and swept tubes
// in a local frame (forward +Z, origin on the ground). Parts are grouped by material so the
// renderer can tint the paint, switch brake lights and flash emergency beacons per vehicle.
import Foundation
import Metal
import EmberCore
import EmberGame

enum VehiclePart: Hashable {
    case paint, glass, trim, rubber, chrome, cargo, lightWhite, lightRed, sign, beaconRed, beaconBlue, stripeRed
}

extension VehiclePart {
    func descriptor(paint: SIMD3<Float>, brakeLights: Bool, flash: Bool, emergency: Bool, textures: TextureLibrary) -> MaterialDescriptor {
        // Scanned detail set tinted by the part colour; roughness is the multiplier on the ORM roughness map.
        func detail(_ name: String, _ tint: SIMD3<Float>, roughness: Float, metallic: Float = 0, tiling: Float, normalStrength: Float = 1, aoStrength: Float = 0.85) -> MaterialDescriptor {
            let s = textures.detail(name)
            return MaterialDescriptor(albedo: s.albedo, normal: s.normal, emissive: nil, baseColor: SIMD4<Float>(tint.x, tint.y, tint.z, 1), roughness: roughness, metallic: metallic, hasAlbedo: s.hasAlbedo, hasNormal: s.hasNormal, emissiveStrength: 0, orm: s.orm, hasORM: s.hasORM, tiling: tiling, normalStrength: normalStrength, aoStrength: aoStrength)
        }
        // Smooth surfaces: glass and the emissive lenses / beacons.
        func solid(_ r: Float, _ g: Float, _ b: Float, roughness: Float, metallic: Float, emissiveStrength: Float = 0) -> MaterialDescriptor {
            MaterialDescriptor(albedo: textures.white, normal: nil, emissive: emissiveStrength > 0 ? textures.white : nil, baseColor: SIMD4<Float>(r, g, b, 1), roughness: roughness, metallic: metallic, hasAlbedo: false, hasNormal: false, emissiveStrength: emissiveStrength)
        }
        switch self {
        case .paint:
            // Clear-coated body paint: scanned plate detail (subtle dents, swirls) under the paint colour.
            let pc = SIMD3<Float>(min(1, paint.x * 1.08), min(1, paint.y * 1.08), min(1, paint.z * 1.08))
            return detail("paint", pc, roughness: 1.0, metallic: 0.55, tiling: 3.0, normalStrength: 0.45)
        case .glass:
            return solid(0.025, 0.045, 0.065, roughness: 0.06, metallic: 0.35)
        case .trim:
            return detail("polymer", SIMD3<Float>(0.045, 0.047, 0.052), roughness: 0.8, metallic: 0.1, tiling: 4.0, normalStrength: 0.8)
        case .rubber:
            return detail("rubber", SIMD3<Float>(0.030, 0.030, 0.032), roughness: 1.15, metallic: 0, tiling: 8.0, normalStrength: 1.3)
        case .chrome:
            return detail("metal", SIMD3<Float>(0.72, 0.74, 0.78), roughness: 0.30, metallic: 0, tiling: 2.0, normalStrength: 0.35)
        case .cargo:
            return detail("polymer", SIMD3<Float>(0.82, 0.82, 0.80), roughness: 0.6, metallic: 0.1, tiling: 3.0, normalStrength: 0.7)
        case .lightWhite:
            return solid(1.0, 0.94, 0.82, roughness: 0.2, metallic: 0, emissiveStrength: 2.6)
        case .lightRed:
            return solid(0.8, 0.08, 0.05, roughness: 0.25, metallic: 0, emissiveStrength: brakeLights ? 4.2 : 0.9)
        case .sign:
            return solid(0.55, 0.42, 0.1, roughness: 0.4, metallic: 0, emissiveStrength: 2.6)
        case .beaconRed:
            let on = emergency && flash
            return solid(0.45, 0.04, 0.03, roughness: 0.25, metallic: 0, emissiveStrength: on ? 6.0 : 0.15)
        case .beaconBlue:
            let on = emergency && !flash
            return solid(0.04, 0.12, 0.5, roughness: 0.25, metallic: 0, emissiveStrength: on ? 6.0 : 0.15)
        case .stripeRed:
            return detail("paint", SIMD3<Float>(0.62, 0.06, 0.05), roughness: 1.0, metallic: 0.3, tiling: 3.0, normalStrength: 0.4)
        }
    }
}

private struct VehicleParts {
    var builders: [VehiclePart: GeometryBuilder] = [:]
    /// Wheels built around their own pivot so the renderer can spin and steer them.
    var wheels: [(pivot: Vec3, front: Bool, parts: [VehiclePart: GeometryBuilder])] = []

    mutating func add(_ part: VehiclePart, _ body: (inout GeometryBuilder) -> Void) {
        var g = builders[part] ?? GeometryBuilder()
        body(&g)
        builders[part] = g
    }

    /// Plain box, kept for small flat details (plates, seams).
    mutating func box(_ part: VehiclePart, x: Float, y: Float, z: Float, w: Float, h: Float, l: Float) {
        var g = builders[part] ?? GeometryBuilder()
        g.addBox(minX: x - w * 0.5, maxX: x + w * 0.5, minZ: z - l * 0.5, maxZ: z + l * 0.5, y0: y - h * 0.5, y1: y + h * 0.5)
        builders[part] = g
    }

    /// Rounded box with smooth fillets: the main building block for body panels, bumpers,
    /// light bars, mirrors and beacons.
    mutating func rounded(_ part: VehiclePart, x: Float, y: Float, z: Float, w: Float, h: Float, l: Float, radius: Float, yaw: Float = 0, fillet: Int = 2, face: Int = 1) {
        var g = builders[part] ?? GeometryBuilder()
        g.addRoundedBox(center: Vec3(x, y, z), size: Vec3(w, h, l), radius: radius, filletSegments: fillet, faceSegments: face, yaw: yaw)
        builders[part] = g
    }

    /// Tapered box, kept for thin sloped panels (windscreens, pillars).
    mutating func tapered(_ part: VehiclePart, center: Vec3, y0: Float, y1: Float, bottomX: Float, bottomZ: Float, topX: Float, topZ: Float, topOffsetZ: Float = 0) {
        var g = builders[part] ?? GeometryBuilder()
        g.addTaperedBox(center: center, y0: y0, y1: y1, bottomX: bottomX, bottomZ: bottomZ, topX: topX, topZ: topZ, topOffsetZ: topOffsetZ)
        builders[part] = g
    }

    mutating func cylinder(_ part: VehiclePart, x: Float, y: Float, z: Float, radius: Float, bottomRadius: Float? = nil, width: Float, axis: CylinderAxis, segments: Int = 24) {
        var g = builders[part] ?? GeometryBuilder()
        g.addCylinder(center: Vec3(x, y, z), radiusBottom: bottomRadius ?? radius, radiusTop: radius, height: width, segments: segments, axis: axis, caps: true)
        builders[part] = g
    }

    mutating func lathe(_ part: VehiclePart, x: Float, y: Float, z: Float, profile: [LathePoint], axis: CylinderAxis = .y, segments: Int = 24) {
        var g = builders[part] ?? GeometryBuilder()
        g.addLathe(center: Vec3(x, y, z), profile: profile, segments: segments, axis: axis)
        builders[part] = g
    }

    mutating func torus(_ part: VehiclePart, x: Float, y: Float, z: Float, major: Float, minor: Float, segments: Int = 28, ringSegments: Int = 14, axis: CylinderAxis = .x) {
        var g = builders[part] ?? GeometryBuilder()
        g.addTorus(center: Vec3(x, y, z), majorRadius: major, minorRadius: minor, segments: segments, ringSegments: ringSegments, axis: axis)
        builders[part] = g
    }

    mutating func capsule(_ part: VehiclePart, x: Float, y: Float, z: Float, radius: Float, height: Float, axis: CylinderAxis = .y, segments: Int = 20) {
        var g = builders[part] ?? GeometryBuilder()
        g.addCapsule(center: Vec3(x, y, z), radius: radius, height: height, segments: segments, capRings: 6, axis: axis)
        builders[part] = g
    }

    mutating func tube(_ part: VehiclePart, points: [Vec3], radius: Float, segments: Int = 12) {
        var g = builders[part] ?? GeometryBuilder()
        g.addTube(points: points, radius: radius, segments: segments)
        builders[part] = g
    }

    mutating func loft(_ part: VehiclePart, sections: [LoftSection], segments: Int = 32) {
        var g = builders[part] ?? GeometryBuilder()
        g.addLoft(sections: sections, segments: segments)
        builders[part] = g
    }

    /// High-polygon wheel around the X axis: a torus tire, a lathed rim dish with five spokes
    /// and a hub cap on the outer side (`side` = +1 or -1). `bothSides` adds a dish on both faces
    /// (motorcycles).
    mutating func wheel(x: Float, y: Float, z: Float, radius r: Float, width: Float, side: Float, bothSides: Bool = false, spokes: Int = 5) {
        let saved = builders
        builders = [:]
        wheelGeometry(x: 0, y: 0, z: 0, radius: r, width: width, side: side, bothSides: bothSides, spokes: spokes)
        wheels.append((Vec3(x, y, z), z > 0, builders))
        builders = saved
    }

    private mutating func wheelGeometry(x: Float, y: Float, z: Float, radius r: Float, width: Float, side: Float, bothSides: Bool, spokes: Int) {
        let tube = min(width * 0.5, r * 0.36)
        let major = max(r - tube, 0.02)
        torus(.rubber, x: x, y: y, z: z, major: major, minor: tube, segments: 24, ringSegments: 12, axis: .x)
        let rimR = max(major - tube * 0.10, 0.03)
        let outer = width * 0.30
        let sides: [Float] = bothSides ? [1, -1] : [side >= 0 ? 1 : -1]
        for sd in sides {
            let o = sd * outer
            let profile: [LathePoint]
            if sd > 0 {
                profile = [LathePoint(rimR, o - 0.08), LathePoint(rimR, o - 0.015), LathePoint(rimR * 0.90, o + 0.012), LathePoint(rimR * 0.50, o + 0.022), LathePoint(0, o + 0.026)]
            } else {
                profile = [LathePoint(0, o - 0.026), LathePoint(rimR * 0.50, o - 0.022), LathePoint(rimR * 0.90, o - 0.012), LathePoint(rimR, o + 0.015), LathePoint(rimR, o + 0.08)]
            }
            lathe(.chrome, x: x, y: y, z: z, profile: profile, axis: .x, segments: 24)
            // Hub cap.
            var hub = builders[.chrome] ?? GeometryBuilder()
            hub.addEllipsoid(center: Vec3(x + sd * (o + 0.012), y, z), radii: Vec3(0.03, r * 0.17, r * 0.17), segments: 12, rings: 6)
            builders[.chrome] = hub
            // Spokes fanned around the wheel axis.
            if spokes > 0 {
                let sw = max(r * 0.07, 0.02)
                var spoke = GeometryBuilder()
                spoke.addRoundedBox(center: Vec3(0, 0, rimR * 0.55), size: Vec3(0.032, sw, rimR * 0.92), radius: 0.01, filletSegments: 1, faceSegments: 1)
                var g = builders[.chrome] ?? GeometryBuilder()
                for k in 0..<spokes {
                    let a = Float(k) / Float(spokes) * Float.pi * 2
                    g.append(spoke.mesh, transform: Mat4.translation(Vec3(x + sd * (o + 0.004), y, z)) * Mat4.rotationX(a))
                }
                builders[.chrome] = g
            }
        }
    }
}

/// GPU meshes for one vehicle model: body parts (with a simplified far LOD) and wheels.
struct VehicleMeshSet {
    struct Part { let part: VehiclePart; let mesh: StaticMesh; let lod1: StaticMesh? }
    struct Wheel { let pivot: Vec3; let front: Bool; let parts: [(part: VehiclePart, mesh: StaticMesh)] }
    var body: [Part] = []
    var wheels: [Wheel] = []
}

enum VehicleMeshBuilder {
    /// Distance (m) beyond which the simplified body is drawn.
    static let lodDistance: Float = 55

    static func build(spec: VehicleSpec, device: MTLDevice) -> VehicleMeshSet {
        var p = VehicleParts()
        switch spec.kind {
        case .moto: buildMoto(&p, spec)
        case .truck, .fire, .ambulance, .bus: buildTruckFamily(&p, spec)
        default: buildCar(&p, spec)
        }
        var set = VehicleMeshSet()
        for (part, builder) in p.builders.sorted(by: { "\($0.key)" < "\($1.key)" }) {
            let data = builder.mesh
            guard let mesh = MeshFactory.makeMesh(data, device: device) else { continue }
            let low = MeshSimplifier.simplify(data, cellSize: 0.09)
            let lod1 = low.indices.count < data.indices.count ? MeshFactory.makeMesh(low, device: device) : nil
            set.body.append(VehicleMeshSet.Part(part: part, mesh: mesh, lod1: lod1))
        }
        for w in p.wheels {
            var parts: [(part: VehiclePart, mesh: StaticMesh)] = []
            for (part, builder) in w.parts {
                if let mesh = MeshFactory.makeMesh(builder.mesh, device: device) { parts.append((part, mesh)) }
            }
            set.wheels.append(VehicleMeshSet.Wheel(pivot: w.pivot, front: w.front, parts: parts))
        }
        return set
    }

    // MARK: - Cars, SUVs, vans, pickups

    private static func buildCar(_ p: inout VehicleParts, _ s: VehicleSpec) {
        let L = s.length, W = s.width, H = s.height, wb = s.wheelbase, r = s.wheelRadius
        let gc = max(0.22, r * 0.62)
        let belt = gc + (H - gc) * 0.50
        let track = W - 0.20

        // Wheels (4): torus tires, lathed rims with five spokes, and a dark side sill.
        for sz in [-1.0, 1.0] as [Float] {
            for sx in [-1.0, 1.0] as [Float] {
                p.wheel(x: sx * (track * 0.5), y: r, z: sz * (wb * 0.5), radius: r, width: 0.26, side: sx)
            }
            // Side skirt between the axles.
            p.rounded(.trim, x: sz * (W * 0.5 - 0.03), y: gc + 0.03, z: 0, w: 0.09, h: 0.14, l: wb - r * 2.2, radius: 0.03)
        }

        var cabinCenter = -L * 0.06
        var cabinLen = L * 0.46
        var topInset: Float = 0.76
        var roofSlope: Float = 0.74
        var roofShift: Float = 0.42
        var beltY = belt

        switch s.kind {
        case .hatch:
            cabinCenter = -L * 0.10; cabinLen = L * 0.54; roofSlope = 0.80; roofShift = 0.26
        case .wagon:
            cabinCenter = -L * 0.13; cabinLen = L * 0.62; roofSlope = 0.84; roofShift = 0.16; topInset = 0.78
        case .coupe:
            cabinCenter = -L * 0.07; cabinLen = L * 0.44
        case .sports:
            cabinCenter = -L * 0.07; cabinLen = L * 0.42; topInset = 0.74; roofSlope = 0.70; beltY = gc + (H - gc) * 0.56
        case .roadster:
            cabinCenter = -L * 0.12; cabinLen = L * 0.36; topInset = 0.72; roofSlope = 0.66; beltY = gc + (H - gc) * 0.58
        case .muscle:
            cabinCenter = -L * 0.10; cabinLen = L * 0.40; roofSlope = 0.72
        case .suv, .crossover:
            cabinCenter = -L * 0.10; cabinLen = L * 0.62; roofSlope = 0.84; roofShift = 0.16; topInset = 0.82
        case .pickup:
            cabinCenter = L * 0.10; cabinLen = L * 0.34; roofSlope = 0.80; roofShift = 0.2; topInset = 0.80
        case .limo:
            cabinCenter = -L * 0.01; cabinLen = L * 0.66; roofSlope = 0.88; roofShift = 0.2; topInset = 0.78
        case .police:
            if H > 1.6 { cabinCenter = -L * 0.10; cabinLen = L * 0.62; roofSlope = 0.84; roofShift = 0.16; topInset = 0.82 }
            else { cabinCenter = -L * 0.07; cabinLen = L * 0.44 }
        default:
            break
        }

        // Lower body: a smooth lofted hull (rounded shoulders, tapered nose and tail) and a hood crease.
        let hullMid = (gc + beltY) * 0.5
        let hullHalf = (beltY - gc) * 0.5
        let sleek = s.kind == .sports || s.kind == .coupe || s.kind == .roadster || s.kind == .muscle
        p.add(.paint) { g in
            let secs: [LoftSection] = [
                LoftSection(y: hullMid - 0.012, z: -L * 0.5, halfWidth: W * 0.46, halfHeight: hullHalf * 0.88, exponent: 3.0),
                LoftSection(y: hullMid, z: -L * 0.455, halfWidth: W * 0.492, halfHeight: hullHalf * 0.975, exponent: 3.8),
                LoftSection(y: hullMid, z: -L * 0.25, halfWidth: W * 0.5, halfHeight: hullHalf, exponent: 4.4),
                LoftSection(y: hullMid, z: 0.0, halfWidth: W * 0.5, halfHeight: hullHalf, exponent: 4.4),
                LoftSection(y: hullMid, z: L * 0.25, halfWidth: W * 0.5, halfHeight: hullHalf, exponent: 4.4),
                LoftSection(y: hullMid - 0.004, z: L * 0.45, halfWidth: W * 0.49, halfHeight: hullHalf * (sleek ? 0.94 : 0.97), exponent: 3.8),
                LoftSection(y: hullMid - (sleek ? 0.03 : 0.012), z: L * 0.5, halfWidth: W * 0.455, halfHeight: hullHalf * 0.88, exponent: 3.0),
            ]
            g.addLoft(sections: secs, segments: 36)
            // Hood crease and boot lid lip.
            g.addRoundedBox(center: Vec3(0, beltY + 0.012, L * 0.34), size: Vec3(W * 0.76, 0.045, L * 0.24), radius: 0.02)
        }

        // Cabin glass + roof.
        let roofY = H - 0.06
        let cabinBottomW = W * 0.90, cabinTopW = W * topInset
        let topLen = cabinLen * roofSlope
        let topZ = cabinCenter + roofShift * (cabinLen - topLen) * 0.5
        let cabinRear = cabinCenter - cabinLen * 0.5
        let cabinFront = cabinCenter + cabinLen * 0.5
        let roofRear = topZ - topLen * 0.5
        let roofFront = topZ + topLen * 0.5
        let cabMid = (beltY + roofY) * 0.5
        let cabHalf = (roofY - beltY) * 0.5
        p.add(.glass) { g in
            if s.kind != .roadster {
                // Raked greenhouse lofted from the beltline to the roof.
                let secs: [LoftSection] = [
                    LoftSection(y: cabMid - 0.025, z: cabinRear, halfWidth: cabinBottomW * 0.445, halfHeight: cabHalf * 0.86, exponent: 3.0),
                    LoftSection(y: cabMid, z: roofRear, halfWidth: cabinTopW * 0.49, halfHeight: cabHalf, exponent: 3.8),
                    LoftSection(y: cabMid, z: roofFront, halfWidth: cabinTopW * 0.49, halfHeight: cabHalf, exponent: 3.8),
                    LoftSection(y: cabMid - 0.025, z: cabinFront, halfWidth: cabinBottomW * 0.445, halfHeight: cabHalf * 0.86, exponent: 3.0),
                ]
                g.addLoft(sections: secs, segments: 32)
            } else {
                // Low raked windscreen for the roadster, lofted as a rounded wedge.
                let zs = cabinCenter + cabinLen * 0.4
                let secs: [LoftSection] = [
                    LoftSection(y: beltY + 0.03, z: zs + 0.40, halfWidth: cabinBottomW * 0.42, halfHeight: 0.035, exponent: 3.4),
                    LoftSection(y: beltY + 0.12, z: zs + 0.12, halfWidth: cabinBottomW * 0.40, halfHeight: 0.075, exponent: 3.2),
                    LoftSection(y: beltY + 0.17, z: zs - 0.16, halfWidth: cabinBottomW * 0.36, halfHeight: 0.105, exponent: 3.0),
                ]
                g.addLoft(sections: secs, segments: 28)
            }
        }
        if s.kind == .roadster {
            // Open cockpit: dark interior tub and chrome roll hoops.
            p.rounded(.trim, x: 0, y: beltY + 0.02, z: cabinCenter - cabinLen * 0.17, w: cabinBottomW * 0.84, h: 0.08, l: cabinLen * 0.66, radius: 0.04)
            for x in [-0.32, 0.32] as [Float] {
                p.torus(.chrome, x: x, y: beltY + 0.13, z: cabinCenter - cabinLen * 0.5 + 0.16, major: 0.105, minor: 0.022, segments: 18, ringSegments: 10, axis: .x)
            }
        } else {
            // Body-colour roof panel with a rounded crown.
            p.add(.paint) { g in
                let rMid = (roofY + H) * 0.5
                let rHalf = (H - roofY) * 0.5
                let secs: [LoftSection] = [
                    LoftSection(y: rMid - 0.004, z: roofRear - 0.015, halfWidth: cabinTopW * 0.46, halfHeight: rHalf * 0.95, exponent: 3.2),
                    LoftSection(y: rMid, z: roofRear + topLen * 0.12, halfWidth: cabinTopW * 0.52, halfHeight: rHalf, exponent: 4.4),
                    LoftSection(y: rMid, z: roofFront - topLen * 0.12, halfWidth: cabinTopW * 0.52, halfHeight: rHalf, exponent: 4.4),
                    LoftSection(y: rMid - 0.004, z: roofFront + 0.015, halfWidth: cabinTopW * 0.46, halfHeight: rHalf * 0.95, exponent: 3.2),
                ]
                g.addLoft(sections: secs, segments: 32)
            }
            // Slim body-colour pillars at the cabin corners break up the glass.
            let px = cabinBottomW * 0.47
            for sx in [-1.0, 1.0] as [Float] {
                p.rounded(.paint, x: sx * px, y: (beltY + roofY) * 0.5, z: cabinFront - 0.05, w: 0.085, h: roofY - beltY, l: 0.11, radius: 0.03)
                p.rounded(.paint, x: sx * px, y: (beltY + roofY) * 0.5, z: cabinRear + 0.05, w: 0.085, h: roofY - beltY, l: 0.13, radius: 0.03)
            }
        }

        // Bumpers, grille, mirrors, handles, plates, exhaust.
        p.rounded(.trim, x: 0, y: gc + 0.16, z: L * 0.5 - 0.09, w: W * 0.95, h: 0.26, l: 0.28, radius: 0.09)
        p.rounded(.trim, x: 0, y: gc + 0.18, z: -L * 0.5 + 0.09, w: W * 0.95, h: 0.26, l: 0.28, radius: 0.09)
        p.rounded(.trim, x: 0, y: beltY - 0.22, z: L * 0.5 + 0.004, w: W * 0.52, h: 0.18, l: 0.07, radius: 0.04)
        p.rounded(.chrome, x: 0, y: beltY - 0.22, z: L * 0.5 + 0.035, w: W * 0.44, h: 0.035, l: 0.03, radius: 0.012)
        for sx in [-1.0, 1.0] as [Float] {
            let mx = sx * (W * 0.5 + 0.08), my = beltY + 0.09
            let mz = cabinCenter + cabinLen * 0.36
            p.rounded(.paint, x: mx, y: my, z: mz, w: 0.17, h: 0.10, l: 0.12, radius: 0.04)
            p.rounded(.trim, x: mx - sx * 0.07, y: my - 0.03, z: mz + 0.02, w: 0.10, h: 0.03, l: 0.05, radius: 0.012)
            p.rounded(.trim, x: sx * (cabinBottomW * 0.5 + 0.006), y: beltY - 0.10, z: cabinCenter - cabinLen * 0.12, w: 0.035, h: 0.045, l: 0.17, radius: 0.015)
            p.rounded(.trim, x: sx * (cabinBottomW * 0.5 + 0.006), y: beltY - 0.10, z: cabinCenter + cabinLen * 0.12, w: 0.035, h: 0.045, l: 0.17, radius: 0.015)
            // Headlights and tail lights: rounded lenses.
            p.rounded(.lightWhite, x: sx * (W * 0.5 - 0.40), y: beltY - 0.20, z: L * 0.5 - 0.02, w: 0.40, h: 0.15, l: 0.12, radius: 0.05)
            p.rounded(.lightRed, x: sx * (W * 0.5 - 0.40), y: beltY - 0.15, z: -L * 0.5 + 0.02, w: 0.42, h: 0.14, l: 0.10, radius: 0.045)
            p.cylinder(.chrome, x: sx * W * 0.27, y: gc + 0.05, z: -L * 0.5 - 0.03, radius: 0.055, width: 0.2, axis: .z, segments: 20)
        }
        p.rounded(.chrome, x: 0, y: gc + 0.20, z: L * 0.5 + 0.075, w: 0.46, h: 0.12, l: 0.03, radius: 0.012)
        p.rounded(.chrome, x: 0, y: beltY - 0.36, z: -L * 0.5 - 0.01, w: 0.48, h: 0.12, l: 0.03, radius: 0.012)

        // Kind-specific extras.
        switch s.kind {
        case .sports, .muscle:
            p.rounded(.paint, x: 0, y: beltY + 0.34, z: -L * 0.5 + 0.22, w: W * 0.84, h: 0.05, l: 0.30, radius: 0.025)
            for sx in [-1.0, 1.0] as [Float] {
                p.rounded(.trim, x: sx * W * 0.30, y: beltY + 0.18, z: -L * 0.5 + 0.24, w: 0.07, h: 0.30, l: 0.16, radius: 0.025)
            }
            p.rounded(.trim, x: 0, y: beltY + 0.04, z: L * 0.26, w: 0.52, h: 0.07, l: 0.72, radius: 0.03)
        case .suv, .crossover:
            // Roof rails.
            for sx in [-1.0, 1.0] as [Float] {
                p.tube(.trim, points: [Vec3(sx * cabinTopW * 0.36, H + 0.055, roofRear + 0.15), Vec3(sx * cabinTopW * 0.36, H + 0.07, topZ), Vec3(sx * cabinTopW * 0.36, H + 0.055, roofFront - 0.15)], radius: 0.028, segments: 10)
            }
        case .pickup:
            let bedFront = -L * 0.5 + L * 0.40
            let bedBack = -L * 0.5 + 0.06
            for sx in [-1.0, 1.0] as [Float] {
                p.rounded(.paint, x: sx * (W * 0.5 - 0.07), y: beltY + 0.20, z: (bedFront + bedBack) * 0.5, w: 0.14, h: 0.42, l: bedFront - bedBack, radius: 0.05)
            }
            p.rounded(.paint, x: 0, y: beltY + 0.20, z: bedBack, w: W, h: 0.42, l: 0.13, radius: 0.05)
            p.rounded(.trim, x: 0, y: beltY + 0.02, z: (bedFront + bedBack) * 0.5, w: W * 0.84, h: 0.045, l: bedFront - bedBack - 0.1, radius: 0.02)
            for sx in [-1.0, 1.0] as [Float] {
                p.tube(.trim, points: [Vec3(sx * cabinTopW * 0.36, H + 0.05, roofRear + 0.1), Vec3(sx * cabinTopW * 0.36, H + 0.06, roofFront - 0.1)], radius: 0.025, segments: 10)
            }
        case .taxi:
            p.rounded(.trim, x: 0, y: H + 0.035, z: topZ, w: 0.80, h: 0.06, l: 0.30, radius: 0.025)
            p.rounded(.sign, x: 0, y: H + 0.15, z: topZ, w: 0.70, h: 0.20, l: 0.26, radius: 0.05)
        case .police:
            // Push bar and roof light bar.
            p.rounded(.trim, x: 0, y: gc + 0.44, z: L * 0.5 + 0.13, w: W * 0.62, h: 0.46, l: 0.08, radius: 0.035)
            for sx in [-1.0, 1.0] as [Float] {
                p.rounded(.trim, x: sx * W * 0.22, y: gc + 0.42, z: L * 0.5 + 0.13, w: 0.08, h: 0.50, l: 0.10, radius: 0.03)
            }
            p.rounded(.trim, x: 0, y: H + 0.035, z: topZ, w: 1.24, h: 0.07, l: 0.32, radius: 0.03)
            p.rounded(.beaconRed, x: -0.31, y: H + 0.15, z: topZ, w: 0.52, h: 0.16, l: 0.28, radius: 0.06)
            p.rounded(.beaconBlue, x: 0.31, y: H + 0.15, z: topZ, w: 0.52, h: 0.16, l: 0.28, radius: 0.06)
        case .van:
            break
        default:
            break
        }

        if s.kind == .van {
            buildVan(&p, s)
        }
    }

    /// Van: tall rounded cargo box with a raked windscreen, cab side windows and roof ribs.
    private static func buildVan(_ p: inout VehicleParts, _ s: VehicleSpec) {
        let L = s.length, W = s.width, H = s.height, r = s.wheelRadius
        let gc = max(0.24, r * 0.62)
        let belt = gc + (H - gc) * 0.50
        // The lower hull from buildCar already exists; add the rounded cargo box above it.
        p.rounded(.paint, x: 0, y: (belt + H) * 0.5, z: -L * 0.04, w: W * 0.98, h: H - belt, l: L * 0.94, radius: 0.14, fillet: 3, face: 2)
        // Windscreen and cab side windows.
        p.tapered(.glass, center: Vec3(0, 0, L * 0.5 - 0.32), y0: belt + 0.06, y1: H * 0.84, bottomX: W * 0.88, bottomZ: 0.86, topX: W * 0.82, topZ: 0.28, topOffsetZ: -0.42)
        for sx in [-1.0, 1.0] as [Float] {
            p.rounded(.glass, x: sx * (W * 0.5 - 0.02), y: (belt + H * 0.78) * 0.5 + 0.04, z: L * 0.30, w: 0.06, h: H * 0.30, l: L * 0.22, radius: 0.025)
            p.rounded(.paint, x: sx * (W * 0.5 - 0.03), y: H * 0.52, z: -L * 0.12, w: 0.07, h: H * 0.72, l: 0.11, radius: 0.03)
        }
        // Roof ribs and rear door seam.
        for z in stride(from: -L * 0.30, through: L * 0.20, by: L * 0.14) {
            p.rounded(.paint, x: 0, y: H + 0.008, z: z, w: W * 0.84, h: 0.04, l: 0.075, radius: 0.018)
        }
        p.rounded(.trim, x: 0, y: H * 0.60, z: -L * 0.5 + 0.02, w: 0.05, h: H * 0.60, l: 0.05, radius: 0.015)
        p.rounded(.trim, x: 0, y: belt + 0.1, z: L * 0.5 - 0.01, w: W * 0.90, h: 0.10, l: 0.07, radius: 0.03)
        p.cylinder(.chrome, x: W * 0.36, y: gc + 0.32, z: -L * 0.12, radius: 0.14, width: 0.9, axis: .z, segments: 20)
    }

    // MARK: - Trucks, buses, emergency vehicles

    private static func buildTruckFamily(_ p: inout VehicleParts, _ s: VehicleSpec) {
        let L = s.length, W = s.width, H = s.height, wb = s.wheelbase, r = s.wheelRadius
        let gc = max(0.28, r * 0.6)
        let track = W - 0.30
        let isBus = s.kind == .bus
        let isFire = s.kind == .fire
        let isAmbulance = s.kind == .ambulance

        // Wheels: front axle and a rear tandem pair (single axle for the bus).
        var axles: [Float] = [wb * 0.5, -wb * 0.5]
        if !isBus { axles.append(-wb * 0.5 + 1.15) }
        for az in axles {
            for sx in [-1.0, 1.0] as [Float] {
                p.wheel(x: sx * (track * 0.5), y: r, z: az, radius: r, width: 0.32, side: sx, spokes: 6)
            }
        }
        // Chassis rail.
        p.rounded(.trim, x: 0, y: gc + 0.10, z: 0, w: W * 0.72, h: 0.24, l: L * 0.9, radius: 0.05)

        if isBus {
            // One long rounded body with a continuous window band.
            p.add(.paint) { g in
                let mid = (gc + 0.1 + H * 0.95) * 0.5
                let half = (H * 0.95 - gc - 0.1) * 0.5
                let secs: [LoftSection] = [
                    LoftSection(y: mid, z: -L * 0.5, halfWidth: W * 0.46, halfHeight: half * 0.94, exponent: 4.0),
                    LoftSection(y: mid, z: -L * 0.47, halfWidth: W * 0.492, halfHeight: half * 0.99, exponent: 5.0),
                    LoftSection(y: mid, z: 0, halfWidth: W * 0.50, halfHeight: half, exponent: 5.0),
                    LoftSection(y: mid, z: L * 0.47, halfWidth: W * 0.492, halfHeight: half * 0.99, exponent: 5.0),
                    LoftSection(y: mid, z: L * 0.5, halfWidth: W * 0.46, halfHeight: half * 0.94, exponent: 4.0),
                ]
                g.addLoft(sections: secs, segments: 32)
            }
            for sx in [-1.0, 1.0] as [Float] {
                p.rounded(.glass, x: sx * (W * 0.5 - 0.012), y: H * 0.60, z: 0, w: 0.06, h: H * 0.30, l: L * 0.84, radius: 0.025)
                p.rounded(.trim, x: sx * (W * 0.5 - 0.008), y: gc + 0.22, z: 0, w: 0.065, h: 0.18, l: L * 0.92, radius: 0.03)
            }
            p.rounded(.glass, x: 0, y: H * 0.60, z: L * 0.5 - 0.03, w: W * 0.84, h: H * 0.36, l: 0.09, radius: 0.035)
            p.rounded(.glass, x: 0, y: H * 0.62, z: -L * 0.5 + 0.03, w: W * 0.78, h: H * 0.26, l: 0.09, radius: 0.035)
            p.rounded(.cargo, x: 0, y: H * 0.965, z: 0, w: W * 0.80, h: 0.10, l: L * 0.76, radius: 0.04)
            p.rounded(.sign, x: 0, y: H * 0.82, z: L * 0.5 + 0.005, w: W * 0.62, h: 0.30, l: 0.06, radius: 0.04)
            p.rounded(.trim, x: 0, y: gc + 0.30, z: L * 0.5 - 0.02, w: W * 0.94, h: 0.36, l: 0.24, radius: 0.09)
            p.rounded(.trim, x: 0, y: gc + 0.30, z: -L * 0.5 + 0.02, w: W * 0.94, h: 0.36, l: 0.24, radius: 0.09)
            for sx in [-1.0, 1.0] as [Float] {
                p.rounded(.lightWhite, x: sx * (W * 0.5 - 0.42), y: H * 0.36, z: L * 0.5 - 0.01, w: 0.42, h: 0.18, l: 0.10, radius: 0.05)
                p.rounded(.lightRed, x: sx * (W * 0.5 - 0.42), y: H * 0.36, z: -L * 0.5 + 0.01, w: 0.42, h: 0.18, l: 0.10, radius: 0.05)
            }
            return
        }

        // Cab at the front (rounded box with a sloped roof crest).
        let cabFront = L * 0.5
        let cabBack = L * 0.5 - 2.05
        let cabH = H * 0.80
        p.rounded(.paint, x: 0, y: (gc + 0.2 + cabH) * 0.5, z: (cabFront + cabBack) * 0.5, w: W, h: cabH - gc - 0.2, l: cabFront - cabBack, radius: 0.12, fillet: 3, face: 2)
        p.rounded(.glass, x: 0, y: cabH * 0.62, z: cabFront - 0.02, w: W * 0.82, h: cabH * 0.34, l: 0.10, radius: 0.035)
        for sx in [-1.0, 1.0] as [Float] {
            p.rounded(.glass, x: sx * (W * 0.5 + 0.002), y: cabH * 0.64, z: cabFront - 0.95, w: 0.06, h: cabH * 0.30, l: 1.15, radius: 0.025)
            p.rounded(.trim, x: sx * (W * 0.5 + 0.10), y: cabH * 0.66, z: cabFront - 0.45, w: 0.10, h: 0.42, l: 0.15, radius: 0.035)
            p.rounded(.lightWhite, x: sx * (W * 0.5 - 0.36), y: gc + 0.85, z: cabFront + 0.005, w: 0.36, h: 0.20, l: 0.10, radius: 0.05)
            p.cylinder(.chrome, x: sx * (W * 0.5 + 0.07), y: gc + 0.55, z: cabBack + 0.6, radius: 0.26, width: 1.0, axis: .z, segments: 24)
        }
        p.rounded(.trim, x: 0, y: gc + 0.42, z: cabFront + 0.06, w: W * 1.0, h: 0.36, l: 0.26, radius: 0.09)
        p.rounded(.trim, x: 0, y: gc + 0.90, z: cabFront + 0.005, w: W * 0.58, h: 0.52, l: 0.08, radius: 0.04)
        for k in 0..<3 {
            p.rounded(.chrome, x: 0, y: gc + 0.72 + Float(k) * 0.16, z: cabFront + 0.055, w: W * 0.52, h: 0.035, l: 0.03, radius: 0.012)
        }

        // Rear body: a rounded cargo / service box.
        let bodyFront = cabBack - 0.22
        let bodyBack = -L * 0.5 + 0.12
        let bodyMid = (bodyFront + bodyBack) * 0.5
        let bodyLen = bodyFront - bodyBack
        let bodyTop = H
        let bodyMat: VehiclePart = (isFire || isAmbulance) ? .paint : .cargo
        p.rounded(bodyMat, x: 0, y: (gc + 0.55 + bodyTop) * 0.5, z: bodyMid, w: W, h: bodyTop - gc - 0.55, l: bodyLen, radius: 0.10, fillet: 3, face: 2)
        // Side ribs, rear door frame and tail lights.
        for sx in [-1.0, 1.0] as [Float] {
            var z = bodyBack + 0.4
            while z < bodyFront - 0.2 {
                p.rounded(.trim, x: sx * (W * 0.5 + 0.002), y: (gc + 0.55 + bodyTop) * 0.5, z: z, w: 0.04, h: bodyTop - gc - 0.80, l: 0.075, radius: 0.015)
                z += 0.62
            }
            p.rounded(.lightRed, x: sx * (W * 0.5 - 0.36), y: gc + 0.72, z: bodyBack - 0.005, w: 0.38, h: 0.18, l: 0.10, radius: 0.05)
        }
        p.rounded(.trim, x: 0, y: gc + 0.34, z: bodyBack - 0.04, w: W * 0.96, h: 0.26, l: 0.24, radius: 0.09)
        p.rounded(.trim, x: 0, y: (gc + 0.55 + bodyTop) * 0.5, z: bodyBack - 0.005, w: 0.08, h: bodyTop - gc - 0.85, l: 0.07, radius: 0.02)

        if isAmbulance {
            for sx in [-1.0, 1.0] as [Float] {
                p.rounded(.stripeRed, x: sx * (W * 0.5 + 0.004), y: H * 0.56, z: bodyMid, w: 0.03, h: 0.34, l: bodyLen * 0.92, radius: 0.012)
            }
            p.rounded(.stripeRed, x: 0, y: H * 0.56, z: bodyBack - 0.02, w: W * 0.92, h: 0.34, l: 0.04, radius: 0.015)
            p.rounded(.trim, x: 0, y: cabH + 0.035, z: (cabFront + cabBack) * 0.5 - 0.1, w: 1.30, h: 0.08, l: 0.34, radius: 0.03)
            p.rounded(.beaconRed, x: -0.32, y: cabH + 0.15, z: (cabFront + cabBack) * 0.5 - 0.1, w: 0.54, h: 0.16, l: 0.30, radius: 0.06)
            p.rounded(.beaconBlue, x: 0.32, y: cabH + 0.15, z: (cabFront + cabBack) * 0.5 - 0.1, w: 0.54, h: 0.16, l: 0.30, radius: 0.06)
            p.rounded(.glass, x: 0, y: H * 0.78, z: bodyBack - 0.01, w: W * 0.5, h: 0.42, l: 0.07, radius: 0.03)
        }
        if isFire {
            // Chrome roll-up compartment doors, a swept roof ladder and the light bar.
            for sx in [-1.0, 1.0] as [Float] {
                for k in 0..<3 {
                    let z = bodyMid + (Float(k) - 1) * bodyLen * 0.30
                    p.rounded(.chrome, x: sx * (W * 0.5 + 0.004), y: gc + 1.35, z: z, w: 0.045, h: 1.15, l: bodyLen * 0.26, radius: 0.02)
                }
                p.rounded(.stripeRed, x: sx * (W * 0.5 + 0.012), y: gc + 0.5, z: bodyMid, w: 0.04, h: 0.16, l: bodyLen * 0.94, radius: 0.015)
            }
            for sx in [-0.46, 0.46] as [Float] {
                p.tube(.chrome, points: [Vec3(sx, H + 0.30, bodyBack + 0.12), Vec3(sx, H + 0.30, bodyMid), Vec3(sx, H + 0.30, bodyFront - 0.12)], radius: 0.042, segments: 12)
            }
            var z = bodyBack + 0.3
            while z < bodyFront - 0.4 {
                p.tube(.chrome, points: [Vec3(-0.46, H + 0.30, z), Vec3(0.46, H + 0.30, z)], radius: 0.026, segments: 8)
                z += 0.42
            }
            for sx in [-0.8, 0.8] as [Float] {
                p.rounded(.trim, x: sx, y: H + 0.14, z: bodyMid, w: 0.10, h: 0.24, l: bodyLen * 0.78, radius: 0.03)
            }
            p.rounded(.trim, x: 0, y: cabH + 0.04, z: (cabFront + cabBack) * 0.5 - 0.1, w: 1.5, h: 0.08, l: 0.34, radius: 0.03)
            p.rounded(.beaconRed, x: -0.36, y: cabH + 0.17, z: (cabFront + cabBack) * 0.5 - 0.1, w: 0.62, h: 0.17, l: 0.30, radius: 0.06)
            p.rounded(.beaconRed, x: 0.06, y: cabH + 0.17, z: (cabFront + cabBack) * 0.5 - 0.1, w: 0.20, h: 0.17, l: 0.28, radius: 0.06)
            p.rounded(.beaconBlue, x: 0.44, y: cabH + 0.17, z: (cabFront + cabBack) * 0.5 - 0.1, w: 0.50, h: 0.17, l: 0.30, radius: 0.06)
        }
    }

    // MARK: - Motorcycles

    private static func buildMoto(_ p: inout VehicleParts, _ s: VehicleSpec) {
        let W = s.width, H = s.height, wb = s.wheelbase, r = s.wheelRadius
        for sz in [-1.0, 1.0] as [Float] {
            p.wheel(x: 0, y: r, z: sz * (wb * 0.5), radius: r, width: 0.15, side: 1, bothSides: true, spokes: 3)
        }
        // Tank, frame and tail: a rounded lofted body with a tapered nose.
        p.add(.paint) { g in
            let mid = (r * 0.55 + H * 0.70) * 0.5
            let half = (H * 0.70 - r * 0.55) * 0.5
            let secs: [LoftSection] = [
                LoftSection(y: mid - 0.04, z: -0.56, halfWidth: 0.10, halfHeight: half * 0.55, exponent: 3.0),
                LoftSection(y: mid, z: -0.30, halfWidth: 0.155, halfHeight: half * 0.95, exponent: 3.4),
                LoftSection(y: mid + 0.02, z: 0.0, halfWidth: 0.18, halfHeight: half, exponent: 3.4),
                LoftSection(y: mid, z: 0.30, halfWidth: 0.14, halfHeight: half * 0.82, exponent: 3.2),
                LoftSection(y: mid - 0.02, z: 0.48, halfWidth: 0.09, halfHeight: half * 0.55, exponent: 3.0),
            ]
            g.addLoft(sections: secs, segments: 28)
            // Tail cowl and front cowl.
            g.addRoundedBox(center: Vec3(0, H * 0.63, -wb * 0.5 - 0.06), size: Vec3(0.22, 0.10, 0.48), radius: 0.045)
            g.addRoundedBox(center: Vec3(0, r * 1.70, wb * 0.5 + 0.0), size: Vec3(0.18, 0.24, 0.30), radius: 0.07)
        }
        // Seat, engine, forks, bars, exhaust, lights.
        p.rounded(.trim, x: 0, y: H * 0.74, z: -0.36, w: 0.30, h: 0.12, l: 0.62, radius: 0.055)
        p.rounded(.trim, x: 0, y: H * 0.42, z: 0.02, w: 0.34, h: 0.36, l: 0.44, radius: 0.08)
        for sx in [-1.0, 1.0] as [Float] {
            p.tube(.chrome, points: [Vec3(sx * 0.09, r, wb * 0.5), Vec3(sx * 0.09, H * 0.80, wb * 0.5 - 0.40)], radius: 0.027, segments: 10)
            p.rounded(.trim, x: sx * 0.16, y: H * 0.80, z: wb * 0.5 - 0.40, w: 0.05, h: 0.035, l: 0.42, radius: 0.015)
        }
        p.tube(.chrome, points: [Vec3(-0.36, H * 0.80, wb * 0.5 - 0.40), Vec3(0, H * 0.80, wb * 0.5 - 0.36), Vec3(0.36, H * 0.80, wb * 0.5 - 0.40)], radius: 0.024, segments: 10)
        // Swept twin exhaust.
        p.tube(.chrome, points: [Vec3(W * 0.5 - 0.03, r * 0.95, 0.10), Vec3(W * 0.5, r * 0.95, -0.35), Vec3(W * 0.5, r * 1.05, -0.68)], radius: 0.058, segments: 14)
        // Round headlight (lathed lens) and tail light.
        p.lathe(.lightWhite, x: 0, y: H * 0.68, z: wb * 0.5 - 0.26, profile: [LathePoint(0.105, -0.02), LathePoint(0.105, 0.03), LathePoint(0.088, 0.075), LathePoint(0.05, 0.105), LathePoint(0, 0.115)], axis: .z, segments: 24)
        p.rounded(.lightRed, x: 0, y: H * 0.64, z: -wb * 0.5 - 0.30, w: 0.16, h: 0.07, l: 0.06, radius: 0.025)
        p.rounded(.sign, x: 0, y: H * 0.46, z: -wb * 0.5 + 0.12, w: 0.20, h: 0.12, l: 0.035, radius: 0.012)
    }
}
