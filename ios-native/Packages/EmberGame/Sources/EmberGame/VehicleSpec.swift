// Vehicle catalogue: 36 fixed cars, bikes and service vehicles, each with its own
// dimensions, mass, engine, brakes, grip and steering. The renderer builds one body
// shape per VehicleKind and tints it with the chosen paint colour.
import Foundation
import EmberCore

public enum VehicleKind: String, CaseIterable, Hashable {
    case sedan, hatch, wagon, coupe, sports, roadster, muscle, suv, crossover
    case pickup, van, truck, limo, bus, taxi, police, ambulance, fire, moto
}

public struct VehicleSpec: Equatable {
    public let id: String
    public let name: String
    public let classLabel: String
    public let kind: VehicleKind
    public let length: Float
    public let width: Float
    public let height: Float
    public let mass: Float
    /// Top speed in metres per second.
    public let topSpeed: Float
    /// Engine acceleration in m/s² at low speed.
    public let accel: Float
    public let brake: Float
    public let grip: Float
    public let steer: Float
    public let wheelbase: Float
    public let wheelRadius: Float
    /// Engine power shown in the HUD (horsepower, approximate).
    public let horsepower: Int
    public let isEmergency: Bool
    public let colors: [SIMD3<Float>]

    public var topSpeedKmh: Int { Int((topSpeed * 3.6).rounded()) }
    public var halfLength: Float { length * 0.5 }
    public var halfWidth: Float { width * 0.5 }
}

public func hexColor(_ hex: String) -> SIMD3<Float> {
    var s = hex
    if s.hasPrefix("#") { s.removeFirst() }
    guard s.count == 6, let v = UInt32(s, radix: 16) else { return SIMD3<Float>(0.5, 0.5, 0.5) }
    let r = Float((v >> 16) & 0xFF) / 255
    let g = Float((v >> 8) & 0xFF) / 255
    let b = Float(v & 0xFF) / 255
    // Convert sRGB to linear so paints light correctly in the linear renderer.
    return SIMD3<Float>(powf(r, 2.2), powf(g, 2.2), powf(b, 2.2))
}

private func C(_ hexes: String...) -> [SIMD3<Float>] { hexes.map { hexColor($0) } }

public enum VehicleCatalog {
    /// Every vehicle in the game, in fixed order. Parking slots index into this table.
    public static let all: [VehicleSpec] = [
        VehicleSpec(id: "sedan", name: "Caligo L4", classLabel: "Sedan", kind: .sedan, length: 4.65, width: 1.86, height: 1.42, mass: 1400, topSpeed: 40, accel: 9.6, brake: 22, grip: 8.0, steer: 0.62, wheelbase: 2.75, wheelRadius: 0.34, horsepower: 180, isEmergency: false,
                    colors: C("#203a52", "#8b9298", "#b9b3a4", "#7a1f24", "#e6e2d8", "#1c1e22", "#3d5a45", "#5b4a7a")),
        VehicleSpec(id: "compact", name: "Marisol Metro", classLabel: "City car", kind: .hatch, length: 3.95, width: 1.74, height: 1.48, mass: 1180, topSpeed: 36, accel: 8.8, brake: 21, grip: 8.2, steer: 0.66, wheelbase: 2.50, wheelRadius: 0.31, horsepower: 130, isEmergency: false,
                    colors: C("#3a7ca5", "#e8e4d8", "#c2452d", "#f0b429", "#2f3e46", "#7fb069")),
        VehicleSpec(id: "hatch", name: "Vesper VX", classLabel: "Hot hatch", kind: .hatch, length: 4.10, width: 1.80, height: 1.45, mass: 1260, topSpeed: 42, accel: 11.2, brake: 23, grip: 8.8, steer: 0.64, wheelbase: 2.58, wheelRadius: 0.33, horsepower: 200, isEmergency: false,
                    colors: C("#d94f2b", "#f2f2ef", "#1f6fb2", "#1b1d21", "#f4c20d")),
        VehicleSpec(id: "wagon", name: "Harborview Estate", classLabel: "Estate", kind: .wagon, length: 4.85, width: 1.86, height: 1.48, mass: 1560, topSpeed: 41, accel: 10.0, brake: 22, grip: 8.1, steer: 0.58, wheelbase: 2.85, wheelRadius: 0.35, horsepower: 210, isEmergency: false,
                    colors: C("#3d5a45", "#2b3a4a", "#8a6f4e", "#cfc9ba", "#6b2020")),
        VehicleSpec(id: "coupe", name: "Lumen C2", classLabel: "Coupe", kind: .coupe, length: 4.45, width: 1.88, height: 1.34, mass: 1420, topSpeed: 46, accel: 12.6, brake: 24, grip: 9.0, steer: 0.60, wheelbase: 2.70, wheelRadius: 0.34, horsepower: 260, isEmergency: false,
                    colors: C("#c9ccd0", "#1c1e22", "#a3231d", "#16324f", "#d5a021")),
        VehicleSpec(id: "sports", name: "Vesper V12", classLabel: "Sports car", kind: .sports, length: 4.56, width: 1.98, height: 1.16, mass: 1380, topSpeed: 56, accel: 15.6, brake: 27, grip: 9.8, steer: 0.56, wheelbase: 2.66, wheelRadius: 0.34, horsepower: 560, isEmergency: false,
                    colors: C("#b8bcc2", "#a3231d", "#e3b21f", "#16324f", "#e8e8e4", "#202226")),
        VehicleSpec(id: "roadster", name: "Solano Spyder", classLabel: "Roadster", kind: .roadster, length: 4.10, width: 1.88, height: 1.18, mass: 1240, topSpeed: 54, accel: 15.0, brake: 26, grip: 9.6, steer: 0.60, wheelbase: 2.50, wheelRadius: 0.33, horsepower: 420, isEmergency: false,
                    colors: C("#d62828", "#f4f1de", "#003049", "#f77f00", "#1b1b1e")),
        VehicleSpec(id: "muscle", name: "Caligo Ember GT", classLabel: "Muscle car", kind: .muscle, length: 4.72, width: 1.94, height: 1.30, mass: 1520, topSpeed: 48, accel: 13.2, brake: 25, grip: 8.6, steer: 0.58, wheelbase: 2.82, wheelRadius: 0.35, horsepower: 485, isEmergency: false,
                    colors: C("#c4461c", "#111418", "#ece7da", "#1f4b70", "#6b2020", "#d5a021")),
        VehicleSpec(id: "super", name: "Vanta Vector", classLabel: "Supercar", kind: .sports, length: 4.58, width: 2.02, height: 1.12, mass: 1450, topSpeed: 61, accel: 17.0, brake: 29, grip: 10.2, steer: 0.54, wheelbase: 2.68, wheelRadius: 0.35, horsepower: 710, isEmergency: false,
                    colors: C("#121316", "#e8b31a", "#b5121b", "#f2f2f2", "#1e4ed8")),
        VehicleSpec(id: "ev", name: "Aster E", classLabel: "Electric sedan", kind: .sedan, length: 4.78, width: 1.92, height: 1.44, mass: 1850, topSpeed: 50, accel: 16.5, brake: 26, grip: 9.0, steer: 0.58, wheelbase: 2.90, wheelRadius: 0.36, horsepower: 480, isEmergency: false,
                    colors: C("#e6e9ee", "#1d3557", "#457b9d", "#2a2d34", "#b1a7a6")),
        VehicleSpec(id: "suv", name: "Northgate Trail", classLabel: "SUV", kind: .suv, length: 4.86, width: 2.00, height: 1.82, mass: 2000, topSpeed: 38, accel: 8.8, brake: 21, grip: 7.6, steer: 0.55, wheelbase: 2.90, wheelRadius: 0.39, horsepower: 270, isEmergency: false,
                    colors: C("#2c3136", "#e8e6e0", "#304c3e", "#6a2a24", "#4b5d73", "#8a7a62")),
        VehicleSpec(id: "crossover", name: "Kestrel Cross", classLabel: "Crossover", kind: .crossover, length: 4.52, width: 1.90, height: 1.66, mass: 1700, topSpeed: 40, accel: 9.6, brake: 22, grip: 8.0, steer: 0.58, wheelbase: 2.74, wheelRadius: 0.36, horsepower: 240, isEmergency: false,
                    colors: C("#7a8b99", "#d9d2c5", "#9c3b2e", "#243b4a", "#3f5d45")),
        VehicleSpec(id: "offroad", name: "Bastion 4x4", classLabel: "Off-roader", kind: .suv, length: 4.70, width: 2.02, height: 1.95, mass: 2200, topSpeed: 37, accel: 9.0, brake: 22, grip: 7.8, steer: 0.58, wheelbase: 2.80, wheelRadius: 0.42, horsepower: 300, isEmergency: false,
                    colors: C("#4a5d23", "#6b4423", "#2f3437", "#c2b280", "#8f2d1e")),
        VehicleSpec(id: "pickup", name: "Foundry 250", classLabel: "Pickup", kind: .pickup, length: 5.40, width: 2.05, height: 1.86, mass: 2100, topSpeed: 36, accel: 8.2, brake: 20, grip: 7.2, steer: 0.52, wheelbase: 3.30, wheelRadius: 0.40, horsepower: 310, isEmergency: false,
                    colors: C("#5a2a22", "#2d3c4e", "#d9d5c8", "#3e4d3a", "#1c1d20", "#b26a2c")),
        VehicleSpec(id: "crewcab", name: "Foundry 350 Crew", classLabel: "Crew cab", kind: .pickup, length: 5.85, width: 2.08, height: 1.90, mass: 2350, topSpeed: 35, accel: 7.8, brake: 19, grip: 7.0, steer: 0.50, wheelbase: 3.55, wheelRadius: 0.42, horsepower: 360, isEmergency: false,
                    colors: C("#1f2a36", "#b8b2a4", "#7c1d1d", "#35524a", "#d08c2a")),
        VehicleSpec(id: "van", name: "Vanta Courier Van", classLabel: "Van", kind: .van, length: 5.50, width: 2.05, height: 2.34, mass: 2300, topSpeed: 33, accel: 7.2, brake: 19, grip: 7.0, steer: 0.50, wheelbase: 3.30, wheelRadius: 0.38, horsepower: 250, isEmergency: false,
                    colors: C("#e6e3da", "#2a6d73", "#353b45", "#c46a22")),
        VehicleSpec(id: "minivan", name: "Marisol Family", classLabel: "Minivan", kind: .van, length: 5.10, width: 1.98, height: 1.86, mass: 1950, topSpeed: 36, accel: 8.0, brake: 20, grip: 7.4, steer: 0.54, wheelbase: 3.05, wheelRadius: 0.36, horsepower: 220, isEmergency: false,
                    colors: C("#4d6a8a", "#c9c3b6", "#7b2d35", "#3b5249", "#2b2d31")),
        VehicleSpec(id: "boxvan", name: "Portside Box Van", classLabel: "Box van", kind: .van, length: 6.20, width: 2.20, height: 2.75, mass: 3200, topSpeed: 30, accel: 6.2, brake: 17, grip: 6.8, steer: 0.46, wheelbase: 3.70, wheelRadius: 0.42, horsepower: 240, isEmergency: false,
                    colors: C("#d7d4cc", "#6f757c", "#3d586b", "#8a5c32")),
        VehicleSpec(id: "truck", name: "Heavy Box Truck", classLabel: "Box truck", kind: .truck, length: 7.20, width: 2.45, height: 3.15, mass: 5200, topSpeed: 26, accel: 5.2, brake: 16, grip: 6.6, steer: 0.45, wheelbase: 4.40, wheelRadius: 0.48, horsepower: 300, isEmergency: false,
                    colors: C("#d7d4cc", "#6f757c", "#3d586b", "#8a5c32")),
        VehicleSpec(id: "flatbed", name: "Dock Flatbed", classLabel: "Flatbed", kind: .truck, length: 7.60, width: 2.42, height: 2.60, mass: 4800, topSpeed: 27, accel: 5.6, brake: 16, grip: 6.6, steer: 0.46, wheelbase: 4.50, wheelRadius: 0.48, horsepower: 320, isEmergency: false,
                    colors: C("#7a5c3a", "#35424d", "#b5b0a3", "#8c2f24")),
        VehicleSpec(id: "cement", name: "Foundry Mixer", classLabel: "Cement mixer", kind: .truck, length: 8.20, width: 2.50, height: 3.60, mass: 7200, topSpeed: 24, accel: 4.6, brake: 14, grip: 6.2, steer: 0.42, wheelbase: 4.90, wheelRadius: 0.52, horsepower: 380, isEmergency: false,
                    colors: C("#c86b1c", "#e0ddd5", "#59636e")),
        VehicleSpec(id: "limo", name: "Caligo Executive", classLabel: "Limousine", kind: .limo, length: 6.20, width: 1.96, height: 1.50, mass: 2400, topSpeed: 40, accel: 9.4, brake: 21, grip: 7.8, steer: 0.52, wheelbase: 3.90, wheelRadius: 0.37, horsepower: 320, isEmergency: false,
                    colors: C("#141518", "#e9e7e0", "#3a2c4a")),
        VehicleSpec(id: "bus", name: "Caligo Transit", classLabel: "City bus", kind: .bus, length: 10.50, width: 2.52, height: 3.10, mass: 9500, topSpeed: 28, accel: 5.0, brake: 15, grip: 6.4, steer: 0.44, wheelbase: 6.00, wheelRadius: 0.50, horsepower: 320, isEmergency: false,
                    colors: C("#2a6f97", "#e8e6e0", "#b23a2b")),
        VehicleSpec(id: "taxi", name: "Caligo Cab", classLabel: "Taxi", kind: .taxi, length: 4.68, width: 1.86, height: 1.46, mass: 1420, topSpeed: 41, accel: 10.0, brake: 22, grip: 8.0, steer: 0.62, wheelbase: 2.75, wheelRadius: 0.34, horsepower: 190, isEmergency: false,
                    colors: C("#e7b51d")),
        VehicleSpec(id: "police", name: "Caligo PD Interceptor", classLabel: "Police car", kind: .police, length: 4.82, width: 1.93, height: 1.50, mass: 1650, topSpeed: 49, accel: 13.8, brake: 26, grip: 9.2, steer: 0.60, wheelbase: 2.85, wheelRadius: 0.35, horsepower: 430, isEmergency: true,
                    colors: C("#171b20")),
        VehicleSpec(id: "policeSuv", name: "Caligo PD Rook", classLabel: "Police SUV", kind: .police, length: 4.95, width: 2.05, height: 1.85, mass: 2150, topSpeed: 43, accel: 11.0, brake: 23, grip: 8.2, steer: 0.54, wheelbase: 3.00, wheelRadius: 0.40, horsepower: 360, isEmergency: true,
                    colors: C("#171b20")),
        VehicleSpec(id: "policeVan", name: "Caligo PD Transport", classLabel: "Police van", kind: .van, length: 5.60, width: 2.08, height: 2.40, mass: 2600, topSpeed: 36, accel: 7.8, brake: 20, grip: 7.4, steer: 0.50, wheelbase: 3.35, wheelRadius: 0.40, horsepower: 280, isEmergency: true,
                    colors: C("#1d232b")),
        VehicleSpec(id: "ambulance", name: "St. Orra Ambulance", classLabel: "Ambulance", kind: .ambulance, length: 5.70, width: 2.15, height: 2.55, mass: 2600, topSpeed: 38, accel: 8.2, brake: 21, grip: 7.3, steer: 0.50, wheelbase: 3.40, wheelRadius: 0.40, horsepower: 300, isEmergency: true,
                    colors: C("#e9e9e4")),
        VehicleSpec(id: "fire", name: "Caligo Fire Engine", classLabel: "Fire truck", kind: .fire, length: 8.40, width: 2.50, height: 3.30, mass: 7000, topSpeed: 30, accel: 6.2, brake: 18, grip: 6.8, steer: 0.45, wheelbase: 5.20, wheelRadius: 0.52, horsepower: 450, isEmergency: true,
                    colors: C("#b7221d")),
        VehicleSpec(id: "moto", name: "Marrow 650", classLabel: "Motorcycle", kind: .moto, length: 2.15, width: 0.82, height: 1.25, mass: 230, topSpeed: 52, accel: 15.5, brake: 24, grip: 7.0, steer: 0.75, wheelbase: 1.45, wheelRadius: 0.31, horsepower: 75, isEmergency: false,
                    colors: C("#b7291f", "#14171c", "#dad7cd", "#24556e", "#c78c1a")),
        VehicleSpec(id: "scooter", name: "Dock Moped", classLabel: "Moped", kind: .moto, length: 1.85, width: 0.70, height: 1.15, mass: 130, topSpeed: 28, accel: 7.5, brake: 18, grip: 7.2, steer: 0.80, wheelbase: 1.25, wheelRadius: 0.25, horsepower: 12, isEmergency: false,
                    colors: C("#f0b429", "#2a9d8f", "#e9ecef", "#e63946")),
        VehicleSpec(id: "motoSport", name: "Rook R1", classLabel: "Sport bike", kind: .moto, length: 2.08, width: 0.78, height: 1.18, mass: 190, topSpeed: 57, accel: 17.0, brake: 26, grip: 7.4, steer: 0.74, wheelbase: 1.42, wheelRadius: 0.31, horsepower: 190, isEmergency: false,
                    colors: C("#1d4ed8", "#111318", "#dc2626", "#f8fafc")),
        VehicleSpec(id: "motoCruiser", name: "Marrow Bobber", classLabel: "Cruiser bike", kind: .moto, length: 2.30, width: 0.86, height: 1.05, mass: 260, topSpeed: 46, accel: 13.0, brake: 22, grip: 7.0, steer: 0.70, wheelbase: 1.62, wheelRadius: 0.33, horsepower: 65, isEmergency: false,
                    colors: C("#23262b", "#6b1e1e", "#3f4a3c", "#ded8c4")),
        VehicleSpec(id: "hothatch", name: "Bex Tuned Rally", classLabel: "Rally hatch", kind: .hatch, length: 4.05, width: 1.82, height: 1.42, mass: 1220, topSpeed: 47, accel: 14.5, brake: 25, grip: 9.2, steer: 0.66, wheelbase: 2.55, wheelRadius: 0.33, horsepower: 330, isEmergency: false,
                    colors: C("#f4f4f2", "#dc2626", "#2563eb", "#111827", "#facc15")),
        VehicleSpec(id: "gt", name: "Caligo GT-S", classLabel: "Grand tourer", kind: .coupe, length: 4.62, width: 1.96, height: 1.26, mass: 1480, topSpeed: 55, accel: 15.2, brake: 27, grip: 9.6, steer: 0.57, wheelbase: 2.75, wheelRadius: 0.35, horsepower: 520, isEmergency: false,
                    colors: C("#0f3d3e", "#c0c0c0", "#7f1d1d", "#1e293b", "#eab308")),
        VehicleSpec(id: "track", name: "Vesper Track R", classLabel: "Track car", kind: .sports, length: 4.50, width: 2.00, height: 1.10, mass: 1280, topSpeed: 59, accel: 16.6, brake: 29, grip: 10.4, steer: 0.55, wheelbase: 2.62, wheelRadius: 0.34, horsepower: 640, isEmergency: false,
                    colors: C("#f5f5f4", "#dc2626", "#0ea5e9", "#111827")),
    ]

    public static var count: Int { all.count }

    public static func spec(_ index: Int) -> VehicleSpec {
        all[((index % all.count) + all.count) % all.count]
    }

    /// Paint colour for a parking slot / spawned car.
    public static func paint(specIndex: Int, colorIndex: Int) -> SIMD3<Float> {
        let s = spec(specIndex)
        let i = ((colorIndex % s.colors.count) + s.colors.count) % s.colors.count
        return s.colors[i]
    }
}
