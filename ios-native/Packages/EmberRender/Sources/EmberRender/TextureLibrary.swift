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
}

final class TextureLibrary {
    let device: MTLDevice
    private let loader: MTKTextureLoader
    private var imageCache: [String: MTLTexture] = [:]
    private var facadeCache: [FacadeStyle: (albedo: MTLTexture, normal: MTLTexture?, emissive: MTLTexture)] = [:]
    let white: MTLTexture
    let black: MTLTexture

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

    /// Loads Textures/<name>.jpg (or .png) with mipmaps. Albedo is sRGB; normal and ORM are linear data.
    private func imageTexture(_ name: String, srgb: Bool) -> MTLTexture? {
        if let cached = imageCache[name] { return cached }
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

    /// Albedo + normal + emissive triple for a facade style. Generated on first use (all at init).
    func facade(_ style: FacadeStyle) -> (albedo: MTLTexture, normal: MTLTexture?, emissive: MTLTexture) {
        if let pair = facadeCache[style] { return pair }
        if let pair = FacadeTextures.make(style: style, device: device, loader: loader) {
            facadeCache[style] = pair
            return pair
        }
        return (white, nil, black)
    }
}
