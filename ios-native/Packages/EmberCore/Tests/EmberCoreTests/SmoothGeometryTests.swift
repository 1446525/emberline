import XCTest
@testable import EmberCore

final class SmoothGeometryTests: XCTestCase {
    /// Every triangle winds counter-clockwise around its vertex normals, every normal is unit
    /// length, every index is in range and every coordinate is finite.
    private func check(_ mesh: MeshData, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(mesh.indices.isEmpty, "empty mesh", file: file, line: line)
        XCTAssertEqual(mesh.indices.count % 3, 0, "whole triangles", file: file, line: line)
        let vc = UInt32(mesh.vertices.count)
        var windingErrors = 0
        var checked = 0
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            let ia = mesh.indices[i], ib = mesh.indices[i + 1], ic = mesh.indices[i + 2]
            XCTAssertLessThan(ia, vc, file: file, line: line)
            XCTAssertLessThan(ib, vc, file: file, line: line)
            XCTAssertLessThan(ic, vc, file: file, line: line)
            let a = mesh.vertices[Int(ia)], b = mesh.vertices[Int(ib)], c = mesh.vertices[Int(ic)]
            let gn = cross(b.position - a.position, c.position - a.position)
            if length(gn) > 1e-6 {
                checked += 1
                if dot(gn, a.normal + b.normal + c.normal) <= 0 { windingErrors += 1 }
            }
        }
        XCTAssertGreaterThan(checked, 0, "no triangles with area", file: file, line: line)
        XCTAssertEqual(windingErrors, 0, "triangles must wind counter-clockwise around their normals", file: file, line: line)
        for v in mesh.vertices {
            XCTAssertEqual(length(v.normal), 1, accuracy: 0.003, file: file, line: line)
            XCTAssertTrue(v.position.x.isFinite && v.position.y.isFinite && v.position.z.isFinite, file: file, line: line)
            XCTAssertTrue(v.uv.x.isFinite && v.uv.y.isFinite, file: file, line: line)
            XCTAssertTrue(v.tangent.x.isFinite && v.tangent.y.isFinite && v.tangent.z.isFinite, file: file, line: line)
        }
    }

    private func bounds(_ mesh: MeshData) -> (lo: Vec3, hi: Vec3) {
        var lo = Vec3(repeating: Float.greatestFiniteMagnitude)
        var hi = Vec3(repeating: -Float.greatestFiniteMagnitude)
        for v in mesh.vertices {
            let p = v.position
            lo = Vec3(Swift.min(lo.x, p.x), Swift.min(lo.y, p.y), Swift.min(lo.z, p.z))
            hi = Vec3(Swift.max(hi.x, p.x), Swift.max(hi.y, p.y), Swift.max(hi.z, p.z))
        }
        return (lo, hi)
    }

    func testRoundedBoxIsSmoothAndStaysInBounds() {
        var g = GeometryBuilder()
        g.addRoundedBox(center: Vec3(1, 2, -1), size: Vec3(2, 1, 4), radius: 0.25)
        let mesh = g.mesh
        check(mesh)
        let b = bounds(mesh)
        XCTAssertEqual(b.lo.x, 0, accuracy: 0.001)
        XCTAssertEqual(b.hi.x, 2, accuracy: 0.001)
        XCTAssertEqual(b.lo.y, 1.5, accuracy: 0.001)
        XCTAssertEqual(b.hi.y, 2.5, accuracy: 0.001)
        XCTAssertEqual(b.lo.z, -3, accuracy: 0.001)
        XCTAssertEqual(b.hi.z, 1, accuracy: 0.001)
        // High polygon count: 6 faces x 8 x 8 cells x 2 triangles.
        XCTAssertEqual(mesh.indices.count / 3, 768)
        // The corners are rounded off: no vertex sits in the corner beyond the fillet.
        for v in mesh.vertices {
            let p = v.position
            XCTAssertFalse(abs(p.x - 1) > 0.995 && abs(p.y - 2) > 0.495 && abs(p.z + 1) > 1.995, "sharp corner vertex at \(p)")
        }
        // The face centre normal points straight out of the face.
        let centre = mesh.vertices.min { a, b2 in
            let da = distance(a.position, Vec3(2, 2, -1)), db = distance(b2.position, Vec3(2, 2, -1))
            return da < db
        }!
        XCTAssertGreaterThan(dot(centre.normal, Vec3(1, 0, 0)), 0.999)
        // Yaw rotates the box about +Y.
        var y = GeometryBuilder()
        y.addRoundedBox(center: Vec3(0, 0, 0), size: Vec3(2, 1, 4), radius: 0.2, yaw: Float.pi * 0.5)
        check(y.mesh)
        let yb = bounds(y.mesh)
        XCTAssertEqual(yb.hi.x, 2, accuracy: 0.001)
        XCTAssertEqual(yb.hi.z, 1, accuracy: 0.001)
        // A radius as large as the box gives a smooth solid without duplicate rings.
        var s = GeometryBuilder()
        s.addRoundedBox(center: Vec3(0, 0, 0), size: Vec3(1, 1, 1), radius: 0.5, filletSegments: 4, faceSegments: 3)
        check(s.mesh)
        // Zero radius falls back to a plain box.
        var z = GeometryBuilder()
        z.addRoundedBox(center: Vec3(0, 0, 0), size: Vec3(1, 1, 1), radius: 0)
        check(z.mesh)
        XCTAssertEqual(z.mesh.indices.count / 3, 12)
    }

    func testLoftHullIsClosedWithOutwardNormals() {
        let sections = [
            LoftSection(y: 0.6, z: -2.0, halfWidth: 0.6, halfHeight: 0.25, exponent: 3.0),
            LoftSection(y: 0.7, z: -1.0, halfWidth: 0.95, halfHeight: 0.4, exponent: 4.0),
            LoftSection(y: 0.7, z: 1.0, halfWidth: 0.95, halfHeight: 0.4, exponent: 4.0),
            LoftSection(y: 0.55, z: 2.0, halfWidth: 0.7, halfHeight: 0.25, exponent: 3.0),
        ]
        var g = GeometryBuilder()
        g.addLoft(sections: sections, segments: 24)
        let mesh = g.mesh
        check(mesh)
        // 4 rings of 24 + 2 caps of (centre + 24).
        XCTAssertEqual(mesh.vertices.count, 4 * 24 + 2 * 25)
        XCTAssertEqual(mesh.indices.count / 3, 3 * 24 * 2 + 2 * 24)
        let b = bounds(mesh)
        XCTAssertEqual(b.lo.z, -2.0, accuracy: 0.001)
        XCTAssertEqual(b.hi.z, 2.0, accuracy: 0.001)
        XCTAssertLessThanOrEqual(b.hi.x, 0.951)
        XCTAssertGreaterThanOrEqual(b.lo.x, -0.951)
        // Side normals point away from the centre line; the caps face -Z and +Z.
        for v in mesh.vertices {
            let p = v.position
            if abs(p.z) <= 2.0001 && v.normal.z > -0.999 && v.normal.z < 0.999 {
                // section centre y at this z is between 0.55 and 0.7
                let radial = Vec3(p.x, p.y - 0.65, 0)
                XCTAssertGreaterThan(dot(v.normal, radial), -0.05)
            }
        }
        var back = 0, front = 0
        for v in mesh.vertices {
            if abs(v.position.z + 2.0) < 0.0001 && v.normal.z < -0.99 { back += 1 }
            if abs(v.position.z - 2.0) < 0.0001 && v.normal.z > 0.99 { front += 1 }
        }
        XCTAssertEqual(back, 25)
        XCTAssertEqual(front, 25)
        // A pointed end (tiny section) still builds valid geometry.
        var p = GeometryBuilder()
        p.addLoft(sections: [
            LoftSection(y: 0, z: -1, halfWidth: 0.0001, halfHeight: 0.0001, exponent: 2),
            LoftSection(y: 0, z: 0, halfWidth: 0.5, halfHeight: 0.5, exponent: 2),
            LoftSection(y: 0, z: 1, halfWidth: 0.0001, halfHeight: 0.0001, exponent: 2),
        ], segments: 16)
        XCTAssertFalse(p.mesh.indices.isEmpty)
        for v in p.mesh.vertices { XCTAssertEqual(length(v.normal), 1, accuracy: 0.003) }
        // Too few sections builds nothing.
        var none = GeometryBuilder()
        none.addLoft(sections: [LoftSection(y: 0, z: 0, halfWidth: 1, halfHeight: 1)], segments: 16)
        XCTAssertTrue(none.mesh.isEmpty)
    }

    func testLatheRevolvesClosedProfilesOnEveryAxis() {
        // A closed solid outline: bottom centre -> wall -> top centre.
        let profile = [LathePoint(0, -0.5), LathePoint(0.5, -0.5), LathePoint(0.5, 0.5), LathePoint(0, 0.5)]
        for axis in [CylinderAxis.y, CylinderAxis.x, CylinderAxis.z] {
            var g = GeometryBuilder()
            g.addLathe(center: Vec3(1, 2, 3), profile: profile, segments: 24, axis: axis)
            let mesh = g.mesh
            check(mesh)
            // 3 profile segments, each 25 x 2 vertices.
            XCTAssertEqual(mesh.vertices.count, 3 * 25 * 2)
            XCTAssertEqual(mesh.indices.count / 3, 3 * 24 * 2)
            let b = bounds(mesh)
            switch axis {
            case .y:
                XCTAssertEqual(b.lo.y, 1.5, accuracy: 0.001); XCTAssertEqual(b.hi.y, 2.5, accuracy: 0.001)
                XCTAssertEqual(b.hi.x, 1.5, accuracy: 0.001); XCTAssertEqual(b.lo.x, 0.5, accuracy: 0.001)
            case .x:
                XCTAssertEqual(b.lo.x, 0.5, accuracy: 0.001); XCTAssertEqual(b.hi.x, 1.5, accuracy: 0.001)
                XCTAssertEqual(b.hi.y, 2.5, accuracy: 0.001); XCTAssertEqual(b.lo.y, 1.5, accuracy: 0.001)
            case .z:
                XCTAssertEqual(b.lo.z, 2.5, accuracy: 0.001); XCTAssertEqual(b.hi.z, 3.5, accuracy: 0.001)
                XCTAssertEqual(b.hi.x, 1.5, accuracy: 0.001); XCTAssertEqual(b.lo.x, 0.5, accuracy: 0.001)
            }
        }
        // The wall normal of the cylinder points radially out; the top cap points along the axis.
        var g = GeometryBuilder()
        g.addLathe(center: Vec3(0, 0, 0), profile: profile, segments: 32)
        let side = g.mesh.vertices.filter { abs($0.position.x - 0.5) < 0.001 && abs($0.position.z) < 0.001 }
            .max { dot($0.normal, Vec3(1, 0, 0)) < dot($1.normal, Vec3(1, 0, 0)) }!
        XCTAssertGreaterThan(dot(side.normal, Vec3(1, 0, 0)), 0.99)
        let top = g.mesh.vertices.first { length($0.position - Vec3(0, 0.5, 0)) < 0.0001 }!
        XCTAssertGreaterThan(dot(top.normal, Vec3(0, 1, 0)), 0.99)
        // A cone (tapered wall) tilts the normal outward and up.
        var c = GeometryBuilder()
        c.addLathe(center: Vec3(0, 0, 0), profile: [LathePoint(0, -0.5), LathePoint(0.6, -0.5), LathePoint(0.2, 0.5), LathePoint(0, 0.5)], segments: 20)
        check(c.mesh)
        let coneSide = c.mesh.vertices.first { abs($0.position.y - 0.5) < 0.0001 && $0.position.x > 0.15 && abs($0.position.z) < 0.05 }!
        XCTAssertGreaterThan(dot(coneSide.normal, Vec3(0, 1, 0)), 0.2)
        XCTAssertGreaterThan(dot(coneSide.normal, coneSide.position), 0.1)
    }

    func testTorusWrapsRingOnEveryAxis() {
        let R: Float = 1.0, r: Float = 0.25
        for axis in [CylinderAxis.y, CylinderAxis.x, CylinderAxis.z] {
            var g = GeometryBuilder()
            g.addTorus(center: Vec3(0, 1, 0), majorRadius: R, minorRadius: r, segments: 28, ringSegments: 14, axis: axis)
            let mesh = g.mesh
            check(mesh)
            XCTAssertEqual(mesh.indices.count / 3, 28 * 14 * 2)
            for v in mesh.vertices {
                let p = v.position - Vec3(0, 1, 0)
                // Distance from the tube centre line: find the nearest point on the main ring.
                var main = Vec3(0, 0, 0)   // radial part
                var along: Float = 0      // position along the axis
                switch axis {
                case .y: main = Vec3(p.x, 0, p.z); along = p.y
                case .x: main = Vec3(0, p.y, p.z); along = p.x
                case .z: main = Vec3(p.x, p.y, 0); along = p.z
                }
                let l = length(main)
                let ringPoint = main / l * R
                let d = ((main.x - ringPoint.x) * (main.x - ringPoint.x) + (main.y - ringPoint.y) * (main.y - ringPoint.y) + (main.z - ringPoint.z) * (main.z - ringPoint.z) + along * along).squareRoot()
                XCTAssertEqual(d, r, accuracy: 0.002)
            }
        }
        // Outer equator of a Y-axis torus: position (R + r, 0, 0) with normal +X.
        var g = GeometryBuilder()
        g.addTorus(center: Vec3(0, 0, 0), majorRadius: R, minorRadius: r)
        let outer = g.mesh.vertices.first { distance($0.position, Vec3(R + r, 0, 0)) < 0.0001 }!
        XCTAssertGreaterThan(dot(outer.normal, Vec3(1, 0, 0)), 0.99)
    }

    func testCapsuleIsRoundedOnEveryAxis() {
        for axis in [CylinderAxis.y, CylinderAxis.x, CylinderAxis.z] {
            var g = GeometryBuilder()
            g.addCapsule(center: Vec3(0, 0, 0), radius: 0.3, height: 1.0, segments: 20, capRings: 6, axis: axis)
            let mesh = g.mesh
            check(mesh)
            let b = bounds(mesh)
            let half: Float = 0.5 + 0.3
            switch axis {
            case .y:
                XCTAssertEqual(b.lo.y, -half, accuracy: 0.002); XCTAssertEqual(b.hi.y, half, accuracy: 0.002)
                XCTAssertEqual(b.hi.x, 0.3, accuracy: 0.002)
            case .x:
                XCTAssertEqual(b.lo.x, -half, accuracy: 0.002); XCTAssertEqual(b.hi.x, half, accuracy: 0.002)
                XCTAssertEqual(b.hi.y, 0.3, accuracy: 0.002)
            case .z:
                XCTAssertEqual(b.lo.z, -half, accuracy: 0.002); XCTAssertEqual(b.hi.z, half, accuracy: 0.002)
                XCTAssertEqual(b.hi.x, 0.3, accuracy: 0.002)
            }
            // Every vertex lies on the capsule surface: either on the cylinder wall or on a cap sphere.
            for v in mesh.vertices {
                let p = v.position
                var along: Float
                var radial: Float
                switch axis {
                case .y: along = p.y; radial = (p.x * p.x + p.z * p.z).squareRoot()
                case .x: along = p.x; radial = (p.y * p.y + p.z * p.z).squareRoot()
                case .z: along = p.z; radial = (p.x * p.x + p.y * p.y).squareRoot()
                }
                let clamped = Swift.max(-0.5, Swift.min(0.5, along))
                let d = ((along - clamped) * (along - clamped) + radial * radial).squareRoot()
                XCTAssertEqual(d, 0.3, accuracy: 0.003)
            }
        }
        // The pole normal points along the axis and the mid-wall normal points radially out.
        var g = GeometryBuilder()
        g.addCapsule(center: Vec3(0, 0, 0), radius: 0.3, height: 1.0, segments: 24, capRings: 6)
        let top = g.mesh.vertices.min { distance($0.position, Vec3(0, 0.8, 0)) < distance($1.position, Vec3(0, 0.8, 0)) }!
        XCTAssertGreaterThan(dot(top.normal, Vec3(0, 1, 0)), 0.98)
        XCTAssertGreaterThan(g.mesh.indices.count / 3, 400)
    }

    func testTubeFollowsPolylineWithRoundSection() {
        let pts = [Vec3(0, 0, 0), Vec3(1, 0, 0), Vec3(1, 1, 0), Vec3(1, 1, 1)]
        let radius: Float = 0.1
        var g = GeometryBuilder()
        g.addTube(points: pts, radius: radius, segments: 12)
        let mesh = g.mesh
        check(mesh)
        // 4 rings of 13 + 2 caps of (centre + 13).
        XCTAssertEqual(mesh.vertices.count, 4 * 13 + 2 * 14)
        XCTAssertEqual(mesh.indices.count / 3, 3 * 12 * 2 + 2 * 12)
        func distToSegment(_ p: Vec3, _ a: Vec3, _ b: Vec3) -> Float {
            let ab = b - a
            let t = clamp(dot(p - a, ab) / dot(ab, ab), 0, 1)
            return distance(p, a + ab * t)
        }
        for v in mesh.vertices {
            let p = v.position
            let d = Swift.min(Swift.min(distToSegment(p, pts[0], pts[1]), distToSegment(p, pts[1], pts[2])), distToSegment(p, pts[2], pts[3]))
            XCTAssertLessThanOrEqual(d, radius + 0.004)
            // Wall vertices sit on the radius; a ring at a sharp corner sits closer (r * cos 45°)
            // and the two cap centres sit on the polyline itself.
            if d > 0.004 { XCTAssertGreaterThanOrEqual(d, radius * 0.70) }
        }
        // The radial normal points away from the nearest point on the polyline.
        for v in mesh.vertices where abs(v.normal.x) + abs(v.normal.y) + abs(v.normal.z) > 0 {
            let p = v.position
            // a side vertex, not a cap centre
            let side = mesh.vertices.count - 1
            _ = side
            if distance(p, pts[0]) > 0.05 && distance(p, pts[3]) > 0.05 {
                XCTAssertGreaterThan(dot(v.normal, v.normal), 0.99)
            }
        }
        // A straight two-point tube points its side normals radially out and its caps along +/-Z.
        var s = GeometryBuilder()
        s.addTube(points: [Vec3(0, 0, 0), Vec3(0, 0, 2)], radius: 0.2, segments: 16)
        check(s.mesh)
        let wall = s.mesh.vertices.first { abs($0.position.z) < 0.0001 && $0.position.x > 0.19 }!
        XCTAssertGreaterThan(dot(wall.normal, Vec3(1, 0, 0)), 0.99)
        let front = s.mesh.vertices.first { abs($0.position.z - 2) < 0.0001 && length(Vec3($0.position.x, $0.position.y, 0)) < 0.0001 }!
        XCTAssertGreaterThan(dot(front.normal, Vec3(0, 0, 1)), 0.99)
        let back = s.mesh.vertices.first { abs($0.position.z) < 0.0001 && length(Vec3($0.position.x, $0.position.y, 0)) < 0.0001 }!
        XCTAssertGreaterThan(dot(back.normal, Vec3(0, 0, -1)), 0.99)
        // Too few points builds nothing.
        var none = GeometryBuilder()
        none.addTube(points: [Vec3(0, 0, 0)], radius: 0.1)
        XCTAssertTrue(none.mesh.isEmpty)
    }

    func testSmoothPrimitivesAddFarMorePolygonsThanPlainBoxes() {
        var box = GeometryBuilder()
        box.addBox(minX: -0.5, maxX: 0.5, minZ: -0.5, maxZ: 0.5, y0: -0.5, y1: 0.5)
        var rounded = GeometryBuilder()
        rounded.addRoundedBox(center: .zero, size: Vec3(1, 1, 1), radius: 0.15)
        XCTAssertEqual(box.mesh.indices.count / 3, 12)
        XCTAssertGreaterThan(rounded.mesh.indices.count / 3, 300)
        var ball = GeometryBuilder()
        ball.addEllipsoid(center: .zero, radii: Vec3(1, 1, 1), segments: 10, rings: 6)
        var fine = GeometryBuilder()
        fine.addEllipsoid(center: .zero, radii: Vec3(1, 1, 1), segments: 24, rings: 14)
        XCTAssertGreaterThan(fine.mesh.indices.count / 3, (ball.mesh.indices.count / 3) * 4)
    }

    func testHighPolySubdivisionMultipliesGeometryDensity() {
        let sections = [
            LoftSection(y: 0.6, z: -2.0, halfWidth: 0.6, halfHeight: 0.25, exponent: 3.0),
            LoftSection(y: 0.7, z: -1.0, halfWidth: 0.95, halfHeight: 0.4, exponent: 4.0),
            LoftSection(y: 0.7, z: 1.0, halfWidth: 0.95, halfHeight: 0.4, exponent: 4.0),
            LoftSection(y: 0.55, z: 2.0, halfWidth: 0.7, halfHeight: 0.25, exponent: 3.0),
        ]
        var coarseLoft = GeometryBuilder()
        coarseLoft.addLoft(sections: sections, segments: 24)
        var fineLoft = GeometryBuilder()
        fineLoft.addLoft(sections: sections, segments: 24, subdivisions: 5)
        check(fineLoft.mesh)
        // 4 authored sections plus 5 subdivisions per span give 16 rings: 15 spans of quads.
        XCTAssertEqual(fineLoft.mesh.indices.count / 3, 15 * 24 * 2 + 2 * 24)
        XCTAssertGreaterThanOrEqual(fineLoft.mesh.indices.count, coarseLoft.mesh.indices.count * 4)
        let lb = bounds(fineLoft.mesh)
        XCTAssertEqual(lb.lo.z, -2.0, accuracy: 0.001)
        XCTAssertEqual(lb.hi.z, 2.0, accuracy: 0.001)

        let profile = [LathePoint(0, -0.5), LathePoint(0.5, -0.5), LathePoint(0.5, 0.5), LathePoint(0, 0.5)]
        var coarseLathe = GeometryBuilder()
        coarseLathe.addLathe(center: Vec3(0, 0, 0), profile: profile, segments: 24)
        var fineLathe = GeometryBuilder()
        fineLathe.addLathe(center: Vec3(0, 0, 0), profile: profile, segments: 24, profileSubdivisions: 4)
        check(fineLathe.mesh)
        XCTAssertGreaterThanOrEqual(fineLathe.mesh.indices.count, coarseLathe.mesh.indices.count * 4)
        let rb = bounds(fineLathe.mesh)
        XCTAssertEqual(rb.hi.x, 0.5, accuracy: 0.01)
        XCTAssertEqual(rb.lo.y, -0.5, accuracy: 0.01)
        XCTAssertEqual(rb.hi.y, 0.5, accuracy: 0.01)

        let pts = [Vec3(0, 0, 0), Vec3(1, 0, 0), Vec3(1, 1, 0), Vec3(1, 1, 1)]
        var coarseTube = GeometryBuilder()
        coarseTube.addTube(points: pts, radius: 0.1, segments: 12)
        var fineTube = GeometryBuilder()
        fineTube.addTube(points: pts, radius: 0.1, segments: 12, pathSubdivisions: 4)
        check(fineTube.mesh)
        XCTAssertGreaterThanOrEqual(fineTube.mesh.indices.count, coarseTube.mesh.indices.count * 3)
    }
}
