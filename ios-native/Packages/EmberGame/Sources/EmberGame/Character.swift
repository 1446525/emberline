// Characters: 16 distinct body models (player, named cast and civilians), a joint rig
// with procedural walk / aim / down poses, and pedestrians that walk fixed sidewalk loops.
import Foundation
import EmberCore
import EmberWorld

public enum HairStyle: String, CaseIterable, Hashable {
    case short, buzz, long, bun, curly, cap, hardhat, bald
}

/// One of the 16 body models. Colours are linear RGB.
public struct CharacterBody: Equatable {
    public let name: String
    /// Total standing height in metres.
    public let height: Float
    /// Shoulder width (across, metres).
    public let shoulders: Float
    /// Chest depth (front to back, metres).
    public let chest: Float
    /// Waist width.
    public let waist: Float
    /// Hip width.
    public let hips: Float
    /// Leg length as a fraction of total height.
    public let legFraction: Float
    /// Arm length as a fraction of total height.
    public let armFraction: Float
    /// Limb thickness multiplier (0.85 slim ... 1.35 heavy).
    public let bulk: Float
    public let female: Bool
    public let skin: SIMD3<Float>
    public let hair: SIMD3<Float>
    public let top: SIMD3<Float>
    public let accent: SIMD3<Float>
    public let pants: SIMD3<Float>
    public let shoes: SIMD3<Float>
    public let hairStyle: HairStyle
    public let jacket: Bool
    public let vest: Bool
    public let backpack: Bool
    public let glasses: Bool

    public var hipHeight: Float { height * legFraction }
    public var torsoLength: Float { height * (1 - legFraction) * 0.72 }
    public var neckLength: Float { height * 0.032 }
    public var headHeight: Float { height * 0.125 }
    public var headWidth: Float { height * 0.078 }
    public var thighLength: Float { hipHeight * 0.52 }
    public var shinLength: Float { hipHeight * 0.48 }
    public var upperArmLength: Float { height * armFraction * 0.46 }
    public var forearmLength: Float { height * armFraction * 0.42 }
    public var handLength: Float { height * armFraction * 0.12 }
}

private func rgb(_ hex: String) -> SIMD3<Float> { hexColor(hex) }

/// The 16 body models. Index 0 is Rhea Calloway, the player character.
public let characterBodies: [CharacterBody] = [
    // 0 — Rhea Calloway: dark field jacket with an ember-orange lining, faded jeans, dark bun.
    CharacterBody(name: "Rhea Calloway", height: 1.72, shoulders: 0.40, chest: 0.235, waist: 0.30, hips: 0.36, legFraction: 0.495, armFraction: 0.435, bulk: 0.95, female: true,
                  skin: rgb("#c98f6b"), hair: rgb("#2b1c16"), top: rgb("#23262c"), accent: rgb("#e8661a"), pants: rgb("#33475e"), shoes: rgb("#2a201b"),
                  hairStyle: .bun, jacket: true, vest: false, backpack: false, glasses: false),
    // 1 — Marcus: tall, heavy build, grey hoodie.
    CharacterBody(name: "Marcus", height: 1.86, shoulders: 0.52, chest: 0.30, waist: 0.42, hips: 0.40, legFraction: 0.48, armFraction: 0.44, bulk: 1.26, female: false,
                  skin: rgb("#6b4630"), hair: rgb("#141210"), top: rgb("#6e7279"), accent: rgb("#40444a"), pants: rgb("#1c1e22"), shoes: rgb("#d8d4cc"),
                  hairStyle: .buzz, jacket: false, vest: false, backpack: false, glasses: false),
    // 2 — Dana: slim, red jacket, long auburn hair, shoulder bag.
    CharacterBody(name: "Dana", height: 1.64, shoulders: 0.36, chest: 0.21, waist: 0.26, hips: 0.35, legFraction: 0.51, armFraction: 0.43, bulk: 0.88, female: true,
                  skin: rgb("#e0b08f"), hair: rgb("#7a3016"), top: rgb("#a62b2b"), accent: rgb("#e8e2d6"), pants: rgb("#8a7a62"), shoes: rgb("#3a2a22"),
                  hairStyle: .long, jacket: true, vest: false, backpack: true, glasses: false),
    // 3 — Jonah: heavy, white shirt and teal apron, buzz cut.
    CharacterBody(name: "Jonah", height: 1.78, shoulders: 0.50, chest: 0.31, waist: 0.44, hips: 0.40, legFraction: 0.47, armFraction: 0.44, bulk: 1.32, female: false,
                  skin: rgb("#5a3a28"), hair: rgb("#100e0d"), top: rgb("#e9e6dd"), accent: rgb("#1f7a7a"), pants: rgb("#23262b"), shoes: rgb("#2b211c"),
                  hairStyle: .buzz, jacket: false, vest: true, backpack: false, glasses: false),
    // 4 — Mama Sol: short and round, orange top, grey bun.
    CharacterBody(name: "Mama Sol", height: 1.58, shoulders: 0.44, chest: 0.30, waist: 0.46, hips: 0.44, legFraction: 0.47, armFraction: 0.42, bulk: 1.30, female: true,
                  skin: rgb("#b97b58"), hair: rgb("#b8b4ae"), top: rgb("#d9731f"), accent: rgb("#f0e2c4"), pants: rgb("#2e2a28"), shoes: rgb("#3a2a22"),
                  hairStyle: .bun, jacket: false, vest: false, backpack: false, glasses: false),
    // 5 — Bex: mechanic, grey coverall, red hair, cap.
    CharacterBody(name: "Bex", height: 1.67, shoulders: 0.42, chest: 0.24, waist: 0.32, hips: 0.37, legFraction: 0.49, armFraction: 0.44, bulk: 1.04, female: true,
                  skin: rgb("#e3b592"), hair: rgb("#a63d25"), top: rgb("#5b6068"), accent: rgb("#e8661a"), pants: rgb("#8a7d5f"), shoes: rgb("#26221f"),
                  hairStyle: .cap, jacket: true, vest: false, backpack: false, glasses: false),
    // 6 — Detective Hale: dark coat, grey hair, hat.
    CharacterBody(name: "Detective Hale", height: 1.80, shoulders: 0.48, chest: 0.28, waist: 0.38, hips: 0.38, legFraction: 0.48, armFraction: 0.44, bulk: 1.10, female: false,
                  skin: rgb("#c18c68"), hair: rgb("#9a9792"), top: rgb("#2b2d33"), accent: rgb("#3a5a78"), pants: rgb("#2a2c30"), shoes: rgb("#1f1b18"),
                  hairStyle: .cap, jacket: true, vest: false, backpack: false, glasses: false),
    // 7 — Ronan Vane: slim, black suit, grey hair, glasses.
    CharacterBody(name: "Ronan Vane", height: 1.83, shoulders: 0.45, chest: 0.25, waist: 0.33, hips: 0.36, legFraction: 0.50, armFraction: 0.45, bulk: 0.92, female: false,
                  skin: rgb("#dcb090"), hair: rgb("#b5b2ac"), top: rgb("#14161a"), accent: rgb("#8f1d1d"), pants: rgb("#14161a"), shoes: rgb("#0d0d0f"),
                  hairStyle: .short, jacket: true, vest: false, backpack: false, glasses: true),
    // 8 — Patrol officer: navy uniform, cap, vest.
    CharacterBody(name: "Patrol Officer", height: 1.79, shoulders: 0.49, chest: 0.28, waist: 0.35, hips: 0.38, legFraction: 0.48, armFraction: 0.44, bulk: 1.08, female: false,
                  skin: rgb("#c6926d"), hair: rgb("#3a2c22"), top: rgb("#1d2c4a"), accent: rgb("#0f1a2e"), pants: rgb("#1d2c4a"), shoes: rgb("#131313"),
                  hairStyle: .cap, jacket: true, vest: true, backpack: false, glasses: false),
    // 9 — Sergeant: heavy build, navy uniform, gold accent.
    CharacterBody(name: "Sergeant", height: 1.76, shoulders: 0.52, chest: 0.32, waist: 0.43, hips: 0.41, legFraction: 0.47, armFraction: 0.43, bulk: 1.28, female: false,
                  skin: rgb("#d8a585"), hair: rgb("#8f8c86"), top: rgb("#1d2c4a"), accent: rgb("#d9a521"), pants: rgb("#1d2c4a"), shoes: rgb("#131313"),
                  hairStyle: .cap, jacket: true, vest: true, backpack: false, glasses: false),
    // 10 — Thug: heavy, camo jacket, dark pants, buzz cut.
    CharacterBody(name: "Thug", height: 1.84, shoulders: 0.53, chest: 0.32, waist: 0.40, hips: 0.39, legFraction: 0.48, armFraction: 0.44, bulk: 1.25, female: false,
                  skin: rgb("#a36f4d"), hair: rgb("#191512"), top: rgb("#4a5234"), accent: rgb("#2c2f24"), pants: rgb("#191b1f"), shoes: rgb("#1b1816"),
                  hairStyle: .buzz, jacket: true, vest: true, backpack: false, glasses: false),
    // 11 — Clerk: slim, khaki shirt, dark trousers, glasses, short hair.
    CharacterBody(name: "Clerk", height: 1.70, shoulders: 0.42, chest: 0.24, waist: 0.33, hips: 0.34, legFraction: 0.49, armFraction: 0.43, bulk: 0.94, female: false,
                  skin: rgb("#b9835f"), hair: rgb("#2b2019"), top: rgb("#b8a27a"), accent: rgb("#6e5a3c"), pants: rgb("#2a2c31"), shoes: rgb("#24201c"),
                  hairStyle: .short, jacket: false, vest: false, backpack: false, glasses: true),
    // 12 — Student: slim, blue jacket, jeans, long dark hair, backpack.
    CharacterBody(name: "Student", height: 1.68, shoulders: 0.38, chest: 0.22, waist: 0.28, hips: 0.36, legFraction: 0.51, armFraction: 0.43, bulk: 0.90, female: true,
                  skin: rgb("#d6a07c"), hair: rgb("#1f1713"), top: rgb("#2d5f8a"), accent: rgb("#e0dcd2"), pants: rgb("#3a4c63"), shoes: rgb("#e4e0d8"),
                  hairStyle: .long, jacket: true, vest: false, backpack: true, glasses: false),
    // 13 — Runner: lean, green windbreaker, curly hair.
    CharacterBody(name: "Runner", height: 1.75, shoulders: 0.45, chest: 0.25, waist: 0.32, hips: 0.35, legFraction: 0.50, armFraction: 0.45, bulk: 0.92, female: false,
                  skin: rgb("#8a5a3c"), hair: rgb("#15120f"), top: rgb("#2f7a4d"), accent: rgb("#e4e2da"), pants: rgb("#55595f"), shoes: rgb("#e05a1f"),
                  hairStyle: .curly, jacket: true, vest: false, backpack: false, glasses: false),
    // 14 — Elder: average build, purple cardigan, grey trousers, short grey hair.
    CharacterBody(name: "Elder", height: 1.61, shoulders: 0.41, chest: 0.26, waist: 0.36, hips: 0.38, legFraction: 0.48, armFraction: 0.42, bulk: 1.06, female: true,
                  skin: rgb("#dcb294"), hair: rgb("#c4c1bb"), top: rgb("#6d4a7c"), accent: rgb("#d8d2c6"), pants: rgb("#6b6c70"), shoes: rgb("#3a302b"),
                  hairStyle: .short, jacket: true, vest: false, backpack: false, glasses: true),
    // 15 — Construction worker: tall, heavy, hi-vis vest, hard hat.
    CharacterBody(name: "Worker", height: 1.87, shoulders: 0.54, chest: 0.33, waist: 0.43, hips: 0.40, legFraction: 0.48, armFraction: 0.44, bulk: 1.24, female: false,
                  skin: rgb("#bd8763"), hair: rgb("#3b2c1f"), top: rgb("#e06a1a"), accent: rgb("#e8e46a"), pants: rgb("#33465e"), shoes: rgb("#3a2e24"),
                  hairStyle: .hardhat, jacket: false, vest: true, backpack: false, glasses: false),
]

public func characterBody(_ index: Int) -> CharacterBody {
    characterBodies[((index % characterBodies.count) + characterBodies.count) % characterBodies.count]
}

// MARK: - Rig

public enum RigPart: String, CaseIterable, Hashable {
    case torso, head, upperArmL, upperArmR, forearmL, forearmR, thighL, thighR, shinL, shinR, footL, footR
    public var isLeft: Bool { self == .upperArmL || self == .forearmL || self == .thighL || self == .shinL || self == .footL }
}

/// Material layer of a rig part. Each (body, part, layer) pair has its own small mesh.
public enum RigLayer: String, CaseIterable, Hashable {
    case skin, top, accent, pants, shoes, hair, hairSide, hat, eyes
}

public struct PartDraw: Equatable {
    public let part: RigPart
    public let layer: RigLayer
    public let model: Mat4
    public init(part: RigPart, layer: RigLayer, model: Mat4) {
        self.part = part; self.layer = layer; self.model = model
    }
}

/// Pose inputs for the procedural animator.
public struct RigPose: Equatable {
    /// Walk cycle phase in radians.
    public var phase: Float = 0
    /// 0 = standing, 1 = full sprint.
    public var moveAmount: Float = 0
    /// Aiming with a weapon (right arm raised, torso turned slightly).
    public var aiming: Bool = false
    /// Aim pitch in radians (positive = up).
    public var aimPitch: Float = 0
    /// Weapon recoil (0...1) kicks the arm and weapon back.
    public var recoil: Float = 0
    /// Character knocked down / lying on the ground.
    public var down: Bool = false
    /// Ragdoll flail while knocked down: 0 = lying still, 1 = flying and kicking.
    public var ragdoll: Float = 0
    /// Sit/riding pose (on a motorcycle the legs are bent, arms forward).
    public var driving: Bool = false
    public var handbrake: Bool = false

    public init() {}
}

public enum CharacterAnimator {
    /// Local transforms of every part relative to the character root (feet on the ground, facing +Z).
    public static func parts(body: CharacterBody, pose: RigPose) -> [PartDraw] {
        var out: [PartDraw] = []
        let H = body.height
        let hipY = body.hipHeight
        let legFrac = body.legFraction
        let swing = pose.moveAmount
        let ph = pose.phase

        // Walk / run cycle angles.
        var bob: Float = abs(fsin(ph)) * 0.035 * swing
        if pose.down { bob = 0 }
        let lean: Float = 0.07 * swing
        let hipYNow = hipY + bob - (pose.driving ? 0.06 : 0)

        // Legs.
        var thighL: Float, thighR: Float, kneeL: Float, kneeR: Float
        if pose.driving {
            thighL = -1.05; thighR = -1.05; kneeL = 1.35; kneeR = 1.35
        } else if pose.down {
            // Lying flat; a ragdoll in flight (ragdoll > 0) kicks and flails its legs.
            let f = clamp(pose.ragdoll, 0, 1)
            thighL = -0.15 - 0.30 * f + 0.75 * f * fsin(ph)
            thighR = 0.25 - 0.20 * f + 0.75 * f * fsin(ph + 2.3)
            kneeL = 0.25 + 0.45 * f + 0.45 * f * fsin(ph + 0.8)
            kneeR = 0.55 + 0.25 * f + 0.45 * f * fsin(ph + 3.1)
        } else {
            let amp = 0.52 * swing + 0.08
            thighL = -fsin(ph) * amp
            thighR = fsin(ph) * amp
            kneeL = max(0, fsin(ph + 0.9)) * (0.95 * swing + 0.08)
            kneeR = max(0, fsin(ph + 0.9 + Float.pi)) * (0.95 * swing + 0.08)
            if swing < 0.05 { kneeL = 0.04; kneeR = 0.04 }
        }
        let hipHalf = body.hips * 0.5
        let hipJointL = Mat4.translation(Vec3(-hipHalf, hipYNow, 0))
        let hipJointR = Mat4.translation(Vec3(hipHalf, hipYNow, 0))
        let thighLm = hipJointL * Mat4.rotationX(thighL) * Mat4.rotationZ(0.03)
        let thighRm = hipJointR * Mat4.rotationX(thighR) * Mat4.rotationZ(-0.03)
        let kneeOffset = body.thighLength
        let shinLm = thighLm * Mat4.translation(Vec3(0, -kneeOffset, 0)) * Mat4.rotationX(kneeL)
        let shinRm = thighRm * Mat4.translation(Vec3(0, -kneeOffset, 0)) * Mat4.rotationX(kneeR)
        let footLm = shinLm * Mat4.translation(Vec3(0, -body.shinLength, 0))
        let footRm = shinRm * Mat4.translation(Vec3(0, -body.shinLength, 0))
        // Layers: thigh + shin are trousers; feet are shoes.
        out.append(PartDraw(part: .thighL, layer: .pants, model: thighLm))
        out.append(PartDraw(part: .thighR, layer: .pants, model: thighRm))
        out.append(PartDraw(part: .shinL, layer: .pants, model: shinLm))
        out.append(PartDraw(part: .shinR, layer: .pants, model: shinRm))
        out.append(PartDraw(part: .footL, layer: .shoes, model: footLm))
        out.append(PartDraw(part: .footR, layer: .shoes, model: footRm))

        // Torso sits on the hips and can lean and twist.
        let twist: Float = pose.down ? -0.35 : (pose.aiming ? -0.22 : fsin(ph) * 0.07 * swing)
        var torsoBase = Mat4.translation(Vec3(0, hipYNow, 0)) * Mat4.rotationY(twist) * Mat4.rotationX(-lean)
        if pose.down { torsoBase = Mat4.translation(Vec3(0, 0.34, 0)) * Mat4.rotationX(-1.45) * Mat4.rotationY(-0.35) }
        out.append(PartDraw(part: .torso, layer: .top, model: torsoBase))
        out.append(PartDraw(part: .torso, layer: .pants, model: torsoBase))

        // Head.
        let neckY = body.torsoLength + body.neckLength * 0.4
        let headPitch: Float = pose.down ? 0.2 : (pose.aiming ? -pose.aimPitch * 0.6 : 0)
        let headM = torsoBase * Mat4.translation(Vec3(0, neckY, 0)) * Mat4.rotationY(-twist * 0.6) * Mat4.rotationX(headPitch)
        out.append(PartDraw(part: .head, layer: .skin, model: headM))
        out.append(PartDraw(part: .head, layer: .eyes, model: headM))
        let hairLayer: RigLayer = (body.hairStyle == .cap || body.hairStyle == .hardhat) ? .hat : .hair
        out.append(PartDraw(part: .head, layer: hairLayer, model: headM))
        if body.hairStyle != .bald && body.hairStyle != .cap && body.hairStyle != .hardhat {
            out.append(PartDraw(part: .head, layer: .hair, model: headM))
        } else if body.hairStyle == .cap || body.hairStyle == .hardhat {
            // Hair under the hat.
            out.append(PartDraw(part: .head, layer: .hairSide, model: headM))
        }

        // Arms. Shoulders ride on the torso.
        let shoulderY = body.torsoLength * 0.86
        let shoulderX = body.shoulders * 0.5
        var armUpperL: Float, armUpperR: Float, armRollL: Float, armRollR: Float
        var foreL: Float, foreR: Float
        if pose.driving {
            armUpperL = -1.05; armUpperR = -1.05; foreL = -0.45; foreR = -0.45
            armRollL = 0.25; armRollR = -0.25
        } else if pose.aiming {
            armUpperR = -1.25 - pose.recoil * 0.18
            armUpperL = -1.10
            armRollR = 0.12
            armRollL = -0.55
            foreR = -0.55
            foreL = -0.75
        } else if pose.down {
            let f = clamp(pose.ragdoll, 0, 1)
            armUpperL = -0.6 - 0.35 * f + 0.80 * f * fsin(ph * 1.3 + 0.3)
            armUpperR = 0.5 - 0.25 * f + 0.80 * f * fsin(ph * 1.1 + 1.9)
            foreL = -0.4 - 0.30 * f + 0.30 * f * fsin(ph + 0.5)
            foreR = -0.2 - 0.35 * f + 0.30 * f * fsin(ph + 2.7)
            armRollL = 0.5 + 0.45 * f
            armRollR = 0.6 + 0.45 * f
        } else {
            let amp = 0.42 * swing + 0.04
            armUpperL = fsin(ph) * amp
            armUpperR = -fsin(ph) * amp
            foreL = -0.22 - max(0, fsin(ph)) * 0.35 * swing
            foreR = -0.22 - max(0, -fsin(ph)) * 0.35 * swing
            armRollL = 0.08
            armRollR = -0.08
        }
        let shoulderL = torsoBase * Mat4.translation(Vec3(-shoulderX, shoulderY, 0))
        let shoulderR = torsoBase * Mat4.translation(Vec3(shoulderX, shoulderY, 0))
        let upperLm = shoulderL * Mat4.rotationX(armUpperL) * Mat4.rotationZ(armRollL)
        let upperRm = shoulderR * Mat4.rotationX(armUpperR) * Mat4.rotationZ(armRollR)
        let foreLm = upperLm * Mat4.translation(Vec3(0, -body.upperArmLength, 0)) * Mat4.rotationX(foreL)
        let foreRm = upperRm * Mat4.translation(Vec3(0, -body.upperArmLength, 0)) * Mat4.rotationX(foreR)
        // Upper arm: top layer (sleeve). Forearm: top layer (sleeve) + skin hands.
        out.append(PartDraw(part: .upperArmL, layer: .top, model: upperLm))
        out.append(PartDraw(part: .upperArmR, layer: .top, model: upperRm))
        out.append(PartDraw(part: .forearmL, layer: .top, model: foreLm))
        out.append(PartDraw(part: .forearmR, layer: .top, model: foreRm))
        out.append(PartDraw(part: .forearmL, layer: .skin, model: foreLm))
        out.append(PartDraw(part: .forearmR, layer: .skin, model: foreRm))
        // Jacket cuff accent at the wrist.
        if body.jacket {
            out.append(PartDraw(part: .forearmL, layer: .accent, model: foreLm))
            out.append(PartDraw(part: .forearmR, layer: .accent, model: foreRm))
        }
        return out
    }

    /// World matrix for a weapon held in the right hand.
    public static func weaponMatrix(body: CharacterBody, pose: RigPose, root: Mat4) -> Mat4 {
        let p = parts(body: body, pose: pose)
        let rightFore = p.first { $0.part == .forearmR && $0.layer == .top }?.model ?? root
        let hand = rightFore * Mat4.translation(Vec3(0, -(body.forearmLength + body.handLength * 0.5), 0.02))
        // The weapon model is built pointing along +Z with the grip at the origin; rotate the
        // hand so the barrel points forward when the arm is raised in the aim pose.
        return root * hand * Mat4.rotationX(pose.aiming ? 1.48 : 1.2)
    }
}

// MARK: - Pedestrians

public struct Pedestrian: Equatable {
    public var bodyIndex: Int
    public var loopIndex: Int
    /// Distance travelled along the loop in metres.
    public var distance: Float
    public var direction: Int
    public var speed: Float
    public var x: Float
    public var z: Float
    public var heading: Float
    public var phase: Float
    public var down: Bool
    public var downTimer: Float
    public var health: Float
    // Ragdoll state (used while `down` is true).
    /// Height of the body above the pavement in metres (0 when standing or lying at rest).
    public var y: Float
    /// Velocity of the knocked-down body in metres per second.
    public var vx: Float
    public var vy: Float
    public var vz: Float
    /// Tumble of the body around the X axis (pitch) and Z axis (roll), radians.
    public var tumblePitch: Float
    public var tumbleRoll: Float
    /// Tumble rates, radians per second.
    public var spinPitch: Float
    public var spinRoll: Float
    /// 0 = lying still, 1 = flailing in flight.
    public var flail: Float

    public init(bodyIndex: Int, loopIndex: Int, distance: Float, direction: Int, speed: Float, x: Float, z: Float, heading: Float) {
        self.bodyIndex = bodyIndex
        self.loopIndex = loopIndex
        self.distance = distance
        self.direction = direction
        self.speed = speed
        self.x = x
        self.z = z
        self.heading = heading
        self.phase = 0
        self.down = false
        self.downTimer = 0
        self.health = 100
        self.y = 0
        self.vx = 0
        self.vy = 0
        self.vz = 0
        self.tumblePitch = 0
        self.tumbleRoll = 0
        self.spinPitch = 0
        self.spinRoll = 0
        self.flail = 0
    }
}

public enum PedestrianSim {
    /// Total length of a walk loop.
    public static func loopLength(_ loop: WalkLoop) -> Float {
        let pts = loop.points
        guard pts.count > 1 else { return 1 }
        var total: Float = 0
        for i in 0..<pts.count {
            let a = pts[i], b = pts[(i + 1) % pts.count]
            total += ((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y)).squareRoot()
        }
        return max(total, 1)
    }

    /// Position and heading at a distance along the loop.
    public static func point(on loop: WalkLoop, distance: Float) -> (x: Float, z: Float, heading: Float) {
        let pts = loop.points
        let total = loopLength(loop)
        var d = distance.truncatingRemainder(dividingBy: total)
        if d < 0 { d += total }
        for i in 0..<pts.count {
            let a = pts[i], b = pts[(i + 1) % pts.count]
            let dx = b.x - a.x, dz = b.y - a.y
            let len = (dx * dx + dz * dz).squareRoot()
            if len < 1e-4 { continue }
            if d <= len {
                let t = d / len
                return (a.x + dx * t, a.y + dz * t, fatan2(dx, dz))
            }
            d -= len
        }
        let a = pts[0]
        return (a.x, a.y, 0)
    }

    /// One fixed-time step for a pedestrian. A knocked-down pedestrian is a ragdoll: the body
    /// flies, tumbles, bounces on the pavement, slides to rest and gets up when the timer runs out.
    public static func step(_ ped: inout Pedestrian, dt: Float, loops: [WalkLoop], colliders: [OBB] = []) {
        if ped.down {
            ragdollStep(&ped, dt: dt, colliders: colliders)
            ped.downTimer -= dt
            if ped.downTimer <= 0 { getUp(&ped) }
            return
        }
        guard loops.indices.contains(ped.loopIndex) else { return }
        let loop = loops[ped.loopIndex]
        let total = loopLength(loop)
        ped.distance += Float(ped.direction) * ped.speed * dt
        if ped.distance > total { ped.distance -= total }
        if ped.distance < 0 { ped.distance += total }
        let p = point(on: loop, distance: ped.distance)
        let dx = p.x - ped.x, dz = p.z - ped.z
        if dx * dx + dz * dz > 1e-6 {
            let target = fatan2(dx, dz)
            var diff = target - ped.heading
            while diff > Float.pi { diff -= Float.pi * 2 }
            while diff < -Float.pi { diff += Float.pi * 2 }
            ped.heading += clamp(diff, -4 * dt, 4 * dt)
        }
        ped.x = p.x
        ped.z = p.z
        // Walk cycle: about 1.7 steps per second at 1.35 m/s.
        ped.phase += dt * (2.2 + ped.speed * 2.6)
    }

    // MARK: - Ragdoll physics

    /// Gravity that pulls a knocked-down body to the ground (m/s²).
    public static let ragdollGravity: Float = 22
    /// Radius of the body on the ground (XZ), used against buildings.
    public static let ragdollRadius: Float = 0.34

    /// Knocks a pedestrian down and launches the body: `vx` / `vz` carry it along the ground,
    /// `vy` lifts it off the pavement and `spinPitch` / `spinRoll` tumble it (radians per second).
    /// The body lies on the ground for `downTime` seconds, then gets up at full health.
    public static func knockDown(_ ped: inout Pedestrian, vx: Float, vy: Float, vz: Float, spinPitch: Float = 0, spinRoll: Float = 0, downTime: Float = 9) {
        ped.down = true
        ped.downTimer = downTime
        ped.health = 0
        ped.vx = vx
        ped.vy = max(vy, 0)
        ped.vz = vz
        ped.spinPitch = clamp(spinPitch, -10, 10)
        ped.spinRoll = clamp(spinRoll, -10, 10)
        ped.flail = 1
    }

    /// Stands the pedestrian up again: the ragdoll state is cleared and health is back to 100.
    public static func getUp(_ ped: inout Pedestrian) {
        ped.down = false
        ped.downTimer = 0
        ped.health = 100
        ped.y = 0
        ped.vx = 0; ped.vy = 0; ped.vz = 0
        ped.tumblePitch = 0; ped.tumbleRoll = 0
        ped.spinPitch = 0; ped.spinRoll = 0
        ped.flail = 0
    }

    /// One physics step of a knocked-down body: gravity, collision with buildings and the bay,
    /// ground bounce, sliding friction and tumble.
    public static func ragdollStep(_ ped: inout Pedestrian, dt: Float, colliders: [OBB]) {
        let wasAirborne = ped.y > 0.001
        ped.vy -= ragdollGravity * dt
        var nx = ped.x + ped.vx * dt
        var nz = ped.z + ped.vz * dt
        // Buildings and props stop the body; it bounces back at 30 % of its speed.
        if abs(ped.vx) + abs(ped.vz) > 0.05 {
            for box in colliders where box.top > 0.25 {
                let res = box.pushCircle(x: nx, z: nz, radius: ragdollRadius)
                guard res.hit else { continue }
                let dx = res.x - nx, dz = res.z - nz
                let l = (dx * dx + dz * dz).squareRoot()
                if l > 1e-4 {
                    let nxn = dx / l, nzn = dz / l
                    let vn = ped.vx * nxn + ped.vz * nzn
                    if vn < 0 {
                        ped.vx -= 1.3 * vn * nxn
                        ped.vz -= 1.3 * vn * nzn
                    }
                }
                nx = res.x
                nz = res.z
            }
            // The bay is not walkable: a body never falls into the water.
            if inHarborWater(nx, nz) {
                if !inHarborWater(nx, ped.z) { nx = ped.x; ped.vx *= -0.25 }
                if inHarborWater(nx, nz) { nz = ped.z; ped.vz *= -0.25 }
                if inHarborWater(nx, nz) { nx = ped.x; nz = ped.z; ped.vx = 0; ped.vz = 0 }
            }
        }
        ped.x = clamp(nx, FixedCityConfig.minX + 8, FixedCityConfig.maxX - 8)
        ped.z = clamp(nz, FixedCityConfig.minZ + 8, FixedCityConfig.maxZ - 8)
        ped.y += ped.vy * dt

        // Tumble in flight; air drag slowly slows the spin.
        ped.tumblePitch += ped.spinPitch * dt
        ped.tumbleRoll += ped.spinRoll * dt
        let airDrag = expf(-0.35 * dt)
        ped.spinPitch *= airDrag
        ped.spinRoll *= airDrag

        if ped.y <= 0 {
            ped.y = 0
            let landing = -ped.vy
            if wasAirborne && landing > 1.6 {
                // The body skips on the pavement and loses most of its speed.
                ped.vy = landing * 0.3
                ped.vx *= 0.62; ped.vz *= 0.62
                ped.spinPitch *= 0.55; ped.spinRoll *= 0.55
            } else {
                // Sliding on the pavement: friction stops the body and the tumble settles flat.
                ped.vy = 0
                let friction = expf(-5.5 * dt)
                ped.vx *= friction; ped.vz *= friction
                let spinDrag = expf(-6 * dt)
                ped.spinPitch *= spinDrag; ped.spinRoll *= spinDrag
                // Finish the rotation at the nearest whole turn: the root is upright again and the
                // lying pose takes over.
                let twoPi = Float.pi * 2
                ped.tumblePitch -= twoPi * (ped.tumblePitch / twoPi).rounded()
                ped.tumbleRoll -= twoPi * (ped.tumbleRoll / twoPi).rounded()
                let settle = expf(-7 * dt)
                ped.tumblePitch *= settle; ped.tumbleRoll *= settle
                if ped.vx * ped.vx + ped.vz * ped.vz < 0.01 { ped.vx = 0; ped.vz = 0 }
                if abs(ped.spinPitch) < 0.05 { ped.spinPitch = 0 }
                if abs(ped.spinRoll) < 0.05 { ped.spinRoll = 0 }
                if abs(ped.tumblePitch) < 0.02 { ped.tumblePitch = 0 }
                if abs(ped.tumbleRoll) < 0.02 { ped.tumbleRoll = 0 }
            }
        }
        // Limbs flail while the body flies; they go slack once it lies still.
        let slide = (ped.vx * ped.vx + ped.vz * ped.vz).squareRoot()
        let motion = abs(ped.vy) * 0.22 + slide * 0.12 + abs(ped.spinPitch) * 0.10 + abs(ped.spinRoll) * 0.10
        ped.flail = clamp(ped.y > 0.02 ? max(0.4, motion) : motion * 0.7, 0, 1)
        ped.phase += dt * (3 + 12 * ped.flail)
    }
}
