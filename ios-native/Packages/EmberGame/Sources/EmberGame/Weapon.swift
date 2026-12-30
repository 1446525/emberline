// Weapons: six distinct gun models with their own handling stats, plus runtime ammo,
// reload, fire-rate, recoil and muzzle flash state.
import Foundation
import EmberCore

public enum WeaponKind: String, CaseIterable, Hashable {
    case pistol, revolver, smg, shotgun, rifle, carbine
}

public struct WeaponSpec: Equatable {
    public let id: String
    public let name: String
    public let classLabel: String
    public let kind: WeaponKind
    public let damage: Float
    /// Seconds between shots.
    public let fireInterval: Float
    public let magazine: Int
    public let reloadTime: Float
    /// Cone half-angle in radians when firing from the hip.
    public let hipSpread: Float
    /// Cone half-angle while aiming.
    public let aimSpread: Float
    public let pellets: Int
    public let automatic: Bool
    /// Vertical camera kick in radians per shot.
    public let recoil: Float
    public let range: Float

    public init(id: String, name: String, classLabel: String, kind: WeaponKind, damage: Float, fireInterval: Float, magazine: Int,
                reloadTime: Float, hipSpread: Float, aimSpread: Float, pellets: Int, automatic: Bool, recoil: Float, range: Float) {
        self.id = id; self.name = name; self.classLabel = classLabel; self.kind = kind; self.damage = damage
        self.fireInterval = fireInterval; self.magazine = magazine; self.reloadTime = reloadTime
        self.hipSpread = hipSpread; self.aimSpread = aimSpread; self.pellets = pellets; self.automatic = automatic
        self.recoil = recoil; self.range = range
    }
}

public enum WeaponCatalog {
    public static let all: [WeaponSpec] = [
        WeaponSpec(id: "p9", name: "Caligo P9", classLabel: "9mm pistol", kind: .pistol, damage: 26, fireInterval: 0.16, magazine: 15,
                   reloadTime: 1.3, hipSpread: 0.035, aimSpread: 0.010, pellets: 1, automatic: false, recoil: 0.012, range: 70),
        WeaponSpec(id: "harbor44", name: "Harbor .44", classLabel: "Revolver", kind: .revolver, damage: 58, fireInterval: 0.42, magazine: 6,
                   reloadTime: 1.8, hipSpread: 0.040, aimSpread: 0.008, pellets: 1, automatic: false, recoil: 0.032, range: 85),
        WeaponSpec(id: "vp9", name: "Vesper VP9", classLabel: "Submachine gun", kind: .smg, damage: 19, fireInterval: 0.075, magazine: 32,
                   reloadTime: 1.7, hipSpread: 0.055, aimSpread: 0.022, pellets: 1, automatic: true, recoil: 0.009, range: 65),
        WeaponSpec(id: "m12", name: "Marisol M12", classLabel: "Pump shotgun", kind: .shotgun, damage: 15, fireInterval: 0.78, magazine: 6,
                   reloadTime: 2.4, hipSpread: 0.085, aimSpread: 0.065, pellets: 8, automatic: false, recoil: 0.045, range: 32),
        WeaponSpec(id: "ar15", name: "Foundry AR", classLabel: "Assault rifle", kind: .rifle, damage: 28, fireInterval: 0.105, magazine: 30,
                   reloadTime: 1.9, hipSpread: 0.042, aimSpread: 0.012, pellets: 1, automatic: true, recoil: 0.013, range: 120),
        WeaponSpec(id: "pc9", name: "Precinct Carbine", classLabel: "Carbine", kind: .carbine, damage: 24, fireInterval: 0.13, magazine: 24,
                   reloadTime: 1.6, hipSpread: 0.034, aimSpread: 0.009, pellets: 1, automatic: true, recoil: 0.011, range: 100),
    ]

    public static var count: Int { all.count }
}

public struct WeaponRuntime: Equatable {
    public var index: Int = 0
    public var ammo: [Int]
    public var cooldown: Float = 0
    public var reloadTimer: Float = 0
    /// 1 right after a shot, decays to 0: drives the arm kick and muzzle flash.
    public var recoil: Float = 0
    public var muzzleFlash: Float = 0

    public var spec: WeaponSpec { WeaponCatalog.all[index] }
    public var isReloading: Bool { reloadTimer > 0 }

    public init() {
        self.ammo = WeaponCatalog.all.map { $0.magazine }
    }

    public mutating func select(_ i: Int) {
        let n = WeaponCatalog.count
        let next = ((i % n) + n) % n
        if next == index { return }
        index = next
        reloadTimer = 0
        cooldown = max(cooldown, 0.25)
    }

    public mutating func next() { select(index + 1) }
    public mutating func previous() { select(index - 1) }

    public mutating func startReload() {
        guard reloadTimer <= 0, ammo[index] < spec.magazine else { return }
        reloadTimer = spec.reloadTime
    }

    /// Advances timers. Returns true on the step the magazine is refilled.
    @discardableResult
    public mutating func tick(dt: Float) -> Bool {
        cooldown = max(0, cooldown - dt)
        recoil = max(0, recoil - dt * 5.0)
        muzzleFlash = max(0, muzzleFlash - dt * 14.0)
        if reloadTimer > 0 {
            reloadTimer -= dt
            if reloadTimer <= 0 {
                reloadTimer = 0
                ammo[index] = spec.magazine
                return true
            }
        }
        return false
    }

    /// Consumes one shot (for single-shot weapons) or the first shot of a burst.
    public mutating func consumeShot() {
        ammo[index] = max(0, ammo[index] - 1)
        cooldown = spec.fireInterval
        recoil = 1
        muzzleFlash = 1
    }
}
