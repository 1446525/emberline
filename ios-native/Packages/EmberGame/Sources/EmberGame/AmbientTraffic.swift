// Ambient traffic: AI cars that follow the road polylines in their lane, keep their
// distance, stop for the player and get recycled near the camera when they fall far behind.
import Foundation
import EmberCore
import EmberWorld

public struct TrafficAgent: Equatable {
    /// Index into `CityModel.roads`.
    public var road: Int
    /// Distance along the road polyline (metres).
    public var s: Float
    /// +1 drives with the point order, -1 against it.
    public var direction: Int
    /// Lateral offset to the right of the travel direction (metres).
    public var laneOffset: Float
    /// Preferred cruising speed (m/s).
    public var cruise: Float
}

/// Precomputed lane geometry for every road.
public struct TrafficRoutes {
    public struct Route {
        public let points: [Vec2]
        public let cumulative: [Float]
        public let length: Float
        public let closed: Bool
        public let halfWidth: Float
        public let lanes: Int
    }

    public let routes: [Route]

    public init(city: CityModel) {
        routes = city.roads.map { road in
            var pts = road.points
            if road.closed, let first = pts.first { pts.append(first) }
            var cum: [Float] = [0]
            for i in 1..<max(1, pts.count) {
                let d = pts[i] - pts[i - 1]
                cum.append(cum[i - 1] + (d.x * d.x + d.y * d.y).squareRoot())
            }
            return Route(points: pts, cumulative: cum, length: cum.last ?? 0, closed: road.closed, halfWidth: road.halfWidth, lanes: road.lanes)
        }
    }

    /// Centre-line point and unit tangent (along the point order) at distance `s`.
    public func sample(road: Int, s: Float) -> (point: Vec2, tangent: Vec2) {
        let r = routes[road]
        guard r.points.count >= 2, r.length > 0 else { return (r.points.first ?? Vec2(0, 0), Vec2(0, 1)) }
        var d = s
        if r.closed {
            d = d.truncatingRemainder(dividingBy: r.length)
            if d < 0 { d += r.length }
        } else {
            d = min(max(d, 0), r.length)
        }
        // Binary search the segment.
        var lo = 0, hi = r.cumulative.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if r.cumulative[mid] <= d { lo = mid } else { hi = mid }
        }
        let a = r.points[lo], b = r.points[hi]
        let segLen = max(1e-4, r.cumulative[hi] - r.cumulative[lo])
        let t = (d - r.cumulative[lo]) / segLen
        let dir = b - a
        let len = max(1e-4, (dir.x * dir.x + dir.y * dir.y).squareRoot())
        return (a + dir * t, dir / len)
    }

    /// World pose of an agent: position, heading (forward = (sin h, cos h)).
    public func pose(_ a: TrafficAgent) -> (x: Float, z: Float, heading: Float) {
        let (p, t) = sample(road: a.road, s: a.s)
        let f = t * Float(a.direction)
        // Right of forward (fx, fz) is (-fz, fx) in this game's convention.
        let right = Vec2(-f.y, f.x)
        let q = p + right * a.laneOffset
        return (q.x, q.y, fatan2(f.x, f.y))
    }

    /// Lane offsets for a road (outer lanes first).
    public func laneOffsets(road: Int) -> [Float] {
        let r = routes[road]
        let perSide = max(1, r.lanes / 2)
        let laneWidth = r.halfWidth / Float(perSide)
        return (0..<perSide).map { i in laneWidth * (Float(i) + 0.5) }
    }
}

public enum TrafficAI {
    /// Gap (metres) to the nearest obstacle ahead in the agent's lane, or nil.
    public static func gapAhead(x: Float, z: Float, heading: Float, obstacles: [(x: Float, z: Float, radius: Float)], lookahead: Float) -> Float? {
        let fx = fsin(heading), fz = fcos(heading)
        let rx = -fz, rz = fx
        var best: Float?
        for o in obstacles {
            let dx = o.x - x, dz = o.z - z
            let along = dx * fx + dz * fz
            if along <= 0.5 || along > lookahead { continue }
            let lateral = abs(dx * rx + dz * rz)
            if lateral > 1.6 + o.radius { continue }
            let g = along - o.radius
            if best == nil || g < best! { best = g }
        }
        return best
    }

    /// Target speed given the free-road cruise speed and the gap ahead (IDM-like, simplified).
    public static func targetSpeed(cruise: Float, gap: Float?) -> Float {
        guard let g = gap else { return cruise }
        let stopGap: Float = 3.5
        if g <= stopGap { return 0 }
        return min(cruise, (g - stopGap) * 0.9)
    }

    /// Advances an agent along its road. Open roads U-turn at the ends.
    public static func advance(_ a: inout TrafficAgent, speed: Float, dt: Float, routes: TrafficRoutes) {
        let r = routes.routes[a.road]
        a.s += speed * dt * Float(a.direction)
        if !r.closed {
            if a.s > r.length - 4 { a.s = r.length - 4; a.direction = -1 }
            if a.s < 4 { a.s = 4; a.direction = 1 }
        }
    }
}
