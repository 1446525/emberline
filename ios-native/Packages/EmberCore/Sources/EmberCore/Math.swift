// Core math for the native EMBERLINE rebuild.
// Uses SIMD types from the Swift standard library only (no `simd` module), so the
// logic packages build and test on Linux as well as on iOS and macOS.
import Foundation

public typealias Vec3 = SIMD3<Float>
public typealias Vec4 = SIMD4<Float>

// MARK: - Scalar helpers

@inlinable public func fsin(_ x: Float) -> Float { Float(sin(Double(x))) }
@inlinable public func fcos(_ x: Float) -> Float { Float(cos(Double(x))) }
@inlinable public func ftan(_ x: Float) -> Float { Float(tan(Double(x))) }
@inlinable public func fatan2(_ y: Float, _ x: Float) -> Float { Float(atan2(Double(y), Double(x))) }

@inlinable public func clamp(_ v: Float, _ lo: Float, _ hi: Float) -> Float {
    v < lo ? lo : (v > hi ? hi : v)
}

@inlinable public func lerp(_ a: Float, _ b: Float, _ t: Float) -> Float {
    a + (b - a) * t
}

@inlinable public func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
    if edge0 == edge1 { return x < edge0 ? 0 : 1 }
    let t = clamp((x - edge0) / (edge1 - edge0), 0, 1)
    return t * t * (3 - 2 * t)
}

// MARK: - Vector helpers

@inlinable public func dot(_ a: Vec3, _ b: Vec3) -> Float {
    a.x * b.x + a.y * b.y + a.z * b.z
}

@inlinable public func cross(_ a: Vec3, _ b: Vec3) -> Vec3 {
    Vec3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}

@inlinable public func length(_ v: Vec3) -> Float {
    dot(v, v).squareRoot()
}

@inlinable public func normalize(_ v: Vec3) -> Vec3 {
    let l = length(v)
    return l > 1e-6 ? v / l : Vec3(0, 0, 0)
}

@inlinable public func distance(_ a: Vec3, _ b: Vec3) -> Float {
    length(a - b)
}

// MARK: - 4x4 matrix (column-major, Metal clip space: z in [0, 1])

public struct Mat4: Equatable {
    public var c0: Vec4
    public var c1: Vec4
    public var c2: Vec4
    public var c3: Vec4

    public init(_ c0: Vec4, _ c1: Vec4, _ c2: Vec4, _ c3: Vec4) {
        self.c0 = c0
        self.c1 = c1
        self.c2 = c2
        self.c3 = c3
    }

    public static let zero = Mat4(Vec4(0, 0, 0, 0), Vec4(0, 0, 0, 0), Vec4(0, 0, 0, 0), Vec4(0, 0, 0, 0))

    public static let identity = Mat4(Vec4(1, 0, 0, 0), Vec4(0, 1, 0, 0), Vec4(0, 0, 1, 0), Vec4(0, 0, 0, 1))

    public static func translation(_ t: Vec3) -> Mat4 {
        Mat4(Vec4(1, 0, 0, 0), Vec4(0, 1, 0, 0), Vec4(0, 0, 1, 0), Vec4(t.x, t.y, t.z, 1))
    }

    /// Rotation about the Y axis. Maps +Z to (sin a, 0, cos a).
    public static func rotationY(_ a: Float) -> Mat4 {
        let c = fcos(a), s = fsin(a)
        return Mat4(Vec4(c, 0, -s, 0), Vec4(0, 1, 0, 0), Vec4(s, 0, c, 0), Vec4(0, 0, 0, 1))
    }

    /// Rotation about the X axis. Maps +Y to (0, cos a, sin a) and +Z to (0, -sin a, cos a).
    public static func rotationX(_ a: Float) -> Mat4 {
        let c = fcos(a), s = fsin(a)
        return Mat4(Vec4(1, 0, 0, 0), Vec4(0, c, s, 0), Vec4(0, -s, c, 0), Vec4(0, 0, 0, 1))
    }

    /// Rotation about the Z axis. Maps +X to (cos a, sin a, 0).
    public static func rotationZ(_ a: Float) -> Mat4 {
        let c = fcos(a), s = fsin(a)
        return Mat4(Vec4(c, s, 0, 0), Vec4(-s, c, 0, 0), Vec4(0, 0, 1, 0), Vec4(0, 0, 0, 1))
    }

    public static func scale(_ s: Vec3) -> Mat4 {
        Mat4(Vec4(s.x, 0, 0, 0), Vec4(0, s.y, 0, 0), Vec4(0, 0, s.z, 0), Vec4(0, 0, 0, 1))
    }

    /// Translation * rotationY * rotationX * rotationZ helper for model parts.
    public static func transform(_ t: Vec3, yaw: Float = 0, pitch: Float = 0, roll: Float = 0) -> Mat4 {
        translation(t) * rotationY(yaw) * rotationX(pitch) * rotationZ(roll)
    }

    public static func * (lhs: Mat4, rhs: Mat4) -> Mat4 {
        Mat4(lhs * rhs.c0, lhs * rhs.c1, lhs * rhs.c2, lhs * rhs.c3)
    }

    public static func * (m: Mat4, v: Vec4) -> Vec4 {
        m.c0 * v.x + m.c1 * v.y + m.c2 * v.z + m.c3 * v.w
    }

    /// Transforms a point (w = 1).
    public func transformPoint(_ p: Vec3) -> Vec3 {
        let r = self * Vec4(p.x, p.y, p.z, 1)
        return Vec3(r.x, r.y, r.z)
    }

    /// Transforms a direction (w = 0).
    public func transformDirection(_ d: Vec3) -> Vec3 {
        let r = self * Vec4(d.x, d.y, d.z, 0)
        return Vec3(r.x, r.y, r.z)
    }

    /// Right-handed perspective projection with a [0, 1] depth range (Metal).
    public static func perspective(fovYRadians: Float, aspect: Float, near: Float, far: Float) -> Mat4 {
        let ys = 1 / ftan(fovYRadians * 0.5)
        let xs = ys / Swift.max(aspect, 0.0001)
        let a = far / (near - far)
        let b = far * near / (near - far)
        return Mat4(
            Vec4(xs, 0, 0, 0),
            Vec4(0, ys, 0, 0),
            Vec4(0, 0, a, -1),
            Vec4(0, 0, b, 0)
        )
    }

    /// Right-handed view matrix.
    public static func lookAt(eye: Vec3, target: Vec3, up: Vec3) -> Mat4 {
        let f = normalize(target - eye)
        let s = normalize(cross(f, up))
        let u = cross(s, f)
        return Mat4(
            Vec4(s.x, u.x, -f.x, 0),
            Vec4(s.y, u.y, -f.y, 0),
            Vec4(s.z, u.z, -f.z, 0),
            Vec4(-dot(s, eye), -dot(u, eye), dot(f, eye), 1)
        )
    }

    /// Right-handed orthographic projection with a [0, 1] depth range, centred on the origin.
    public static func orthographic(halfExtent: Float, near: Float, far: Float) -> Mat4 {
        let n = -near / (far - near)
        let zScale = -1 / (far - near)
        return Mat4(
            Vec4(1 / halfExtent, 0, 0, 0),
            Vec4(0, 1 / halfExtent, 0, 0),
            Vec4(0, 0, zScale, 0),
            Vec4(0, 0, n, 1)
        )
    }
}

// MARK: - Bounds and rays

public struct AABB: Equatable {
    public var lo: Vec3
    public var hi: Vec3

    public init(lo: Vec3, hi: Vec3) {
        self.lo = lo
        self.hi = hi
    }

    /// Box on the ground: centre x/z, size w/d, base height y0, height h.
    public init(x: Float, z: Float, w: Float, d: Float, y0: Float = 0, h: Float) {
        self.lo = Vec3(x - w * 0.5, y0, z - d * 0.5)
        self.hi = Vec3(x + w * 0.5, y0 + h, z + d * 0.5)
    }

    public func contains(x: Float, z: Float, margin: Float = 0) -> Bool {
        x >= lo.x - margin && x <= hi.x + margin && z >= lo.z - margin && z <= hi.z + margin
    }
}

/// Segment test against an AABB. Returns the entry parameter in [0, 1] or nil when the segment misses.
public func segmentAABB(origin: Vec3, target: Vec3, box: AABB) -> Float? {
    let dir = target - origin
    var tmin: Float = 0
    var tmax: Float = 1
    for axis in 0..<3 {
        let o = origin[axis]
        let d = dir[axis]
        let lo = box.lo[axis]
        let hi = box.hi[axis]
        if abs(d) < 1e-7 {
            if o < lo || o > hi { return nil }
            continue
        }
        var t1 = (lo - o) / d
        var t2 = (hi - o) / d
        if t1 > t2 { swap(&t1, &t2) }
        tmin = Swift.max(tmin, t1)
        tmax = Swift.min(tmax, t2)
        if tmin > tmax { return nil }
    }
    return tmin
}
