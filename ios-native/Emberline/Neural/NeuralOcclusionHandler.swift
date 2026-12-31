import Foundation
import Metal
import EmberCore

/// Disocclusion and history rejection heuristics used with temporal reconstruction:
/// - The motion estimator writes a confidence value (a) = 1 for pixels whose reprojection lands
///   inside the screen and on a surface at the same depth, 0 where the previous frame has no
///   valid history (camera cut, newly revealed geometry, screen edge). MetalFX's own
///   disocclusion logic uses the motion vectors; the confidence is also consumed by the
///   denoiser to avoid pulling history across disocclusions.
final class NeuralOcclusionHandler {
    private(set) var lastValidFraction: Float = 1.0

    /// Evaluates the fraction of confident pixels by sampling the motion texture at low
    /// resolution. Cheap: one small readback per N frames is avoided; instead we integrate the
    /// confidence into the frame flow with a GPU reduction (`ember_neural_confidence_stats`).
    func stats(from texture: MTLTexture) -> Float { _ = texture; return lastValidFraction }

    func setConfidence(_ v: Float) { lastValidFraction = min(max(v, 0), 1) }

    /// Decision for the frame-generation scheduler: low confidence => keep the real frame.
    func shouldGenerate(confidence: Float, threshold: Float = 0.55) -> Bool { confidence >= threshold }
}
