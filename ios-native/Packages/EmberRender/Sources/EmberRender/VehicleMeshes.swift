// Procedural vehicle body meshes: one model per catalogue entry, built from boxes,
// tapered boxes and cylinders in a local frame (forward +Z, origin on the ground).
// Parts are grouped by material so the renderer can tint the paint, switch brake
// lights and flash emergency beacons per vehicle.
import Foundation
import Metal
import EmberCore
import EmberGame

enum VehiclePart: Hashable {
    case paint, glass, trim, rubber, chrome, cargo, lightWhite, lightRed, sign, beaconRed, beaconBlue, stripeRed
}

extension VehiclePart {
    func descriptor(paint: SIMD3<Float>, brakeLights: Bool, flash: Bool, emergency: Bool, white: MTLTexture) -> MaterialDescriptor {
        switch self {
        case .paint:
            return MaterialDescriptor(albedo: white, normal: nil, emissive: nil, baseColor: SIMD4<Float>(paint.x, paint.y, paint.z, 1), roughness: 0.26, metallic: 0.55, hasAlbedo: false, hasNormal: false, emissiveStrength: 0)
        case .glass:
            return MaterialDescriptor(albedo: white, normal: nil, emissive: nil, baseColor: SIMD4<Float>(0.025, 0.045, 0.065, 1), roughness: 0.06, metallic: 0.35, hasAlbedo: false, hasNormal: false, emissiveStrength: 0)
        case .trim:
            return MaterialDescriptor(albedo: white, normal: nil, emissive: nil, baseColor: SIMD4<Float>(0.045, 0.047, 0.052, 1), roughness: 0.72, metallic: 0.1, hasAlbedo: false, hasNormal: false, emissiveStrength: 0)
        case .rubber:
            return MaterialDescriptor(albedo: white, normal: nil, emissive: nil, baseColor: SIMD4<Float>(0.018, 0.018, 0.019, 1), roughness: 0.95, metallic: 0, hasAlbedo: false, hasNormal: false, emissiveStrength: 0)
        case .chrome:
            return MaterialDescriptor(albedo: white, normal: nil, emissive: nil, baseColor: SIMD4<Float>(0.62, 0.64, 0.67, 1), roughness: 0.18, metallic: 1.0, hasAlbedo: false, hasNormal: false, emissiveStrength: 0)
        case .cargo:
            return MaterialDescriptor(albedo: white, normal: nil, emissive: nil, baseColor: SIMD4<Float>(0.72, 0.72, 0.70, 1), roughness: 0.5, metallic: 0.25, hasAlbedo: false, hasNormal: false, emissiveStrength: 0)
        case .lightWhite:
            return MaterialDescriptor(albedo: white, normal: nil, emissive: white, baseColor: SIMD4<Float>(1.0, 0.94, 0.82, 1), roughness: 0.2, metallic: 0, hasAlbedo: false, hasNormal: false, emissiveStrength: 2.6)
        case .lightRed:
            return MaterialDescriptor(albedo: white, normal: nil, emissive: white, baseColor: SIMD4<Float>(0.8, 0.08, 0.05, 1), roughness: 0.25, metallic: 0, hasAlbedo: false, hasNormal: false, emissiveStrength: brakeLights ? 4.2 : 0.9)
        case .sign:
            return MaterialDescriptor(albedo: white, normal: nil, emissive: white, baseColor: SIMD4<Float>(0.55, 0.42, 0.1, 1), roughness: 0.4, metallic: 0, hasAlbedo: false, hasNormal: false, emissiveStrength: 2.6)
        case .beaconRed:
            let on = emergency && flash
            return MaterialDescriptor(albedo: white, normal: nil, emissive: white, baseColor: SIMD4<Float>(0.45, 0.04, 0.03, 1), roughness: 0.25, metallic: 0, hasAlbedo: false, hasNormal: false, emissiveStrength: on ? 6.0 : 0.15)
        case .beaconBlue:
            let on = emergency && !flash
            return MaterialDescriptor(albedo: white, normal: nil, emissive: white, baseColor: SIMD4<Float>(0.04, 0.12, 0.5, 1), roughness: 0.25, metallic: 0, hasAlbedo: false, hasNormal: false, emissiveStrength: on ? 6.0 : 0.15)
        case .stripeRed:
            return MaterialDescriptor(albedo: white, normal: nil, emissive: nil, baseColor: SIMD4<Float>(0.62, 0.06, 0.05, 1), roughness: 0.35, metallic: 0.3, hasAlbedo: false, hasNormal: false, emissiveStrength: 0)
        }
    }
}

private struct VehicleParts {
    var builders: [VehiclePart: GeometryBuilder] = [:]

    mutating func add(_ part: VehiclePart, _ body: (inout GeometryBuilder) -> Void) {
        var g = builders[part] ?? GeometryBuilder()
        body(&g)
        builders[part] = g
    }

    mutating func box(_ part: VehiclePart, x: Float, y: Float, z: Float, w: Float, h: Float, l: Float) {
        var g = builders[part] ?? GeometryBuilder()
        g.addBox(minX: x - w * 0.5, maxX: x + w * 0.5, minZ: z - l * 0.5, maxZ: z + l * 0.5, y0: y - h * 0.5, y1: y + h * 0.5)
        builders[part] = g
    }

    mutating func cylinder(_ part: VehiclePart, x: Float, y: Float, z: Float, radius: Float, bottomRadius: Float? = nil, width: Float, axis: CylinderAxis, segments: Int = 14) {
        var g = builders[part] ?? GeometryBuilder()
        g.addCylinder(center: Vec3(x, y, z), radiusBottom: bottomRadius ?? radius, radiusTop: radius, height: width, segments: segments, axis: axis, caps: true)
        builders[part] = g
    }
}

enum VehicleMeshBuilder {
    static func build(spec: VehicleSpec, device: MTLDevice) -> [(part: VehiclePart, mesh: StaticMesh)] {
        var p = VehicleParts()
        switch spec.kind {
        case .moto: buildMoto(&p, spec)
        case .truck, .fire, .ambulance, .bus: buildTruckFamily(&p, spec)
        default: buildCar(&p, spec)
        }
        var result: [(part: VehiclePart, mesh: StaticMesh)] = []
        for (part, builder) in p.builders {
            if let mesh = MeshFactory.makeMesh(builder.mesh, device: device) {
                result.append((part, mesh))
            }
        }
        return result
    }

    // MARK: - Cars, SUVs, vans, pickups

    private static func buildCar(_ p: inout VehicleParts, _ s: VehicleSpec) {
        let L = s.length, W = s.width, H = s.height, wb = s.wheelbase, r = s.wheelRadius
        let gc = max(0.22, r * 0.62)
        let belt = gc + (H - gc) * 0.50
        let track = W - 0.20

        // Wheels (4) with chrome hub caps.
        for sz in [-1.0, 1.0] as [Float] {
            for sx in [-1.0, 1.0] as [Float] {
                let wx = sx * (track * 0.5), wz = sz * (wb * 0.5)
                p.cylinder(.rubber, x: wx, y: r, z: wz, radius: r, width: 0.26, axis: .x)
                p.cylinder(.chrome, x: wx + sx * 0.01, y: r, z: wz, radius: r * 0.56, width: 0.28, axis: .x, segments: 10)
                // Dark wheel arch.
                p.box(.trim, x: sx * (track * 0.5 - 0.04), y: r * 1.5, z: wz, w: 0.22, h: r * 0.9, l: r * 2.9)
            }
            // Side skirt between the axles.
            p.box(.trim, x: sz * (W * 0.5 - 0.03), y: gc + 0.03, z: 0, w: 0.08, h: 0.14, l: wb - r * 2.2)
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

        // Lower body.
        p.add(.paint) { g in
            g.addTaperedBox(center: Vec3(0, 0, 0), y0: gc, y1: beltY, bottomX: W * 0.92, bottomZ: L * 0.96, topX: W, topZ: L)
            // Hood crease and boot lid lip.
            g.addBox(minX: -W * 0.40, maxX: W * 0.40, minZ: L * 0.22, maxZ: L * 0.46, y0: beltY - 0.01, y1: beltY + 0.035)
        }
        // Cabin glass + roof.
        let roofY = H - 0.04
        let cabinBottomW = W * 0.90, cabinTopW = W * topInset
        let topLen = cabinLen * roofSlope
        let topZ = cabinCenter + roofShift * (cabinLen - topLen) * 0.5
        p.add(.glass) { g in
            if s.kind != .roadster {
                g.addTaperedBox(center: Vec3(0, 0, cabinCenter), y0: beltY, y1: roofY, bottomX: cabinBottomW, bottomZ: cabinLen, topX: cabinTopW, topZ: topLen, topOffsetZ: topZ - cabinCenter)
            } else {
                // Low windscreen for the roadster.
                g.addTaperedBox(center: Vec3(0, 0, cabinCenter + cabinLen * 0.4), y0: beltY, y1: beltY + 0.34, bottomX: cabinBottomW * 0.86, bottomZ: 0.8, topX: cabinTopW * 0.8, topZ: 0.16, topOffsetZ: -0.25)
            }
        }
        if s.kind == .roadster {
            // Open cockpit: dark interior tub and roll hoops.
            p.add(.trim) { g in
                g.addBox(minX: -cabinBottomW * 0.42, maxX: cabinBottomW * 0.42, minZ: cabinCenter - cabinLen * 0.5, maxZ: cabinCenter + cabinLen * 0.16, y0: beltY - 0.02, y1: beltY + 0.06)
            }
            p.add(.chrome) { g in
                for x in [-0.32, 0.32] as [Float] {
                    g.addBox(minX: x - 0.04, maxX: x + 0.04, minZ: cabinCenter - cabinLen * 0.5 + 0.1, maxZ: cabinCenter - cabinLen * 0.5 + 0.22, y0: beltY, y1: beltY + 0.28)
                }
            }
        } else {
            p.add(.paint) { g in
                g.addTaperedBox(center: Vec3(0, 0, topZ), y0: roofY, y1: H, bottomX: cabinTopW * 1.01, bottomZ: topLen, topX: cabinTopW * 0.9, topZ: topLen * 0.84)
            }
            // Thin body-colour pillars at the cabin corners break up the glass.
            p.add(.paint) { g in
                let px = cabinBottomW * 0.47
                for sx in [-1.0, 1.0] as [Float] {
                    g.addTaperedBox(center: Vec3(sx * px, 0, cabinCenter + cabinLen * 0.42), y0: beltY, y1: roofY, bottomX: 0.10, bottomZ: 0.12, topX: 0.08, topZ: 0.10, topOffsetZ: -cabinLen * 0.24)
                    g.addTaperedBox(center: Vec3(sx * px, 0, cabinCenter - cabinLen * 0.42), y0: beltY, y1: roofY, bottomX: 0.10, bottomZ: 0.14, topX: 0.08, topZ: 0.12, topOffsetZ: cabinLen * (s.kind == .hatch || s.kind == .suv || s.kind == .crossover || s.kind == .wagon ? 0.05 : 0.22))
                }
            }
        }

        // Bumpers, grille, mirrors, handles, plates, exhaust.
        p.box(.trim, x: 0, y: gc + 0.16, z: L * 0.5 - 0.10, w: W * 1.0, h: 0.26, l: 0.30)
        p.box(.trim, x: 0, y: gc + 0.18, z: -L * 0.5 + 0.10, w: W * 1.0, h: 0.26, l: 0.30)
        p.box(.trim, x: 0, y: beltY - 0.22, z: L * 0.5 + 0.005, w: W * 0.52, h: 0.18, l: 0.06)
        p.box(.chrome, x: 0, y: beltY - 0.22, z: L * 0.5 + 0.03, w: W * 0.44, h: 0.035, l: 0.03)
        for sx in [-1.0, 1.0] as [Float] {
            let mx = sx * (W * 0.5 + 0.08), my = beltY + 0.09
            let mz = cabinCenter + cabinLen * 0.36
            p.box(.paint, x: mx, y: my, z: mz, w: 0.17, h: 0.10, l: 0.11)
            p.box(.trim, x: sx * (cabinBottomW * 0.5 + 0.005), y: beltY - 0.10, z: cabinCenter - cabinLen * 0.12, w: 0.03, h: 0.045, l: 0.17)
            p.box(.trim, x: sx * (cabinBottomW * 0.5 + 0.005), y: beltY - 0.10, z: cabinCenter + cabinLen * 0.12, w: 0.03, h: 0.045, l: 0.17)
            // Headlights and tail lights.
            p.box(.lightWhite, x: sx * (W * 0.5 - 0.38), y: beltY - 0.20, z: L * 0.5 - 0.005, w: 0.38, h: 0.15, l: 0.09)
            p.box(.lightRed, x: sx * (W * 0.5 - 0.40), y: beltY - 0.15, z: -L * 0.5 + 0.005, w: 0.44, h: 0.14, l: 0.09)
            p.cylinder(.chrome, x: sx * W * 0.27, y: gc + 0.05, z: -L * 0.5 - 0.03, radius: 0.055, width: 0.2, axis: .z, segments: 8)
        }
        p.box(.chrome, x: 0, y: gc + 0.20, z: L * 0.5 + 0.07, w: 0.46, h: 0.12, l: 0.03)
        p.box(.chrome, x: 0, y: beltY - 0.36, z: -L * 0.5 - 0.01, w: 0.48, h: 0.12, l: 0.03)

        // Kind-specific extras.
        switch s.kind {
        case .sports, .muscle:
            p.box(.paint, x: 0, y: beltY + 0.34, z: -L * 0.5 + 0.22, w: W * 0.84, h: 0.05, l: 0.30)
            for sx in [-1.0, 1.0] as [Float] {
                p.box(.trim, x: sx * W * 0.30, y: beltY + 0.18, z: -L * 0.5 + 0.24, w: 0.07, h: 0.30, l: 0.16)
            }
            p.box(.trim, x: 0, y: beltY + 0.035, z: L * 0.26, w: 0.52, h: 0.07, l: 0.72)
        case .suv, .crossover:
            // Roof rails.
            for sx in [-1.0, 1.0] as [Float] {
                p.box(.trim, x: sx * cabinTopW * 0.36, y: H + 0.035, z: cabinCenter - 0.1, w: 0.055, h: 0.06, l: topLen * 0.78)
            }
        case .pickup:
            let bedFront = -L * 0.5 + L * 0.40
            let bedBack = -L * 0.5 + 0.06
            for sx in [-1.0, 1.0] as [Float] {
                p.box(.paint, x: sx * (W * 0.5 - 0.07), y: beltY + 0.20, z: (bedFront + bedBack) * 0.5, w: 0.14, h: 0.42, l: bedFront - bedBack)
            }
            p.box(.paint, x: 0, y: beltY + 0.20, z: bedBack, w: W, h: 0.42, l: 0.12)
            p.box(.trim, x: 0, y: beltY + 0.015, z: (bedFront + bedBack) * 0.5, w: W * 0.84, h: 0.04, l: bedFront - bedBack - 0.1)
            for sx in [-1.0, 1.0] as [Float] {
                p.box(.trim, x: sx * cabinTopW * 0.36, y: H + 0.03, z: cabinCenter, w: 0.05, h: 0.05, l: topLen * 0.8)
            }
        case .taxi:
            p.box(.trim, x: 0, y: H + 0.035, z: topZ, w: 0.80, h: 0.06, l: 0.30)
            p.box(.sign, x: 0, y: H + 0.15, z: topZ, w: 0.70, h: 0.20, l: 0.26)
        case .police:
            // Push bar and roof light bar.
            p.box(.trim, x: 0, y: gc + 0.44, z: L * 0.5 + 0.13, w: W * 0.62, h: 0.46, l: 0.07)
            for sx in [-1.0, 1.0] as [Float] {
                p.box(.trim, x: sx * W * 0.22, y: gc + 0.42, z: L * 0.5 + 0.13, w: 0.07, h: 0.50, l: 0.09)
            }
            p.box(.trim, x: 0, y: H + 0.035, z: topZ, w: 1.24, h: 0.07, l: 0.32)
            p.box(.beaconRed, x: -0.31, y: H + 0.15, z: topZ, w: 0.52, h: 0.15, l: 0.28)
            p.box(.beaconBlue, x: 0.31, y: H + 0.15, z: topZ, w: 0.52, h: 0.15, l: 0.28)
        case .van:
            break
        default:
            break
        }

        if s.kind == .van {
            buildVan(&p, s)
        }
    }

    /// Van: tall cargo box with a raked windscreen, cab side windows and ribbed roof.
    private static func buildVan(_ p: inout VehicleParts, _ s: VehicleSpec) {
        let L = s.length, W = s.width, H = s.height, wb = s.wheelbase, r = s.wheelRadius
        let gc = max(0.24, r * 0.62)
        let belt = gc + (H - gc) * 0.50
        // The lower body from buildCar already exists; add the cargo box above it.
        p.add(.paint) { g in
            g.addTaperedBox(center: Vec3(0, 0, -L * 0.04), y0: belt, y1: H, bottomX: W, bottomZ: L * 0.97, topX: W * 0.94, topZ: L * 0.90, topOffsetZ: -L * 0.02)
        }
        // Windscreen and cab side windows.
        p.add(.glass) { g in
            g.addTaperedBox(center: Vec3(0, 0, L * 0.5 - 0.32), y0: belt + 0.06, y1: H * 0.84, bottomX: W * 0.88, bottomZ: 0.86, topX: W * 0.82, topZ: 0.28, topOffsetZ: -0.42)
        }
        for sx in [-1.0, 1.0] as [Float] {
            p.box(.glass, x: sx * (W * 0.5 - 0.005), y: (belt + H * 0.78) * 0.5, z: L * 0.30, w: 0.04, h: H * 0.30, l: L * 0.22)
            p.box(.paint, x: sx * (W * 0.5 - 0.02), y: H * 0.52, z: -L * 0.12, w: 0.06, h: H * 0.72, l: 0.10)
        }
        // Roof ribs and rear door seam.
        for z in stride(from: -L * 0.30, through: L * 0.20, by: L * 0.14) {
            p.box(.paint, x: 0, y: H + 0.005, z: z, w: W * 0.86, h: 0.035, l: 0.07)
        }
        p.box(.trim, x: 0, y: H * 0.60, z: -L * 0.5 + 0.01, w: 0.05, h: H * 0.62, l: 0.05)
        p.box(.trim, x: 0, y: belt + 0.1, z: L * 0.5 - 0.01, w: W * 0.90, h: 0.10, l: 0.06)
        p.cylinder(.chrome, x: W * 0.36, y: gc + 0.32, z: -L * 0.12, radius: 0.14, width: 0.9, axis: .z, segments: 10)
        _ = wb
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
                let wx = sx * (track * 0.5)
                p.cylinder(.rubber, x: wx, y: r, z: az, radius: r, width: 0.32, axis: .x)
                p.cylinder(.chrome, x: wx + sx * 0.01, y: r, z: az, radius: r * 0.52, width: 0.34, axis: .x, segments: 10)
            }
        }
        // Chassis rail.
        p.box(.trim, x: 0, y: gc + 0.10, z: 0, w: W * 0.72, h: 0.24, l: L * 0.9)

        if isBus {
            // One long body with a continuous window band.
            p.add(.paint) { g in
                g.addTaperedBox(center: Vec3(0, 0, 0), y0: gc + 0.1, y1: H * 0.95, bottomX: W, bottomZ: L, topX: W * 0.96, topZ: L * 0.97)
            }
            for sx in [-1.0, 1.0] as [Float] {
                p.box(.glass, x: sx * (W * 0.5 - 0.005), y: H * 0.60, z: 0, w: 0.05, h: H * 0.30, l: L * 0.86)
                p.box(.trim, x: sx * (W * 0.5 - 0.01), y: gc + 0.22, z: 0, w: 0.06, h: 0.18, l: L * 0.96)
            }
            p.box(.glass, x: 0, y: H * 0.60, z: L * 0.5 - 0.03, w: W * 0.86, h: H * 0.36, l: 0.08)
            p.box(.glass, x: 0, y: H * 0.62, z: -L * 0.5 + 0.03, w: W * 0.80, h: H * 0.26, l: 0.08)
            p.box(.cargo, x: 0, y: H * 0.975, z: 0, w: W * 0.84, h: 0.08, l: L * 0.80)
            p.box(.sign, x: 0, y: H * 0.82, z: L * 0.5 + 0.005, w: W * 0.62, h: 0.30, l: 0.05)
            p.box(.trim, x: 0, y: gc + 0.30, z: L * 0.5 - 0.02, w: W * 0.96, h: 0.36, l: 0.22)
            p.box(.trim, x: 0, y: gc + 0.30, z: -L * 0.5 + 0.02, w: W * 0.96, h: 0.36, l: 0.22)
            for sx in [-1.0, 1.0] as [Float] {
                p.box(.lightWhite, x: sx * (W * 0.5 - 0.42), y: H * 0.36, z: L * 0.5 - 0.01, w: 0.42, h: 0.18, l: 0.08)
                p.box(.lightRed, x: sx * (W * 0.5 - 0.42), y: H * 0.36, z: -L * 0.5 + 0.01, w: 0.42, h: 0.18, l: 0.08)
            }
            return
        }

        // Cab at the front.
        let cabFront = L * 0.5
        let cabBack = L * 0.5 - 2.05
        let cabH = H * 0.80
        p.box(.paint, x: 0, y: (gc + 0.2 + cabH) * 0.5, z: (cabFront + cabBack) * 0.5, w: W, h: cabH - gc - 0.2, l: cabFront - cabBack)
        p.box(.glass, x: 0, y: cabH * 0.62, z: cabFront - 0.02, w: W * 0.84, h: cabH * 0.36, l: 0.08)
        for sx in [-1.0, 1.0] as [Float] {
            p.box(.glass, x: sx * (W * 0.5 + 0.005), y: cabH * 0.64, z: cabFront - 0.95, w: 0.05, h: cabH * 0.32, l: 1.15)
            p.box(.trim, x: sx * (W * 0.5 + 0.10), y: cabH * 0.66, z: cabFront - 0.45, w: 0.10, h: 0.42, l: 0.14)
            p.box(.lightWhite, x: sx * (W * 0.5 - 0.36), y: gc + 0.85, z: cabFront + 0.005, w: 0.36, h: 0.20, l: 0.08)
            p.cylinder(.chrome, x: sx * (W * 0.5 + 0.07), y: gc + 0.55, z: cabBack + 0.6, radius: 0.26, width: 1.0, axis: .z, segments: 12)
        }
        p.box(.trim, x: 0, y: gc + 0.42, z: cabFront + 0.06, w: W * 1.02, h: 0.36, l: 0.24)
        p.box(.trim, x: 0, y: gc + 0.90, z: cabFront + 0.005, w: W * 0.58, h: 0.52, l: 0.07)
        for k in 0..<3 {
            p.box(.chrome, x: 0, y: gc + 0.72 + Float(k) * 0.16, z: cabFront + 0.05, w: W * 0.52, h: 0.035, l: 0.03)
        }

        // Rear body.
        let bodyFront = cabBack - 0.22
        let bodyBack = -L * 0.5 + 0.12
        let bodyMid = (bodyFront + bodyBack) * 0.5
        let bodyLen = bodyFront - bodyBack
        let bodyTop = isAmbulance ? H : H
        let bodyMat: VehiclePart = (isFire || isAmbulance) ? .paint : .cargo
        p.add(bodyMat) { g in
            g.addTaperedBox(center: Vec3(0, 0, bodyMid), y0: gc + 0.55, y1: bodyTop, bottomX: W, bottomZ: bodyLen, topX: W * 0.97, topZ: bodyLen * 0.99)
        }
        // Side ribs, rear door frame and tail lights.
        for sx in [-1.0, 1.0] as [Float] {
            var z = bodyBack + 0.4
            while z < bodyFront - 0.2 {
                p.box(.trim, x: sx * (W * 0.5 + 0.005), y: (gc + 0.55 + bodyTop) * 0.5, z: z, w: 0.03, h: bodyTop - gc - 0.75, l: 0.07)
                z += 0.62
            }
            p.box(.lightRed, x: sx * (W * 0.5 - 0.36), y: gc + 0.72, z: bodyBack - 0.005, w: 0.38, h: 0.18, l: 0.08)
        }
        p.box(.trim, x: 0, y: gc + 0.34, z: bodyBack - 0.04, w: W * 0.98, h: 0.26, l: 0.22)
        p.box(.trim, x: 0, y: (gc + 0.55 + bodyTop) * 0.5, z: bodyBack - 0.005, w: 0.08, h: bodyTop - gc - 0.85, l: 0.06)

        if isAmbulance {
            for sx in [-1.0, 1.0] as [Float] {
                p.box(.stripeRed, x: sx * (W * 0.5 + 0.008), y: H * 0.56, z: bodyMid, w: 0.03, h: 0.34, l: bodyLen * 0.94)
            }
            p.box(.stripeRed, x: 0, y: H * 0.56, z: bodyBack - 0.02, w: W * 0.94, h: 0.34, l: 0.03)
            p.box(.trim, x: 0, y: cabH + 0.035, z: (cabFront + cabBack) * 0.5 - 0.1, w: 1.30, h: 0.08, l: 0.34)
            p.box(.beaconRed, x: -0.32, y: cabH + 0.15, z: (cabFront + cabBack) * 0.5 - 0.1, w: 0.54, h: 0.15, l: 0.30)
            p.box(.beaconBlue, x: 0.32, y: cabH + 0.15, z: (cabFront + cabBack) * 0.5 - 0.1, w: 0.54, h: 0.15, l: 0.30)
            p.box(.glass, x: 0, y: H * 0.78, z: bodyBack - 0.01, w: W * 0.5, h: 0.42, l: 0.05)
        }
        if isFire {
            // Chrome roll-up compartment doors, roof ladder and light bar.
            for sx in [-1.0, 1.0] as [Float] {
                for k in 0..<3 {
                    let z = bodyMid + (Float(k) - 1) * bodyLen * 0.30
                    p.box(.chrome, x: sx * (W * 0.5 + 0.012), y: gc + 1.35, z: z, w: 0.035, h: 1.15, l: bodyLen * 0.26)
                }
                p.box(.stripeRed, x: sx * (W * 0.5 + 0.02), y: gc + 0.5, z: bodyMid, w: 0.04, h: 0.16, l: bodyLen * 0.96)
            }
            for sx in [-0.46, 0.46] as [Float] {
                p.box(.chrome, x: sx, y: H + 0.30, z: bodyMid, w: 0.07, h: 0.10, l: bodyLen * 0.96)
            }
            var z = bodyBack + 0.3
            while z < bodyFront - 0.4 {
                p.box(.chrome, x: 0, y: H + 0.30, z: z, w: 0.92, h: 0.045, l: 0.05)
                z += 0.42
            }
            for sx in [-0.8, 0.8] as [Float] {
                p.box(.trim, x: sx, y: H + 0.14, z: bodyMid, w: 0.08, h: 0.24, l: bodyLen * 0.8)
            }
            p.box(.trim, x: 0, y: cabH + 0.04, z: (cabFront + cabBack) * 0.5 - 0.1, w: 1.5, h: 0.08, l: 0.34)
            p.box(.beaconRed, x: -0.36, y: cabH + 0.17, z: (cabFront + cabBack) * 0.5 - 0.1, w: 0.62, h: 0.17, l: 0.30)
            p.box(.beaconRed, x: 0.06, y: cabH + 0.17, z: (cabFront + cabBack) * 0.5 - 0.1, w: 0.20, h: 0.17, l: 0.28)
            p.box(.beaconBlue, x: 0.44, y: cabH + 0.17, z: (cabFront + cabBack) * 0.5 - 0.1, w: 0.50, h: 0.17, l: 0.30)
        }
        _ = isBus
    }

    // MARK: - Motorcycles

    private static func buildMoto(_ p: inout VehicleParts, _ s: VehicleSpec) {
        let W = s.width, H = s.height, wb = s.wheelbase, r = s.wheelRadius
        for sz in [-1.0, 1.0] as [Float] {
            let z = sz * (wb * 0.5)
            p.cylinder(.rubber, x: 0, y: r, z: z, radius: r, width: 0.15, axis: .x)
            p.cylinder(.chrome, x: 0, y: r, z: z, radius: r * 0.48, width: 0.16, axis: .x, segments: 10)
        }
        // Tank / frame / tail.
        p.add(.paint) { g in
            g.addTaperedBox(center: Vec3(0, 0, -0.02), y0: r * 0.55, y1: H * 0.70, bottomX: 0.24, bottomZ: 0.95, topX: 0.36, topZ: 0.70, topOffsetZ: 0.08)
            g.addTaperedBox(center: Vec3(0, 0, -wb * 0.5 - 0.06), y0: H * 0.58, y1: H * 0.68, bottomX: 0.24, bottomZ: 0.5, topX: 0.20, topZ: 0.42, topOffsetZ: 0.08)
            g.addTaperedBox(center: Vec3(0, 0, wb * 0.5 + 0.02), y0: r * 1.35, y1: r * 2.05, bottomX: 0.20, bottomZ: 0.46, topX: 0.16, topZ: 0.30, topOffsetZ: -0.08)
        }
        // Seat, engine, forks, bars, exhaust, lights.
        p.box(.trim, x: 0, y: H * 0.72, z: -0.36, w: 0.32, h: 0.11, l: 0.62)
        p.box(.trim, x: 0, y: H * 0.42, z: 0.02, w: 0.34, h: 0.34, l: 0.46)
        for sx in [-1.0, 1.0] as [Float] {
            p.add(.chrome) { g in
                g.addTaperedBox(center: Vec3(sx * 0.09, 0, wb * 0.5 - 0.14), y0: r, y1: H * 0.80, bottomX: 0.05, bottomZ: 0.05, topX: 0.05, topZ: 0.05, topOffsetZ: -0.26)
            }
            p.box(.trim, x: sx * 0.16, y: H * 0.80, z: wb * 0.5 - 0.40, w: 0.04, h: 0.03, l: 0.42)
        }
        p.cylinder(.chrome, x: 0, y: H * 0.80, z: wb * 0.5 - 0.40, radius: 0.025, width: 0.72, axis: .x, segments: 8)
        p.cylinder(.chrome, x: W * 0.5, y: r * 0.95, z: -0.45, radius: 0.06, width: 0.9, axis: .z, segments: 10)
        p.cylinder(.lightWhite, x: 0, y: H * 0.68, z: wb * 0.5 - 0.20, radius: 0.105, width: 0.14, axis: .z, segments: 12)
        p.box(.lightRed, x: 0, y: H * 0.64, z: -wb * 0.5 - 0.30, w: 0.16, h: 0.07, l: 0.05)
        p.box(.sign, x: 0, y: H * 0.46, z: -wb * 0.5 + 0.12, w: 0.20, h: 0.12, l: 0.03)
    }
}
