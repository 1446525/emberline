// Ray-traced screen-space reflections: platform-neutral reference math for the Metal
// reflection pass (Emberline/Shaders/Shaders.metal, `ember_ssr_fragment`). The fragment
// shader mirrors these functions step for step; the tests here check the reflection
// vector, the octahedral normal packing used by the G-buffer and the depth-buffer ray
// march on the CPU.
import Foundation

/// Octahedral normal packing: a unit normal stored in two [0, 1] texture channels.
public enum OctahedralNormal {
    /// Packs a unit normal into two [0, 1] values (the same mapping as `ember_oct_encode`).
    public static func encode(_ n: Vec3) -> SIMD2<Float> {
        let l = abs(n.x) + abs(n.y) + abs(n.z)
        let inv: Float = l > 1e-6 ? 1 / l : 0
        let x = n.x * inv
        let y = n.y * inv
        var ex = x
        var ey = y
        if n.z < 0 {
            ex = (1 - abs(y)) * (x >= 0 ? 1 : -1)
            ey = (1 - abs(x)) * (y >= 0 ? 1 : -1)
        }
        return SIMD2<Float>(ex * 0.5 + 0.5, ey * 0.5 + 0.5)
    }

    /// Unpacks two [0, 1] values back into a unit normal (`ember_oct_decode`).
    public static func decode(_ e: SIMD2<Float>) -> Vec3 {
        var x = e.x * 2 - 1
        var y = e.y * 2 - 1
        let z = 1 - abs(x) - abs(y)
        if z < 0 {
            let ox = x
            let oy = y
            x = (1 - abs(oy)) * (ox >= 0 ? 1 : -1)
            y = (1 - abs(ox)) * (oy >= 0 ? 1 : -1)
        }
        return normalize(Vec3(x, y, z))
    }
}

/// Result of a reflection ray that hit scene geometry: texture coordinates (u right, v
/// down) and the distance `t` along the ray in metres.
public struct ReflectionHit: Equatable {
    public var u: Float
    public var v: Float
    public var t: Float

    public init(u: Float, v: Float, t: Float) {
        self.u = u
        self.v = v
        self.t = t
    }
}

/// Reference implementation of the reflection ray march. The constants and the step
/// pattern match `ember_ssr_fragment` in Shaders.metal.
public enum ReflectionTrace {
    public static let maxSteps = 28
    public static let maxDistance: Float = 38
    public static let thicknessBase: Float = 0.18
    /// Thickness grows with the view depth at the same rate as the march step, so a forward
    /// ray cannot step over a surface without the crossing test accepting it.
    public static let thicknessScale: Float = 0.16
    public static let farPlane: Float = 3500
    public static let stepStart: Float = 0.10
    public static let stepBase: Float = 0.08
    public static let stepGrowth: Float = 0.16
    public static let minViewZ: Float = 0.05

    /// Reflects an incoming ray direction (pointing towards the surface) about a unit normal.
    public static func reflect(incoming: Vec3, normal: Vec3) -> Vec3 {
        incoming - 2 * dot(incoming, normal) * normal
    }

    /// Projects a world point to texture coordinates (u right, v down) and linear view
    /// depth. Returns nil when the point is behind the camera.
    public static func project(_ point: Vec3, eye: Vec3, forward: Vec3, viewProjection: Mat4) -> (u: Float, v: Float, viewZ: Float)? {
        let clip = viewProjection * Vec4(point.x, point.y, point.z, 1)
        guard clip.w > 0.001 else { return nil }
        let ndcX = clip.x / clip.w
        let ndcY = clip.y / clip.w
        return (ndcX * 0.5 + 0.5, 0.5 - ndcY * 0.5, dot(point - eye, forward))
    }

    /// Marches one reflection ray against a linear depth buffer. `origin` is the surface
    /// point (already lifted along the normal). `sample` returns the linear view depth in
    /// metres and the world normal at a texture coordinate, or nil off screen.
    public static func trace(origin: Vec3, direction: Vec3, eye: Vec3, forward: Vec3, viewProjection: Mat4,
                             far: Float = ReflectionTrace.farPlane, maxSteps: Int = ReflectionTrace.maxSteps,
                             maxDistance: Float = ReflectionTrace.maxDistance,
                             thicknessBase: Float = ReflectionTrace.thicknessBase,
                             thicknessScale: Float = ReflectionTrace.thicknessScale,
                             sample: (Float, Float) -> (depth: Float, normal: Vec3)?) -> ReflectionHit? {
        let dir = normalize(direction)
        let dirViewZ = dot(dir, forward)
        let originViewZ = dot(origin - eye, forward)
        var t = stepStart
        var tPrev: Float = 0
        var prevDelta: Float = -1
        var hasPrev = false
        for _ in 0..<maxSteps {
            if t > maxDistance { break }
            let pos = origin + dir * t
            let rayZ = originViewZ + dirViewZ * t
            if rayZ <= minViewZ { break }
            guard let p = project(pos, eye: eye, forward: forward, viewProjection: viewProjection) else { break }
            if p.u < 0 || p.u > 1 || p.v < 0 || p.v > 1 { break }
            var delta: Float = -1
            if let s = sample(p.u, p.v) {
                let sceneZ = s.depth * far
                delta = rayZ - sceneZ
                let thickness = thicknessBase + thicknessScale * rayZ
                // A hit is a crossing: the ray was in front of the scene at the previous
                // step and is behind it now (within the thickness), on a front face.
                if hasPrev && delta > 0 && delta <= thickness && prevDelta <= 0 && dot(s.normal, dir) < 0 {
                    // Bisect between the previous step and this one for a clean hit point.
                    var a = tPrev
                    var b = t
                    for _ in 0..<4 {
                        let m = 0.5 * (a + b)
                        let pm = origin + dir * m
                        guard let q = project(pm, eye: eye, forward: forward, viewProjection: viewProjection),
                              let sm = sample(q.u, q.v) else { break }
                        let dM = (originViewZ + dirViewZ * m) - sm.depth * far
                        if dM > 0 { b = m } else { a = m }
                    }
                    let hp = origin + dir * b
                    guard let h = project(hp, eye: eye, forward: forward, viewProjection: viewProjection) else { return nil }
                    return ReflectionHit(u: clamp(h.u, 0, 1), v: clamp(h.v, 0, 1), t: b)
                }
            }
            prevDelta = delta
            tPrev = t
            hasPrev = true
            t += max(0.06, stepBase + t * stepGrowth)
        }
        return nil
    }
}
