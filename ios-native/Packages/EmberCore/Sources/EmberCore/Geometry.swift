// Platform-neutral geometry building blocks. Logic packages and the Metal renderer
// both build meshes with these types, so mesh generation can be tested without Xcode.
import Foundation

public typealias Vec2 = SIMD2<Float>

public struct GeoVertex: Equatable {
    public var position: Vec3
    public var normal: Vec3
    public var uv: Vec2
    /// xyz = tangent, w = handedness (1).
    public var tangent: Vec4

    public init(position: Vec3, normal: Vec3, uv: Vec2, tangent: Vec4) {
        self.position = position
        self.normal = normal
        self.uv = uv
        self.tangent = tangent
    }
}

public struct MeshData: Equatable {
    public var vertices: [GeoVertex]
    public var indices: [UInt32]

    public init(vertices: [GeoVertex] = [], indices: [UInt32] = []) {
        self.vertices = vertices
        self.indices = indices
    }

    public var isEmpty: Bool { indices.isEmpty }

    public mutating func append(_ other: MeshData, transform: Mat4 = .identity) {
        guard !other.isEmpty else { return }
        let base = UInt32(vertices.count)
        let linear = Mat4(transform.c0, transform.c1, transform.c2, Vec4(0, 0, 0, 1))
        for v in other.vertices {
            let p = transform.transformPoint(v.position)
            let n = normalize(linear.transformDirection(v.normal))
            let t = linear.transformDirection(Vec3(v.tangent.x, v.tangent.y, v.tangent.z))
            vertices.append(GeoVertex(position: p, normal: n, uv: v.uv, tangent: Vec4(t.x, t.y, t.z, v.tangent.w)))
        }
        indices.reserveCapacity(indices.count + other.indices.count)
        for i in other.indices { indices.append(base + i) }
    }
}

public enum CylinderAxis {
    case x, y, z
}

/// Growable mesh builder. Every method appends triangles with explicit normals, UVs and tangents.
public struct GeometryBuilder {
    public internal(set) var vertices: [GeoVertex] = []
    public internal(set) var indices: [UInt32] = []
    public init() {}

    public var isEmpty: Bool { indices.isEmpty }
    public var mesh: MeshData { MeshData(vertices: vertices, indices: indices) }

    public mutating func append(_ other: MeshData, transform: Mat4 = .identity) {
        guard !other.isEmpty else { return }
        let base = UInt32(vertices.count)
        let linear = Mat4(transform.c0, transform.c1, transform.c2, Vec4(0, 0, 0, 1))
        for v in other.vertices {
            let p = transform.transformPoint(v.position)
            let n = normalize(linear.transformDirection(v.normal))
            let t = linear.transformDirection(Vec3(v.tangent.x, v.tangent.y, v.tangent.z))
            vertices.append(GeoVertex(position: p, normal: n, uv: v.uv, tangent: Vec4(t.x, t.y, t.z, v.tangent.w)))
        }
        indices.reserveCapacity(indices.count + other.indices.count)
        for i in other.indices { indices.append(base + i) }
    }

    public mutating func addVertex(_ position: Vec3, _ normal: Vec3, _ uv: Vec2, _ tangent: Vec3) -> UInt32 {
        let idx = UInt32(vertices.count)
        vertices.append(GeoVertex(position: position, normal: normal, uv: uv, tangent: Vec4(tangent.x, tangent.y, tangent.z, 1)))
        return idx
    }

    public mutating func addTriangle(_ a: UInt32, _ b: UInt32, _ c: UInt32) {
        indices.append(a); indices.append(b); indices.append(c)
    }

    /// Quad with explicit vertices. Order p0 -> p1 -> p2 -> p3 is counter-clockwise when seen from the normal side.
    public mutating func addQuad(_ p0: Vec3, _ p1: Vec3, _ p2: Vec3, _ p3: Vec3,
                                 normal: Vec3, tangent: Vec3,
                                 uv0: Vec2, uv1: Vec2, uv2: Vec2, uv3: Vec2) {
        let base = UInt32(vertices.count)
        vertices.append(GeoVertex(position: p0, normal: normal, uv: uv0, tangent: Vec4(tangent.x, tangent.y, tangent.z, 1)))
        vertices.append(GeoVertex(position: p1, normal: normal, uv: uv1, tangent: Vec4(tangent.x, tangent.y, tangent.z, 1)))
        vertices.append(GeoVertex(position: p2, normal: normal, uv: uv2, tangent: Vec4(tangent.x, tangent.y, tangent.z, 1)))
        vertices.append(GeoVertex(position: p3, normal: normal, uv: uv3, tangent: Vec4(tangent.x, tangent.y, tangent.z, 1)))
        indices.append(base); indices.append(base + 1); indices.append(base + 2)
        indices.append(base); indices.append(base + 2); indices.append(base + 3)
    }

    /// Flat quad on the ground plane facing up, with world-space UVs (x, z) * uvScale, optionally rotated about `center`.
    public mutating func addHorizontalQuad(minX: Float, maxX: Float, minZ: Float, maxZ: Float, y: Float, uvScale: Float, yaw: Float = 0, pivotX: Float? = nil, pivotZ: Float? = nil) {
        let px = pivotX ?? (minX + maxX) * 0.5
        let pz = pivotZ ?? (minZ + maxZ) * 0.5
        let c = fcos(yaw), s = fsin(yaw)
        func pt(_ x: Float, _ z: Float) -> Vec3 {
            let dx = x - px, dz = z - pz
            return Vec3(px + dx * c + dz * s, y, pz - dx * s + dz * c)
        }
        // Corners in CCW when seen from above (+Y): (minX, maxZ), (maxX, maxZ), (maxX, minZ), (minX, minZ).
        let p0 = pt(minX, maxZ), p1 = pt(maxX, maxZ), p2 = pt(maxX, minZ), p3 = pt(minX, minZ)
        let tan = Vec3(c, 0, -s)
        addQuad(p0, p1, p2, p3,
                normal: Vec3(0, 1, 0), tangent: tan,
                uv0: Vec2(p0.x, p0.z) * uvScale, uv1: Vec2(p1.x, p1.z) * uvScale,
                uv2: Vec2(p2.x, p2.z) * uvScale, uv3: Vec2(p3.x, p3.z) * uvScale)
    }

    /// Vertical wall. `center` is the wall midpoint on the ground plane; `right` is the unit direction of
    /// increasing U. V runs from 0 at the top to `vMax` at the base (facade tiles grow upward).
    public mutating func addWall(center: Vec3, right: Vec3, normal: Vec3, width: Float, height: Float,
                                 uMax: Float, vMax: Float, baseY: Float = 0) {
        let half = right * (width * 0.5)
        let a = Vec3(center.x - half.x, baseY, center.z - half.z)
        let b = Vec3(center.x + half.x, baseY, center.z + half.z)
        let c = Vec3(b.x, baseY + height, b.z)
        let d = Vec3(a.x, baseY + height, a.z)
        addQuad(a, b, c, d, normal: normal, tangent: right,
                uv0: Vec2(0, vMax), uv1: Vec2(uMax, vMax), uv2: Vec2(uMax, 0), uv3: Vec2(0, 0))
    }

    /// Box with 0..1 UVs. yaw rotates about (center.x, center.z).
    public mutating func addBox(minX: Float, maxX: Float, minZ: Float, maxZ: Float, y0: Float, y1: Float, yaw: Float = 0, pivotX: Float? = nil, pivotZ: Float? = nil) {
        let cx = (minX + maxX) * 0.5, cz = (minZ + maxZ) * 0.5
        let w = maxX - minX, d = maxZ - minZ, h = y1 - y0
        let px = pivotX ?? cx, pz = pivotZ ?? cz
        let c = fcos(yaw), s = fsin(yaw)
        func P(_ lx: Float, _ lz: Float, _ y: Float) -> Vec3 {
            let dx = lx - px, dz = lz - pz
            return Vec3(px + dx * c + dz * s, y, pz - dx * s + dz * c)
        }
        let hw = w * 0.5, hd = d * 0.5
        let x0 = cx - hw, x1 = cx + hw, z0 = cz - hd, z1 = cz + hd
        // -Z face (normal -Z)
        addQuad(P(x1, z0, y0), P(x0, z0, y0), P(x0, z0, y1), P(x1, z0, y1), normal: Vec3(-s, 0, -c), tangent: Vec3(-c, 0, s),
                uv0: Vec2(0, 0), uv1: Vec2(1, 0), uv2: Vec2(1, 1), uv3: Vec2(0, 1))
        // +Z face
        addQuad(P(x0, z1, y0), P(x1, z1, y0), P(x1, z1, y1), P(x0, z1, y1), normal: Vec3(s, 0, c), tangent: Vec3(c, 0, -s),
                uv0: Vec2(0, 0), uv1: Vec2(1, 0), uv2: Vec2(1, 1), uv3: Vec2(0, 1))
        // +X face
        addQuad(P(x1, z1, y0), P(x1, z0, y0), P(x1, z0, y1), P(x1, z1, y1), normal: Vec3(c, 0, -s), tangent: Vec3(-s, 0, -c),
                uv0: Vec2(0, 0), uv1: Vec2(1, 0), uv2: Vec2(1, 1), uv3: Vec2(0, 1))
        // -X face
        addQuad(P(x0, z0, y0), P(x0, z1, y0), P(x0, z1, y1), P(x0, z0, y1), normal: Vec3(-c, 0, s), tangent: Vec3(s, 0, c),
                uv0: Vec2(0, 0), uv1: Vec2(1, 0), uv2: Vec2(1, 1), uv3: Vec2(0, 1))
        // Top (+Y), CCW seen from above.
        addQuad(P(x0, z1, y1), P(x1, z1, y1), P(x1, z0, y1), P(x0, z0, y1), normal: Vec3(0, 1, 0), tangent: Vec3(c, 0, -s),
                uv0: Vec2(0, 1), uv1: Vec2(1, 1), uv2: Vec2(1, 0), uv3: Vec2(0, 0))
        // Bottom (-Y).
        addQuad(P(x0, z0, y0), P(x1, z0, y0), P(x1, z1, y0), P(x0, z1, y0), normal: Vec3(0, -1, 0), tangent: Vec3(c, 0, -s),
                uv0: Vec2(0, 0), uv1: Vec2(1, 0), uv2: Vec2(1, 1), uv3: Vec2(0, 1))
    }

    /// Solid box from centre and size (used by props and parts).
    public mutating func addBox(center: Vec3, size: Vec3, yaw: Float = 0) {
        addBox(minX: center.x - size.x * 0.5, maxX: center.x + size.x * 0.5,
               minZ: center.z - size.z * 0.5, maxZ: center.z + size.z * 0.5,
               y0: center.y - size.y * 0.5, y1: center.y + size.y * 0.5, yaw: yaw, pivotX: center.x, pivotZ: center.z)
    }

    /// Box with a different size at the bottom and the top (sloped sides), e.g. car cabins, torsos, tree trunks.
    public mutating func addTaperedBox(center: Vec3, y0: Float, y1: Float, bottomX: Float, bottomZ: Float, topX: Float, topZ: Float,
                                       topOffsetX: Float = 0, topOffsetZ: Float = 0, yaw: Float = 0) {
        let c = fcos(yaw), s = fsin(yaw)
        func P(_ lx: Float, _ lz: Float, _ y: Float) -> Vec3 {
            Vec3(center.x + lx * c + lz * s, y, center.z - lx * s + lz * c)
        }
        let bHX = bottomX * 0.5, bHZ = bottomZ * 0.5
        let tHX = topX * 0.5, tHZ = topZ * 0.5
        func side(_ a: Vec3, _ b: Vec3, _ c2: Vec3, _ d: Vec3) {
            let n = normalize(cross(b - a, d - a))
            let t = normalize(b - a)
            addQuad(a, b, c2, d, normal: n, tangent: t, uv0: Vec2(0, 0), uv1: Vec2(1, 0), uv2: Vec2(1, 1), uv3: Vec2(0, 1))
        }
        // Sides CCW from outside.
        side(P(bHX, -bHZ, y0), P(-bHX, -bHZ, y0), P(-tHX + topOffsetX, -tHZ + topOffsetZ, y1), P(tHX + topOffsetX, -tHZ + topOffsetZ, y1))
        side(P(-bHX, bHZ, y0), P(bHX, bHZ, y0), P(tHX + topOffsetX, tHZ + topOffsetZ, y1), P(-tHX + topOffsetX, tHZ + topOffsetZ, y1))
        side(P(bHX, bHZ, y0), P(bHX, -bHZ, y0), P(tHX + topOffsetX, -tHZ + topOffsetZ, y1), P(tHX + topOffsetX, tHZ + topOffsetZ, y1))
        side(P(-bHX, -bHZ, y0), P(-bHX, bHZ, y0), P(-tHX + topOffsetX, tHZ + topOffsetZ, y1), P(-tHX + topOffsetX, -tHZ + topOffsetZ, y1))
        // Top.
        side(P(-tHX + topOffsetX, tHZ + topOffsetZ, y1), P(tHX + topOffsetX, tHZ + topOffsetZ, y1),
             P(tHX + topOffsetX, -tHZ + topOffsetZ, y1), P(-tHX + topOffsetX, -tHZ + topOffsetZ, y1))
        // Bottom.
        side(P(-bHX, -bHZ, y0), P(bHX, -bHZ, y0), P(bHX, bHZ, y0), P(-bHX, bHZ, y0))
    }

    /// Cylinder / cone along an axis. `center` is the midpoint. UVs wrap once around (u) and 0..1 along (v).
    public mutating func addCylinder(center: Vec3, radiusBottom: Float, radiusTop: Float, height: Float, segments: Int = 10,
                                     axis: CylinderAxis = .y, caps: Bool = true) {
        let segs = max(3, segments)
        let half = height * 0.5
        func frame(_ angle: Float, _ t: Float, _ r: Float) -> (Vec3, Vec3) {
            let ca = fcos(angle), sa = fsin(angle)
            switch axis {
            case .y:
                return (Vec3(center.x + ca * r, center.y + t, center.z + sa * r), Vec3(ca, 0, sa))
            case .x:
                return (Vec3(center.x + t, center.y + ca * r, center.z + sa * r), Vec3(0, ca, sa))
            case .z:
                return (Vec3(center.x + ca * r, center.y + sa * r, center.z + t), Vec3(ca, sa, 0))
            }
        }
        func axisVec() -> Vec3 {
            switch axis {
            case .y: return Vec3(0, 1, 0)
            case .x: return Vec3(1, 0, 0)
            case .z: return Vec3(0, 0, 1)
            }
        }
        let av = axisVec()
        let slope = (radiusBottom - radiusTop) / max(height, 0.0001)
        for i in 0..<segs {
            let a0 = Float(i) / Float(segs) * Float.pi * 2
            let a1 = Float(i + 1) / Float(segs) * Float.pi * 2
            let (b0, n0) = frame(a0, -half, radiusBottom)
            let (b1, n1) = frame(a1, -half, radiusBottom)
            let (t0, _) = frame(a0, half, radiusTop)
            let (t1, _) = frame(a1, half, radiusTop)
            let nn0 = normalize(n0 + av * slope)
            let nn1 = normalize(n1 + av * slope)
            let base = UInt32(vertices.count)
            let u0 = Float(i) / Float(segs), u1 = Float(i + 1) / Float(segs)
            let tan = normalize(cross(av, nn0))
            vertices.append(GeoVertex(position: b0, normal: nn0, uv: Vec2(u0, 0), tangent: Vec4(tan.x, tan.y, tan.z, 1)))
            vertices.append(GeoVertex(position: b1, normal: nn1, uv: Vec2(u1, 0), tangent: Vec4(tan.x, tan.y, tan.z, 1)))
            vertices.append(GeoVertex(position: t1, normal: nn1, uv: Vec2(u1, 1), tangent: Vec4(tan.x, tan.y, tan.z, 1)))
            vertices.append(GeoVertex(position: t0, normal: nn0, uv: Vec2(u0, 1), tangent: Vec4(tan.x, tan.y, tan.z, 1)))
            addTriangle(base, base + 2, base + 1)
            addTriangle(base, base + 3, base + 2)
        }
        guard caps else { return }
        let ca = axisVec() * half
        let cb = -ca
        for cap in 0..<2 {
            let up = cap == 0
            let r = up ? radiusTop : radiusBottom
            if r <= 0.0001 { continue }
            let n = up ? av : -av
            let centre = center + (up ? ca : cb)
            let tan = normalize(cross(n, Vec3(0.1, 0.2, 0.3)))
            let start = UInt32(vertices.count)
            vertices.append(GeoVertex(position: centre, normal: n, uv: Vec2(0.5, 0.5), tangent: Vec4(tan.x, tan.y, tan.z, 1)))
            for i in 0...segs {
                let a = Float(i) / Float(segs) * Float.pi * 2
                let ca2 = fcos(a), sa2 = fsin(a)
                var p = centre
                switch axis {
                case .y: p = Vec3(centre.x + ca2 * r, centre.y, centre.z + sa2 * r)
                case .x: p = Vec3(centre.x, centre.y + ca2 * r, centre.z + sa2 * r)
                case .z: p = Vec3(centre.x + ca2 * r, centre.y + sa2 * r, centre.z)
                }
                vertices.append(GeoVertex(position: p, normal: n, uv: Vec2(0.5 + ca2 * 0.5, 0.5 + sa2 * 0.5), tangent: Vec4(tan.x, tan.y, tan.z, 1)))
            }
            for i in 0..<segs {
                if up {
                    addTriangle(start, start + UInt32(i + 2), start + UInt32(i + 1))
                } else {
                    addTriangle(start, start + UInt32(i + 1), start + UInt32(i + 2))
                }
            }
        }
    }

    /// Ellipsoid (used for tree crowns and rounded body parts).
    public mutating func addEllipsoid(center: Vec3, radii: Vec3, segments: Int = 10, rings: Int = 6) {
        let segs = max(3, segments), rgs = max(2, rings)
        for r in 0..<rgs {
            let phi0 = Float(r) / Float(rgs) * Float.pi - Float.pi * 0.5
            let phi1 = Float(r + 1) / Float(rgs) * Float.pi - Float.pi * 0.5
            for s in 0..<segs {
                let th0 = Float(s) / Float(segs) * Float.pi * 2
                let th1 = Float(s + 1) / Float(segs) * Float.pi * 2
                func pt(_ phi: Float, _ th: Float) -> (Vec3, Vec3) {
                    let cp = fcos(phi), sp = fsin(phi)
                    let n = normalize(Vec3(fcos(th) * cp, sp, fsin(th) * cp))
                    return (center + Vec3(n.x * radii.x, n.y * radii.y, n.z * radii.z), n)
                }
                let (p00, n00) = pt(phi0, th0), (p10, n10) = pt(phi0, th1)
                let (p11, n11) = pt(phi1, th1), (p01, n01) = pt(phi1, th0)
                let base = UInt32(vertices.count)
                let u0 = Float(s) / Float(segs), u1 = Float(s + 1) / Float(segs)
                let v0 = Float(r) / Float(rgs), v1 = Float(r + 1) / Float(rgs)
                vertices.append(GeoVertex(position: p00, normal: n00, uv: Vec2(u0, v0), tangent: Vec4(1, 0, 0, 1)))
                vertices.append(GeoVertex(position: p10, normal: n10, uv: Vec2(u1, v0), tangent: Vec4(1, 0, 0, 1)))
                vertices.append(GeoVertex(position: p11, normal: n11, uv: Vec2(u1, v1), tangent: Vec4(1, 0, 0, 1)))
                vertices.append(GeoVertex(position: p01, normal: n01, uv: Vec2(u0, v1), tangent: Vec4(1, 0, 0, 1)))
                addTriangle(base, base + 1, base + 2)
                addTriangle(base, base + 2, base + 3)
            }
        }
    }

    /// Flat road / path ribbon that follows a polyline. `offset` shifts it sideways (positive = left of travel).
    public mutating func addRibbon(points: [Vec2], halfWidth: Float, y: Float, uvScale: Float, closed: Bool, offset: Float = 0) {
        guard points.count >= 2 else { return }
        let n = points.count
        let count = closed ? n + 1 : n
        var lefts: [Vec2] = []
        lefts.reserveCapacity(count)
        for i in 0..<count {
            let p = points[i % n]
            let prev = points[(i - 1 + n) % n]
            let next = points[(i + 1) % n]
            var d0 = p - prev, d1 = next - p
            if !closed {
                if i == 0 { d0 = d1 }
                if i == count - 1 { d1 = d0 }
            }
            let t0 = normalize2(d0), t1 = normalize2(d1)
            let l0 = Vec2(-t0.y, t0.x), l1 = Vec2(-t1.y, t1.x)
            var l = normalize2(l0 + l1)
            if l.x == 0 && l.y == 0 { l = l0 }
            // Miter length correction, clamped for sharp corners.
            let miter = min(1.6, 1.0 / max(0.35, dot2(l, l0)))
            lefts.append(l * miter)
        }
        for i in 0..<(count - 1) {
            let p0 = points[i % n], p1 = points[(i + 1) % n]
            let l0 = lefts[i], l1 = lefts[i + 1]
            let ext0 = p0 + l0 * offset
            let ext1 = p1 + l1 * offset
            let a = ext0 - l0 * halfWidth
            let b = ext0 + l0 * halfWidth
            let c = ext1 + l1 * halfWidth
            let d = ext1 - l1 * halfWidth
            // CCW from above for left = (-t.y, t.x): a -> d -> c -> b.
            let vA = Vec3(a.x, y, a.y), vB = Vec3(b.x, y, b.y), vC = Vec3(c.x, y, c.y), vD = Vec3(d.x, y, d.y)
            addQuad(vA, vD, vC, vB, normal: Vec3(0, 1, 0), tangent: Vec3(1, 0, 0),
                    uv0: Vec2(vA.x, vA.z) * uvScale, uv1: Vec2(vD.x, vD.z) * uvScale,
                    uv2: Vec2(vC.x, vC.z) * uvScale, uv3: Vec2(vB.x, vB.z) * uvScale)
        }
    }

    private func normalize2(_ v: Vec2) -> Vec2 {
        let l = (v.x * v.x + v.y * v.y).squareRoot()
        return l > 1e-6 ? v / l : Vec2(0, 0)
    }

    private func dot2(_ a: Vec2, _ b: Vec2) -> Float { a.x * b.x + a.y * b.y }
}

public extension GeometryBuilder {
    /// Adds a raised curb / sidewalk strip along one side of a polyline (top + inner face).
    mutating func addCurb(points: [Vec2], halfWidth: Float, side: Float, width: Float, y: Float, height: Float, uvScale: Float, closed: Bool) {
        guard points.count >= 2 else { return }
        let n = points.count
        let count = closed ? n + 1 : n
        for i in 0..<(count - 1) {
            let p0 = points[i % n], p1 = points[(i + 1) % n]
            let dir = p1 - p0
            let l = (dir.x * dir.x + dir.y * dir.y).squareRoot()
            guard l > 1e-4 else { continue }
            let t = dir / l
            let left = Vec2(-t.y, t.x) * side
            let inner0 = p0 + left * halfWidth
            let inner1 = p1 + left * halfWidth
            let outer0 = p0 + left * (halfWidth + width)
            let outer1 = p1 + left * (halfWidth + width)
            let top = y + height
            // Top surface (CCW from above).
            let ta = Vec3(outer0.x, top, outer0.y), tb = Vec3(inner0.x, top, inner0.y)
            let tc = Vec3(inner1.x, top, inner1.y), td = Vec3(outer1.x, top, outer1.y)
            addQuad(ta, tb, tc, td, normal: Vec3(0, 1, 0), tangent: Vec3(1, 0, 0),
                    uv0: Vec2(ta.x, ta.z) * uvScale, uv1: Vec2(tb.x, tb.z) * uvScale,
                    uv2: Vec2(tc.x, tc.z) * uvScale, uv3: Vec2(td.x, td.z) * uvScale)
            // Road-facing vertical face.
            let normal = Vec3(left.x, 0, left.y) * -1
            addQuad(Vec3(inner0.x, y, inner0.y), Vec3(inner1.x, y, inner1.y), Vec3(inner1.x, top, inner1.y), Vec3(inner0.x, top, inner0.y),
                    normal: normal, tangent: Vec3(t.x, 0, t.y),
                    uv0: Vec2(0, 1), uv1: Vec2(l * uvScale, 1), uv2: Vec2(l * uvScale, 0), uv3: Vec2(0, 0))
        }
    }
}

// MARK: - Oriented boxes

/// Oriented bounding box in the XZ plane with a vertical extent. Every building, prop and
/// vehicle-facing wall is one of these; yaw rotates about +Y with the same convention as Mat4.rotationY.
public struct OBB: Equatable {
    public var x: Float
    public var z: Float
    public var halfW: Float
    public var halfD: Float
    public var yaw: Float
    public var y0: Float
    public var height: Float

    public init(x: Float, z: Float, halfW: Float, halfD: Float, yaw: Float = 0, y0: Float = 0, height: Float) {
        self.x = x; self.z = z; self.halfW = halfW; self.halfD = halfD; self.yaw = yaw; self.y0 = y0; self.height = height
    }

    /// Convenience: centre, footprint size and height.
    public init(x: Float, z: Float, w: Float, d: Float, yaw: Float = 0, y0: Float = 0, height: Float) {
        self.init(x: x, z: z, halfW: w * 0.5, halfD: d * 0.5, yaw: yaw, y0: y0, height: height)
    }

    public var top: Float { y0 + height }

    public func toLocalXZ(_ px: Float, _ pz: Float) -> Vec2 {
        let dx = px - x, dz = pz - z
        let c = fcos(yaw), s = fsin(yaw)
        // Inverse of rotationY in XZ: local x = dx*cos - dz*sin, local z = dx*sin + dz*cos.
        return Vec2(dx * c - dz * s, dx * s + dz * c)
    }

    public func toWorldXZ(_ lx: Float, _ lz: Float) -> Vec2 {
        let c = fcos(yaw), s = fsin(yaw)
        return Vec2(x + lx * c + lz * s, z - lx * s + lz * c)
    }

    public func contains(x px: Float, z pz: Float, margin: Float = 0) -> Bool {
        let l = toLocalXZ(px, pz)
        return abs(l.x) <= halfW + margin && abs(l.y) <= halfD + margin
    }

    /// Pushes a circle (XZ) out of the box. Returns the resolved position and whether it moved.
    public func pushCircle(x px: Float, z pz: Float, radius: Float) -> (x: Float, z: Float, hit: Bool) {
        let l = toLocalXZ(px, pz)
        let loX = -halfW - radius, hiX = halfW + radius
        let loZ = -halfD - radius, hiZ = halfD + radius
        if l.x <= loX || l.x >= hiX || l.y <= loZ || l.y >= hiZ { return (px, pz, false) }
        let dl = l.x - loX, dr = hiX - l.x, dn = l.y - loZ, df = hiZ - l.y
        var lx = l.x, lz = l.y
        let m = min(min(dl, dr), min(dn, df))
        if m == dl { lx = loX } else if m == dr { lx = hiX } else if m == dn { lz = loZ } else { lz = hiZ }
        let w = toWorldXZ(lx, lz)
        return (w.x, w.y, true)
    }

    /// Segment entry parameter (0...1) for a ray from `origin` to `target`, or nil when it misses.
    public func rayEntry(from origin: Vec3, to target: Vec3) -> Float? {
        let c = fcos(yaw), s = fsin(yaw)
        func local(_ p: Vec3) -> Vec3 {
            let dx = p.x - x, dz = p.z - z
            return Vec3(dx * c - dz * s, p.y - y0, dx * s + dz * c)
        }
        let o = local(origin), t = local(target)
        let box = AABB(lo: Vec3(-halfW, 0, -halfD), hi: Vec3(halfW, height, halfD))
        return segmentAABB(origin: o, target: t, box: box)
    }
}
