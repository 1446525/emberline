// Clustered local lights, view frusta, cascaded shadow fitting and LOD mesh simplification.
// Pure Swift so the CPU side of the renderer is unit tested on Linux.
import Foundation

// MARK: - Local lights

/// GPU layout (48 bytes): position + radius, colour + intensity, spot direction + cos(cone).
/// `spotCos <= -1` means an omni light.
public struct LocalLight: Equatable {
    public var position: Vec3
    public var radius: Float
    public var color: Vec3
    public var intensity: Float
    public var direction: Vec3
    public var spotCos: Float

    public init(position: Vec3, radius: Float, color: Vec3, intensity: Float, direction: Vec3 = Vec3(0, -1, 0), spotCos: Float = -2) {
        self.position = position; self.radius = radius; self.color = color; self.intensity = intensity
        self.direction = direction; self.spotCos = spotCos
    }

    public var gpu: (Vec4, Vec4, Vec4) {
        (Vec4(position.x, position.y, position.z, radius),
         Vec4(color.x, color.y, color.z, intensity),
         Vec4(direction.x, direction.y, direction.z, spotCos))
    }
}

/// A 2D world-space light grid over XZ, centred on the camera. Each cell stores up to
/// `maxPerCell` light indices; the shader looks up the cell of the shaded point.
public struct LightGrid {
    public let cellsPerSide: Int
    public let cellSize: Float
    public let maxPerCell: Int
    public private(set) var originX: Float = 0
    public private(set) var originZ: Float = 0
    /// Per cell: count followed by `maxPerCell` indices, as UInt32 (size cells^2 * (1 + maxPerCell)).
    public private(set) var cells: [UInt32]
    public private(set) var lights: [LocalLight] = []

    public init(cellsPerSide: Int = 32, cellSize: Float = 12, maxPerCell: Int = 15) {
        self.cellsPerSide = cellsPerSide
        self.cellSize = cellSize
        self.maxPerCell = maxPerCell
        cells = [UInt32](repeating: 0, count: cellsPerSide * cellsPerSide * (1 + maxPerCell))
    }

    public var stride: Int { 1 + maxPerCell }
    public var extent: Float { Float(cellsPerSide) * cellSize }

    /// Rebuilds the grid. Lights are ordered by priority (nearest the camera first) and only
    /// lights whose sphere touches the grid are kept, up to `maxLights`.
    public mutating func build(lights input: [LocalLight], center: Vec3, maxLights: Int) {
        let half = extent * 0.5
        // Snap the origin to whole cells so lights do not shimmer as the camera moves.
        originX = (floorf((center.x - half) / cellSize)) * cellSize
        originZ = (floorf((center.z - half) / cellSize)) * cellSize
        for i in cells.indices { cells[i] = 0 }
        let minX = originX, minZ = originZ, maxX = originX + extent, maxZ = originZ + extent
        var kept: [LocalLight] = []
        kept.reserveCapacity(min(maxLights, input.count))
        let sorted = input.enumerated().map { ($0.element, distSq2D($0.element.position, center)) }
            .sorted { $0.1 < $1.1 }
        for (l, _) in sorted {
            if kept.count >= maxLights { break }
            if l.position.x + l.radius < minX || l.position.x - l.radius > maxX { continue }
            if l.position.z + l.radius < minZ || l.position.z - l.radius > maxZ { continue }
            if l.intensity <= 0 || l.radius <= 0 { continue }
            let index = UInt32(kept.count)
            kept.append(l)
            let x0 = max(0, Int(floorf((l.position.x - l.radius - minX) / cellSize)))
            let x1 = min(cellsPerSide - 1, Int(floorf((l.position.x + l.radius - minX) / cellSize)))
            let z0 = max(0, Int(floorf((l.position.z - l.radius - minZ) / cellSize)))
            let z1 = min(cellsPerSide - 1, Int(floorf((l.position.z + l.radius - minZ) / cellSize)))
            if x0 > x1 || z0 > z1 { continue }
            for cz in z0...z1 {
                for cx in x0...x1 {
                    // Sphere vs cell rectangle.
                    let rx0 = minX + Float(cx) * cellSize, rz0 = minZ + Float(cz) * cellSize
                    let px = Swift.max(rx0, Swift.min(l.position.x, rx0 + cellSize))
                    let pz = Swift.max(rz0, Swift.min(l.position.z, rz0 + cellSize))
                    let dx = px - l.position.x, dz = pz - l.position.z
                    if dx * dx + dz * dz > l.radius * l.radius { continue }
                    let base = (cz * cellsPerSide + cx) * stride
                    let n = Int(cells[base])
                    if n < maxPerCell {
                        cells[base + 1 + n] = index
                        cells[base] = UInt32(n + 1)
                    }
                }
            }
        }
        lights = kept
    }

    /// Light indices affecting a world point (CPU mirror of the shader lookup).
    public func lightsAt(x: Float, z: Float) -> [UInt32] {
        let cx = Int(floorf((x - originX) / cellSize)), cz = Int(floorf((z - originZ) / cellSize))
        guard cx >= 0, cz >= 0, cx < cellsPerSide, cz < cellsPerSide else { return [] }
        let base = (cz * cellsPerSide + cx) * stride
        let n = Int(cells[base])
        return Array(cells[(base + 1)..<(base + 1 + n)])
    }

    private func distSq2D(_ a: Vec3, _ b: Vec3) -> Float {
        let dx = a.x - b.x, dz = a.z - b.z
        return dx * dx + dz * dz
    }
}

// MARK: - Frustum

/// Six planes (xyz normal pointing inwards, w distance) extracted from a view-projection
/// matrix with a [0, 1] depth range.
public struct Frustum: Equatable {
    public var planes: [Vec4]

    public init(viewProjection m: Mat4) {
        // Rows of the matrix (Mat4 stores columns).
        let r0 = Vec4(m.c0.x, m.c1.x, m.c2.x, m.c3.x)
        let r1 = Vec4(m.c0.y, m.c1.y, m.c2.y, m.c3.y)
        let r2 = Vec4(m.c0.z, m.c1.z, m.c2.z, m.c3.z)
        let r3 = Vec4(m.c0.w, m.c1.w, m.c2.w, m.c3.w)
        var p = [r3 + r0, r3 - r0, r3 + r1, r3 - r1, r2, r3 - r2]
        for i in p.indices {
            let n = Vec3(p[i].x, p[i].y, p[i].z)
            let len = Swift.max(1e-6, length(n))
            p[i] = p[i] / len
        }
        planes = p
    }

    /// Conservative AABB test.
    public func intersects(_ box: AABB) -> Bool {
        for p in planes {
            let v = Vec3(p.x >= 0 ? box.hi.x : box.lo.x, p.y >= 0 ? box.hi.y : box.lo.y, p.z >= 0 ? box.hi.z : box.lo.z)
            if p.x * v.x + p.y * v.y + p.z * v.z + p.w < 0 { return false }
        }
        return true
    }

    public func intersects(center: Vec3, radius: Float) -> Bool {
        for p in planes where p.x * center.x + p.y * center.y + p.z * center.z + p.w < -radius {
            return false
        }
        return true
    }
}

/// Distance-based LOD selection shared by the GPU cull kernel and CPU fallback.
public enum LODSelect {
    /// Distance from a point to an AABB (0 inside).
    public static func distance(_ p: Vec3, _ box: AABB) -> Float {
        let dx = Swift.max(Swift.max(box.lo.x - p.x, 0), p.x - box.hi.x)
        let dy = Swift.max(Swift.max(box.lo.y - p.y, 0), p.y - box.hi.y)
        let dz = Swift.max(Swift.max(box.lo.z - p.z, 0), p.z - box.hi.z)
        return (dx * dx + dy * dy + dz * dz).squareRoot()
    }

    /// LOD 0 inside `switchDistance`, LOD 1 beyond.
    public static func level(camera: Vec3, box: AABB, switchDistance: Float) -> Int {
        distance(camera, box) < switchDistance ? 0 : 1
    }
}

// MARK: - Cascaded shadow maps

public struct ShadowCascade: Equatable {
    public var viewProjection: Mat4
    public var splitFar: Float
    public var halfExtent: Float
    public var texelWorld: Float
}

public enum ShadowCascades {
    /// Practical split scheme (log/uniform blend).
    public static func splits(near: Float, far: Float, count: Int, lambda: Float = 0.82) -> [Float] {
        (1...count).map { i in
            let f = Float(i) / Float(count)
            let log = near * powf(far / near, f)
            let uni = near + (far - near) * f
            return lerp(uni, log, lambda)
        }
    }

    /// Fits stable (bounding-sphere, texel-snapped) orthographic cascades around the camera frustum.
    public static func fit(eye: Vec3, forward: Vec3, right: Vec3, up: Vec3, tanHalfX: Float, tanHalfY: Float,
                           lightDirection: Vec3, near: Float, splits: [Float], resolution: Int) -> [ShadowCascade] {
        var out: [ShadowCascade] = []
        var prev = near
        let l = normalize(lightDirection)
        let lUp: Vec3 = abs(l.y) > 0.95 ? Vec3(0, 0, 1) : Vec3(0, 1, 0)
        for far in splits {
            // Bounding sphere of the frustum slice.
            let mid = (prev + far) * 0.5
            let center = eye + forward * mid
            let cornerFar = forward * far + right * (far * tanHalfX) + up * (far * tanHalfY)
            let cornerNear = forward * prev + right * (prev * tanHalfX) + up * (prev * tanHalfY)
            var radius = Swift.max(length(eye + cornerFar - center), length(eye + cornerNear - center))
            radius = ceilf(radius * 4) / 4
            let texel = (radius * 2) / Float(resolution)
            // Snap the centre in light space to whole texels.
            let view0 = Mat4.lookAt(eye: Vec3(0, 0, 0), target: -l, up: lUp)
            var ls = view0.transformPoint(center)
            ls.x = floorf(ls.x / texel) * texel
            ls.y = floorf(ls.y / texel) * texel
            let snapped = view0.inverse().transformPoint(ls)
            let depthRange = Swift.max(radius * 2, 260)
            let lightEye = snapped + l * (depthRange * 0.5 + 40)
            let view = Mat4.lookAt(eye: lightEye, target: snapped, up: lUp)
            let proj = Mat4.orthographic(halfExtent: radius, near: 1, far: depthRange + 80)
            out.append(ShadowCascade(viewProjection: proj * view, splitFar: far, halfExtent: radius, texelWorld: texel))
            prev = far
        }
        return out
    }
}

// MARK: - Mesh simplification (vertex clustering)

public enum MeshSimplifier {
    /// Collapses vertices into a uniform grid with `cellSize` metres per cell, averaging
    /// positions, normals and uvs per cell and dropping degenerate triangles. Vertices whose
    /// normals disagree strongly keep separate clusters so hard edges survive.
    public static func simplify(_ mesh: MeshData, cellSize: Float) -> MeshData {
        guard !mesh.indices.isEmpty, cellSize > 0 else { return mesh }
        struct Key: Hashable { let x: Int32, y: Int32, z: Int32, n: UInt8 }
        func normalBucket(_ n: Vec3) -> UInt8 {
            // Six axis buckets.
            let ax = abs(n.x), ay = abs(n.y), az = abs(n.z)
            if ax >= ay && ax >= az { return n.x >= 0 ? 0 : 1 }
            if ay >= az { return n.y >= 0 ? 2 : 3 }
            return n.z >= 0 ? 4 : 5
        }
        var map: [Key: Int] = [:]
        var sumP: [Vec3] = [], sumN: [Vec3] = [], sumUV: [Vec2] = [], sumT: [Vec4] = [], count: [Float] = []
        var remap = [Int](repeating: 0, count: mesh.vertices.count)
        for (i, v) in mesh.vertices.enumerated() {
            let k = Key(x: Int32(floorf(v.position.x / cellSize)), y: Int32(floorf(v.position.y / cellSize)),
                        z: Int32(floorf(v.position.z / cellSize)), n: normalBucket(v.normal))
            if let idx = map[k] {
                sumP[idx] += v.position; sumN[idx] += v.normal; sumUV[idx] += v.uv; sumT[idx] += v.tangent; count[idx] += 1
                remap[i] = idx
            } else {
                let idx = sumP.count
                map[k] = idx
                sumP.append(v.position); sumN.append(v.normal); sumUV.append(v.uv); sumT.append(v.tangent); count.append(1)
                remap[i] = idx
            }
        }
        var verts: [GeoVertex] = []
        verts.reserveCapacity(sumP.count)
        for i in sumP.indices {
            let c = count[i]
            var n = sumN[i]
            n = length(n) > 1e-5 ? normalize(n) : Vec3(0, 1, 0)
            var t = sumT[i] / c
            let t3 = Vec3(t.x, t.y, t.z)
            if length(t3) > 1e-5 { let tn = normalize(t3); t = Vec4(tn.x, tn.y, tn.z, t.w >= 0 ? 1 : -1) } else { t = Vec4(1, 0, 0, 1) }
            verts.append(GeoVertex(position: sumP[i] / c, normal: n, uv: sumUV[i] / c, tangent: t))
        }
        var indices: [UInt32] = []
        indices.reserveCapacity(mesh.indices.count)
        var seen = Set<SIMD3<UInt32>>()
        var t = 0
        while t + 2 < mesh.indices.count {
            let a = remap[Int(mesh.indices[t])], b = remap[Int(mesh.indices[t + 1])], c = remap[Int(mesh.indices[t + 2])]
            t += 3
            if a == b || b == c || a == c { continue }
            // Drop duplicate triangles (same winding, any rotation).
            let m = Swift.min(a, Swift.min(b, c))
            let key: SIMD3<UInt32> = m == a ? SIMD3(UInt32(a), UInt32(b), UInt32(c)) : (m == b ? SIMD3(UInt32(b), UInt32(c), UInt32(a)) : SIMD3(UInt32(c), UInt32(a), UInt32(b)))
            if seen.contains(key) { continue }
            seen.insert(key)
            indices.append(UInt32(a)); indices.append(UInt32(b)); indices.append(UInt32(c))
        }
        return MeshData(vertices: verts, indices: indices)
    }

    /// Axis-aligned bounds of a mesh.
    public static func bounds(_ mesh: MeshData) -> AABB? {
        guard let first = mesh.vertices.first else { return nil }
        var lo = first.position, hi = first.position
        for v in mesh.vertices {
            lo = Vec3(Swift.min(lo.x, v.position.x), Swift.min(lo.y, v.position.y), Swift.min(lo.z, v.position.z))
            hi = Vec3(Swift.max(hi.x, v.position.x), Swift.max(hi.y, v.position.y), Swift.max(hi.z, v.position.z))
        }
        return AABB(lo: lo, hi: hi)
    }
}
