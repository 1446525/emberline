// High-polygon smooth primitives for the native models: rounded boxes, lofted hulls,
// lathed surfaces, tori, capsules and swept tubes. Like the rest of GeometryBuilder this
// is platform neutral (no Metal), so every primitive is unit tested on Linux as well.
import Foundation

/// One cross-section of a lofted hull: centred at (x, y, z) in the XY plane (width along X,
/// height along Y) with a superellipse outline. `exponent` 2 = ellipse, 4 = rounded rectangle,
/// higher values are squarer.
public struct LoftSection: Equatable {
    public var x: Float
    public var y: Float
    public var z: Float
    public var halfWidth: Float
    public var halfHeight: Float
    public var exponent: Float

    public init(x: Float = 0, y: Float, z: Float = 0, halfWidth: Float, halfHeight: Float, exponent: Float = 4) {
        self.x = x
        self.y = y
        self.z = z
        self.halfWidth = halfWidth
        self.halfHeight = halfHeight
        self.exponent = exponent
    }
}

/// A radial profile point for lathed surfaces: `r` = distance from the axis, `t` = position along it.
public struct LathePoint: Equatable {
    public var r: Float
    public var t: Float

    public init(_ r: Float, _ t: Float) {
        self.r = r
        self.t = t
    }
}

// MARK: - High-poly subdivision helpers

/// Cubic Hermite interpolation between `p0` and `p1` with tangents `m0` and `m1` at `t` in 0...1.
private func hermiteValue(_ p0: Float, _ p1: Float, _ m0: Float, _ m1: Float, _ t: Float) -> Float {
    let t2 = t * t
    let t3 = t2 * t
    return (2 * t3 - 3 * t2 + 1) * p0
        + (t3 - 2 * t2 + t) * m0
        + (-2 * t3 + 3 * t2) * p1
        + (t3 - t2) * m1
}

/// Tangent for one channel of a sampled sequence: the central difference in the interior and the
/// chord at the ends.
private func splineTangent(_ prev: Float?, _ current: Float, _ next: Float?) -> Float {
    if let p = prev, let n = next { return 0.5 * (n - p) }
    if let n = next { return n - current }
    if let p = prev { return current - p }
    return 0
}

/// Subdivides a loft's cross-sections with cubic Hermite interpolation so the hull has many
/// intermediate rings and a smooth silhouette along its length.
private func refineLoftSections(_ sections: [LoftSection], subdivisions: Int) -> [LoftSection] {
    let sub = max(1, subdivisions)
    let n = sections.count
    guard sub > 1, n >= 2 else { return sections }
    var tangents: [(x: Float, y: Float, z: Float, w: Float, h: Float, e: Float)] = []
    tangents.reserveCapacity(n)
    for i in 0..<n {
        let s = sections[i]
        let p: LoftSection? = i > 0 ? sections[i - 1] : nil
        let q: LoftSection? = i + 1 < n ? sections[i + 1] : nil
        tangents.append((
            splineTangent(p?.x, s.x, q?.x),
            splineTangent(p?.y, s.y, q?.y),
            splineTangent(p?.z, s.z, q?.z),
            splineTangent(p?.halfWidth, s.halfWidth, q?.halfWidth),
            splineTangent(p?.halfHeight, s.halfHeight, q?.halfHeight),
            splineTangent(p?.exponent, s.exponent, q?.exponent)
        ))
    }
    var out: [LoftSection] = []
    out.reserveCapacity((n - 1) * sub + 1)
    for i in 0..<(n - 1) {
        let a = sections[i], b = sections[i + 1]
        let ta = tangents[i], tb = tangents[i + 1]
        for k in 0..<sub {
            if k == 0 {
                out.append(a)
                continue
            }
            let t = Float(k) / Float(sub)
            out.append(LoftSection(
                x: hermiteValue(a.x, b.x, ta.x, tb.x, t),
                y: hermiteValue(a.y, b.y, ta.y, tb.y, t),
                z: hermiteValue(a.z, b.z, ta.z, tb.z, t),
                halfWidth: max(0.00005, hermiteValue(a.halfWidth, b.halfWidth, ta.w, tb.w, t)),
                halfHeight: max(0.00005, hermiteValue(a.halfHeight, b.halfHeight, ta.h, tb.h, t)),
                exponent: max(1.2, hermiteValue(a.exponent, b.exponent, ta.e, tb.e, t))
            ))
        }
    }
    out.append(sections[n - 1])
    return out
}

/// Subdivides a lathe profile with cubic Hermite interpolation. Gentle bends (under 60 degrees)
/// become curved, densely sampled profiles; sharper corners keep their crisp edge.
private func refineLatheProfile(_ profile: [LathePoint], subdivisions: Int) -> [LathePoint] {
    let sub = max(1, subdivisions)
    let n = profile.count
    guard sub > 1, n >= 2 else { return profile }
    var edges: [(r: Float, t: Float)] = []
    edges.reserveCapacity(n - 1)
    for i in 0..<(n - 1) {
        let dr = profile[i + 1].r - profile[i].r
        let dt = profile[i + 1].t - profile[i].t
        let l = max(1e-7, (dr * dr + dt * dt).squareRoot())
        edges.append((dr / l, dt / l))
    }
    var incoming: [(r: Float, t: Float)] = []
    var outgoing: [(r: Float, t: Float)] = []
    incoming.reserveCapacity(n)
    outgoing.reserveCapacity(n)
    for i in 0..<n {
        if i == 0 {
            let d = (r: profile[1].r - profile[0].r, t: profile[1].t - profile[0].t)
            incoming.append(d); outgoing.append(d)
        } else if i == n - 1 {
            let d = (r: profile[n - 1].r - profile[n - 2].r, t: profile[n - 1].t - profile[n - 2].t)
            incoming.append(d); outgoing.append(d)
        } else {
            let turnDot = edges[i - 1].r * edges[i].r + edges[i - 1].t * edges[i].t
            if turnDot > 0.5 {
                let c = (r: 0.5 * (profile[i + 1].r - profile[i - 1].r), t: 0.5 * (profile[i + 1].t - profile[i - 1].t))
                incoming.append(c); outgoing.append(c)
            } else {
                incoming.append((r: profile[i].r - profile[i - 1].r, t: profile[i].t - profile[i - 1].t))
                outgoing.append((r: profile[i + 1].r - profile[i].r, t: profile[i + 1].t - profile[i].t))
            }
        }
    }
    var out: [LathePoint] = []
    out.reserveCapacity((n - 1) * sub + 1)
    for i in 0..<(n - 1) {
        let a = profile[i], b = profile[i + 1]
        let m0 = outgoing[i], m1 = incoming[i + 1]
        for k in 0..<sub {
            if k == 0 {
                out.append(a)
                continue
            }
            let t = Float(k) / Float(sub)
            out.append(LathePoint(
                max(0, hermiteValue(a.r, b.r, m0.r, m1.r, t)),
                hermiteValue(a.t, b.t, m0.t, m1.t, t)
            ))
        }
    }
    out.append(profile[n - 1])
    return out
}

/// Subdivides a swept tube's polyline with cubic Hermite interpolation, turning straight runs
/// between points into smoothly curved, densely ringed pipe runs.
private func refineTubePath(_ points: [Vec3], subdivisions: Int) -> [Vec3] {
    let sub = max(1, subdivisions)
    let n = points.count
    guard sub > 1, n >= 3 else { return points }
    var tangents: [Vec3] = []
    tangents.reserveCapacity(n)
    for i in 0..<n {
        let p: Vec3? = i > 0 ? points[i - 1] : nil
        let q: Vec3? = i + 1 < n ? points[i + 1] : nil
        if let p = p, let q = q {
            tangents.append((q - p) * 0.5)
        } else if let q = q {
            tangents.append(q - points[i])
        } else if let p = p {
            tangents.append(points[i] - p)
        } else {
            tangents.append(Vec3(0, 0, 0))
        }
    }
    var out: [Vec3] = []
    out.reserveCapacity((n - 1) * sub + 1)
    for i in 0..<(n - 1) {
        let a = points[i], b = points[i + 1]
        let ma = tangents[i], mb = tangents[i + 1]
        for k in 0..<sub {
            if k == 0 {
                out.append(a)
                continue
            }
            let t = Float(k) / Float(sub)
            out.append(Vec3(
                hermiteValue(a.x, b.x, ma.x, mb.x, t),
                hermiteValue(a.y, b.y, ma.y, mb.y, t),
                hermiteValue(a.z, b.z, ma.z, mb.z, t)
            ))
        }
    }
    out.append(points[n - 1])
    return out
}

public extension GeometryBuilder {
    /// High-polygon box with rounded edges and corners: a box of size `size` whose edges and
    /// corners are filleted by `radius`. `filletSegments` steps shape each fillet and
    /// `faceSegments` steps each flat face; normals are smooth over the fillets and flat on the
    /// faces. `yaw` rotates about +Y around the centre.
    mutating func addRoundedBox(center: Vec3, size: Vec3, radius: Float, filletSegments: Int = 3, faceSegments: Int = 2, yaw: Float = 0) {
        let hx = max(size.x * 0.5, 0.0005), hy = max(size.y * 0.5, 0.0005), hz = max(size.z * 0.5, 0.0005)
        let r = min(max(radius, 0), min(hx, min(hy, hz)) * 0.995)
        if r < 0.0005 {
            addBox(minX: center.x - hx, maxX: center.x + hx, minZ: center.z - hz, maxZ: center.z + hz,
                   y0: center.y - hy, y1: center.y + hy, yaw: yaw, pivotX: center.x, pivotZ: center.z)
            return
        }
        let c = fcos(yaw), s = fsin(yaw)
        func world(_ p: Vec3) -> Vec3 {
            Vec3(center.x + p.x * c + p.z * s, center.y + p.y, center.z - p.x * s + p.z * c)
        }
        func worldDir(_ p: Vec3) -> Vec3 {
            Vec3(p.x * c + p.z * s, p.y, -p.x * s + p.z * c)
        }
        let es = max(1, filletSegments), fs = max(1, faceSegments)
        // Grid coordinates on one axis: dense over the two fillets, sparse over the flat middle.
        func axis(_ h: Float) -> [Float] {
            let inner = h - r
            var v: [Float] = []
            v.reserveCapacity(2 * es + fs + 2)
            for i in 0...es {
                let a = Float(i) / Float(es) * Float.pi * 0.5
                v.append(-inner - r * fcos(a))
            }
            if inner > 0.0001 {
                for i in 1..<fs { v.append(-inner + 2 * inner * Float(i) / Float(fs)) }
            }
            for i in 0...es {
                let a = Float(i) / Float(es) * Float.pi * 0.5
                let x = inner + r * fsin(a)
                if i == 0 && inner <= 0.0001 && abs(x - v.last!) < 0.00001 { continue }
                v.append(x)
            }
            return v
        }
        let xs = axis(hx), ys = axis(hy), zs = axis(hz)
        // Cube surface point -> rounded box: clamp to the inner core, then push out by the radius
        // along the direction away from the core. The direction is also the smooth normal.
        func rounded(_ p: Vec3) -> (Vec3, Vec3) {
            let core = Vec3(clamp(p.x, -(hx - r), hx - r), clamp(p.y, -(hy - r), hy - r), clamp(p.z, -(hz - r), hz - r))
            let d = p - core
            let n = normalize(d)
            return (core + n * r, n)
        }
        // Grid over one face. u runs along U, v along V, with U x V pointing out of the face.
        func face(_ u: [Float], _ v: [Float], _ p: (Float, Float) -> Vec3) {
            let nu = u.count, nv = v.count
            let base = UInt32(vertices.count)
            for j in 0..<nv {
                for i in 0..<nu {
                    let (pos, n) = rounded(p(u[i], v[j]))
                    let pPrev = rounded(p(u[max(i - 1, 0)], v[j])).0
                    let pNext = rounded(p(u[min(i + 1, nu - 1)], v[j])).0
                    let t = normalize(pNext - pPrev)
                    let wn = normalize(worldDir(n))
                    vertices.append(GeoVertex(
                        position: world(pos), normal: wn,
                        uv: Vec2(Float(i) / Float(nu - 1), Float(j) / Float(nv - 1)),
                        tangent: Vec4(t.x, t.y, t.z, 1)
                    ))
                }
            }
            for j in 0..<(nv - 1) {
                for i in 0..<(nu - 1) {
                    let a = base + UInt32(j * nu + i)
                    let b = a + 1
                    let c2 = base + UInt32((j + 1) * nu + i + 1)
                    let d = base + UInt32((j + 1) * nu + i)
                    addTriangle(a, b, c2)
                    addTriangle(a, c2, d)
                }
            }
        }
        // U x V = outward normal of each face (+Y x +Z = +X, +Z x +X = +Y, +X x +Y = +Z, ...).
        face(ys, zs) { u, v in Vec3(hx, u, v) }      // +X
        face(zs, ys) { u, v in Vec3(-hx, v, u) }     // -X
        face(zs, xs) { u, v in Vec3(v, hy, u) }      // +Y
        face(xs, zs) { u, v in Vec3(u, -hy, v) }     // -Y
        face(xs, ys) { u, v in Vec3(u, v, hz) }      // +Z
        face(ys, xs) { u, v in Vec3(v, u, -hz) }     // -Z
    }

    /// Lofts a closed hull through superellipse cross-sections ordered along +Z and caps both ends.
    /// Cross-sections are sampled at `segments` points around the ring; normals are smooth across
    /// rings and around the ring. `subdivisions` inserts smoothly interpolated rings between each
    /// pair of sections (1 keeps the authored sections only).
    mutating func addLoft(sections inputSections: [LoftSection], segments: Int = 24, capStart: Bool = true, capEnd: Bool = true, subdivisions: Int = 1) {
        let sections = refineLoftSections(inputSections, subdivisions: subdivisions)
        guard sections.count >= 2 else { return }
        let segs = max(3, segments)
        let n = sections.count
        // 1) Sample the rings.
        var rings: [[Vec3]] = []
        rings.reserveCapacity(n)
        for sec in sections {
            var ring: [Vec3] = []
            ring.reserveCapacity(segs)
            let e = max(sec.exponent, 1.2)
            for k in 0..<segs {
                let th = Float(k) / Float(segs) * Float.pi * 2
                let ca = fcos(th), sa = fsin(th)
                let x = sec.x + sec.halfWidth * (ca < 0 ? -1 : 1) * powf(abs(ca), 2 / e)
                let y = sec.y + sec.halfHeight * (sa < 0 ? -1 : 1) * powf(abs(sa), 2 / e)
                ring.append(Vec3(x, y, sec.z))
            }
            rings.append(ring)
        }
        // 2) Vertices with smooth normals from finite differences around and along the hull.
        let base = UInt32(vertices.count)
        for i in 0..<n {
            let sec = sections[i]
            for k in 0..<segs {
                let prevK = (k - 1 + segs) % segs, nextK = (k + 1) % segs
                let dTheta = rings[i][nextK] - rings[i][prevK]
                let dZ = rings[min(i + 1, n - 1)][k] - rings[max(i - 1, 0)][k]
                var nn = cross(dTheta, dZ)
                if length(nn) < 0.05 {
                    // Degenerate ring (a point): use the radial direction as the normal.
                    let radial = rings[i][k] - Vec3(sec.x, sec.y, sec.z)
                    nn = Vec3(radial.x, radial.y, radial.z == 0 ? 0 : radial.z)
                    if length(nn) < 1e-4 { nn = Vec3(0, 0, i == 0 ? -1 : 1) }
                }
                let unit = normalize(nn)
                let tan = normalize(dTheta)
                vertices.append(GeoVertex(
                    position: rings[i][k], normal: unit,
                    uv: Vec2(Float(k) / Float(segs), Float(i) / Float(n - 1)),
                    tangent: Vec4(tan.x, tan.y, tan.z, 1)
                ))
            }
        }
        // 3) Side quads: (ring i, k) -> (ring i, k+1) -> (ring i+1, k+1) -> (ring i+1, k).
        for i in 0..<(n - 1) {
            for k in 0..<segs {
                let k1 = (k + 1) % segs
                let a = base + UInt32(i * segs + k)
                let b = base + UInt32(i * segs + k1)
                let c = base + UInt32((i + 1) * segs + k1)
                let d = base + UInt32((i + 1) * segs + k)
                addTriangle(a, b, c)
                addTriangle(a, c, d)
            }
        }
        // 4) Flat end caps.
        func cap(_ ringIndex: Int, front: Bool) {
            let sec = sections[ringIndex]
            let ring = rings[ringIndex]
            let centre = Vec3(sec.x, sec.y, sec.z)
            let nrm = Vec3(0, 0, front ? 1 : -1)
            let start = UInt32(vertices.count)
            vertices.append(GeoVertex(position: centre, normal: nrm, uv: Vec2(0.5, 0.5), tangent: Vec4(1, 0, 0, 1)))
            for k in 0..<segs {
                let u = 0.5 + (ring[k].x - sec.x) / (2 * max(sec.halfWidth, 1e-4))
                let v = 0.5 + (ring[k].y - sec.y) / (2 * max(sec.halfHeight, 1e-4))
                vertices.append(GeoVertex(position: ring[k], normal: nrm, uv: Vec2(u, v), tangent: Vec4(1, 0, 0, 1)))
            }
            for k in 0..<segs {
                let k1 = (k + 1) % segs
                if front {
                    addTriangle(start, start + UInt32(1 + k), start + UInt32(1 + k1))
                } else {
                    addTriangle(start, start + UInt32(1 + k1), start + UInt32(1 + k))
                }
            }
        }
        if capStart { cap(0, front: false) }
        if capEnd { cap(n - 1, front: true) }
    }

    /// Surface of revolution around an axis. The profile is (radius, axial offset) relative to
    /// `center`, traversed from the low end of the axis to the high end so a closed solid outline
    /// (centre -> outer wall -> top centre) gets outward normals. A profile point with radius 0
    /// closes the surface at that end. Bends sharper than 60 degrees stay crisp. `profileSubdivisions`
    /// inserts smoothly interpolated profile points along gentle bends for a dense, smooth surface.
    mutating func addLathe(center: Vec3, profile inputProfile: [LathePoint], segments: Int = 24, axis: CylinderAxis = .y, profileSubdivisions: Int = 1) {
        let profile = refineLatheProfile(inputProfile, subdivisions: profileSubdivisions)
        guard profile.count >= 2 else { return }
        let segs = max(3, segments)
        func pos(_ r: Float, _ t: Float, _ angle: Float) -> Vec3 {
            let ca = fcos(angle), sa = fsin(angle)
            switch axis {
            case .y: return Vec3(center.x + ca * r, center.y + t, center.z + sa * r)
            case .x: return Vec3(center.x + t, center.y + ca * r, center.z + sa * r)
            case .z: return Vec3(center.x + ca * r, center.y + sa * r, center.z + t)
            }
        }
        // Direction in world space from radial and axial components.
        func dir(_ radial: Float, _ axial: Float, _ angle: Float) -> Vec3 {
            let ca = fcos(angle), sa = fsin(angle)
            switch axis {
            case .y: return Vec3(ca * radial, axial, sa * radial)
            case .x: return Vec3(axial, ca * radial, sa * radial)
            case .z: return Vec3(ca * radial, sa * radial, axial)
            }
        }
        // Direction around the axis (increasing angle).
        func aroundDir(_ angle: Float) -> Vec3 {
            let ca = fcos(angle), sa = fsin(angle)
            switch axis {
            case .y: return Vec3(-sa, 0, ca)
            case .x: return Vec3(0, -sa, ca)
            case .z: return Vec3(-sa, ca, 0)
            }
        }
        // Outward normal of each profile segment in the (r, t) plane.
        var segNormals: [(nr: Float, nt: Float)] = []
        segNormals.reserveCapacity(profile.count - 1)
        for j in 0..<(profile.count - 1) {
            let dr = profile[j + 1].r - profile[j].r
            let dt = profile[j + 1].t - profile[j].t
            let l = max(0.0000001, (dr * dr + dt * dt).squareRoot())
            segNormals.append((dt / l, -dr / l))
        }
        // Normal at a profile point for the segment on one side: smoothed across gentle bends.
        func vertexNormal(seg j: Int, point k: Int) -> (nr: Float, nt: Float) {
            if k > 0 && k < profile.count - 1 {
                let a = segNormals[k - 1], b = segNormals[k]
                if a.nr * b.nr + a.nt * b.nt > 0.5 {
                    let nr = a.nr + b.nr, nt = a.nt + b.nt
                    let l = max(0.0000001, (nr * nr + nt * nt).squareRoot())
                    return (nr / l, nt / l)
                }
            }
            return segNormals[j]
        }
        let flip = axis != .y
        for j in 0..<(profile.count - 1) {
            let p0 = profile[j], p1 = profile[j + 1]
            if p0.r < 1e-5 && p1.r < 1e-5 { continue }
            let n0 = vertexNormal(seg: j, point: j)
            let n1 = vertexNormal(seg: j, point: j + 1)
            let base = UInt32(vertices.count)
            let v0 = Float(j) / Float(profile.count - 1), v1 = Float(j + 1) / Float(profile.count - 1)
            for i in 0...segs {
                let ang = Float(i) / Float(segs) * Float.pi * 2
                let u = Float(i) / Float(segs)
                let around = aroundDir(ang)
                vertices.append(GeoVertex(position: pos(p0.r, p0.t, ang), normal: normalize(dir(n0.nr, n0.nt, ang)), uv: Vec2(u, v0), tangent: Vec4(around.x, around.y, around.z, 1)))
                vertices.append(GeoVertex(position: pos(p1.r, p1.t, ang), normal: normalize(dir(n1.nr, n1.nt, ang)), uv: Vec2(u, v1), tangent: Vec4(around.x, around.y, around.z, 1)))
            }
            for i in 0..<segs {
                let a0 = base + UInt32(i * 2), a1 = a0 + 1
                let b0 = base + UInt32((i + 1) * 2), b1 = b0 + 1
                if flip {
                    addTriangle(a0, b0, a1)
                    addTriangle(a1, b0, b1)
                } else {
                    addTriangle(a0, a1, b0)
                    addTriangle(a1, b1, b0)
                }
            }
        }
    }

    /// Torus (ring) around an axis: `majorRadius` to the tube centre, `minorRadius` tube thickness.
    mutating func addTorus(center: Vec3, majorRadius: Float, minorRadius: Float, segments: Int = 28, ringSegments: Int = 14, axis: CylinderAxis = .y) {
        let segs = max(3, segments), rings = max(3, ringSegments)
        let R = max(majorRadius, 0.0001), r = max(minorRadius, 0.0001)
        func radial(_ a: Float) -> Vec3 {
            switch axis {
            case .y: return Vec3(fcos(a), 0, fsin(a))
            case .x: return Vec3(0, fcos(a), fsin(a))
            case .z: return Vec3(fcos(a), fsin(a), 0)
            }
        }
        func axial() -> Vec3 {
            switch axis {
            case .y: return Vec3(0, 1, 0)
            case .x: return Vec3(1, 0, 0)
            case .z: return Vec3(0, 0, 1)
            }
        }
        let av = axial()
        let base = UInt32(vertices.count)
        for i in 0...segs {
            let th = Float(i) / Float(segs) * Float.pi * 2
            let rd = radial(th)
            let ringCentre = center + rd * R
            for j in 0...rings {
                let ph = Float(j) / Float(rings) * Float.pi * 2
                let n = rd * fcos(ph) + av * fsin(ph)
                vertices.append(GeoVertex(
                    position: ringCentre + n * r, normal: n,
                    uv: Vec2(Float(i) / Float(segs), Float(j) / Float(rings)),
                    tangent: Vec4(-rd.z, 0, rd.x, 1)
                ))
            }
        }
        let stride = rings + 1
        let flip = axis != .y
        for i in 0..<segs {
            for j in 0..<rings {
                let a = base + UInt32(i * stride + j)
                let b = base + UInt32((i + 1) * stride + j)
                let c = base + UInt32(i * stride + j + 1)
                let d = base + UInt32((i + 1) * stride + j + 1)
                if flip {
                    addTriangle(a, b, c)
                    addTriangle(b, d, c)
                } else {
                    addTriangle(a, c, b)
                    addTriangle(b, c, d)
                }
            }
        }
    }

    /// Capsule along an axis: a cylinder of length `height` and radius `radius` with hemispherical
    /// caps. Total length along the axis is `height + 2 * radius`.
    mutating func addCapsule(center: Vec3, radius: Float, height: Float, segments: Int = 20, capRings: Int = 6, axis: CylinderAxis = .y) {
        let r = max(radius, 0.0001)
        let half = max(height, 0) * 0.5
        let rings = max(2, capRings)
        var profile: [LathePoint] = []
        profile.reserveCapacity(2 * rings + 2)
        // Bottom hemisphere: pole -> equator.
        for i in 0...rings {
            let a = -Float.pi * 0.5 + Float(i) / Float(rings) * Float.pi * 0.5
            profile.append(LathePoint(r * fcos(a), -half + r * fsin(a)))
        }
        // Top hemisphere: equator -> pole.
        for i in 0...rings {
            let a = Float(i) / Float(rings) * Float.pi * 0.5
            profile.append(LathePoint(r * fcos(a), half + r * fsin(a)))
        }
        addLathe(center: center, profile: profile, segments: segments, axis: axis)
    }

    /// Swept tube along a polyline with a round cross-section: pipes, roll bars, cables, hoses.
    /// `radius` is constant; both ends are capped with flat discs. `pathSubdivisions` resamples a
    /// bent path with a smooth spline and inserts many intermediate rings.
    mutating func addTube(points inputPoints: [Vec3], radius: Float, segments: Int = 12, caps: Bool = true, pathSubdivisions: Int = 1) {
        let points = refineTubePath(inputPoints, subdivisions: pathSubdivisions)
        guard points.count >= 2 else { return }
        let segs = max(3, segments)
        let r = max(radius, 0.0001)
        let n = points.count
        var tangents: [Vec3] = []
        tangents.reserveCapacity(n)
        for i in 0..<n {
            let a = points[max(i - 1, 0)], b = points[min(i + 1, n - 1)]
            var t = normalize(b - a)
            if length(t) < 0.5 { t = Vec3(0, 0, 1) }
            tangents.append(t)
        }
        // Parallel transport frames so the tube does not twist.
        var normals: [Vec3] = []
        var binormals: [Vec3] = []
        var nrm: Vec3
        let t0 = tangents[0]
        if abs(t0.y) < 0.9 { nrm = normalize(cross(Vec3(0, 1, 0), t0)) } else { nrm = normalize(cross(Vec3(1, 0, 0), t0)) }
        for i in 0..<n {
            let t1 = tangents[i]
            if i > 0 {
                let tPrev = tangents[i - 1]
                let axisV = cross(tPrev, t1)
                let s = length(axisV), c = dot(tPrev, t1)
                if s > 1e-5 {
                    let k = axisV / s
                    let ang = fatan2(s, c)
                    nrm = nrm * fcos(ang) + cross(k, nrm) * fsin(ang) + k * dot(k, nrm) * (1 - fcos(ang))
                }
                nrm = normalize(nrm - t1 * dot(nrm, t1))
                if length(nrm) < 0.5 { nrm = normalize(cross(Vec3(1, 0, 0), t1)) }
            }
            normals.append(nrm)
            binormals.append(normalize(cross(t1, nrm)))
        }
        var total = Float(0)
        var lengths: [Float] = [0]
        for i in 1..<n {
            total += length(points[i] - points[i - 1])
            lengths.append(total)
        }
        let base = UInt32(vertices.count)
        let stride = segs + 1
        for i in 0..<n {
            let vCoord = total > 1e-5 ? lengths[i] / total : 0
            for k in 0...segs {
                let ang = Float(k) / Float(segs) * Float.pi * 2
                let d = normals[i] * fcos(ang) + binormals[i] * fsin(ang)
                vertices.append(GeoVertex(
                    position: points[i] + d * r, normal: d,
                    uv: Vec2(Float(k) / Float(segs), vCoord),
                    tangent: Vec4(binormals[i].x, binormals[i].y, binormals[i].z, 1)
                ))
            }
        }
        for i in 0..<(n - 1) {
            for k in 0..<segs {
                let a = base + UInt32(i * stride + k)
                let b = base + UInt32((i + 1) * stride + k)
                let c = base + UInt32(i * stride + k + 1)
                let d = base + UInt32((i + 1) * stride + k + 1)
                // Checked against the normal: around (+angle) x along (+tangent) = outward.
                addTriangle(a, c, b)
                addTriangle(b, c, d)
            }
        }
        guard caps else { return }
        func cap(at i: Int, normal nrmCap: Vec3, reverse: Bool) {
            let start = UInt32(vertices.count)
            let tan = normals[i]
            vertices.append(GeoVertex(position: points[i], normal: nrmCap, uv: Vec2(0.5, 0.5), tangent: Vec4(tan.x, tan.y, tan.z, 1)))
            for k in 0...segs {
                let ang = Float(k) / Float(segs) * Float.pi * 2
                let d = normals[i] * fcos(ang) + binormals[i] * fsin(ang)
                vertices.append(GeoVertex(
                    position: points[i] + d * r, normal: nrmCap,
                    uv: Vec2(0.5 + fcos(ang) * 0.5, 0.5 + fsin(ang) * 0.5),
                    tangent: Vec4(binormals[i].x, binormals[i].y, binormals[i].z, 1)
                ))
            }
            for k in 0..<segs {
                if reverse {
                    addTriangle(start, start + UInt32(2 + k), start + UInt32(1 + k))
                } else {
                    addTriangle(start, start + UInt32(1 + k), start + UInt32(2 + k))
                }
            }
        }
        cap(at: n - 1, normal: tangents[n - 1], reverse: false)
        cap(at: 0, normal: -tangents[0], reverse: true)
    }
}
