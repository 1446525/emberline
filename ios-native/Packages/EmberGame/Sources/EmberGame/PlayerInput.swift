// Frame input for the on-foot player. The touch UI and (later) controllers both
// write this struct; the game rules never read UIKit or SwiftUI directly.
import Foundation

public struct PlayerInput: Equatable {
    /// x = strafe right, y = forward. The length is clamped to 1.
    public var move: SIMD2<Float>
    /// True only on the simulation step where the jump control was pressed.
    public var jump: Bool
    public var sprint: Bool

    public init(move: SIMD2<Float> = .zero, jump: Bool = false, sprint: Bool = false) {
        self.move = move
        self.jump = jump
        self.sprint = sprint
    }
}
