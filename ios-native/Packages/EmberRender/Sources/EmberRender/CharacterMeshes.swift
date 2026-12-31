// Character part meshes: for every one of the 16 body models and every rig part/layer
// pair, an articulated high-polygon mesh is built on demand from the body measurements
// (height, shoulders, chest, waist, hips, limb bulk, clothing colours): lofted torso and
// limbs, a lofted head with ellipsoid cranium and ears, lathed collar and cuffs, rounded
// shoes and hair caps, all smooth shaded.
import Foundation
import Metal
import EmberCore
import EmberGame

struct CharacterMeshKey: Hashable {
    let body: Int
    let part: RigPart
    let layer: RigLayer
}

enum CharacterLayerStyle {
    static func color(body: CharacterBody, layer: RigLayer) -> (rgb: SIMD3<Float>, roughness: Float) {
        switch layer {
        case .skin: return (body.skin, 0.62)
        case .top: return (body.top, 0.82)
        case .accent: return (body.accent, 0.78)
        case .pants: return (body.pants, 0.86)
        case .shoes: return (body.shoes, 0.55)
        case .hair, .hairSide: return (body.hair, 0.58)
        case .hat: return (body.hairStyle == .hardhat ? body.accent : body.top, 0.62)
        case .eyes: return (SIMD3<Float>(0.02, 0.018, 0.016), 0.25)
        }
    }
}

enum CharacterMeshBuilder {
    /// Vertical loft helper: `LoftSection.x` is the X centre offset, `.y` the height and `.z`
    /// the Z centre offset; `halfWidth` spans X and `halfHeight` spans Z. The loft is built
    /// along +Z and rotated -90° about X so the sections stack along +Y.
    private static func verticalLoft(_ g: inout GeometryBuilder, _ sections: [LoftSection], segments: Int = 20) {
        let secs = sections.map { LoftSection(x: $0.x, y: -$0.z, z: $0.y, halfWidth: $0.halfWidth, halfHeight: $0.halfHeight, exponent: $0.exponent) }
        var loft = GeometryBuilder()
        loft.addLoft(sections: secs, segments: segments)
        g.append(loft.mesh, transform: Mat4.rotationX(-Float.pi * 0.5))
    }

    /// Rounded box shorthand.
    private static func rounded(_ g: inout GeometryBuilder, center: Vec3, size: Vec3, radius: Float, fillet: Int = 2, face: Int = 1) {
        g.addRoundedBox(center: center, size: size, radius: radius, filletSegments: fillet, faceSegments: face)
    }

    static func build(body: CharacterBody, part: RigPart, layer: RigLayer, device: MTLDevice) -> StaticMesh? {
        guard let data = buildData(body: body, part: part, layer: layer) else { return nil }
        return MeshFactory.makeMesh(data, device: device)
    }

    /// Distance (m) beyond which characters use the simplified mesh.
    static let lodDistance: Float = 40

    /// Builds the near mesh and a vertex-clustered far mesh.
    static func buildLOD(body: CharacterBody, part: RigPart, layer: RigLayer, device: MTLDevice) -> (near: StaticMesh, far: StaticMesh?)? {
        guard let data = buildData(body: body, part: part, layer: layer), let near = MeshFactory.makeMesh(data, device: device) else { return nil }
        let low = MeshSimplifier.simplify(data, cellSize: 0.05)
        let far = low.indices.count < data.indices.count * 9 / 10 ? MeshFactory.makeMesh(low, device: device) : nil
        return (near, far)
    }

    static func buildData(body: CharacterBody, part: RigPart, layer: RigLayer) -> MeshData? {
        var g = GeometryBuilder()
        let H = body.height
        let scale = H / 1.75
        let bulk = body.bulk
        let torsoLen = body.torsoLength
        let neck = body.neckLength
        let headH = body.headHeight
        let headW = body.headWidth
        let chest = body.chest
        let shoulders = body.shoulders
        let waist = body.waist
        let hips = body.hips

        switch (part, layer) {
        // MARK: Torso
        case (.torso, .top):
            // Chest and shoulders: a smooth loft, broad at the top and tapered to the waist.
            let secs: [LoftSection] = [
                LoftSection(y: torsoLen * 0.26, halfWidth: waist * 0.53, halfHeight: chest * 0.45, exponent: 3.2),
                LoftSection(y: torsoLen * 0.44, halfWidth: waist * 0.52, halfHeight: chest * 0.46, exponent: 3.2),
                LoftSection(y: torsoLen * 0.68, halfWidth: (waist + (chest - waist) * 0.55) * 0.52, halfHeight: chest * 0.49, exponent: 3.4),
                LoftSection(y: torsoLen * 0.86, halfWidth: shoulders * 0.485, halfHeight: chest * 0.50, exponent: 3.6),
                LoftSection(y: torsoLen * 0.97, halfWidth: shoulders * 0.47, halfHeight: chest * 0.47, exponent: 3.2),
                LoftSection(y: torsoLen * 1.02, halfWidth: shoulders * 0.36, halfHeight: chest * 0.36, exponent: 2.8),
            ]
            verticalLoft(&g, secs, segments: 24)
            // Rounded upper chest / shoulder line.
            g.addEllipsoid(center: Vec3(0, torsoLen * 0.86, 0), radii: Vec3(shoulders * 0.49, torsoLen * 0.13, chest * 0.5), segments: 20, rings: 10)
            if body.female {
                // Subtle bust shaping.
                g.addEllipsoid(center: Vec3(0, torsoLen * 0.66, chest * 0.30), radii: Vec3(waist * 0.42, torsoLen * 0.12, chest * 0.26), segments: 16, rings: 8)
            }
            // Neck base (collar), lathed as a smooth band.
            g.addLathe(center: Vec3(0, 0, 0), profile: [
                LathePoint(shoulders * 0.215, torsoLen * 0.975),
                LathePoint(shoulders * 0.205, torsoLen * 1.0),
                LathePoint(shoulders * 0.16, torsoLen * 1.045),
            ], segments: 20)
        case (.torso, .pants):
            // Pelvis bridging the trousers and the torso.
            let secs: [LoftSection] = [
                LoftSection(y: -torsoLen * 0.10, halfWidth: hips * 0.49, halfHeight: chest * 0.39, exponent: 3.0),
                LoftSection(y: 0.0, halfWidth: hips * 0.50, halfHeight: chest * 0.40, exponent: 3.2),
                LoftSection(y: torsoLen * 0.22, halfWidth: waist * 0.53, halfHeight: chest * 0.43, exponent: 3.2),
                LoftSection(y: torsoLen * 0.36, halfWidth: waist * 0.53, halfHeight: chest * 0.43, exponent: 3.2),
            ]
            verticalLoft(&g, secs, segments: 24)
        case (.torso, .accent):
            // Belt, jacket zip / lapels, vest panels and backpack, all with soft edges.
            rounded(&g, center: Vec3(0, torsoLen * 0.30, 0), size: Vec3(waist * 1.12, torsoLen * 0.08, chest * 0.93), radius: 0.02)
            if body.jacket {
                rounded(&g, center: Vec3(0, torsoLen * 0.655, chest * 0.50), size: Vec3(0.044, torsoLen * 0.63, 0.08), radius: 0.014)
                // Collar lapels.
                for sx in [-1.0, 1.0] as [Float] {
                    rounded(&g, center: Vec3(sx * shoulders * 0.13, torsoLen * 0.935, chest * 0.46), size: Vec3(0.10, torsoLen * 0.11, chest * 0.20), radius: 0.022)
                }
            }
            if body.vest {
                let zf = chest * 0.5 + 0.012
                for sx in [-1.0, 1.0] as [Float] {
                    rounded(&g, center: Vec3(sx * shoulders * 0.25, torsoLen * 0.645, zf + 0.005), size: Vec3(shoulders * 0.30, torsoLen * 0.61, 0.05), radius: 0.02)
                }
                rounded(&g, center: Vec3(0, torsoLen * 0.645, -chest * 0.5 - 0.01), size: Vec3(shoulders * 0.88, torsoLen * 0.61, 0.06), radius: 0.022)
                for sx in [-1.0, 1.0] as [Float] {
                    rounded(&g, center: Vec3(sx * shoulders * 0.30, torsoLen * 0.995, 0), size: Vec3(0.11, torsoLen * 0.07, chest * 0.84), radius: 0.022)
                }
            }
            if body.backpack {
                rounded(&g, center: Vec3(0, torsoLen * 0.64, -chest * 0.80), size: Vec3(shoulders * 0.58, torsoLen * 0.68, chest * 0.62), radius: 0.06, fillet: 3, face: 2)
                for sx in [-1.0, 1.0] as [Float] {
                    rounded(&g, center: Vec3(sx * shoulders * 0.28, torsoLen * 0.775, chest * 0.44), size: Vec3(0.08, torsoLen * 0.45, 0.06), radius: 0.02)
                }
            }

        // MARK: Head
        case (.head, .skin):
            // Neck: a smooth capsule from the collar into the jaw.
            let nr = 0.052 * bulk * scale
            let neckCap = max(neck * 1.05 - 2 * nr, 0.01)
            g.addCapsule(center: Vec3(0, neck * 0.45, 0), radius: nr, height: neckCap, segments: 20, capRings: 5, axis: .y)
            // Jaw and skull: a smooth loft (narrow chin, full cheeks, tapering crown).
            let secs: [LoftSection] = [
                LoftSection(y: neck, halfWidth: headW * 0.32, halfHeight: headW * 0.34, exponent: 2.6),
                LoftSection(y: neck + headH * 0.10, z: 0.004, halfWidth: headW * 0.38, halfHeight: headW * 0.42, exponent: 2.8),
                LoftSection(y: neck + headH * 0.28, z: 0.008, halfWidth: headW * 0.44, halfHeight: headW * 0.49, exponent: 3.0),
                LoftSection(y: neck + headH * 0.50, z: 0.004, halfWidth: headW * 0.47, halfHeight: headW * 0.52, exponent: 3.2),
                LoftSection(y: neck + headH * 0.70, z: -0.004, halfWidth: headW * 0.47, halfHeight: headW * 0.52, exponent: 3.2),
                LoftSection(y: neck + headH * 0.86, z: -0.008, halfWidth: headW * 0.40, halfHeight: headW * 0.44, exponent: 3.0),
                LoftSection(y: neck + headH * 0.95, z: -0.008, halfWidth: headW * 0.26, halfHeight: headW * 0.28, exponent: 2.6),
            ]
            verticalLoft(&g, secs, segments: 24)
            // Rounded cranium.
            g.addEllipsoid(center: Vec3(0, neck + headH * 0.72, -0.008), radii: Vec3(headW * 0.50, headH * 0.34, headW * 0.52), segments: 24, rings: 12)
            // Chin, nose, ears and brow.
            rounded(&g, center: Vec3(0, neck + headH * 0.08, headW * 0.40), size: Vec3(headW * 0.40, headH * 0.16, headW * 0.12), radius: 0.025)
            rounded(&g, center: Vec3(0, neck + headH * 0.46, headW * 0.53), size: Vec3(0.036, headH * 0.20, headW * 0.16), radius: 0.016)
            for sx in [-1.0, 1.0] as [Float] {
                g.addEllipsoid(center: Vec3(sx * headW * 0.50, neck + headH * 0.50, 0), radii: Vec3(0.022, 0.042, 0.030), segments: 12, rings: 6)
            }
            rounded(&g, center: Vec3(0, neck + headH * 0.63, headW * 0.45), size: Vec3(headW * 0.88, headH * 0.06, headW * 0.10), radius: 0.015)
            if body.glasses {
                // Only draw the frame here; the lenses are in the eyes layer.
                for sx in [-1.0, 1.0] as [Float] {
                    rounded(&g, center: Vec3(sx * headW * 0.22, neck + headH * 0.555, headW * 0.525), size: Vec3(headW * 0.38, headH * 0.05, 0.022), radius: 0.01)
                }
                rounded(&g, center: Vec3(0, neck + headH * 0.56, headW * 0.52), size: Vec3(headW * 0.08, headH * 0.02, 0.018), radius: 0.006)
            }
        case (.head, .eyes):
            for sx in [-1.0, 1.0] as [Float] {
                // Eyeball (a flattened ellipsoid) and eyebrow.
                g.addEllipsoid(center: Vec3(sx * headW * 0.21, neck + headH * 0.578, headW * 0.48), radii: Vec3(0.024, headH * 0.0125, 0.014), segments: 12, rings: 6)
                rounded(&g, center: Vec3(sx * headW * 0.21, neck + headH * 0.625, headW * 0.47), size: Vec3(0.066, headH * 0.022, 0.02), radius: 0.008)
            }
            if body.glasses {
                for sx in [-1.0, 1.0] as [Float] {
                    rounded(&g, center: Vec3(sx * headW * 0.22, neck + headH * 0.5575, headW * 0.515), size: Vec3(headW * 0.34, headH * 0.035, 0.02), radius: 0.008)
                }
            }
        case (.head, .hair), (.head, .hairSide):
            let top = neck + headH
            switch body.hairStyle {
            case .bald:
                break
            case .short:
                if layer == .hair {
                    let cap: [LoftSection] = [
                        LoftSection(y: top - headH * 0.42, z: -headW * 0.15, halfWidth: headW * 0.50, halfHeight: headW * 0.40, exponent: 2.6),
                        LoftSection(y: top - headH * 0.30, z: -headW * 0.10, halfWidth: headW * 0.53, halfHeight: headW * 0.46, exponent: 2.8),
                        LoftSection(y: top - headH * 0.12, z: -headW * 0.04, halfWidth: headW * 0.54, halfHeight: headW * 0.55, exponent: 3.2),
                        LoftSection(y: top + headH * 0.02, z: -headW * 0.03, halfWidth: headW * 0.48, halfHeight: headW * 0.49, exponent: 3.0),
                        LoftSection(y: top + headH * 0.08, z: -headW * 0.02, halfWidth: headW * 0.28, halfHeight: headW * 0.29, exponent: 2.4),
                    ]
                    verticalLoft(&g, cap, segments: 24)
                    rounded(&g, center: Vec3(0, top - headH * 0.40, -headW * 0.46), size: Vec3(headW * 1.02, headH * 0.44, headW * 0.20), radius: 0.03)
                }
            case .buzz:
                if layer == .hair {
                    let cap: [LoftSection] = [
                        LoftSection(y: top - headH * 0.30, z: -headW * 0.09, halfWidth: headW * 0.50, halfHeight: headW * 0.42, exponent: 2.6),
                        LoftSection(y: top - headH * 0.12, z: -headW * 0.035, halfWidth: headW * 0.51, halfHeight: headW * 0.51, exponent: 3.0),
                        LoftSection(y: top + headH * 0.01, z: -headW * 0.02, halfWidth: headW * 0.46, halfHeight: headW * 0.47, exponent: 2.8),
                        LoftSection(y: top + headH * 0.05, z: -headW * 0.02, halfWidth: headW * 0.27, halfHeight: headW * 0.27, exponent: 2.4),
                    ]
                    verticalLoft(&g, cap, segments: 24)
                }
            case .long:
                if layer == .hair {
                    let cap: [LoftSection] = [
                        LoftSection(y: top - headH * 0.42, z: -headW * 0.15, halfWidth: headW * 0.50, halfHeight: headW * 0.42, exponent: 2.6),
                        LoftSection(y: top - headH * 0.28, z: -headW * 0.09, halfWidth: headW * 0.54, halfHeight: headW * 0.47, exponent: 2.8),
                        LoftSection(y: top - headH * 0.12, z: -headW * 0.04, halfWidth: headW * 0.55, halfHeight: headW * 0.55, exponent: 3.2),
                        LoftSection(y: top + headH * 0.02, z: -headW * 0.03, halfWidth: headW * 0.49, halfHeight: headW * 0.49, exponent: 3.0),
                        LoftSection(y: top + headH * 0.08, z: -headW * 0.02, halfWidth: headW * 0.28, halfHeight: headW * 0.29, exponent: 2.4),
                    ]
                    verticalLoft(&g, cap, segments: 24)
                    // Hair falling behind the shoulders.
                    let back: [LoftSection] = [
                        LoftSection(y: neck - headH * 0.95, z: -headW * 0.50, halfWidth: headW * 0.44, halfHeight: 0.04, exponent: 2.6),
                        LoftSection(y: neck - headH * 0.55, z: -headW * 0.52, halfWidth: headW * 0.48, halfHeight: 0.05, exponent: 2.8),
                        LoftSection(y: neck, z: -headW * 0.50, halfWidth: headW * 0.50, halfHeight: 0.055, exponent: 3.0),
                        LoftSection(y: top - headH * 0.30, z: -headW * 0.46, halfWidth: headW * 0.52, halfHeight: 0.06, exponent: 3.0),
                    ]
                    verticalLoft(&g, back, segments: 20)
                    for sx in [-1.0, 1.0] as [Float] {
                        let side: [LoftSection] = [
                            LoftSection(x: sx * headW * 0.49, y: neck - headH * 0.55, z: -0.01, halfWidth: 0.03, halfHeight: headW * 0.25, exponent: 2.6),
                            LoftSection(x: sx * headW * 0.50, y: neck, z: -0.01, halfWidth: 0.036, halfHeight: headW * 0.30, exponent: 2.8),
                            LoftSection(x: sx * headW * 0.48, y: top - headH * 0.30, z: -0.01, halfWidth: 0.036, halfHeight: headW * 0.35, exponent: 2.8),
                        ]
                        verticalLoft(&g, side, segments: 20)
                    }
                }
            case .bun:
                if layer == .hair {
                    let cap: [LoftSection] = [
                        LoftSection(y: top - headH * 0.40, z: -headW * 0.14, halfWidth: headW * 0.50, halfHeight: headW * 0.40, exponent: 2.6),
                        LoftSection(y: top - headH * 0.26, z: -headW * 0.09, halfWidth: headW * 0.53, halfHeight: headW * 0.46, exponent: 2.8),
                        LoftSection(y: top - headH * 0.10, z: -headW * 0.04, halfWidth: headW * 0.53, halfHeight: headW * 0.54, exponent: 3.2),
                        LoftSection(y: top + headH * 0.02, z: -headW * 0.03, halfWidth: headW * 0.47, halfHeight: headW * 0.48, exponent: 3.0),
                        LoftSection(y: top + headH * 0.07, z: -headW * 0.02, halfWidth: headW * 0.26, halfHeight: headW * 0.27, exponent: 2.4),
                    ]
                    verticalLoft(&g, cap, segments: 24)
                    g.addEllipsoid(center: Vec3(0, top + headH * 0.02, -headW * 0.56), radii: Vec3(headW * 0.30, headH * 0.26, headW * 0.30), segments: 16, rings: 8)
                    rounded(&g, center: Vec3(0, top - headH * 0.41, -headW * 0.46), size: Vec3(headW * 0.96, headH * 0.42, headW * 0.20), radius: 0.03)
                }
            case .curly:
                if layer == .hair {
                    g.addEllipsoid(center: Vec3(0, top - headH * 0.02, -headW * 0.04), radii: Vec3(headW * 0.66, headH * 0.44, headW * 0.68), segments: 20, rings: 10)
                    g.addEllipsoid(center: Vec3(-headW * 0.42, top - headH * 0.26, -headW * 0.10), radii: Vec3(headW * 0.34, headH * 0.32, headW * 0.46), segments: 14, rings: 7)
                    g.addEllipsoid(center: Vec3(headW * 0.42, top - headH * 0.26, -headW * 0.10), radii: Vec3(headW * 0.34, headH * 0.32, headW * 0.46), segments: 14, rings: 7)
                }
            case .cap:
                if layer == .hairSide {
                    rounded(&g, center: Vec3(0, top - headH * 0.30, -headW * 0.49), size: Vec3(headW * 1.0, headH * 0.40, headW * 0.14), radius: 0.03)
                }
            case .hardhat:
                if layer == .hairSide {
                    rounded(&g, center: Vec3(0, top - headH * 0.28, -headW * 0.49), size: Vec3(headW * 1.0, headH * 0.36, headW * 0.14), radius: 0.03)
                }
            }
        case (.head, .hat):
            let top = neck + headH
            if body.hairStyle == .cap {
                // Baseball cap: smooth dome and a rounded forward brim.
                g.addEllipsoid(center: Vec3(0, top - headH * 0.10, -0.01), radii: Vec3(headW * 0.57, headH * 0.36, headW * 0.59), segments: 20, rings: 10)
                rounded(&g, center: Vec3(0, top - headH * 0.23, headW * 0.62), size: Vec3(headW * 0.92, headH * 0.07, headW * 0.62), radius: 0.02, fillet: 2, face: 2)
                rounded(&g, center: Vec3(0, top - headH * 0.245, headW * 0.60), size: Vec3(headW * 0.80, headH * 0.05, headW * 0.50), radius: 0.018)
            } else if body.hairStyle == .hardhat {
                g.addEllipsoid(center: Vec3(0, top - headH * 0.08, 0), radii: Vec3(headW * 0.62, headH * 0.38, headW * 0.64), segments: 20, rings: 10)
                // Lathed brim around the dome and a rounded ridge along the top.
                g.addLathe(center: Vec3(0, 0, headW * 0.06), profile: [
                    LathePoint(headW * 0.62, top - headH * 0.27),
                    LathePoint(headW * 0.80, top - headH * 0.265),
                    LathePoint(headW * 0.82, top - headH * 0.245),
                    LathePoint(headW * 0.80, top - headH * 0.225),
                    LathePoint(headW * 0.62, top - headH * 0.225),
                ], segments: 28)
                rounded(&g, center: Vec3(0, top - headH * 0.02, 0), size: Vec3(0.07, headH * 0.10, headW * 1.24), radius: 0.02)
            }

        // MARK: Arms
        case (.upperArmL, .top), (.upperArmR, .top):
            let len = body.upperArmLength
            let t = 0.094 * scale * bulk
            // Lofted sleeve from elbow (bottom) to shoulder (top).
            let secs: [LoftSection] = [
                LoftSection(y: -len, halfWidth: t * 0.40, halfHeight: t * 0.43, exponent: 2.6),
                LoftSection(y: -len * 0.70, halfWidth: t * 0.45, halfHeight: t * 0.48, exponent: 2.8),
                LoftSection(y: -len * 0.35, halfWidth: t * 0.50, halfHeight: t * 0.52, exponent: 2.8),
                LoftSection(y: 0.0, halfWidth: t * 0.52, halfHeight: t * 0.54, exponent: 2.8),
                LoftSection(y: 0.03, halfWidth: t * 0.46, halfHeight: t * 0.48, exponent: 2.6),
            ]
            verticalLoft(&g, secs, segments: 20)
            // Shoulder cap.
            g.addEllipsoid(center: Vec3(0, 0.0, 0), radii: Vec3(t * 0.60, t * 0.60, t * 0.64), segments: 16, rings: 8)
        case (.forearmL, .top), (.forearmR, .top):
            let len = body.forearmLength
            let t = 0.090 * scale * bulk
            let secs: [LoftSection] = [
                LoftSection(y: -len * 0.96, halfWidth: t * 0.34, halfHeight: t * 0.37, exponent: 2.6),
                LoftSection(y: -len * 0.62, halfWidth: t * 0.42, halfHeight: t * 0.45, exponent: 2.8),
                LoftSection(y: -len * 0.28, halfWidth: t * 0.44, halfHeight: t * 0.46, exponent: 2.8),
                LoftSection(y: 0.0, halfWidth: t * 0.44, halfHeight: t * 0.46, exponent: 2.8),
                LoftSection(y: 0.03, halfWidth: t * 0.40, halfHeight: t * 0.42, exponent: 2.6),
            ]
            verticalLoft(&g, secs, segments: 20)
            g.addEllipsoid(center: Vec3(0, 0, 0), radii: Vec3(t * 0.48, t * 0.48, t * 0.52), segments: 14, rings: 7)
        case (.forearmL, .accent), (.forearmR, .accent):
            let len = body.forearmLength
            let t = 0.094 * scale * bulk
            // Lathed cuff with rolled edges.
            g.addLathe(center: Vec3(0, 0, 0), profile: [
                LathePoint(t * 0.38, -len * 0.92),
                LathePoint(t * 0.45, -len * 0.925),
                LathePoint(t * 0.47, -len * 0.90),
                LathePoint(t * 0.47, -len * 0.82),
                LathePoint(t * 0.42, -len * 0.80),
            ], segments: 20)
        case (.forearmL, .skin), (.forearmR, .skin):
            let len = body.forearmLength
            let handLen = body.handLength
            // Wrist, palm, fingers and thumb.
            let wrist: [LoftSection] = [
                LoftSection(y: -len - handLen * 0.50, halfWidth: 0.040, halfHeight: 0.026, exponent: 2.6),
                LoftSection(y: -len - handLen * 0.10, halfWidth: 0.046, halfHeight: 0.030, exponent: 2.8),
                LoftSection(y: -len * 0.88, halfWidth: 0.036, halfHeight: 0.034, exponent: 2.6),
            ]
            verticalLoft(&g, wrist, segments: 20)
            g.addEllipsoid(center: Vec3(0, -len - handLen * 0.32, 0.005), radii: Vec3(0.040, handLen * 0.42, 0.026), segments: 16, rings: 8)
            rounded(&g, center: Vec3(0, -len - handLen * 0.74, 0.005), size: Vec3(0.078, handLen * 0.44, 0.036), radius: 0.015)
            g.addCapsule(center: Vec3(0.048, -len - handLen * 0.44, 0.03), radius: 0.014, height: max(handLen * 0.40 - 0.028, 0.005), segments: 12, capRings: 4)

        // MARK: Legs
        case (.thighL, .pants), (.thighR, .pants):
            let len = body.thighLength
            let topW = hips * 0.50 + 0.030 * bulk * scale
            let topD = chest * 0.62 + 0.02
            let secs: [LoftSection] = [
                LoftSection(y: -len, halfWidth: topW * 0.39, halfHeight: topD * 0.40, exponent: 2.8),
                LoftSection(y: -len * 0.72, halfWidth: topW * 0.43, halfHeight: topD * 0.44, exponent: 3.0),
                LoftSection(y: -len * 0.40, halfWidth: topW * 0.47, halfHeight: topD * 0.47, exponent: 3.0),
                LoftSection(y: -len * 0.12, halfWidth: topW * 0.50, halfHeight: topD * 0.50, exponent: 3.0),
                LoftSection(y: 0.06, halfWidth: topW * 0.50, halfHeight: topD * 0.50, exponent: 2.8),
            ]
            verticalLoft(&g, secs, segments: 20)
            g.addEllipsoid(center: Vec3(0, 0.01, 0), radii: Vec3(topW * 0.52, topD * 0.40, topD * 0.52), segments: 16, rings: 8)
        case (.shinL, .pants), (.shinR, .pants):
            let len = body.shinLength
            let k = 0.094 * scale * bulk
            let secs: [LoftSection] = [
                LoftSection(y: -len, halfWidth: k * 0.51, halfHeight: k * 0.55, exponent: 2.8),
                LoftSection(y: -len * 0.70, halfWidth: k * 0.60, halfHeight: k * 0.68, exponent: 3.0),
                LoftSection(y: -len * 0.42, halfWidth: k * 0.62, halfHeight: k * 0.68, exponent: 3.0),
                LoftSection(y: -len * 0.15, halfWidth: k * 0.68, halfHeight: k * 0.73, exponent: 3.0),
                LoftSection(y: 0.04, halfWidth: k * 0.68, halfHeight: k * 0.73, exponent: 2.8),
            ]
            verticalLoft(&g, secs, segments: 20)
            g.addEllipsoid(center: Vec3(0, 0.0, 0), radii: Vec3(k * 0.78, k * 0.60, k * 0.82), segments: 16, rings: 8)
        case (.footL, .shoes), (.footR, .shoes):
            // Shoe: rounded sole, lofted upper, ellipsoid toe cap, heel counter and ankle collar.
            let footLen = 0.255 * scale
            rounded(&g, center: Vec3(0, -0.055, footLen * 0.27), size: Vec3(0.108 * scale, 0.042, footLen), radius: 0.018)
            let upper: [LoftSection] = [
                LoftSection(y: -0.036, z: footLen * 0.10, halfWidth: 0.046 * scale, halfHeight: footLen * 0.33, exponent: 3.2),
                LoftSection(y: 0.004, z: footLen * 0.16, halfWidth: 0.050 * scale, halfHeight: footLen * 0.36, exponent: 3.4),
                LoftSection(y: 0.045, z: footLen * 0.05, halfWidth: 0.044 * scale, halfHeight: footLen * 0.26, exponent: 3.0),
                LoftSection(y: 0.075, z: -0.015, halfWidth: 0.046 * scale, halfHeight: footLen * 0.16, exponent: 2.8),
            ]
            verticalLoft(&g, upper, segments: 22)
            g.addEllipsoid(center: Vec3(0, -0.012, footLen * 0.56), radii: Vec3(0.041 * scale, 0.040, footLen * 0.22), segments: 16, rings: 8)
            rounded(&g, center: Vec3(0, 0.036, -0.045), size: Vec3(0.098 * scale, 0.085, 0.09), radius: 0.028)
        default:
            return nil
        }
        return g.isEmpty ? nil : g.mesh
    }

    static func descriptor(body: CharacterBody, layer: RigLayer, textures: TextureLibrary) -> MaterialDescriptor {
        let c = CharacterLayerStyle.color(body: body, layer: layer)
        // Scanned cloth / leather / paint detail tinted by the body's own clothing colour.
        func detail(_ name: String, roughness: Float, metallic: Float = 0, tiling: Float, normalStrength: Float = 1) -> MaterialDescriptor {
            let s = textures.detail(name)
            return MaterialDescriptor(albedo: s.albedo, normal: s.normal, emissive: nil, baseColor: SIMD4<Float>(c.rgb.x, c.rgb.y, c.rgb.z, 1), roughness: roughness, metallic: metallic, hasAlbedo: s.hasAlbedo, hasNormal: s.hasNormal, emissiveStrength: 0, orm: s.orm, hasORM: s.hasORM, tiling: tiling, normalStrength: normalStrength)
        }
        func plain() -> MaterialDescriptor {
            MaterialDescriptor(albedo: textures.white, normal: nil, emissive: nil, baseColor: SIMD4<Float>(c.rgb.x, c.rgb.y, c.rgb.z, 1), roughness: c.roughness, metallic: 0.0, hasAlbedo: false, hasNormal: false, emissiveStrength: 0)
        }
        switch layer {
        case .skin, .hair, .hairSide, .eyes:
            return plain()
        case .top:
            return detail("cotton", roughness: 1.0, tiling: 4.0)
        case .accent:
            return detail("fabric", roughness: 1.0, tiling: 5.0, normalStrength: 0.8)
        case .pants:
            return detail("fabric", roughness: 1.0, tiling: 5.0)
        case .shoes:
            return detail("leather", roughness: 0.9, tiling: 3.0, normalStrength: 0.8)
        case .hat:
            if body.hairStyle == .hardhat {
                return detail("paint", roughness: 1.6, metallic: 0.1, tiling: 3.0, normalStrength: 0.4)
            }
            return detail("cotton", roughness: 1.0, tiling: 4.0)
        }
    }
}
