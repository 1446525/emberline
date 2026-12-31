// The static city packed into one vertex buffer and one index buffer, split into draw records
// (material x chunk x LOD) with bounds for culling. Records are sorted so each material is one
// contiguous range (decals last): the renderer binds a material once and either draws its
// visible records (CPU culling) or executes the matching range of a GPU-built indirect command
// buffer. The same buffers feed the ray-tracing acceleration structure.
import Foundation
import Metal
import EmberCore

final class StaticWorld {
    struct Record {
        var material: SceneMaterial
        var lod: Int
        var firstIndex: Int
        var baseVertex: Int
        var indexCount: Int
        var bounds: AABB
        var castsShadow: Bool
    }

    struct MaterialRun {
        var material: SceneMaterial
        var range: Range<Int>
        var isDecal: Bool
    }

    /// Matches RTRecord in RayTracing.metal.
    struct RTRecord {
        var albedo: SIMD4<Float>
        var emissive: SIMD4<Float>
        var draw: SIMD4<UInt32>
    }

    let vertexBuffer: MTLBuffer
    let indexBuffer: MTLBuffer
    let records: [Record]
    let runs: [MaterialRun]
    let lights: [LocalLight]
    let recordBuffer: MTLBuffer
    let vertexCount: Int
    let indexCount: Int

    /// Distance (m) at which chunk detail switches from LOD 0 to LOD 1.
    static let lodDistance: Float = 180

    init?(geometry: WorldGeometry, device: MTLDevice) {
        func key(_ m: SceneMaterial) -> String { "\(m)" }
        let sorted = geometry.batches.filter { !$0.mesh.isEmpty }.sorted { a, b in
            if a.material.isDecal != b.material.isDecal { return !a.material.isDecal }
            let ka = key(a.material), kb = key(b.material)
            if ka != kb { return ka < kb }
            return a.lod < b.lod
        }
        var vertices: [GeoVertex] = []
        var indices: [UInt32] = []
        vertices.reserveCapacity(sorted.reduce(0) { $0 + $1.mesh.vertices.count })
        indices.reserveCapacity(sorted.reduce(0) { $0 + $1.mesh.indices.count })
        var recs: [Record] = []
        for b in sorted {
            let first = indices.count
            let base = vertices.count
            vertices.append(contentsOf: b.mesh.vertices)
            // Indices are rebased into the shared buffer, so every draw uses base vertex 0
            // (base-vertex draws are not reliable on every Metal target, e.g. the Simulator).
            let b32 = UInt32(base)
            indices.append(contentsOf: b.mesh.indices.map { UInt32($0) + b32 })
            let casts: Bool
            switch b.material {
            case .decal, .water, .fountainWater, .lampGlow, .markingWhite, .markingYellow, .crosswalk: casts = false
            default: casts = true
            }
            recs.append(Record(material: b.material, lod: b.lod, firstIndex: first, baseVertex: 0,
                               indexCount: b.mesh.indices.count, bounds: b.bounds, castsShadow: casts))
        }
        guard !indices.isEmpty else { return nil }
        let vb: MTLBuffer? = vertices.withUnsafeBytes { raw in raw.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: raw.count, options: .storageModeShared) } }
        let ib: MTLBuffer? = indices.withUnsafeBytes { raw in raw.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: raw.count, options: .storageModeShared) } }
        guard let vbuf = vb, let ibuf = ib else { return nil }
        vbuf.label = "StaticWorldVertices"
        ibuf.label = "StaticWorldIndices"
        vertexBuffer = vbuf
        indexBuffer = ibuf
        vertexCount = vertices.count
        indexCount = indices.count
        records = recs
        lights = geometry.lights

        var rs: [MaterialRun] = []
        var start = 0
        for i in 1...recs.count {
            if i == recs.count || key(recs[i].material) != key(recs[start].material) {
                rs.append(MaterialRun(material: recs[start].material, range: start..<i, isDecal: recs[start].material.isDecal))
                start = i
            }
        }
        runs = rs

        var gpu: [CullRecord] = recs.map { r in
            CullRecord(boundsMin: SIMD4<Float>(r.bounds.lo.x, r.bounds.lo.y, r.bounds.lo.z, Float(r.lod)),
                       boundsMax: SIMD4<Float>(r.bounds.hi.x, r.bounds.hi.y, r.bounds.hi.z, r.castsShadow ? 0 : 5),
                       draw: SIMD4<UInt32>(UInt32(r.indexCount), UInt32(r.firstIndex), UInt32(r.baseVertex), 0))
        }
        guard let rb = device.makeBuffer(bytes: &gpu, length: MemoryLayout<CullRecord>.stride * max(gpu.count, 1), options: .storageModeShared) else { return nil }
        rb.label = "CullRecords"
        recordBuffer = rb
    }

    /// CPU culling: indices of the visible records of `run` for a view.
    func visible(run: MaterialRun, frustum: Frustum, camera: Vec3, shadowPass: Bool, lodDistance: Float = StaticWorld.lodDistance) -> [Int] {
        var out: [Int] = []
        for i in run.range {
            let r = records[i]
            if shadowPass && !r.castsShadow { continue }
            if r.lod >= 0 && LODSelect.level(camera: camera, box: r.bounds, switchDistance: lodDistance) != r.lod { continue }
            if !frustum.intersects(r.bounds) { continue }
            out.append(i)
        }
        return out
    }

    /// Draws the given records of the bound material (vertex buffer 0 must be this world's buffer).
    func draw(_ enc: MTLRenderCommandEncoder, records idx: [Int]) {
        for i in idx {
            let r = records[i]
            enc.drawIndexedPrimitives(type: .triangle, indexCount: r.indexCount, indexType: .uint32, indexBuffer: indexBuffer,
                                      indexBufferOffset: r.firstIndex * 4)
        }
    }

    // MARK: - Ray tracing

    /// Builds the primitive acceleration structure (near LOD and global records, no decals) and
    /// the per-geometry material table. Returns nil when ray tracing is unsupported.
    func makeAccelerationStructure(device: MTLDevice, queue: MTLCommandQueue, textures: TextureLibrary) -> (accel: MTLAccelerationStructure, table: MTLBuffer)? {
        #if targetEnvironment(simulator)
        return nil
        #else
        guard device.supportsRaytracing else { return nil }
        var geometries: [MTLAccelerationStructureTriangleGeometryDescriptor] = []
        var table: [RTRecord] = []
        for r in records where r.lod != 1 && !r.material.isDecal && r.indexCount >= 3 {
            let g = MTLAccelerationStructureTriangleGeometryDescriptor()
            g.vertexBuffer = vertexBuffer
            g.vertexBufferOffset = r.baseVertex * MemoryLayout<GeoVertex>.stride
            g.vertexStride = MemoryLayout<GeoVertex>.stride
            g.indexBuffer = indexBuffer
            g.indexBufferOffset = r.firstIndex * 4
            g.indexType = .uint32
            g.triangleCount = r.indexCount / 3
            g.opaque = true
            geometries.append(g)
            let tc = r.material.traceColor
            let d = r.material.descriptor(in: textures)
            table.append(RTRecord(albedo: SIMD4<Float>(tc.albedo.x, tc.albedo.y, tc.albedo.z, d.roughness),
                                  emissive: SIMD4<Float>(tc.emissive.x, tc.emissive.y, tc.emissive.z, r.material.shading.material2.y),
                                  draw: SIMD4<UInt32>(UInt32(r.firstIndex), UInt32(r.baseVertex), UInt32(r.indexCount), 0)))
        }
        guard !geometries.isEmpty else { return nil }
        let desc = MTLPrimitiveAccelerationStructureDescriptor()
        desc.geometryDescriptors = geometries
        let sizes = device.accelerationStructureSizes(descriptor: desc)
        guard let accel = device.makeAccelerationStructure(size: sizes.accelerationStructureSize),
              let scratch = device.makeBuffer(length: max(sizes.buildScratchBufferSize, 16), options: .storageModePrivate),
              let cb = queue.makeCommandBuffer(),
              let enc = cb.makeAccelerationStructureCommandEncoder(),
              let tbuf = device.makeBuffer(bytes: &table, length: MemoryLayout<RTRecord>.stride * table.count, options: .storageModeShared) else { return nil }
        accel.label = "CityAccel"
        tbuf.label = "RTRecords"
        enc.build(accelerationStructure: accel, descriptor: desc, scratchBuffer: scratch, scratchBufferOffset: 0)
        enc.endEncoding()
        cb.commit()
        return (accel, tbuf)
        #endif
    }
}
