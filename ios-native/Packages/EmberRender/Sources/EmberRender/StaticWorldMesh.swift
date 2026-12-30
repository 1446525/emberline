// Turns a CityModel into a small set of merged GPU meshes (one per material),
// plus per-material draw settings. Also builds the blocky player model.
import Foundation
import Metal
import EmberCore
import EmberWorld

enum StaticMaterial: Hashable {
    case ground, asphalt, sidewalk, plaza, lawn, lotAsphalt, water, roofFlat, roofTile, roofMetal, concrete, wood
    case containerBlue, containerRed, containerOrange, containerTeal, containerGreen
    case facade(FacadeStyle)
    case playerJacket, playerPants, playerSkin
}

extension StaticMaterial {
    func descriptor(in textures: TextureLibrary) -> MaterialDescriptor {
        func surface(_ name: String, tint: SIMD4<Float> = SIMD4<Float>(1, 1, 1, 1), roughness: Float) -> MaterialDescriptor {
            let s = textures.surface(name)
            return MaterialDescriptor(albedo: s.albedo, normal: s.normal, emissive: nil, baseColor: tint, roughness: roughness, metallic: 0, hasAlbedo: s.hasAlbedo, hasNormal: s.hasNormal, emissiveStrength: 0)
        }
        func solid(_ r: Float, _ g: Float, _ b: Float, roughness: Float) -> MaterialDescriptor {
            MaterialDescriptor(albedo: textures.white, normal: nil, emissive: nil, baseColor: SIMD4<Float>(r, g, b, 1), roughness: roughness, metallic: 0, hasAlbedo: false, hasNormal: false, emissiveStrength: 0)
        }
        switch self {
        case .ground:
            return surface("ground", roughness: 0.95)
        case .asphalt:
            return surface("asphalt", roughness: 0.50)
        case .sidewalk:
            return surface("sidewalk", roughness: 0.86)
        case .plaza:
            return surface("concrete", roughness: 0.82)
        case .lawn:
            return solid(0.20, 0.34, 0.16, roughness: 0.95)
        case .lotAsphalt:
            return surface("asphalt", tint: SIMD4<Float>(0.86, 0.86, 0.88, 1), roughness: 0.62)
        case .water:
            return solid(0.05, 0.14, 0.20, roughness: 0.08)
        case .roofFlat:
            return solid(0.17, 0.18, 0.20, roughness: 0.9)
        case .roofTile:
            return surface("rooftile", roughness: 0.85)
        case .roofMetal:
            return surface("roofmetal", roughness: 0.5)
        case .concrete:
            return surface("concrete", roughness: 0.86)
        case .wood:
            return surface("wood", roughness: 0.82)
        case .containerBlue:
            return solid(0.10, 0.28, 0.50, roughness: 0.55)
        case .containerRed:
            return solid(0.56, 0.13, 0.11, roughness: 0.55)
        case .containerOrange:
            return solid(0.80, 0.39, 0.10, roughness: 0.55)
        case .containerTeal:
            return solid(0.08, 0.43, 0.45, roughness: 0.55)
        case .containerGreen:
            return solid(0.16, 0.40, 0.20, roughness: 0.55)
        case .playerJacket:
            return solid(0.84, 0.34, 0.10, roughness: 0.7)
        case .playerPants:
            return solid(0.10, 0.11, 0.14, roughness: 0.8)
        case .playerSkin:
            return solid(0.72, 0.52, 0.40, roughness: 0.75)
        case .facade(let style):
            let pair = textures.facade(style)
            let glass = style == .glassDark || style == .glassBlue
            return MaterialDescriptor(
                albedo: pair.albedo, normal: nil, emissive: pair.emissive,
                baseColor: SIMD4<Float>(1, 1, 1, 1), roughness: glass ? 0.3 : 0.72, metallic: 0,
                hasAlbedo: true, hasNormal: false, emissiveStrength: 1.35
            )
        }
    }
}

enum WorldMeshBuilder {
    private static let containerMaterials: [StaticMaterial] = [.containerBlue, .containerRed, .containerOrange, .containerTeal, .containerGreen]

    static func build(city: CityModel, device: MTLDevice) -> [(material: StaticMaterial, mesh: StaticMesh)] {
        var buckets: [StaticMaterial: MeshBuilder] = [:]

        // Ground across the whole 8 km map and the bay water over the harbor basin.
        buckets[.ground, default: MeshBuilder()].addHorizontalQuad(
            minX: -WorldConfig.half, maxX: WorldConfig.half, minZ: -WorldConfig.half, maxZ: WorldConfig.half,
            y: -0.05, uvScale: 1.0 / 24.0
        )
        buckets[.water, default: MeshBuilder()].addHorizontalQuad(
            minX: HarborConfig.minX, maxX: HarborConfig.maxX, minZ: HarborConfig.minZ, maxZ: HarborConfig.maxZ,
            y: 0.04, uvScale: 1.0 / 40.0
        )

        for road in city.roads {
            buckets[.asphalt, default: MeshBuilder()].addHorizontalQuad(
                minX: road.minX, maxX: road.maxX, minZ: road.minZ, maxZ: road.maxZ, y: 0.0, uvScale: 1.0 / 12.0
            )
        }

        for block in city.blocks {
            let b = block.bounds
            buckets[.sidewalk, default: MeshBuilder()].addHorizontalQuad(
                minX: b.minX, maxX: b.maxX, minZ: b.minZ, maxZ: b.maxZ, y: 0.06, uvScale: 1.0 / 6.0
            )
            let inset = block.lotInset
            let minX = b.lotMinX + inset, maxX = b.lotMaxX - inset
            let minZ = b.lotMinZ + inset, maxZ = b.lotMaxZ - inset
            guard maxX - minX > 2, maxZ - minZ > 2 else { continue }
            let lotMat: StaticMaterial
            let lotUV: Float
            switch block.lotKind {
            case .plaza: lotMat = .plaza; lotUV = 1.0 / 8.0
            case .lawn: lotMat = .lawn; lotUV = 1.0
            case .lotAsphalt: lotMat = .lotAsphalt; lotUV = 1.0 / 12.0
            case .concrete: lotMat = .concrete; lotUV = 1.0 / 8.0
            case .none: continue
            }
            buckets[lotMat, default: MeshBuilder()].addHorizontalQuad(
                minX: minX, maxX: maxX, minZ: minZ, maxZ: maxZ, y: 0.085, uvScale: lotUV
            )
        }

        for bld in city.buildings {
            let key = StaticMaterial.facade(bld.style)
            var walls = buckets[key] ?? MeshBuilder()
            addBuildingWalls(&walls, x: bld.x, z: bld.z, w: bld.w, d: bld.d, baseY: 0.1, height: bld.height)
            if bld.podium {
                addBuildingWalls(&walls, x: bld.x, z: bld.z, w: bld.w + 8, d: bld.d + 8, baseY: 0.1, height: 8)
            }
            buckets[key] = walls

            let roofMat: StaticMaterial
            switch bld.roof {
            case .flat: roofMat = .roofFlat
            case .tile: roofMat = .roofTile
            case .metal: roofMat = .roofMetal
            }
            buckets[roofMat, default: MeshBuilder()].addHorizontalQuad(
                minX: bld.x - bld.w * 0.5, maxX: bld.x + bld.w * 0.5,
                minZ: bld.z - bld.d * 0.5, maxZ: bld.z + bld.d * 0.5,
                y: 0.1 + bld.height + 0.05, uvScale: 1.0 / 10.0
            )
            if bld.podium {
                let pw = bld.w + 8, pd = bld.d + 8
                buckets[roofMat, default: MeshBuilder()].addHorizontalQuad(
                    minX: bld.x - pw * 0.5, maxX: bld.x + pw * 0.5,
                    minZ: bld.z - pd * 0.5, maxZ: bld.z + pd * 0.5,
                    y: 0.1 + 8 + 0.04, uvScale: 1.0 / 10.0
                )
            }
        }

        for c in city.containers {
            let count = containerMaterials.count
            let index = ((c.colorIndex % count) + count) % count
            buckets[containerMaterials[index], default: MeshBuilder()].addBox(
                centerX: c.x, centerZ: c.z, width: c.w, depth: c.d, y0: c.y0 + 0.1, height: c.height
            )
        }

        var result: [(material: StaticMaterial, mesh: StaticMesh)] = []
        for (material, builder) in buckets {
            if let mesh = MeshFactory.makeMesh(builder, device: device) {
                result.append((material, mesh))
            }
        }
        return result
    }

    private static func addBuildingWalls(_ mb: inout MeshBuilder, x: Float, z: Float, w: Float, d: Float, baseY: Float, height: Float) {
        let tileU: Float = 16.0   // one facade tile spans 16 m of wall
        let tileV: Float = 14.0   // and 4 floors x 3.5 m = 14 m of height
        let vMax = height / tileV
        mb.addWall(center: Vec3(x, 0, z - d * 0.5), right: Vec3(-1, 0, 0), normal: Vec3(0, 0, -1), width: w, height: height, uMax: w / tileU, vMax: vMax, baseY: baseY)
        mb.addWall(center: Vec3(x, 0, z + d * 0.5), right: Vec3(1, 0, 0), normal: Vec3(0, 0, 1), width: w, height: height, uMax: w / tileU, vMax: vMax, baseY: baseY)
        mb.addWall(center: Vec3(x + w * 0.5, 0, z), right: Vec3(0, 0, -1), normal: Vec3(1, 0, 0), width: d, height: height, uMax: d / tileU, vMax: vMax, baseY: baseY)
        mb.addWall(center: Vec3(x - w * 0.5, 0, z), right: Vec3(0, 0, 1), normal: Vec3(-1, 0, 0), width: d, height: height, uMax: d / tileU, vMax: vMax, baseY: baseY)
    }
}

enum PlayerMeshBuilder {
    static func build(device: MTLDevice) -> [(material: StaticMaterial, mesh: StaticMesh)] {
        var jacket = MeshBuilder()
        var pants = MeshBuilder()
        var skin = MeshBuilder()

        // Legs.
        pants.addBox(centerX: -0.13, centerZ: 0, width: 0.17, depth: 0.2, y0: 0, height: 0.92)
        pants.addBox(centerX: 0.13, centerZ: 0, width: 0.17, depth: 0.2, y0: 0, height: 0.92)
        // Torso and arms.
        jacket.addBox(centerX: 0, centerZ: 0, width: 0.52, depth: 0.3, y0: 0.9, height: 0.6)
        jacket.addBox(centerX: -0.35, centerZ: 0, width: 0.15, depth: 0.18, y0: 0.92, height: 0.56)
        jacket.addBox(centerX: 0.35, centerZ: 0, width: 0.15, depth: 0.18, y0: 0.92, height: 0.56)
        // Head and hair.
        skin.addBox(centerX: 0, centerZ: 0.01, width: 0.26, depth: 0.26, y0: 1.5, height: 0.27)
        pants.addBox(centerX: 0, centerZ: -0.02, width: 0.28, depth: 0.28, y0: 1.72, height: 0.1)

        var result: [(material: StaticMaterial, mesh: StaticMesh)] = []
        if let mesh = MeshFactory.makeMesh(jacket, device: device) { result.append((.playerJacket, mesh)) }
        if let mesh = MeshFactory.makeMesh(pants, device: device) { result.append((.playerPants, mesh)) }
        if let mesh = MeshFactory.makeMesh(skin, device: device) { result.append((.playerSkin, mesh)) }
        return result
    }
}
