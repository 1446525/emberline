// Converts platform-neutral MeshData (EmberCore) into Metal vertex/index buffers.
import Foundation
import Metal
import EmberCore

struct StaticMesh {
    let vertexBuffer: MTLBuffer
    let indexBuffer: MTLBuffer
    let indexCount: Int
}

enum MeshFactory {
    static func makeMesh(_ data: MeshData, device: MTLDevice) -> StaticMesh? {
        guard !data.indices.isEmpty, !data.vertices.isEmpty else { return nil }
        let vertices = data.vertices
        let indices = data.indices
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

    static func makeMesh(_ builder: GeometryBuilder, device: MTLDevice) -> StaticMesh? {
        makeMesh(builder.mesh, device: device)
    }
}
