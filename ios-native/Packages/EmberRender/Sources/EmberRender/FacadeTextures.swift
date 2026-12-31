// Runtime facade textures (milestone 2): each facade style gets a 1024 x 1024
// albedo tile, a 1024 x 1024 emissive tile (lit windows) and a 512 x 512 normal map
// derived from the albedo luminance. A tile covers 4 bays x 4 floors = 16 m x 14 m.
import Foundation
import CoreGraphics
import ImageIO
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

    private static let glassTop: (CGFloat, CGFloat, CGFloat) = (0.05, 0.08, 0.12)
    private static let glassBottom: (CGFloat, CGFloat, CGFloat) = (0.17, 0.25, 0.34)
    private static let litColor: (CGFloat, CGFloat, CGFloat) = (1.0, 0.80, 0.50)
    private static let litEmissive: (CGFloat, CGFloat, CGFloat) = (1.0, 0.70, 0.36)

    private static func recipe(for style: FacadeStyle) -> Recipe {
        switch style {
        case .brickRed:
            return Recipe(wall: (0.52, 0.21, 0.15), trim: (0.82, 0.77, 0.68), litChance: 0.30, brick: true, curtain: false, seed: 11)
        case .brickDark:
            return Recipe(wall: (0.27, 0.17, 0.15), trim: (0.58, 0.53, 0.46), litChance: 0.32, brick: true, curtain: false, seed: 23)
        case .brownstone:
            return Recipe(wall: (0.43, 0.29, 0.21), trim: (0.80, 0.74, 0.64), litChance: 0.32, brick: true, curtain: false, seed: 37)
        case .stucco:
            return Recipe(wall: (0.78, 0.72, 0.60), trim: (0.92, 0.89, 0.82), litChance: 0.26, brick: false, curtain: false, seed: 41)
        case .stuccoBlue:
            return Recipe(wall: (0.46, 0.59, 0.68), trim: (0.90, 0.92, 0.92), litChance: 0.26, brick: false, curtain: false, seed: 43)
        case .stuccoCoral:
            return Recipe(wall: (0.80, 0.49, 0.41), trim: (0.94, 0.89, 0.82), litChance: 0.26, brick: false, curtain: false, seed: 47)
        case .concrete:
            return Recipe(wall: (0.55, 0.56, 0.57), trim: (0.34, 0.35, 0.37), litChance: 0.24, brick: false, curtain: false, seed: 53)
        case .decoStone:
            return Recipe(wall: (0.74, 0.69, 0.59), trim: (0.40, 0.36, 0.31), litChance: 0.28, brick: false, curtain: false, seed: 59)
        case .glassDark:
            return Recipe(wall: (0.06, 0.08, 0.11), trim: (0.24, 0.27, 0.32), litChance: 0.36, brick: false, curtain: true, seed: 61)
        case .glassBlue:
            return Recipe(wall: (0.19, 0.33, 0.50), trim: (0.56, 0.64, 0.72), litChance: 0.28, brick: false, curtain: true, seed: 67)
        case .metal:
            return Recipe(wall: (0.40, 0.44, 0.47), trim: (0.20, 0.22, 0.24), litChance: 0.14, brick: false, curtain: false, seed: 71)
        case .houseBlue:
            return Recipe(wall: (0.44, 0.56, 0.66), trim: (0.94, 0.94, 0.92), litChance: 0.26, brick: false, curtain: false, seed: 73)
        case .houseSage:
            return Recipe(wall: (0.48, 0.56, 0.42), trim: (0.94, 0.94, 0.90), litChance: 0.26, brick: false, curtain: false, seed: 79)
        case .houseCream:
            return Recipe(wall: (0.85, 0.80, 0.68), trim: (0.96, 0.94, 0.90), litChance: 0.26, brick: false, curtain: false, seed: 83)
        case .houseRose:
            return Recipe(wall: (0.76, 0.56, 0.52), trim: (0.96, 0.92, 0.88), litChance: 0.26, brick: false, curtain: false, seed: 89)
        case .adobe:
            return Recipe(wall: (0.72, 0.52, 0.38), trim: (0.50, 0.34, 0.24), litChance: 0.22, brick: false, curtain: false, seed: 97)
        }
    }

    static func make(style: FacadeStyle, device: MTLDevice, loader: MTKTextureLoader) -> (albedo: MTLTexture, normal: MTLTexture?, emissive: MTLTexture, height: MTLTexture?)? {
        // Window openings (tile pixels) for the parallax height map: (rect, depth 0 = deepest).
        var openings: [(CGRect, CGFloat)] = []
        let size = 1024
        let space = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let albedo = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: bitmapInfo),
              let emissive = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: bitmapInfo) else {
            return nil
        }
        let s = CGFloat(size)
        albedo.translateBy(x: 0, y: s)
        albedo.scaleBy(x: 1, y: -1)
        emissive.translateBy(x: 0, y: s)
        emissive.scaleBy(x: 1, y: -1)

        let r = recipe(for: style)
        func fill(_ ctx: CGContext, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ c: (CGFloat, CGFloat, CGFloat), _ a: CGFloat = 1) {
            ctx.setFillColor(red: c.0, green: c.1, blue: c.2, alpha: a)
            ctx.fill(CGRect(x: x, y: y, width: w, height: h))
        }
        func shade(_ c: (CGFloat, CGFloat, CGFloat), _ k: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
            (min(1, max(0, c.0 * k)), min(1, max(0, c.1 * k)), min(1, max(0, c.2 * k)))
        }

        // Base colours.
        fill(albedo, 0, 0, s, s, r.wall)
        fill(emissive, 0, 0, s, s, (0, 0, 0))

        // Photoreal base: real brick for brick styles, real plaster for painted / stone walls,
        // tiled and tinted to the style's wall colour. Glass curtain walls keep the flat
        // backing because the glass panels cover it.
        let baseImage: CGImage? = r.curtain ? nil : bundleImage(r.brick ? "brick_albedo" : "stucco_albedo")
        if let image = baseImage {
            albedo.setBlendMode(.copy)
            drawTiled(albedo, image: image, tiles: r.brick ? 5 : 4, size: s)
            albedo.setBlendMode(.multiply)
            let tint: (CGFloat, CGFloat, CGFloat)
            if r.brick {
                tint = brickTint(style)
            } else {
                tint = (min(1, r.wall.0 * 1.08), min(1, r.wall.1 * 1.08), min(1, r.wall.2 * 1.08))
            }
            fill(albedo, 0, 0, s, s, tint)
            albedo.setBlendMode(.normal)
        } else if r.brick {
            // Fallback: procedural brick courses with per-block variation.
            var y: CGFloat = 0
            var row = 0
            while y < s {
                fill(albedo, 0, y, s, 2.2, (0, 0, 0), 0.16)
                let offset: CGFloat = row % 2 == 0 ? 0 : 16
                var x: CGFloat = offset
                var col = 0
                while x < s {
                    let v = hash2(col, row, r.seed)
                    if v > 0.5 {
                        fill(albedo, x, y, 30, 28, v > 0.75 ? (1, 1, 1) : (0, 0, 0), CGFloat(0.05 + (v - 0.5) * 0.08))
                    }
                    fill(albedo, x, y, 2.0, 30, (0, 0, 0), 0.10)
                    x += 32
                    col += 1
                }
                y += 32
                row += 1
            }
        } else if r.curtain {
            // Backing panels behind the curtain wall.
            var y: CGFloat = 0
            var row = 0
            while y < s {
                fill(albedo, 0, y, s, 2.0, (0, 0, 0), 0.10)
                var x: CGFloat = (row % 2 == 0 ? 0 : 64)
                while x < s {
                    fill(albedo, x, y, 2.0, 64, (0, 0, 0), 0.07)
                    x += 128
                }
                y += 64
                row += 1
            }
        }

        if r.curtain {
            // Glass curtain wall: 4 bays x 4 floors of large panels with spandrel bands,
            // mullions, reflections and lit offices.
            for fl in 0..<4 {
                for bay in 0..<4 {
                    let x0 = CGFloat(bay) * 256 + 8
                    let y0 = CGFloat(fl) * 256 + 8
                    let w: CGFloat = 240
                    let h: CGFloat = 240
                    let lit = hash2(bay, fl, r.seed) < r.litChance
                    let warm = hash2(bay, fl, r.seed + 5)
                    // Spandrel (opaque band at the floor edge).
                    fill(albedo, x0, y0, w, 44, shade(r.wall, 1.25))
                    openings.append((CGRect(x: x0, y: y0 + 44, width: w, height: h - 44), 0.55))
                    if lit {
                        let wf = CGFloat(warm)
                        let c: (CGFloat, CGFloat, CGFloat) = (min(1, litColor.0), min(1, litColor.1 * (0.88 + wf * 0.2)), min(1, litColor.2 * (0.8 + wf * 0.3)))
                        fill(albedo, x0, y0 + 44, w, h - 44, c)
                        fill(emissive, x0, y0 + 44, w, h - 44, litEmissive, 0.55 + CGFloat(warm) * 0.45)
                        // Blinds.
                        let blind = CGFloat(hash2(bay, fl, r.seed + 9)) * 0.5
                        fill(albedo, x0, y0 + 44, w, (h - 44) * blind, (0.8, 0.72, 0.58), 0.55)
                        fill(emissive, x0, y0 + 44, w, (h - 44) * blind, (0.85, 0.7, 0.5), 0.4)
                    } else {
                        let gx = x0 + w * 0.15
                        fill(albedo, x0, y0 + 44, w, h - 44, glassTop)
                        // Vertical reflection gradient.
                        var k: CGFloat = 0
                        while k < 1 {
                            fill(albedo, x0, y0 + 44 + (h - 44) * k, w, (h - 44) / 8, glassBottom, 0.22 * (k + 0.4))
                            k += 0.125
                        }
                        fill(albedo, gx, y0 + 44, w * 0.16, h - 44, (0.75, 0.85, 0.95), 0.10)
                    }
                    // Mullions.
                    fill(albedo, x0 + w * 0.5 - 3, y0, 6, h, r.trim, 0.9)
                    fill(albedo, x0, y0 + 44 - 3, w, 6, r.trim, 0.9)
                    fill(albedo, x0 - 8, y0, 8, h + 8, r.trim, 0.55)
                    fill(albedo, x0, y0 - 8, w + 8, 8, r.trim, 0.55)
                }
            }
            // Floor line highlight.
            for fl in 0...4 {
                fill(albedo, 0, CGFloat(fl) * 256 - 3, s, 6, r.trim, 0.5)
            }
        } else {
            // Punched windows: 4 bays x 4 floors, with frames, sills, lintels, glass gradients,
            // blinds, curtains and warm lit windows.
            let winW: CGFloat = 152
            let winH: CGFloat = 146
            for fl in 0..<4 {
                let fy = CGFloat(fl) * 256
                // Band shadow under the floor line and a string course.
                fill(albedo, 0, fy, s, 10, (0, 0, 0), 0.14)
                if fl > 0 {
                    fill(albedo, 0, fy - 8, s, 14, r.trim, 0.75)
                    fill(albedo, 0, fy + 6, s, 6, (0, 0, 0), 0.18)
                }
                for bay in 0..<4 {
                    let bx = CGFloat(bay) * 256
                    let wx = bx + (256 - winW) * 0.5
                    let wy = fy + 54
                    // Stone surround: lintel, jambs and projecting sill.
                    fill(albedo, wx - 18, wy - 20, winW + 36, 22, r.trim)
                    fill(albedo, wx - 14, wy - 2, 14, winH + 4, r.trim)
                    fill(albedo, wx + winW, wy - 2, 14, winH + 4, r.trim)
                    fill(albedo, wx - 26, wy + winH + 2, winW + 52, 16, shade(r.trim, 1.08))
                    fill(albedo, wx - 22, wy + winH + 18, winW + 44, 8, (0, 0, 0), 0.30)
                    // Recess shadow at the top and left of the opening.
                    fill(albedo, wx, wy, winW, 8, (0, 0, 0), 0.35)
                    fill(albedo, wx, wy, 7, winH, (0, 0, 0), 0.25)
                    openings.append((CGRect(x: wx - 14, y: wy - 20, width: winW + 28, height: winH + 22), 0.82))
                    openings.append((CGRect(x: wx, y: wy, width: winW, height: winH), 0.0))
                    let lit = hash2(bay, fl, r.seed) < r.litChance
                    let warm = hash2(bay, fl, r.seed + 3)
                    if lit {
                        fill(albedo, wx, wy, winW, winH, litColor)
                        fill(emissive, wx, wy, winW, winH, litEmissive, 0.55 + CGFloat(warm) * 0.45)
                        // Curtain / blind shape.
                        if warm > 0.45 {
                            fill(albedo, wx, wy, winW * 0.34, winH, (0.86, 0.76, 0.60), 0.50)
                            fill(albedo, wx + winW * 0.66, wy, winW * 0.34, winH, (0.86, 0.76, 0.60), 0.50)
                            fill(emissive, wx, wy, winW, winH, litEmissive, 0.16)
                        }
                        // Dark silhouette of a plant or lamp.
                        if hash2(bay, fl, r.seed + 13) > 0.6 {
                            fill(albedo, wx + winW * 0.62, wy + winH * 0.52, winW * 0.10, winH * 0.46, (0.12, 0.10, 0.08), 0.75)
                        }
                    } else {
                        fill(albedo, wx, wy, winW, winH, glassTop)
                        var k: CGFloat = 0
                        while k < 1 {
                            fill(albedo, wx, wy + winH * k, winW, winH / 6, glassBottom, 0.26 * (k + 0.3))
                            k += 1.0 / 6.0
                        }
                        // Diagonal sky reflection.
                        fill(albedo, wx + winW * 0.12, wy, winW * 0.14, winH, (0.8, 0.88, 0.95), 0.10)
                        if hash2(bay, fl, r.seed + 7) > 0.72 {
                            let blind = CGFloat(hash2(bay, fl, r.seed + 8)) * 0.45
                            fill(albedo, wx, wy, winW, winH * blind, (0.72, 0.68, 0.60), 0.65)
                        }
                    }
                    // Mullions (double hung sash).
                    fill(albedo, wx + winW * 0.5 - 4, wy, 8, winH, r.trim)
                    fill(albedo, wx, wy + winH * 0.5 - 4, winW, 8, r.trim)
                    fill(albedo, wx, wy + 4, winW, 3, (1, 1, 1), 0.25)
                }
            }
            // Ground plinth and roof cornice.
            fill(albedo, 0, s - 40, s, 40, shade(r.wall, 0.62))
            fill(albedo, 0, 0, s, 14, (0, 0, 0), 0.30)
            fill(albedo, 0, 14, s, 10, r.trim, 0.6)
            // Vertical drain pipes for silhouette detail.
            for px in [CGFloat(30), s - 46] {
                fill(albedo, px, 24, 12, s - 64, shade(r.wall, 0.7))
                fill(albedo, px, 24, 4, s - 64, (1, 1, 1), 0.08)
            }
        }
        // Roof cornice at the very top of the tile.
        fill(albedo, 0, 0, s, 10, (0, 0, 0), 0.35)

        guard let albedoImage = albedo.makeImage(), let emissiveImage = emissive.makeImage() else { return nil }
        let opts: [MTKTextureLoader.Option: Any] = [.SRGB: true, .generateMipmaps: true, .allocateMipmaps: true]
        guard let albedoTexture = try? loader.newTexture(cgImage: albedoImage, options: opts),
              let emissiveTexture = try? loader.newTexture(cgImage: emissiveImage, options: opts) else {
            return nil
        }
        let normalTexture = makeNormalMap(from: albedo, loader: loader)
        let heightTexture = makeHeightMap(openings: openings, size: s, loader: loader)
        return (albedoTexture, normalTexture, emissiveTexture, heightTexture)
    }

    /// 256 x 256 height map for parallax occlusion mapping: wall = 1, window frames slightly
    /// recessed, glass deepest. Drawn from the same window rectangles as the albedo tile.
    private static func makeHeightMap(openings: [(CGRect, CGFloat)], size: CGFloat, loader: MTKTextureLoader) -> MTLTexture? {
        let n = 256
        let k = CGFloat(n) / size
        guard let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(n))
        ctx.scaleBy(x: 1, y: -1)
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: n, height: n))
        for (rect, depth) in openings {
            ctx.setFillColor(gray: depth, alpha: 1)
            ctx.fill(CGRect(x: rect.minX * k, y: rect.minY * k, width: rect.width * k, height: rect.height * k))
        }
        guard let image = ctx.makeImage() else { return nil }
        return try? loader.newTexture(cgImage: image, options: [.SRGB: false, .generateMipmaps: true, .allocateMipmaps: true])
    }

    /// Relative tint for the real brick texture so each brick style keeps its own colour.
    private static func brickTint(_ style: FacadeStyle) -> (CGFloat, CGFloat, CGFloat) {
        switch style {
        case .brickRed: return (1.0, 0.96, 0.92)
        case .brickDark: return (0.58, 0.56, 0.60)
        case .brownstone: return (0.92, 0.78, 0.66)
        default: return (1.0, 1.0, 1.0)
        }
    }

    /// Loads a bundled texture from the app's Textures folder (JPEG, PNG fallback).
    private static func bundleImage(_ name: String) -> CGImage? {
        let url = Bundle.main.url(forResource: name, withExtension: "jpg", subdirectory: "Textures")
            ?? Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Textures")
        guard let url = url, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// Draws an image repeated in a `tiles` x `tiles` grid over the square canvas.
    private static func drawTiled(_ ctx: CGContext, image: CGImage, tiles: Int, size: CGFloat) {
        let tile = size / CGFloat(max(1, tiles))
        for row in 0..<tiles {
            for col in 0..<tiles {
                ctx.draw(image, in: CGRect(x: CGFloat(col) * tile, y: CGFloat(row) * tile, width: tile, height: tile))
            }
        }
    }

    /// Sobel-style normal map from albedo luminance (recessed glass, proud stone trim).
    private static func makeNormalMap(from ctx: CGContext, loader: MTKTextureLoader) -> MTLTexture? {
        let n = 512
        guard let data = ctx.data else { return nil }
        let stride = ctx.bytesPerRow
        let px = data.bindMemory(to: UInt8.self, capacity: stride * ctx.height)
        func lum(_ x: Int, _ y: Int) -> Float {
            let xi = min(ctx.width - 1, max(0, x)), yi = min(ctx.height - 1, max(0, y))
            let o = yi * stride + xi * 4
            return (Float(px[o]) * 0.30 + Float(px[o + 1]) * 0.59 + Float(px[o + 2]) * 0.11) / 255
        }
        var out = [UInt8](repeating: 255, count: n * n * 4)
        let step = 2
        let strength: Float = 2.6
        for y in 0..<n {
            for x in 0..<n {
                let sx = x * step, sy = y * step
                let tl = lum(sx - 2, sy - 2), t = lum(sx, sy - 2), tr = lum(sx + 2, sy - 2)
                let l = lum(sx - 2, sy), r = lum(sx + 2, sy)
                let bl = lum(sx - 2, sy + 2), b = lum(sx, sy + 2), br = lum(sx + 2, sy + 2)
                let dx = (tr + 2 * r + br) - (tl + 2 * l + bl)
                let dy = (bl + 2 * b + br) - (tl + 2 * t + tr)
                var nx = -dx * strength, ny = -dy * strength, nz: Float = 1
                let len = (nx * nx + ny * ny + nz * nz).squareRoot()
                nx /= len; ny /= len; nz /= len
                let o = (y * n + x) * 4
                out[o] = UInt8(min(255, max(0, (nx * 0.5 + 0.5) * 255)))
                out[o + 1] = UInt8(min(255, max(0, (-ny * 0.5 + 0.5) * 255)))
                out[o + 2] = UInt8(min(255, max(0, (nz * 0.5 + 0.5) * 255)))
                out[o + 3] = 255
            }
        }
        let space = CGColorSpaceCreateDeviceRGB()
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let provider = CGDataProvider(data: Data(out) as CFData),
              let image = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4, space: space, bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            return nil
        }
        let opts: [MTKTextureLoader.Option: Any] = [.SRGB: false, .generateMipmaps: true, .allocateMipmaps: true]
        return try? loader.newTexture(cgImage: image, options: opts)
    }
}
