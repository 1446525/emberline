// Time of day and weather for the native renderer.
// Pure Swift (no Apple imports) so the lighting model is unit tested on Linux.
import Foundation

/// Weather presets. The environment blends towards the target preset over a few seconds.
public enum WeatherKind: String, CaseIterable, Codable, Hashable {
    case clear, overcast, rain, fog, storm

    public var label: String {
        switch self {
        case .clear: return "Clear"
        case .overcast: return "Overcast"
        case .rain: return "Rain"
        case .fog: return "Fog"
        case .storm: return "Storm"
        }
    }

    /// Target values for cloud cover, rain intensity and fog density (per metre).
    var targets: (cloud: Float, rain: Float, fog: Float, wind: Float) {
        switch self {
        case .clear: return (0.08, 0, 0.0009, 0.25)
        case .overcast: return (0.78, 0, 0.0016, 0.45)
        case .rain: return (0.92, 0.65, 0.0024, 0.6)
        case .fog: return (0.6, 0, 0.0085, 0.15)
        case .storm: return (1.0, 1.0, 0.0032, 1.0)
        }
    }
}

/// The lighting state handed to the renderer every frame.
public struct EnvironmentState: Equatable {
    /// Hours, 0 ..< 24.
    public var hours: Float
    /// Direction towards the dominant light (sun by day, moon by night), normalised.
    public var lightDirection: Vec3
    /// Direction towards the sun (may be below the horizon).
    public var sunDirection: Vec3
    /// Direction towards the moon.
    public var moonDirection: Vec3
    /// Linear radiance of the dominant light.
    public var lightColor: Vec3
    public var lightIntensity: Float
    public var skyZenith: Vec3
    public var skyHorizon: Vec3
    public var groundColor: Vec3
    public var ambientIntensity: Float
    public var fogColor: Vec3
    public var fogDensity: Float
    /// 0 by day, 1 at full night.
    public var night: Float
    public var cloudCover: Float
    public var rain: Float
    /// Surface wetness, lags behind rain (dries slowly).
    public var wetness: Float
    /// Standing water amount, lags behind wetness.
    public var puddles: Float
    public var wind: Float
    /// Lightning flash brightness this frame (0 most of the time).
    public var lightning: Float
    /// Exposure bias in EV the auto exposure starts from.
    public var exposureBias: Float
    public var weather: WeatherKind

    public static let `default` = EnvironmentModel.evaluate(hours: 17.2, cloud: 0.08, rain: 0, wetness: 0, puddles: 0, fog: 0.0009, wind: 0.25, lightning: 0, weather: .clear)
}

/// Deterministic environment simulation: a game clock plus weather blending.
public struct EnvironmentClock {
    /// Current hour, 0 ..< 24.
    public private(set) var hours: Float
    /// Game minutes per real second. 0 freezes time. Default: one day per 48 real minutes.
    public var minutesPerSecond: Float
    public private(set) var weather: WeatherKind
    public private(set) var cloud: Float
    public private(set) var rain: Float
    public private(set) var wetness: Float
    public private(set) var puddles: Float
    public private(set) var fog: Float
    public private(set) var wind: Float
    public private(set) var lightning: Float = 0
    private var lightningTimer: Float = 6
    private var rng: Mulberry32

    public init(hours: Float = 17.2, weather: WeatherKind = .clear, minutesPerSecond: Float = 30, seed: UInt32 = 0xE11B) {
        self.hours = EnvironmentClock.wrap(hours)
        self.minutesPerSecond = minutesPerSecond
        self.weather = weather
        let t = weather.targets
        cloud = t.cloud; rain = t.rain; fog = t.fog; wind = t.wind
        wetness = t.rain > 0 ? 1 : 0
        puddles = t.rain > 0 ? min(1, t.rain * 1.2) : 0
        rng = Mulberry32(seed: seed)
    }

    static func wrap(_ h: Float) -> Float {
        var v = h.truncatingRemainder(dividingBy: 24)
        if v < 0 { v += 24 }
        return v
    }

    public mutating func setHours(_ h: Float) { hours = EnvironmentClock.wrap(h) }

    /// Changes the target weather. With `immediate` the state snaps instead of blending.
    public mutating func setWeather(_ w: WeatherKind, immediate: Bool = false) {
        weather = w
        if immediate {
            let t = w.targets
            cloud = t.cloud; rain = t.rain; fog = t.fog; wind = t.wind
            wetness = t.rain > 0 ? 1 : 0
            puddles = t.rain > 0 ? min(1, t.rain * 1.2) : 0
            lightning = 0
        }
    }

    public mutating func step(dt: Float) {
        let dt = max(0, min(dt, 0.25))
        hours = EnvironmentClock.wrap(hours + dt * minutesPerSecond / 60)
        let t = weather.targets
        func approach(_ v: inout Float, _ target: Float, _ rate: Float) {
            let k = 1 - expf(-rate * dt)
            v += (target - v) * k
        }
        approach(&cloud, t.cloud, 0.12)
        approach(&rain, t.rain, 0.18)
        approach(&fog, t.fog, 0.10)
        approach(&wind, t.wind, 0.15)
        // Surfaces soak quickly in rain, dry slowly.
        if rain > 0.05 {
            approach(&wetness, 1, 0.08 + rain * 0.25)
            approach(&puddles, min(1, rain * 1.2), 0.03 + rain * 0.04)
        } else {
            approach(&wetness, 0, 0.012)
            approach(&puddles, 0, 0.006)
        }
        // Lightning: only in storms, short bright double flashes.
        lightning = max(0, lightning - dt * 7)
        if weather == .storm && rain > 0.6 {
            lightningTimer -= dt
            if lightningTimer <= 0 {
                lightning = 1
                lightningTimer = 4 + rng.next() * 11
            }
        }
    }

    public var state: EnvironmentState {
        EnvironmentModel.evaluate(hours: hours, cloud: cloud, rain: rain, wetness: wetness, puddles: puddles, fog: fog, wind: wind, lightning: lightning, weather: weather)
    }
}

/// Analytic sky / light model. Colours are linear and tuned for an ACES tonemap at EV 0.
public enum EnvironmentModel {
    /// Latitude-ish tilt of the sun path (radians) and the azimuth of sunrise.
    static let tilt: Float = 0.62
    static let azimuth: Float = -0.9

    /// Direction to the sun for a given hour. Sunrise ~6:00, noon 12:00, sunset ~18:00.
    public static func sunDirection(hours: Float) -> Vec3 {
        let a = (hours - 6) / 24 * 2 * Float.pi   // 0 at sunrise, pi/2 at noon
        let up = fsin(a)
        let across = fcos(a)
        // Rotate the east-west arc by the azimuth and tilt it south.
        let x = across * fcos(azimuth)
        let z = across * fsin(azimuth)
        let tiltZ = up * fsin(tilt) * 0.45
        return normalize(Vec3(x - tiltZ * 0.3, up * fcos(tilt * 0.35), z + tiltZ))
    }

    public static func evaluate(hours: Float, cloud: Float, rain: Float, wetness: Float, puddles: Float, fog: Float, wind: Float, lightning: Float, weather: WeatherKind) -> EnvironmentState {
        let sun = sunDirection(hours: hours)
        let moon = normalize(Vec3(-sun.x * 0.9 + 0.1, -sun.y, -sun.z * 0.9 + 0.2))
        let elev = sun.y
        // Day factor: smooth over the horizon (civil twilight to a little above).
        let day = smoothstep(-0.12, 0.10, elev)
        let night = 1 - day
        // Sun colour shifts from deep orange at the horizon to white at noon.
        let warm = 1 - smoothstep(0.0, 0.45, elev)
        let sunColor = Vec3(1.0, lerp(0.96, 0.52, warm), lerp(0.90, 0.26, warm))
        let overcast = clamp(cloud, 0, 1)
        let sunVisible = smoothstep(-0.02, 0.06, elev) * (1 - overcast * 0.82)
        let sunIntensity = 3.4 * sunVisible * lerp(0.55, 1.0, smoothstep(0.0, 0.3, elev))
        let moonColor = Vec3(0.55, 0.65, 0.95)
        let moonIntensity = 0.22 * night * (1 - overcast * 0.7)

        let useSun = sunIntensity >= moonIntensity
        var lightDir = useSun ? sun : moon
        // Keep the light a little above the horizon so shadow maps stay usable.
        if lightDir.y < 0.12 { lightDir = normalize(Vec3(lightDir.x, 0.12, lightDir.z)) }
        var lightColor = useSun ? sunColor : moonColor
        var intensity = useSun ? sunIntensity : moonIntensity

        // Sky colours.
        let dayZenith = Vec3(0.16, 0.36, 0.78)
        let dayHorizon = Vec3(0.62, 0.74, 0.88)
        let duskZenith = Vec3(0.18, 0.20, 0.42)
        let duskHorizon = Vec3(1.0, 0.50, 0.24)
        let nightZenith = Vec3(0.004, 0.007, 0.018)
        let nightHorizon = Vec3(0.03, 0.035, 0.06)
        let dusk = (1 - smoothstep(0.05, 0.35, abs(elev))) * smoothstep(-0.25, -0.02, elev)
        var zenith = mix3(mix3(nightZenith, dayZenith, day), duskZenith, dusk * 0.7)
        var horizon = mix3(mix3(nightHorizon, dayHorizon, day), duskHorizon, dusk)
        let grey = Vec3(0.42, 0.45, 0.50) * lerp(0.05, 1, day)
        zenith = mix3(zenith, grey * 0.8, overcast * 0.85)
        horizon = mix3(horizon, grey, overcast * 0.85)
        // City glow at night (sodium light pollution).
        horizon += Vec3(0.05, 0.03, 0.012) * night * (0.6 + overcast)

        let ground = mix3(Vec3(0.02, 0.02, 0.025), Vec3(0.24, 0.22, 0.19), day)
        let ambient = lerp(0.20, 1.0, day) * lerp(1.0, 0.82, overcast)
        var fogColor = mix3(horizon, grey, 0.4)
        let fogDensity = fog + rain * 0.0012

        // Lightning briefly lights everything with a cold flash.
        if lightning > 0 {
            let f = lightning
            zenith += Vec3(0.5, 0.55, 0.7) * f
            horizon += Vec3(0.6, 0.65, 0.8) * f
            fogColor += Vec3(0.3, 0.32, 0.4) * f
            if f > intensity / 2 {
                lightDir = normalize(Vec3(0.2, 0.9, 0.3))
                lightColor = Vec3(0.75, 0.82, 1.0)
                intensity = max(intensity, 2.4 * f)
            }
        }

        let exposure = lerp(1.4, 0.0, day) + overcast * 0.35
        return EnvironmentState(
            hours: hours, lightDirection: lightDir, sunDirection: sun, moonDirection: moon,
            lightColor: lightColor, lightIntensity: intensity, skyZenith: zenith, skyHorizon: horizon,
            groundColor: ground, ambientIntensity: ambient, fogColor: fogColor, fogDensity: fogDensity,
            night: night, cloudCover: overcast, rain: rain, wetness: clamp(wetness, 0, 1), puddles: clamp(puddles, 0, 1),
            wind: wind, lightning: lightning, exposureBias: exposure, weather: weather
        )
    }

    @inlinable static func mix3(_ a: Vec3, _ b: Vec3, _ t: Float) -> Vec3 { a + (b - a) * t }
}

// MARK: - Colour grading

/// Generates a 3D colour grading LUT (RGBA float, size^3) for the current environment.
/// The LUT is applied after tonemapping in display space.
public enum ColorGrading {
    public struct Params: Equatable {
        public var saturation: Float
        public var contrast: Float
        public var lift: Vec3
        public var gain: Vec3
        public var shadowsTint: Vec3
        public var highlightsTint: Vec3
    }

    public static func params(for env: EnvironmentState) -> Params {
        let day = 1 - env.night
        let golden = (1 - smoothstep(0.08, 0.4, env.sunDirection.y)) * smoothstep(-0.1, 0.02, env.sunDirection.y)
        let o = env.cloudCover
        var p = Params(saturation: 1.08, contrast: 1.06, lift: Vec3(0, 0, 0), gain: Vec3(1, 1, 1),
                       shadowsTint: Vec3(0.98, 1.0, 1.04), highlightsTint: Vec3(1.03, 1.0, 0.96))
        // Golden hour: warm highlights, teal shadows (the GTA look).
        p.highlightsTint = EnvironmentModel.mix3(p.highlightsTint, Vec3(1.10, 0.98, 0.84), golden)
        p.shadowsTint = EnvironmentModel.mix3(p.shadowsTint, Vec3(0.90, 1.0, 1.10), golden)
        p.saturation += golden * 0.10
        // Night: cool, slightly desaturated, lifted blacks.
        p.shadowsTint = EnvironmentModel.mix3(p.shadowsTint, Vec3(0.86, 0.95, 1.18), env.night)
        p.saturation = lerp(p.saturation, 0.92, env.night)
        p.lift = Vec3(0.004, 0.006, 0.012) * env.night
        // Overcast / rain: flatter and greyer.
        p.saturation -= o * 0.16 * day + env.rain * 0.06
        p.contrast -= o * 0.05
        p.gain = Vec3(1, 1, 1) * (1 - env.rain * 0.04)
        return p
    }

    /// Applies the grade to one display-referred colour (0...1).
    public static func apply(_ c: Vec3, _ p: Params) -> Vec3 {
        var v = c
        let l = v.x * 0.2126 + v.y * 0.7152 + v.z * 0.0722
        let tint = EnvironmentModel.mix3(p.shadowsTint, p.highlightsTint, smoothstep(0.1, 0.8, l))
        v = v * tint
        let l2 = v.x * 0.2126 + v.y * 0.7152 + v.z * 0.0722
        v = Vec3(l2, l2, l2) + (v - Vec3(l2, l2, l2)) * p.saturation
        v = (v - Vec3(0.5, 0.5, 0.5)) * p.contrast + Vec3(0.5, 0.5, 0.5)
        v = v * p.gain + p.lift * (Vec3(1, 1, 1) - v)
        return Vec3(clamp(v.x, 0, 1), clamp(v.y, 0, 1), clamp(v.z, 0, 1))
    }

    /// RGBA float32 LUT laid out r fastest, then g, then b.
    public static func makeLUT(size: Int, params p: Params) -> [Float] {
        var out = [Float](repeating: 1, count: size * size * size * 4)
        let d = Float(max(1, size - 1))
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    let c = apply(Vec3(Float(r) / d, Float(g) / d, Float(b) / d), p)
                    let o = ((b * size + g) * size + r) * 4
                    out[o] = c.x; out[o + 1] = c.y; out[o + 2] = c.z; out[o + 3] = 1
                }
            }
        }
        return out
    }
}
