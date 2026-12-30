import XCTest
@testable import EmberCore

final class VolumetricsTests: XCTestCase {
    private let sunDir = normalize(Vec3(-0.62, 0.34, -0.48))
    private let sunRadiance = Vec3(1.0, 0.84, 0.64) * 3.2

    private func volExp(_ x: Float) -> Float { Float(exp(Double(x))) }

    func testPhaseFunction() {
        // Isotropic scattering is 1 / 4π in every direction.
        let iso = 1 / (4 * Float.pi)
        XCTAssertEqual(VolumetricLight.phase(cosTheta: 1, g: 0), iso, accuracy: 1e-6)
        XCTAssertEqual(VolumetricLight.phase(cosTheta: 0, g: 0), iso, accuracy: 1e-6)
        XCTAssertEqual(VolumetricLight.phase(cosTheta: -0.7, g: 0), iso, accuracy: 1e-6)
        // With g = 0.6 the forward peak is much brighter than sideways and backward scattering.
        let g = VolumetricLight.anisotropy
        let forward = VolumetricLight.phase(cosTheta: 1, g: g)
        let side = VolumetricLight.phase(cosTheta: 0, g: g)
        let back = VolumetricLight.phase(cosTheta: -1, g: g)
        // At cos = 1 the denominator is (1 - g)^2 = 0.16, so HG = (1 - g^2) / (4π * 0.16^1.5).
        XCTAssertEqual(forward, 0.64 / (4 * Float.pi * pow(0.16, 1.5)), accuracy: 1e-5)
        XCTAssertGreaterThan(forward, side * 4)
        XCTAssertGreaterThan(side, back * 2)
        // Swapping g for -g mirrors the lobe: HG(cos, g) == HG(-cos, -g).
        XCTAssertEqual(VolumetricLight.phase(cosTheta: 0.4, g: 0.6), VolumetricLight.phase(cosTheta: -0.4, g: -0.6), accuracy: 1e-6)
        // Input cosine is clamped: beyond +-1 gives the same values as the pole.
        XCTAssertEqual(VolumetricLight.phase(cosTheta: 1.5, g: g), forward, accuracy: 1e-6)
        XCTAssertEqual(VolumetricLight.phase(cosTheta: -1.5, g: g), back, accuracy: 1e-6)
    }

    func testDensityFallsWithHeight() {
        XCTAssertEqual(VolumetricLight.density(atHeight: 0), VolumetricLight.density, accuracy: 1e-7)
        // Below the street (negative height) the ground density is kept.
        XCTAssertEqual(VolumetricLight.density(atHeight: -20), VolumetricLight.density, accuracy: 1e-7)
        // At 40 m (a tall roof) the haze is about a quarter of the street density.
        let high = VolumetricLight.density(atHeight: 40)
        XCTAssertEqual(high, VolumetricLight.density * volExp(-0.035 * 40), accuracy: 1e-7)
        XCTAssertEqual(high / VolumetricLight.density, volExp(-1.4), accuracy: 1e-5)
        XCTAssertLessThan(high, VolumetricLight.density * 0.3)
        XCTAssertGreaterThan(high, 0)
        // Monotonic in height.
        var last = VolumetricLight.density(atHeight: 0)
        for h in stride(from: Float(5), through: 200, by: 5) {
            let d = VolumetricLight.density(atHeight: h)
            XCTAssertLessThan(d, last)
            last = d
        }
    }

    func testMarchMatchesAnalyticSingleScattering() {
        // A horizontal ray at eye height through uniform fog with the sun always visible:
        // the march telescopes exactly to (1 - exp(-tau)) * phase * sun * intensity.
        let eye = Vec3(0, 1.7, 0)
        let ray = Vec3(0, 0, -1)
        let sigma = VolumetricLight.density(atHeight: 1.7)
        let tau = sigma * VolumetricLight.maxDistance
        let phase = VolumetricLight.phase(cosTheta: dot(ray, sunDir), g: VolumetricLight.anisotropy)
        let expected = sunRadiance * ((1 - volExp(-tau)) * phase * VolumetricLight.intensity)
        let got = VolumetricLight.march(eye: eye, ray: ray, maxViewDepth: VolumetricLight.farPlane,
                                        sunDirection: sunDir, sunRadiance: sunRadiance,
                                        visibility: { _ in 1 })
        XCTAssertEqual(got.x, expected.x, accuracy: 1e-4)
        XCTAssertEqual(got.y, expected.y, accuracy: 1e-4)
        XCTAssertEqual(got.z, expected.z, accuracy: 1e-4)
        // A sky pixel (far plane depth) scatters the full 90 m; the result is finite and positive.
        XCTAssertGreaterThan(got.x, 0.01)
        XCTAssertLessThan(got.x, 2.0)
        // Transmittance limits the scattered energy: it never exceeds phase * sun * intensity.
        let ceiling = sunRadiance * (phase * VolumetricLight.intensity)
        XCTAssertLessThan(got.x, ceiling.x)
    }

    func testForwardScatteringAndRadianceScaling() {
        let eye = Vec3(0, 1.7, 0)
        let ray = Vec3(0, 0, -1)
        // Looking towards the sun (sun ahead, low) scatters far more light than looking away.
        let ahead = normalize(Vec3(0.2, 0.34, -1))
        let behind = normalize(Vec3(0.2, 0.34, 1))
        let lit = VolumetricLight.march(eye: eye, ray: ray, maxViewDepth: 90, sunDirection: ahead, sunRadiance: sunRadiance, visibility: { _ in 1 })
        let away = VolumetricLight.march(eye: eye, ray: ray, maxViewDepth: 90, sunDirection: behind, sunRadiance: sunRadiance, visibility: { _ in 1 })
        XCTAssertGreaterThan(lit.x, away.x * 5)
        XCTAssertGreaterThan(away.x, 0)
        // With isotropic scattering both directions are equal.
        let isoLit = VolumetricLight.march(eye: eye, ray: ray, maxViewDepth: 90, sunDirection: ahead, sunRadiance: sunRadiance, anisotropy: 0, visibility: { _ in 1 })
        let isoAway = VolumetricLight.march(eye: eye, ray: ray, maxViewDepth: 90, sunDirection: behind, sunRadiance: sunRadiance, anisotropy: 0, visibility: { _ in 1 })
        XCTAssertEqual(isoLit.x, isoAway.x, accuracy: 1e-5)
        // Doubling the sun radiance doubles the scattered light.
        let doubled = VolumetricLight.march(eye: eye, ray: ray, maxViewDepth: 90, sunDirection: ahead, sunRadiance: sunRadiance * 2, visibility: { _ in 1 })
        XCTAssertEqual(doubled.x, lit.x * 2, accuracy: 1e-4)
    }

    func testOcclusionBlocksScatter() {
        let eye = Vec3(0, 1.7, 0)
        let ray = Vec3(0, 0, -1)
        // Air completely in shadow scatters nothing.
        let dark = VolumetricLight.march(eye: eye, ray: ray, maxViewDepth: 90, sunDirection: sunDir, sunRadiance: sunRadiance, visibility: { _ in 0 })
        XCTAssertEqual(dark.x, 0, accuracy: 1e-7)
        XCTAssertEqual(dark.y, 0, accuracy: 1e-7)
        XCTAssertEqual(dark.z, 0, accuracy: 1e-7)
        // Half visibility everywhere halves the scattered light.
        let full = VolumetricLight.march(eye: eye, ray: ray, maxViewDepth: 90, sunDirection: sunDir, sunRadiance: sunRadiance, visibility: { _ in 1 })
        let half = VolumetricLight.march(eye: eye, ray: ray, maxViewDepth: 90, sunDirection: sunDir, sunRadiance: sunRadiance, visibility: { _ in 0.5 })
        XCTAssertEqual(half.x, full.x * 0.5, accuracy: 1e-5)
        // A building shadow covering the first 45 m only lets the far half of the ray scatter:
        // T(45) * (1 - exp(-sigma * 45)) instead of (1 - exp(-sigma * 90)).
        let sigma = VolumetricLight.density(atHeight: 1.7)
        let phase = VolumetricLight.phase(cosTheta: dot(ray, sunDir), g: VolumetricLight.anisotropy)
        let t45 = volExp(-sigma * 45)
        let expected = sunRadiance * (t45 * (1 - t45) * phase * VolumetricLight.intensity)
        let shaft = VolumetricLight.march(eye: eye, ray: ray, maxViewDepth: 90, sunDirection: sunDir, sunRadiance: sunRadiance,
                                          visibility: { p in p.z > -45 ? 0 : 1 })
        XCTAssertEqual(shaft.x, expected.x, accuracy: 1e-4)
        XCTAssertEqual(shaft.y, expected.y, accuracy: 1e-4)
        XCTAssertLessThan(shaft.x, full.x)
        XCTAssertGreaterThan(shaft.x, 0)
    }

    func testHeightFalloffAndDistanceClamp() {
        let eye = Vec3(0, 1.7, 0)
        let horizontal = Vec3(0, 0, -1)
        let sideSun = Vec3(0.5, 0.5, -0.7)
        // A short ray scatters (1 - exp(-sigma * 10)) of the light.
        let sigma = VolumetricLight.density(atHeight: 1.7)
        let phase = VolumetricLight.phase(cosTheta: dot(horizontal, normalize(sideSun)), g: VolumetricLight.anisotropy)
        let short = VolumetricLight.march(eye: eye, ray: horizontal, maxViewDepth: 10, sunDirection: sideSun, sunRadiance: sunRadiance, visibility: { _ in 1 })
        XCTAssertEqual(short.x, sunRadiance.x * ((1 - volExp(-sigma * 10)) * phase * VolumetricLight.intensity), accuracy: 1e-4)
        // Scene depth beyond the maximum distance clamps to 90 m.
        let far = VolumetricLight.march(eye: eye, ray: horizontal, maxViewDepth: 3000, sunDirection: sideSun, sunRadiance: sunRadiance, visibility: { _ in 1 })
        let at90 = VolumetricLight.march(eye: eye, ray: horizontal, maxViewDepth: 90, sunDirection: sideSun, sunRadiance: sunRadiance, visibility: { _ in 1 })
        XCTAssertEqual(far.x, at90.x, accuracy: 1e-6)
        // A ray that climbs leaves the dense ground haze: it scatters less than a horizontal one.
        let climbing = Vec3(0, 1.2, -1)
        let up = VolumetricLight.march(eye: eye, ray: climbing, maxViewDepth: 90, sunDirection: sideSun, sunRadiance: sunRadiance, visibility: { _ in 1 })
        XCTAssertLessThan(up.x, at90.x)
        XCTAssertGreaterThan(up.x, 0)
        // A ray below 0.01 m of view depth returns nothing (the pixel is at the eye).
        let zero = VolumetricLight.march(eye: eye, ray: horizontal, maxViewDepth: 0, sunDirection: sideSun, sunRadiance: sunRadiance, visibility: { _ in 1 })
        XCTAssertEqual(zero.x, 0, accuracy: 1e-7)
    }

    func testJitterAndStepCountKeepEnergy() {
        let eye = Vec3(0, 1.7, 0)
        let ray = Vec3(0, 0, -1)
        let base = VolumetricLight.march(eye: eye, ray: ray, maxViewDepth: 90, sunDirection: sunDir, sunRadiance: sunRadiance, jitter: 0.1, visibility: { _ in 1 })
        let late = VolumetricLight.march(eye: eye, ray: ray, maxViewDepth: 90, sunDirection: sunDir, sunRadiance: sunRadiance, jitter: 0.9, visibility: { _ in 1 })
        // For uniform fog the first-step jitter moves energy within the ray but not its total.
        XCTAssertEqual(base.x, late.x, accuracy: 1e-4)
        // More or fewer steps give the same total for uniform fog.
        for n in [8, 16, 64] {
            let m = VolumetricLight.march(eye: eye, ray: ray, maxViewDepth: 90, sunDirection: sunDir, sunRadiance: sunRadiance, steps: n, visibility: { _ in 1 })
            XCTAssertEqual(m.x, base.x, accuracy: 1e-4, "steps \(n)")
        }
    }
}
