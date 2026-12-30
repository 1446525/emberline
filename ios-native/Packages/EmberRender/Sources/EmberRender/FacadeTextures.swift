// Procedural facade textures for the native renderer.
// Each facade style gets a 512 x 512 albedo tile (4 bays x 4 floors) and an
// emissive tile with the lit windows. The tile repeats every 16 m of wall and
// every 14 m of height (see WorldMeshBuilder).
import Foundation
import CoreGraphics
import Metal
import MetalKit
import EmberCore
import EmberWorld

enum FacadeTextures {
    private struct Recipe {
        let wall: (CGFloat, CGFloat, CGFloat)
        let trim: (CGFloat, CGFloat, CGFloat)
        let litChance: Float
        let brick: Bool
        let curtain: Bool
        let seed: Int
    }

    private static let glassTop: (CGFloat, CGFloat, CGFloat) = (0.06, 0.09, 0.13)
    private static let glassBottom: (CGFloat, CGFloat, CGFloat) = (0.15, 0.22, 0.30)
    private static let litColor: (CGFloat, CGFloat, CGFloat) = (1.0, 0.78, 0.46)
    private static let litEmissive: (CGFloat, CGFloat, CGFloat) = (1.0, 0.70, 0.36)

    private static func recipe(for style: FacadeStyle) -> Recipe {
        switch style {
        case .brickRed:
            return Recipe(wall: (0.52, 0.21, 0.15), trim: (0.80, 0.75, 0.66), litChance: 0.28, brick: true, curtain: false, seed: 11)
        case .brickDark:
            return Recipe(wall: (0.27, 0.17, 0.15), trim: (0.56, 0.51, 0.45), litChance: 0.30, brick: true, curtain: false, seed: 23)
        case .brownstone:
            return Recipe(wall: (0.43, 0.29, 0.21), trim: (0.78, 0.72, 0.62), litChance: 0.30, brick: true, curtain: false, seed: 37)
        case .stucco:
            return Recipe(wall: (0.78, 0.72, 0.60), trim: (0.90, 0.87, 0.80), litChance: 0.24, brick: false, curtain: false, seed: 41)
        case .stuccoBlue:
            return Recipe(wall: (0.46, 0.59, 0.68), trim: (0.88, 0.90, 0.90), litChance: 0.24, brick: false, curtain: false, seed: 43)
        case .stuccoCoral:
            return Recipe(wall: (0.80, 0.49, 0.41), trim: (0.93, 0.88, 0.80), litChance: 0.24, brick: false, curtain: false, seed: 47)
        case .concrete:
            return Recipe(wall: (0.55, 0.56, 0.57), trim: (0.36, 0.37, 0.39), litChance: 0.22, brick: false, curtain: false, seed: 53)
        case .decoStone:
            return Recipe(wall: (0.72, 0.67, 0.58), trim: (0.42, 0.38, 0.33), litChance: 0.26, brick: false, curtain: false, seed: 59)
        case .glassDark:
            return Recipe(wall: (0.07, 0.09, 0.12), trim: (0.26, 0.29, 0.34), litChance: 0.34, brick: false, curtain: true, seed: 61)
        case .glassBlue:
            return Recipe(wall: (0.20, 0.34, 0.50), trim: (0.52, 0.60, 0.68), litChance: 0.26, brick: false, curtain: true, seed: 67)
        case .metal:
            return Recipe(wall: (0.40, 0.44, 0.47), trim: (0.22, 0.24, 0.26), litChance: 0.12, brick: false, curtain: false, seed: 71)
        case .houseBlue:
            return Recipe(wall: (0.44, 0.56, 0.66), trim: (0.92, 0.92, 0.90), litChance: 0.22, brick: false, curtain: false, seed: 73)
        case .houseSage:
            return Recipe(wall: (0.48, 0.56, 0.42), trim: (0.92, 0.92, 0.88), litChance: 0.22, brick: false, curtain: false, seed: 79)
        case .houseCream:
            return Recipe(wall: (0.85, 0.80, 0.68), trim: (0.95, 0.93, 0.88), litChance: 0.22, brick: false, curtain: false, seed: 83)
        case .houseRose:
            return Recipe(wall: (0.76, 0.56, 0.52), trim: (0.94, 0.90, 0.86), litChance: 0.22, brick: false, curtain: false, seed: 89)
        case .adobe:
            return Recipe(wall: (0.72, 0.52, 0.38), trim: (0.50, 0.34, 0.24), litChance: 0.20, brick: false, curtain: false, seed: 97)
        }
    }

    static func make(style: FacadeStyle, device: MTLDevice, loader: MTKTextureLoader) -> (albedo: MTLTexture, emissive: MTLTexture)? {
        let size = 512
        let space = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let albedo = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: bitmapInfo),
              let emissive = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: bitmapInfo) else {
            return nil
        }
        let s = CGFloat(size)
        // Flip both contexts to a top-left origin so y grows downward like the UV layout.
        albedo.translateBy(x: 0, y: s)
        albedo.scaleBy(x: 1, y: -1)
        emissive.translateBy(x: 0, y: s)
        emissive.scaleBy(x: 1, y: -1)

        let r = recipe(for: style)

        func fill(_ ctx: CGContext, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ c: (CGFloat, CGFloat, CGFloat), _ a: CGFloat = 1) {
            ctx.setFillColor(red: c.0, green: c.1, blue: c.2, alpha: a)
            ctx.fill(CGRect(x: x, y: y, width: w, height: h))
        }

        // Base colours.
        fill(albedo, 0, 0, s, s, r.wall)
        fill(emissive, 0, 0, s, s, (0, 0, 0))

        // Brick or stone courses.
        if r.brick {
            var y: CGFloat = 0
            var row = 0
            while y < s {
                fill(albedo, 0, y, s, 1.4, (0, 0, 0), 0.12)
                let offset: CGFloat = row % 2 == 0 ? 0 : 8
                var x: CGFloat = offset
                while x < s {
                    fill(albedo, x, y, 1.2, 8, (0, 0, 0), 0.07)
                    x += 16
                }
                y += 8
                row += 1
            }
        } else {
            // Subtle panel joints on rendered stone.
            var y: CGFloat = 0
            while y < s {
                fill(albedo, 0, y, s, 1.2, (0, 0, 0), 0.07)
                y += 32
            }
        }

        if r.curtain {
            // Glass curtain wall: a grid of large panels.
            for fl in 0..<4 {
                for bay in 0..<4 {
                    let x0 = CGFloat(bay) * 128 + 5
                    let y0 = CGFloat(fl) * 128 + 5
                    let w: CGFloat = 118
                    let h: CGFloat = 118
                    let lit = hash2(bay, fl, r.seed) < r.litChance
                    if lit {
                        fill(albedo, x0, y0, w, h, litColor)
                        fill(emissive, x0, y0, w, h, litEmissive)
                    } else {
                        fill(albedo, x0, y0, w, h * 0.55, glassTop)
                        fill(albedo, x0, y0 + h * 0.55, w, h * 0.45, glassBottom)
                    }
                }
            }
        } else {
            let winW: CGFloat = 70
            let winH: CGFloat = 62
            for fl in 0..<4 {
                let fy = CGFloat(fl) * 128
                if fl > 0 {
                    fill(albedo, 0, fy - 2, s, 4, r.trim, 0.5)
                }
                for bay in 0..<4 {
                    let bx = CGFloat(bay) * 128
                    let wx = bx + (128 - winW) * 0.5
                    let wy = fy + 26
                    // Frame and sill.
                    fill(albedo, wx - 5, wy - 5, winW + 10, winH + 12, r.trim)
                    fill(albedo, wx - 9, wy + winH + 4, winW + 18, 6, r.trim)
                    let lit = hash2(bay, fl, r.seed) < r.litChance
                    if lit {
                        fill(albedo, wx, wy, winW, winH, litColor)
                        fill(emissive, wx, wy, winW, winH, litEmissive)
                    } else {
                        fill(albedo, wx, wy, winW, winH, glassTop)
                        fill(albedo, wx, wy + winH * 0.55, winW, winH * 0.45, glassBottom)
                    }
                    // Mullions.
                    fill(albedo, wx + winW * 0.5 - 2, wy, 4, winH, r.trim)
                    fill(albedo, wx, wy + winH * 0.48, winW, 3, r.trim)
                }
            }
        }

        guard let albedoImage = albedo.makeImage(), let emissiveImage = emissive.makeImage() else { return nil }
        let opts: [MTKTextureLoader.Option: Any] = [.SRGB: true, .generateMipmaps: true, .allocateMipmaps: true]
        guard let albedoTexture = try? loader.newTexture(cgImage: albedoImage, options: opts),
              let emissiveTexture = try? loader.newTexture(cgImage: emissiveImage, options: opts) else {
            return nil
        }
        return (albedoTexture, emissiveTexture)
    }
}
