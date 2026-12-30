// CPU-side mesh builder and GPU mesh wrapper.
import Foundation
import Metal
import EmberCore

struct MeshBuilder {
    private(set) var vertices: [EmberVertex] = []
    private(set) var indices: [UInt32] = []

    var isEmpty: Bool { indices.isEmpty }

    mutating func addQuad(_ p0: Vec3, _ p1: Vec3, _ p2: Vec3, _ p3: Vec3,
                          normal: Vec3, tangent: Vec3,
                          uv0: SIMD2<Float>, uv1: SIMD2<Float>, uv2: SIMD2<Float>, uv3: SIMD2<Float>) {
        let base = UInt32(vertices.count)
        let tan = SIMD4<Float>(tangent.x, tangent.y, tangent.z, 1)
        vertices.append(EmberVertex(position: p0, normal: normal, uv: uv0, tangent: tan))
        vertices.append(EmberVertex(position: p1, normal: normal, uv: uv1, tangent: tan))
        vertices.append(EmberVertex(position: p2, normal: normal, uv: uv2, tangent: tan))
        vertices.append(EmberVertex(position: p3, normal: normal, uv: uv3, tangent: tan))
        indices.append(base)
        indices.append(base + 1)
        indices.append(base + 2)
        indices.append(base)
        indices.append(base + 2)
        indices.append(base + 3)
    }

    /// Horizontal quad facing up. UVs are world x/z times `uvScale`.
    mutating func addHorizontalQuad(minX: Float, maxX: Float, minZ: Float, maxZ: Float, y: Float, uvScale: Float) {
        let u0 = minX * uvScale, u1 = maxX * uvScale
        let v0 = minZ * uvScale, v1 = maxZ * uvScale
        addQuad(
            Vec3(minX, y, maxZ), Vec3(maxX, y, maxZ), Vec3(maxX, y, minZ), Vec3(minX, y, minZ),
            normal: Vec3(0, 1, 0), tangent: Vec3(1, 0, 0),
            uv0: SIMD2(u0, v1), uv1: SIMD2(u1, v1), uv2: SIMD2(u1, v0), uv3: SIMD2(u0, v0)
        )
    }

    /// Vertical wall. `center` is the wall midpoint on the ground plane; `right` is the unit
    /// direction of increasing U. V runs from 0 at the top of the wall to `vMax` at the base.
    mutating func addWall(center: Vec3, right: Vec3, normal: Vec3, width: Float, height: Float,
                          uMax: Float, vMax: Float, baseY: Float = 0) {
        let half = right * (width * 0.5)
        let a = Vec3(center.x - half.x, baseY, center.z - half.z)
        let b = Vec3(center.x + half.x, baseY, center.z + half.z)
        let c = Vec3(b.x, baseY + height, b.z)
        let d = Vec3(a.x, baseY + height, a.z)
        addQuad(a, b, c, d, normal: normal, tangent: right,
                uv0: SIMD2(0, vMax), uv1: SIMD2(uMax, vMax), uv2: SIMD2(uMax, 0), uv3: SIMD2(0, 0))
    }

    /// Solid axis-aligned box (four walls, top and bottom) with 0..1 UVs. Used for
    /// containers and the player model, which use flat material colours.
    mutating func addBox(centerX: Float, centerZ: Float, width: Float, depth: Float, y0: Float, height: Float) {
        let hw = width * 0.5, hd = depth * 0.5
        addWall(center: Vec3(centerX, 0, centerZ - hd), right: Vec3(-1, 0, 0), normal: Vec3(0, 0, -1), width: width, height: height, uMax: 1, vMax: 1, baseY: y0)
        addWall(center: Vec3(centerX, 0, centerZ + hd), right: Vec3(1, 0, 0), normal: Vec3(0, 0, 1), width: width, height: height, uMax: 1, vMax: 1, baseY: y0)
        addWall(center: Vec3(centerX + hw, 0, centerZ), right: Vec3(0, 0, -1), normal: Vec3(1, 0, 0), width: depth, height: height, uMax: 1, vMax: 1, baseY: y0)
        addWall(center: Vec3(centerX - hw, 0, centerZ), right: Vec3(0, 0, 1), normal: Vec3(-1, 0, 0), width: depth, height: height, uMax: 1, vMax: 1, baseY: y0)
        addHorizontalQuad(minX: centerX - hw, maxX: centerX + hw, minZ: centerZ - hd, maxZ: centerZ + hd, y: y0 + height, uvScale: 1)
        addHorizontalQuad(minX: centerX - hw, maxX: centerX + hw, minZ: centerZ - hd, maxZ: centerZ + hd, y: y0, uvScale: 1)
    }
}

struct StaticMesh {
    let vertexBuffer: MTLBuffer
    let indexBuffer: MTLBuffer
    let indexCount: Int
}

enum MeshFactory {
    static func makeMesh(_ builder: MeshBuilder, device: MTLDevice) -> StaticMesh? {
        guard !builder.indices.isEmpty else { return nil }
        let vertices = builder.vertices
        let indices = builder.indices
        let vb: MTLBuffer? = vertices.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return nil }
            return device.makeBuffer(bytes: base, length: raw.count, options: .storageModeShared)
        }
        let ib: MTLBuffer? = indices.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return nil }
            return device.makeBuffer(bytes: base, length: raw.count, options: .storageModeShared)
        }
        guard let vertexBuffer = vb, let indexBuffer = ib else { return nil }
        return StaticMesh(vertexBuffer: vertexBuffer, indexBuffer: indexBuffer, indexCount: indices.count)
    }
}
