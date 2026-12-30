// Volumetric lighting: platform-neutral reference math for the Metal volumetric light pass
// (Emberline/Shaders/Shaders.metal, `ember_volumetric_fragment`). The fragment shader
// marches the view ray to the scene depth in 32 steps, samples the sun shadow map at every
// step and integrates single scattering of sunlight by height fog (Henyey-Greenstein
// phase function, exponential height falloff, exponential transmittance). Air in shadow
// scatters nothing, so the lit parts of the air form visible light shafts. The tests check
// the phase function, the density and the energy of the march on the CPU.
import Foundation

/// Constants, phase function, density and the ray march used by the volumetric light pass.
public enum VolumetricLight {
    public static let intensity: Float = 1.2
    public static let maxDistance: Float = 90
    /// Fog density at height 0 in 1/m.
    public static let density: Float = 0.006
    /// Density falls off as exp(-heightFalloff * height), in 1/m.
    public static let heightFalloff: Float = 0.035
    /// Henyey-Greenstein anisotropy: positive values scatter mostly forward (towards the sun).
    public static let anisotropy: Float = 0.6
    public static let steps = 32
    public static let farPlane: Float = 3500
    /// Depth bias (light clip space) for the shadow map lookup along the ray.
    public static let shadowBias: Float = 0.0015
    public static let minTransmittance: Float = 0.01

    /// Henyey-Greenstein phase function (the same formula as `ember_hg_phase`). `g > 0`
    /// scatters mostly forward, `g = 0` is isotropic (1 / 4π).
    public static func phase(cosTheta: Float, g: Float = VolumetricLight.anisotropy) -> Float {
        let g2 = g * g
        let denom = max(1 + g2 - 2 * g * clamp(cosTheta, -1, 1), 1e-4)
        return Float((1 - Double(g2)) / (4 * Double.pi * pow(Double(denom), 1.5)))
    }

    /// Fog density at a world height: `density * exp(-heightFalloff * max(height, 0))`.
    /// Negative heights (under the street) keep the ground density.
    public static func density(atHeight height: Float,
                               density: Float = VolumetricLight.density,
                               heightFalloff: Float = VolumetricLight.heightFalloff) -> Float {
        density * Float(exp(-Double(heightFalloff) * Double(max(height, 0))))
    }

    /// Marches one view ray through the fog and returns the in-scattered sunlight (HDR
    /// linear, before exposure). `ray` is the camera ray with its forward component equal to
    /// 1 (so `t` is linear view depth in metres) and `maxViewDepth` is the scene view depth
    /// at the pixel (use the far plane for sky). `visibility` returns the sun visibility
    /// (1 = lit, 0 = shadowed) at a world point. Mirrors `ember_volumetric_fragment` step
    /// for step: each step scatters the fraction of light removed from the ray
    /// (`1 - exp(-sigma * ds)`) times visibility and phase, so the march conserves energy
    /// and telescopes to `1 - exp(-tau)` for uniform fog.
    public static func march(eye: Vec3, ray: Vec3, maxViewDepth: Float,
                             sunDirection: Vec3, sunRadiance: Vec3,
                             intensity: Float = VolumetricLight.intensity,
                             maxDistance: Float = VolumetricLight.maxDistance,
                             density: Float = VolumetricLight.density,
                             heightFalloff: Float = VolumetricLight.heightFalloff,
                             anisotropy: Float = VolumetricLight.anisotropy,
                             steps: Int = VolumetricLight.steps,
                             jitter: Float = 0.5,
                             visibility: (Vec3) -> Float) -> Vec3 {
        let tMax = min(maxViewDepth, maxDistance)
        guard tMax > 0.01, steps > 0 else { return Vec3(0, 0, 0) }
        let rayLen = length(ray)
        guard rayLen > 1e-6 else { return Vec3(0, 0, 0) }
        let rd = ray / rayLen
        let ph = phase(cosTheta: dot(rd, normalize(sunDirection)), g: anisotropy)
        let dt = tMax / Float(steps)
        let ds = dt * rayLen
        var transmittance: Float = 1
        var scatter = Vec3(0, 0, 0)
        for i in 0..<steps {
            let t = (Float(i) + jitter) * dt
            let pos = eye + ray * t
            let sigma = VolumetricLight.density(atHeight: pos.y, density: density, heightFalloff: heightFalloff)
            let stepT = Float(exp(-Double(sigma) * Double(ds)))
            let vis = clamp(visibility(pos), 0, 1)
            scatter += sunRadiance * (transmittance * (1 - stepT) * vis * ph)
            transmittance *= stepT
            if transmittance < minTransmittance { break }
        }
        return scatter * intensity
    }
}
