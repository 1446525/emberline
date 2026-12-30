// Global configuration for the native EMBERLINE rebuild.
import Foundation

public enum WorldConfig {
    /// The playable world is now the fixed city and its harbour; the ground plate
    /// extends a little beyond so the horizon never shows an edge.
    public static let size: Float = 1400
    public static let half: Float = 700
    public static let waterY: Float = -0.6
    public static let seed: Int = 18871
}

public struct HarborRect {
    public let minX: Float
    public let maxX: Float
    public let minZ: Float
    public let maxZ: Float
    public let floorY: Float
}

public struct SpawnPoint {
    public let x: Float
    public let z: Float
    public let heading: Float

    public init(x: Float, z: Float, heading: Float) {
        self.x = x
        self.z = z
        self.heading = heading
    }
}

public enum GameConfig {
    public static let title = "EMBERLINE"
    public static let city = "Port Caligo"
    /// Marisol Avenue sidewalk, a few steps from the first parked car. Defined in FixedCityData.
    public static var spawn: SpawnPoint {
        SpawnPoint(x: FixedCityNumbers.spawnX, z: FixedCityNumbers.spawnZ, heading: FixedCityNumbers.spawnHeading)
    }
}

/// Numeric constants of the fixed city that live in EmberCore (kept in sync with FixedCityConfig).
public enum FixedCityNumbers {
    public static let spawnX: Float = 12.6
    public static let spawnZ: Float = 84.0
    public static let spawnHeading: Float = Float.pi
}
