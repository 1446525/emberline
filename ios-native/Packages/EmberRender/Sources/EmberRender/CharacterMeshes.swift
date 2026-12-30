// Character part meshes: for every one of the 16 body models and every rig part/layer
// pair, a small articulated mesh is built on demand from the body measurements
// (height, shoulders, chest, waist, hips, limb bulk, clothing colours).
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
    static func build(body: CharacterBody, part: RigPart, layer: RigLayer, device: MTLDevice) -> StaticMesh? {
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
            // Chest and shoulders (broad at the top, tapered to the waist).
            g.addTaperedBox(center: Vec3(0, 0, 0), y0: torsoLen * 0.30, y1: torsoLen * 0.98,
                            bottomX: waist * 1.08, bottomZ: chest * 0.90, topX: shoulders * 0.97, topZ: chest * 1.0)
            // Rounded upper chest / shoulder line.
            g.addEllipsoid(center: Vec3(0, torsoLen * 0.86, 0), radii: Vec3(shoulders * 0.49, torsoLen * 0.13, chest * 0.5), segments: 12, rings: 6)
            if body.female {
                // Subtle bust shaping.
                g.addEllipsoid(center: Vec3(0, torsoLen * 0.66, chest * 0.30), radii: Vec3(waist * 0.42, torsoLen * 0.12, chest * 0.26), segments: 10, rings: 5)
            }
            // Neck base (collar).
            g.addCylinder(center: Vec3(0, torsoLen * 1.0, 0), radiusBottom: shoulders * 0.20, radiusTop: shoulders * 0.15, height: torsoLen * 0.07, segments: 10, axis: .y, caps: false)
        case (.torso, .pants):
            // Pelvis bridging the trousers and the torso.
            g.addTaperedBox(center: Vec3(0, 0, 0), y0: -torsoLen * 0.10, y1: torsoLen * 0.36, bottomX: hips * 0.98, bottomZ: chest * 0.78, topX: waist * 1.06, topZ: chest * 0.86)
        case (.torso, .accent):
            // Belt, jacket zip / opening, vest panels and backpack.
            g.addBox(minX: -waist * 0.56, maxX: waist * 0.56, minZ: -chest * 0.46, maxZ: chest * 0.47, y0: torsoLen * 0.26, y1: torsoLen * 0.34)
            if body.jacket {
                g.addBox(minX: -0.022, maxX: 0.022, minZ: chest * 0.46, maxZ: chest * 0.54, y0: torsoLen * 0.34, y1: torsoLen * 0.97)
                // Collar lapels.
                for sx in [-1.0, 1.0] as [Float] {
                    g.addBox(minX: sx * shoulders * 0.13 - 0.05, maxX: sx * shoulders * 0.13 + 0.05, minZ: chest * 0.36, maxZ: chest * 0.56, y0: torsoLen * 0.88, y1: torsoLen * 0.99)
                }
            }
            if body.vest {
                let zf = chest * 0.5 + 0.012
                for sx in [-1.0, 1.0] as [Float] {
                    g.addBox(minX: sx * shoulders * 0.25 - shoulders * 0.15, maxX: sx * shoulders * 0.25 + shoulders * 0.15, minZ: zf - 0.02, maxZ: zf + 0.03, y0: torsoLen * 0.34, y1: torsoLen * 0.95)
                }
                g.addBox(minX: -shoulders * 0.44, maxX: shoulders * 0.44, minZ: -chest * 0.5 - 0.04, maxZ: -chest * 0.5 + 0.02, y0: torsoLen * 0.34, y1: torsoLen * 0.95)
                for sx in [-1.0, 1.0] as [Float] {
                    g.addBox(minX: sx * shoulders * 0.30 - 0.055, maxX: sx * shoulders * 0.30 + 0.055, minZ: -chest * 0.42, maxZ: chest * 0.42, y0: torsoLen * 0.96, y1: torsoLen * 1.03)
                }
            }
            if body.backpack {
                g.addTaperedBox(center: Vec3(0, 0, -chest * 0.5 - chest * 0.30), y0: torsoLen * 0.30, y1: torsoLen * 0.98,
                                bottomX: shoulders * 0.6, bottomZ: chest * 0.62, topX: shoulders * 0.56, topZ: chest * 0.5)
                for sx in [-1.0, 1.0] as [Float] {
                    g.addBox(minX: sx * shoulders * 0.28 - 0.04, maxX: sx * shoulders * 0.28 + 0.04, minZ: chest * 0.36, maxZ: chest * 0.52, y0: torsoLen * 0.55, y1: torsoLen * 1.0)
                }
            }

        // MARK: Head
        case (.head, .skin):
            g.addCylinder(center: Vec3(0, neck * 0.45, 0), radiusBottom: 0.058 * bulk * scale, radiusTop: 0.052 * bulk * scale, height: neck * 1.0, segments: 10, axis: .y, caps: false)
            // Jaw and skull (narrower at the jaw, rounded cranium).
            g.addTaperedBox(center: Vec3(0, 0, 0), y0: neck, y1: neck + headH * 0.78,
                            bottomX: headW * 0.76, bottomZ: headW * 0.84, topX: headW * 0.94, topZ: headW * 0.98)
            g.addEllipsoid(center: Vec3(0, neck + headH * 0.72, -0.008), radii: Vec3(headW * 0.50, headH * 0.34, headW * 0.52), segments: 12, rings: 7)
            // Chin, nose, ears and brow.
            g.addBox(minX: -headW * 0.20, maxX: headW * 0.20, minZ: headW * 0.34, maxZ: headW * 0.46, y0: neck + 0.004, y1: neck + headH * 0.16)
            g.addBox(minX: -0.018, maxX: 0.018, minZ: headW * 0.45, maxZ: headW * 0.61, y0: neck + headH * 0.36, y1: neck + headH * 0.56)
            for sx in [-1.0, 1.0] as [Float] {
                g.addEllipsoid(center: Vec3(sx * headW * 0.50, neck + headH * 0.50, 0), radii: Vec3(0.022, 0.042, 0.030), segments: 8, rings: 5)
            }
            g.addBox(minX: -headW * 0.44, maxX: headW * 0.44, minZ: headW * 0.40, maxZ: headW * 0.50, y0: neck + headH * 0.60, y1: neck + headH * 0.66)
            if body.glasses {
                // Only draw the frame here; the lenses are in the eyes layer.
                for sx in [-1.0, 1.0] as [Float] {
                    g.addBox(minX: sx * headW * 0.22 - headW * 0.19, maxX: sx * headW * 0.22 + headW * 0.19, minZ: headW * 0.50, maxZ: headW * 0.55, y0: neck + headH * 0.53, y1: neck + headH * 0.58)
                }
                g.addBox(minX: -headW * 0.04, maxX: headW * 0.04, minZ: headW * 0.50, maxZ: headW * 0.54, y0: neck + headH * 0.55, y1: neck + headH * 0.57)
            }
        case (.head, .eyes):
            for sx in [-1.0, 1.0] as [Float] {
                g.addBox(minX: sx * headW * 0.21 - 0.024, maxX: sx * headW * 0.21 + 0.024, minZ: headW * 0.45, maxZ: headW * 0.505, y0: neck + headH * 0.565, y1: neck + headH * 0.59)
                // Eyebrow.
                g.addBox(minX: sx * headW * 0.22 - 0.036, maxX: sx * headW * 0.22 + 0.030, minZ: headW * 0.45, maxZ: headW * 0.495, y0: neck + headH * 0.615, y1: neck + headH * 0.635)
            }
            if body.glasses {
                for sx in [-1.0, 1.0] as [Float] {
                    g.addBox(minX: sx * headW * 0.22 - headW * 0.17, maxX: sx * headW * 0.22 + headW * 0.17, minZ: headW * 0.505, maxZ: headW * 0.525, y0: neck + headH * 0.54, y1: neck + headH * 0.575)
                }
            }
        case (.head, .hair), (.head, .hairSide):
            let top = neck + headH
            switch body.hairStyle {
            case .bald:
                break
            case .short:
                if layer == .hair {
                    g.addTaperedBox(center: Vec3(0, 0, -headW * 0.03), y0: top - headH * 0.42, y1: top + headH * 0.07, bottomX: headW * 1.04, bottomZ: headW * 1.06, topX: headW * 0.84, topZ: headW * 0.86)
                    g.addBox(minX: -headW * 0.50, maxX: headW * 0.50, minZ: -headW * 0.56, maxZ: -headW * 0.40, y0: top - headH * 0.62, y1: top - headH * 0.18)
                }
            case .buzz:
                if layer == .hair {
                    g.addTaperedBox(center: Vec3(0, 0, -headW * 0.02), y0: top - headH * 0.30, y1: top + headH * 0.045, bottomX: headW * 1.0, bottomZ: headW * 1.02, topX: headW * 0.86, topZ: headW * 0.88)
                }
            case .long:
                if layer == .hair {
                    g.addTaperedBox(center: Vec3(0, 0, -headW * 0.03), y0: top - headH * 0.40, y1: top + headH * 0.06, bottomX: headW * 1.05, bottomZ: headW * 1.06, topX: headW * 0.86, topZ: headW * 0.88)
                    // Hair falling behind the shoulders.
                    g.addTaperedBox(center: Vec3(0, 0, -headW * 0.50), y0: neck - headH * 0.95, y1: top - headH * 0.20, bottomX: headW * 0.96, bottomZ: 0.075, topX: headW * 1.04, topZ: 0.12)
                    for sx in [-1.0, 1.0] as [Float] {
                        g.addTaperedBox(center: Vec3(sx * headW * 0.48, 0, -0.01), y0: neck - headH * 0.55, y1: top - headH * 0.30, bottomX: 0.06, bottomZ: headW * 0.5, topX: 0.075, topZ: headW * 0.7)
                    }
                }
            case .bun:
                if layer == .hair {
                    g.addTaperedBox(center: Vec3(0, 0, -headW * 0.02), y0: top - headH * 0.40, y1: top + headH * 0.06, bottomX: headW * 1.03, bottomZ: headW * 1.05, topX: headW * 0.84, topZ: headW * 0.86)
                    g.addEllipsoid(center: Vec3(0, top + headH * 0.02, -headW * 0.56), radii: Vec3(headW * 0.30, headH * 0.26, headW * 0.30), segments: 10, rings: 6)
                    g.addBox(minX: -headW * 0.48, maxX: headW * 0.48, minZ: -headW * 0.56, maxZ: -headW * 0.40, y0: top - headH * 0.62, y1: top - headH * 0.20)
                }
            case .curly:
                if layer == .hair {
                    g.addEllipsoid(center: Vec3(0, top - headH * 0.02, -headW * 0.04), radii: Vec3(headW * 0.66, headH * 0.44, headW * 0.68), segments: 12, rings: 7)
                    g.addEllipsoid(center: Vec3(-headW * 0.42, top - headH * 0.26, -headW * 0.10), radii: Vec3(headW * 0.34, headH * 0.32, headW * 0.46), segments: 8, rings: 5)
                    g.addEllipsoid(center: Vec3(headW * 0.42, top - headH * 0.26, -headW * 0.10), radii: Vec3(headW * 0.34, headH * 0.32, headW * 0.46), segments: 8, rings: 5)
                }
            case .cap:
                if layer == .hairSide {
                    g.addBox(minX: -headW * 0.50, maxX: headW * 0.50, minZ: -headW * 0.56, maxZ: -headW * 0.42, y0: top - headH * 0.50, y1: top - headH * 0.10)
                }
            case .hardhat:
                if layer == .hairSide {
                    g.addBox(minX: -headW * 0.50, maxX: headW * 0.50, minZ: -headW * 0.56, maxZ: -headW * 0.42, y0: top - headH * 0.46, y1: top - headH * 0.10)
                }
            }
        case (.head, .hat):
            let top = neck + headH
            if body.hairStyle == .cap {
                // Baseball cap: dome and forward brim.
                g.addEllipsoid(center: Vec3(0, top - headH * 0.10, -0.01), radii: Vec3(headW * 0.57, headH * 0.36, headW * 0.59), segments: 12, rings: 6)
                g.addTaperedBox(center: Vec3(0, 0, headW * 0.62), y0: top - headH * 0.26, y1: top - headH * 0.20, bottomX: headW * 0.92, bottomZ: headW * 0.62, topX: headW * 0.80, topZ: headW * 0.50)
            } else if body.hairStyle == .hardhat {
                g.addEllipsoid(center: Vec3(0, top - headH * 0.08, 0), radii: Vec3(headW * 0.62, headH * 0.38, headW * 0.64), segments: 14, rings: 7)
                g.addCylinder(center: Vec3(0, top - headH * 0.24, headW * 0.06), radiusBottom: headW * 0.78, radiusTop: headW * 0.78, height: 0.035, segments: 16, axis: .y, caps: true)
                g.addBox(minX: -0.035, maxX: 0.035, minZ: -headW * 0.62, maxZ: headW * 0.62, y0: top - headH * 0.06, y1: top + headH * 0.04)
            }

        // MARK: Arms
        case (.upperArmL, .top), (.upperArmR, .top):
            let len = body.upperArmLength
            let t = 0.094 * scale * bulk
            g.addTaperedBox(center: Vec3(0, 0, 0), y0: -len, y1: 0.03, bottomX: t * 0.84, bottomZ: t * 0.90, topX: t * 1.04, topZ: t * 1.08)
            // Shoulder cap.
            g.addEllipsoid(center: Vec3(0, 0.0, 0), radii: Vec3(t * 0.60, t * 0.60, t * 0.64), segments: 10, rings: 5)
        case (.forearmL, .top), (.forearmR, .top):
            let len = body.forearmLength
            let t = 0.090 * scale * bulk
            g.addTaperedBox(center: Vec3(0, 0, 0), y0: -len * 0.96, y1: 0.03, bottomX: t * 0.70, bottomZ: t * 0.76, topX: t * 0.88, topZ: t * 0.92)
            g.addEllipsoid(center: Vec3(0, 0, 0), radii: Vec3(t * 0.48, t * 0.48, t * 0.52), segments: 8, rings: 5)
        case (.forearmL, .accent), (.forearmR, .accent):
            let len = body.forearmLength
            let t = 0.094 * scale * bulk
            g.addBox(minX: -t * 0.38, maxX: t * 0.38, minZ: -t * 0.42, maxZ: t * 0.42, y0: -len * 0.92, y1: -len * 0.80)
        case (.forearmL, .skin), (.forearmR, .skin):
            let len = body.forearmLength
            let handLen = body.handLength
            // Wrist and hand with fingers and thumb.
            g.addTaperedBox(center: Vec3(0, 0, 0), y0: -len - handLen * 0.86, y1: -len * 0.90, bottomX: body.female ? 0.062 : 0.074, bottomZ: 0.040, topX: 0.064, topZ: 0.058)
            g.addEllipsoid(center: Vec3(0, -len - handLen * 0.35, 0.005), radii: Vec3(0.040, handLen * 0.42, 0.026), segments: 8, rings: 5)
            g.addTaperedBox(center: Vec3(0.046, 0, 0.03), y0: -len - handLen * 0.66, y1: -len - handLen * 0.20, bottomX: 0.026, bottomZ: 0.030, topX: 0.030, topZ: 0.040)

        // MARK: Legs
        case (.thighL, .pants), (.thighR, .pants):
            let len = body.thighLength
            let topW = hips * 0.50 + 0.030 * bulk * scale
            let topD = chest * 0.62 + 0.02
            g.addTaperedBox(center: Vec3(0, 0, 0), y0: -len, y1: 0.06, bottomX: topW * 0.78, bottomZ: topD * 0.80, topX: topW, topZ: topD)
            g.addEllipsoid(center: Vec3(0, 0.01, 0), radii: Vec3(topW * 0.52, topD * 0.40, topD * 0.52), segments: 10, rings: 5)
        case (.shinL, .pants), (.shinR, .pants):
            let len = body.shinLength
            let k = 0.094 * scale * bulk
            g.addTaperedBox(center: Vec3(0, 0, 0), y0: -len, y1: 0.04, bottomX: k * 1.02, bottomZ: k * 1.10, topX: k * 1.36, topZ: k * 1.46)
            g.addEllipsoid(center: Vec3(0, 0.0, 0), radii: Vec3(k * 0.78, k * 0.60, k * 0.82), segments: 10, rings: 5)
        case (.footL, .shoes), (.footR, .shoes):
            // Shoe with toe box and heel.
            let footLen = 0.255 * scale
            g.addTaperedBox(center: Vec3(0, 0, footLen * 0.28), y0: -0.075, y1: 0.045, bottomX: 0.105 * scale, bottomZ: footLen, topX: 0.095 * scale, topZ: footLen * 0.86, topOffsetZ: -footLen * 0.05)
            g.addBox(minX: -0.050 * scale, maxX: 0.050 * scale, minZ: -0.085, maxZ: -0.02, y0: 0.0, y1: 0.075)
            g.addBox(minX: -0.050 * scale, maxX: 0.050 * scale, minZ: -0.02, maxZ: footLen * 0.42, y0: 0.04, y1: 0.085)
        default:
            return nil
        }
        return MeshFactory.makeMesh(g, device: device)
    }

    static func descriptor(body: CharacterBody, layer: RigLayer, white: MTLTexture) -> MaterialDescriptor {
        let c = CharacterLayerStyle.color(body: body, layer: layer)
        let metallic: Float = layer == .eyes ? 0.0 : 0.0
        return MaterialDescriptor(albedo: white, normal: nil, emissive: nil, baseColor: SIMD4<Float>(c.rgb.x, c.rgb.y, c.rgb.z, 1), roughness: c.roughness, metallic: metallic, hasAlbedo: false, hasNormal: false, emissiveStrength: 0)
    }
}
