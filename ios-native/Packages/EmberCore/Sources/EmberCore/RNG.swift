// Deterministic pseudo-random numbers and value noise.
// Bit-exact port of src/core/rng.ts (hash2, hash3, mulberry32, value noise, fbm, pick).
import Foundation

public func hash2(_ x: Int, _ y: Int, _ seed: Int = 0) -> Float {
    let a = UInt32(bitPattern: Int32(truncatingIfNeeded: x)) &* 374761393
    let b = UInt32(bitPattern: Int32(truncatingIfNeeded: y)) &* 668265263
    let c = UInt32(bitPattern: Int32(truncatingIfNeeded: seed)) &* 1442695041
    var h = a ^ b ^ c
    h = (h ^ (h >> 13)) &* 1274126177
    h ^= h >> 16
    return Float(h) / 4294967296.0
}

public func hash3(_ x: Int, _ y: Int, _ z: Int, _ seed: Int = 0) -> Float {
    let a = UInt32(bitPattern: Int32(truncatingIfNeeded: x)) &* 374761393
    let b = UInt32(bitPattern: Int32(truncatingIfNeeded: y)) &* 668265263
    let c = UInt32(bitPattern: Int32(truncatingIfNeeded: z)) &* 2147483647
    let d = UInt32(bitPattern: Int32(truncatingIfNeeded: seed)) &* 1442695041
    var h = a ^ b ^ c ^ d
    h = (h ^ (h >> 13)) &* 1274126177
    h ^= h >> 16
    return Float(h) / 4294967296.0
}

/// Small fast generator used for runtime randomness (drops, AI choices, effects).
public struct Mulberry32 {
    private var a: UInt32

    public init(seed: UInt32) {
        self.a = seed
    }

    public init(seed: Int) {
        self.a = UInt32(truncatingIfNeeded: seed)
    }

    public mutating func next() -> Float {
        a = a &+ 0x6D2B79F5
        var t = (a ^ (a >> 15)) &* (1 | a)
        t = (t &+ ((t ^ (t >> 7)) &* (61 | t))) ^ t
        return Float(t ^ (t >> 14)) / 4294967296.0
    }

    public mutating func range(_ lo: Float, _ hi: Float) -> Float {
        lo + (hi - lo) * next()
    }
}

public func pick<T>(_ array: [T], _ r: Float) -> T {
    let idx = Swift.min(array.count - 1, Swift.max(0, Int(r * Float(array.count))))
    return array[idx]
}

public func valueNoise(_ x: Float, _ y: Float, seed: Int = 0) -> Float {
    let xi = Int(x.rounded(.down))
    let yi = Int(y.rounded(.down))
    let xf = x - Float(xi)
    let yf = y - Float(yi)
    let u = xf * xf * (3 - 2 * xf)
    let v = yf * yf * (3 - 2 * yf)
    let a = hash2(xi, yi, seed)
    let b = hash2(xi + 1, yi, seed)
    let c = hash2(xi, yi + 1, seed)
    let d = hash2(xi + 1, yi + 1, seed)
    return lerp(lerp(a, b, u), lerp(c, d, u), v)
}

public func fbm(_ x: Float, _ y: Float, octaves: Int = 4, seed: Int = 0) -> Float {
    var value: Float = 0
    var amp: Float = 0.5
    var freq: Float = 1
    var norm: Float = 0
    for i in 0..<octaves {
        value += amp * valueNoise(x * freq, y * freq, seed: seed + i * 17)
        norm += amp
        amp *= 0.5
        freq *= 2.02
    }
    return value / norm
}
