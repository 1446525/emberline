// Global configuration ported from src/config.ts (the values the native port needs first).
import Foundation

public enum WorldConfig {
    public static let size: Float = 8000
    public static let half: Float = 4000
    public static let waterY: Float = -0.6
    public static let seed: Int = 18871
}

public enum CityConfig {
    public static let x0: Float = -4000
    public static let z0: Float = -400
    public static let step: Float = 176
    public static let lines: Int = 25
    public static let minX: Float = -4000
    public static let maxX: Float = 400
    public static let minZ: Float = -400
    public static let maxZ: Float = 4000
    public static let avenueEvery: Int = 5
    public static let streetHalf: Float = 7
    public static let avenueHalf: Float = 12
    public static let highwayHalf: Float = 14
}

public struct HarborRect {
    public let minX: Float
    public let maxX: Float
    public let minZ: Float
    public let maxZ: Float
    public let floorY: Float
}

public enum HarborConfig {
    public static let minX: Float = -4000
    public static let maxX: Float = -1372
    public static let minZ: Float = 3480
    public static let maxZ: Float = 4000
    public static let floorY: Float = -5
}

public struct SpawnPoint {
    public let x: Float
    public let z: Float
    public let heading: Float
}

public enum GameConfig {
    public static let title = "EMBERLINE"
    public static let city = "Port Caligo"
    /// Little Marisol, on 12th Street. Same spawn as the web build.
    public static let spawn = SpawnPoint(x: -600, z: 1722, heading: Float.pi)
}
