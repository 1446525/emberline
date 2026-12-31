// Texture loading: the bundled CC0 photoreal PBR texture sets (Textures/ in the app
// bundle: albedo, normal and packed ORM maps; world surfaces at 1024 px, tintable detail
// maps at 512 px) plus the generated facade tiles (albedo + normal + emissive). Falls
// back to solid colours when a file is missing.
import Foundation
import Metal
import MetalKit
import CoreGraphics
import EmberWorld

struct MaterialDescriptor {
    var albedo: MTLTexture
    var normal: MTLTexture?
    var emissive: MTLTexture?
    var baseColor: SIMD4<Float>
    /// Roughness multiplier when `hasORM` is true, else the constant roughness.
    var roughness: Float
    /// Metalness added to the ORM metalness channel (or the constant when `hasORM` is false).
    var metallic: Float
    var hasAlbedo: Bool
    var hasNormal: Bool
    var emissiveStrength: Float
    var emissiveColor: SIMD4<Float> = SIMD4<Float>(1, 1, 1, 1)
    /// Packed occlusion (r), roughness (g), metalness (b).
    var orm: MTLTexture? = nil
    var hasORM: Bool = false
    /// UV multiplier for tiling textures (1 = the mesh UVs unchanged).
    var tiling: Float = 1
    var normalStrength: Float = 1
    var aoStrength: Float = 1
    /// Parallax height map (facades): 1 = wall plane, 0 = deepest recess.
    var height: MTLTexture? = nil
}

final class TextureLibrary {
    let device: MTLDevice
    private let loader: MTKTextureLoader
    private var imageCache: [String: MTLTexture] = [:]
    private var facadeCache: [FacadeStyle: (albedo: MTLTexture, normal: MTLTexture?, emissive: MTLTexture, height: MTLTexture?)] = [:]
    private var pendingStreams: Set<String> = []
    private let streamQueue = DispatchQueue(label: "ember.texture.stream", qos: .utility)
    let white: MTLTexture
    let black: MTLTexture
    /// 2 x 2 atlas of road decals (oil stain, cracks, manhole cover, tyre marks), RGBA with alpha.
    private(set) lazy var decalAtlas: MTLTexture = makeDecalAtlas() ?? white
    /// Number of textures currently streamed from ASTC (.etex) files.
    private(set) var astcCount = 0

    init?(device: MTLDevice) {
        self.device = device
        self.loader = MTKTextureLoader(device: device)
        guard let white = TextureLibrary.solidTexture(device: device, r: 255, g: 255, b: 255),
              let black = TextureLibrary.solidTexture(device: device, r: 0, g: 0, b: 0) else {
            return nil
        }
        self.white = white
        self.black = black
        // Build all facade tiles up front so the first gameplay frame does not hitch.
        for style in FacadeStyle.allCases {
            _ = facade(style)
        }
    }

    private static func solidTexture(device: MTLDevice, r: UInt8, g: UInt8, b: UInt8) -> MTLTexture? {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        desc.usage = .shaderRead
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        var pixels: [UInt8] = [r, g, b, 255]
        tex.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &pixels, bytesPerRow: 4)
        return tex
    }

    /// Loads Textures/<name>: the ASTC-compressed .etex file when the GPU supports ASTC
    /// (small mips first, large levels streamed in the background), else the .jpg / .png
    /// with generated mipmaps. Albedo is sRGB; normal and ORM are linear data.
    private func imageTexture(_ name: String, srgb: Bool) -> MTLTexture? {
        if let cached = imageCache[name] { return cached }
        if let streamed = astcTexture(name) {
            imageCache[name] = streamed
            return streamed
        }
        let url = Bundle.main.url(forResource: name, withExtension: "jpg", subdirectory: "Textures")
            ?? Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Textures")
        guard let url = url else { return nil }
        let opts: [MTKTextureLoader.Option: Any] = [.SRGB: srgb, .generateMipmaps: true, .allocateMipmaps: true]
        guard let tex = try? loader.newTexture(URL: url, options: opts) else { return nil }
        imageCache[name] = tex
        return tex
    }

    /// Albedo + normal + ORM triple for a bundled world surface ("asphalt", "concrete", ...).
    func surface(_ name: String) -> (albedo: MTLTexture, normal: MTLTexture?, orm: MTLTexture?, hasAlbedo: Bool, hasNormal: Bool, hasORM: Bool) {
        let albedo = imageTexture("\(name)_albedo", srgb: true)
        let normal = imageTexture("\(name)_normal", srgb: false)
        let orm = imageTexture("\(name)_orm", srgb: false)
        return (albedo ?? white, normal, orm, albedo != nil, normal != nil, orm != nil)
    }

    /// Tintable detail set ("paint", "metal", "fabric", ...); the albedo map is grayscale.
    func detail(_ name: String) -> (albedo: MTLTexture, normal: MTLTexture?, orm: MTLTexture?, hasAlbedo: Bool, hasNormal: Bool, hasORM: Bool) {
        surface("detail_\(name)")
    }

    /// Albedo + normal + emissive + parallax height for a facade style. Generated on first use (all at init).
    func facade(_ style: FacadeStyle) -> (albedo: MTLTexture, normal: MTLTexture?, emissive: MTLTexture, height: MTLTexture?) {
        if let pair = facadeCache[style] { return pair }
        if let pair = FacadeTextures.make(style: style, device: device, loader: loader) {
            facadeCache[style] = pair
            return pair
        }
        return (white, nil, black, nil)
    }

    // MARK: - ASTC streaming

    private var supportsASTC: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return device.supportsFamily(.apple2)
        #endif
    }

    /// Parses an .etex file (magic 'ETX1', width, height, levels, block, srgb, then per level
    /// a byte count and the raw ASTC blocks, largest level first). Uploads every level up to
    /// 128 px now and returns a view over them; the large levels upload on a background queue
    /// and the full texture replaces the view in the cache when they are done.
    private func astcTexture(_ name: String) -> MTLTexture? {
        guard supportsASTC,
              let url = Bundle.main.url(forResource: name, withExtension: "etex", subdirectory: "Textures"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count > 24 else { return nil }
        func u32(_ o: Int) -> Int {
            Int(data[o]) | Int(data[o + 1]) << 8 | Int(data[o + 2]) << 16 | Int(data[o + 3]) << 24
        }
        guard data[0] == 0x45, data[1] == 0x54, data[2] == 0x58, data[3] == 0x31 else { return nil }
        let width = u32(4), height = u32(8), levels = u32(12), block = u32(16), srgb = u32(20) != 0
        guard width > 0, height > 0, levels > 0 else { return nil }
        let format: MTLPixelFormat
        switch (block, srgb) {
        case (6, true): format = .astc_6x6_srgb
        case (6, false): format = .astc_6x6_ldr
        case (8, true): format = .astc_8x8_srgb
        case (8, false): format = .astc_8x8_ldr
        case (4, true): format = .astc_4x4_srgb
        default: format = .astc_4x4_ldr
        }
        var ranges: [(offset: Int, count: Int)] = []
        var o = 24
        for _ in 0..<levels {
            guard o + 4 <= data.count else { return nil }
            let n = u32(o)
            o += 4
            guard o + n <= data.count else { return nil }
            ranges.append((o, n))
            o += n
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: true)
        desc.mipmapLevelCount = levels
        desc.usage = .shaderRead
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        tex.label = name
        func upload(_ level: Int) {
            let w = max(1, width >> level), h = max(1, height >> level)
            let bytesPerRow = ((w + block - 1) / block) * 16
            let r = ranges[level]
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: level, slice: 0,
                            withBytes: base + r.offset, bytesPerRow: bytesPerRow, bytesPerImage: r.count)
            }
        }
        // First level that is at most 128 px: everything from there down uploads now.
        var firstSmall = 0
        while firstSmall < levels - 1 && max(width >> firstSmall, height >> firstSmall) > 128 { firstSmall += 1 }
        for level in firstSmall..<levels { upload(level) }
        astcCount += 1
        if firstSmall == 0 { return tex }
        guard let view = tex.makeTextureView(pixelFormat: format, textureType: .type2D,
                                             levels: firstSmall..<levels, slices: 0..<1) else {
            for level in 0..<firstSmall { upload(level) }
            return tex
        }
        pendingStreams.insert(name)
        streamQueue.async { [weak self] in
            for level in stride(from: firstSmall - 1, through: 0, by: -1) { upload(level) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.imageCache[name] = tex
                self.pendingStreams.remove(name)
            }
        }
        return view
    }

    /// True while large texture levels are still streaming in.
    var isStreaming: Bool { !pendingStreams.isEmpty }

    // MARK: - Decals

    private func makeDecalAtlas() -> MTLTexture? {
        let n = 512, half = CGFloat(256)
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: n, height: n))
        var seed: UInt32 = 0x5EED
        func rnd() -> CGFloat { seed = seed &* 1664525 &+ 1013904223; return CGFloat(seed >> 8) / CGFloat(1 << 24) }
        // Tile 0 (top-left): oil stain, dark soft blobs.
        for _ in 0..<26 {
            let r = 18 + rnd() * 70
            let x = 128 + (rnd() - 0.5) * 110, y = 128 + (rnd() - 0.5) * 110
            ctx.setFillColor(red: 0.03, green: 0.03, blue: 0.035, alpha: 0.10 + rnd() * 0.12)
            ctx.fillEllipse(in: CGRect(x: x - r, y: y - r * 0.8, width: r * 2, height: r * 1.6))
        }
        // Tile 1 (top-right): asphalt cracks, branching dark lines.
        ctx.setLineCap(.round)
        for _ in 0..<7 {
            var x = half + 30 + rnd() * 200, y = 20 + rnd() * 30
            ctx.setStrokeColor(red: 0.02, green: 0.02, blue: 0.02, alpha: 0.85)
            ctx.setLineWidth(1.5 + rnd() * 2.5)
            ctx.move(to: CGPoint(x: x, y: y))
            for _ in 0..<12 {
                x += (rnd() - 0.5) * 40; y += 12 + rnd() * 14
                x = min(max(x, half + 6), CGFloat(n) - 6); y = min(y, half - 6)
                ctx.addLine(to: CGPoint(x: x, y: y))
            }
            ctx.strokePath()
        }
        // Tile 2 (bottom-left): manhole cover, iron disc with a grid pattern.
        let mc = CGPoint(x: 128, y: half + 128)
        ctx.setFillColor(red: 0.09, green: 0.085, blue: 0.08, alpha: 1)
        ctx.fillEllipse(in: CGRect(x: mc.x - 112, y: mc.y - 112, width: 224, height: 224))
        ctx.setStrokeColor(red: 0.20, green: 0.19, blue: 0.17, alpha: 1)
        ctx.setLineWidth(6)
        ctx.strokeEllipse(in: CGRect(x: mc.x - 104, y: mc.y - 104, width: 208, height: 208))
        ctx.setLineWidth(4)
        var g: CGFloat = -90
        while g <= 90 {
            let hw = (max(0, 92 * 92 - g * g)).squareRoot()
            ctx.move(to: CGPoint(x: mc.x - hw, y: mc.y + g)); ctx.addLine(to: CGPoint(x: mc.x + hw, y: mc.y + g))
            ctx.move(to: CGPoint(x: mc.x + g, y: mc.y - hw)); ctx.addLine(to: CGPoint(x: mc.x + g, y: mc.y + hw))
            g += 18
        }
        ctx.strokePath()
        // Tile 3 (bottom-right): tyre skid marks, two long dark bands.
        for lane in [CGFloat(0.32), CGFloat(0.68)] {
            let x = half + lane * half
            for k in 0..<40 {
                let y = half + 10 + CGFloat(k) * 6
                ctx.setFillColor(red: 0.02, green: 0.02, blue: 0.02, alpha: 0.10 + rnd() * 0.25)
                ctx.fill(CGRect(x: x - 16 + (rnd() - 0.5) * 4, y: y, width: 32, height: 7))
            }
        }
        guard let image = ctx.makeImage() else { return nil }
        return try? loader.newTexture(cgImage: image, options: [.SRGB: true, .generateMipmaps: true, .allocateMipmaps: true])
    }
}
