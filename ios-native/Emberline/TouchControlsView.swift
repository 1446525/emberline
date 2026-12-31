import SwiftUI
import EmberGame

/// Touch controls in the PS5 (DualSense) layout:
/// left dynamic stick + L1/L2 shoulder buttons, right drag-to-look pad + R1/R2,
/// face buttons △○✕□, D-pad, L3 and R3. Every control writes the shared InputState.
struct TouchControlsView: View {
    let input: InputState

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // Right side: drag anywhere to look around.
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    LookPad(input: input)
                        .frame(width: geo.size.width * 0.56)
                }
                .ignoresSafeArea()

                // Left side: dynamic movement stick.
                HStack(spacing: 0) {
                    JoystickPad(input: input)
                        .frame(width: geo.size.width * 0.44)
                    Spacer(minLength: 0)
                }
                .ignoresSafeArea()

                // Shoulder buttons: L2/L1 top-left, R2/R1 top-right.
                VStack {
                    HStack(alignment: .top, spacing: 10) {
                        Spacer().frame(width: geo.size.width * 0.15)
                        PadButtonView(input: input, button: .l2, caption: "AIM", diameter: 58)
                        PadButtonView(input: input, button: .l1, caption: "SPRINT", diameter: 52)
                        Spacer()
                        PadButtonView(input: input, button: .r2, caption: "FIRE", diameter: 68)
                        PadButtonView(input: input, button: .r1, caption: "SWAP", diameter: 52)
                        Spacer().frame(width: geo.size.width * 0.06)
                    }
                    .padding(.top, 66)
                    Spacer()
                }

                // Face cluster, D-pad, L3 and R3.
                VStack {
                    Spacer()
                    HStack(alignment: .bottom, spacing: 14) {
                        Spacer()
                        PadButtonView(input: input, button: .l3, caption: "SPRINT", diameter: 44)
                        DPadView(input: input)
                        FaceCluster(input: input)
                        VStack {
                            PadButtonView(input: input, button: .r3, caption: "CAM", diameter: 44)
                            Spacer().frame(height: 16)
                        }
                    }
                    .padding(.trailing, 22)
                    .padding(.bottom, 10)
                }
            }
        }
    }
}

/// Drag anywhere on the right side to look around. Deltas are accumulated in points
/// and applied once per frame by the engine.
private struct LookPad: View {
    let input: InputState
    @State private var last: CGSize = .zero

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        let dx = value.translation.width - last.width
                        let dy = value.translation.height - last.height
                        last = value.translation
                        input.touchLook.x += Float(dx)
                        input.touchLook.y += Float(dy)
                    }
                    .onEnded { _ in
                        last = .zero
                    }
            )
    }
}

/// Dynamic joystick: the base appears where the thumb lands inside the left zone.
private struct JoystickPad: View {
    let input: InputState
    @State private var anchor: CGPoint?
    @State private var knob: CGSize = .zero
    // Smaller radius: full run speed is reached with less thumb travel.
    private let radius: CGFloat = 48

    var body: some View {
        GeometryReader { geo in
            let idle = CGPoint(x: 112, y: geo.size.height - 108)
            ZStack {
                if let a = anchor {
                    Circle()
                        .strokeBorder(Color.white.opacity(0.5), lineWidth: 2)
                        .frame(width: radius * 2, height: radius * 2)
                        .position(a)
                    Circle()
                        .fill(Color(red: 1.0, green: 0.54, blue: 0.16).opacity(0.88))
                        .frame(width: 46, height: 46)
                        .position(x: a.x + knob.width, y: a.y + knob.height)
                } else {
                    Circle()
                        .strokeBorder(Color.white.opacity(0.26), lineWidth: 2)
                        .frame(width: radius * 2, height: radius * 2)
                        .position(idle)
                    Circle()
                        .fill(Color.white.opacity(0.30))
                        .frame(width: 44, height: 44)
                        .position(idle)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        let a = anchor ?? value.startLocation
                        if anchor == nil { anchor = a }
                        var dx = value.location.x - a.x
                        var dy = value.location.y - a.y
                        let dist = (dx * dx + dy * dy).squareRoot()
                        if dist > radius {
                            let k = radius / dist
                            dx *= k
                            dy *= k
                        }
                        knob = CGSize(width: dx, height: dy)
                        input.touchMove = SIMD2<Float>(Float(dx / radius), Float(-dy / radius))
                    }
                    .onEnded { _ in
                        anchor = nil
                        knob = .zero
                        input.touchMove = .zero
                    }
            )
        }
    }
}

/// Round PS5 button with glyph and a small caption. Sends hold / press edges.
private struct PadButtonView: View {
    let input: InputState
    let button: PadButton
    var caption: String = ""
    var diameter: CGFloat = 58
    var tint: Color = Color(red: 1.0, green: 0.54, blue: 0.16)
    @State private var held = false

    var body: some View {
        VStack(spacing: 2) {
            Text(button.glyph)
                .font(.system(size: button.glyph.count > 1 ? 14 : 22, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: diameter, height: diameter)
                .background(Circle().fill(held ? tint.opacity(0.78) : Color.black.opacity(0.36)))
                .overlay(Circle().strokeBorder(Color.white.opacity(held ? 0.95 : 0.40), lineWidth: 2))
                .contentShape(Circle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            if !held {
                                held = true
                                input.hold(button)
                            }
                        }
                        .onEnded { _ in
                            held = false
                            input.release(button)
                        }
                )
            if !caption.isEmpty {
                Text(caption)
                    .font(.system(size: 8, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.72))
            }
        }
    }
}

/// Face buttons: △ top, □ left, ○ right, ✕ bottom.
private struct FaceCluster: View {
    let input: InputState
    private let size: CGFloat = 152
    private let d: CGFloat = 54

    var body: some View {
        ZStack {
            PadButtonView(input: input, button: .triangle, diameter: d)
                .position(x: size / 2, y: d / 2 + 2)
            PadButtonView(input: input, button: .square, diameter: d)
                .position(x: d / 2 + 2, y: size / 2)
            PadButtonView(input: input, button: .circle, diameter: d)
                .position(x: size - d / 2 - 2, y: size / 2)
            PadButtonView(input: input, button: .cross, diameter: d)
                .position(x: size / 2, y: size - d / 2 - 2)
        }
        .frame(width: size, height: size)
    }
}

/// D-pad: ← previous weapon, → next weapon (menu navigation in future modules).
private struct DPadView: View {
    let input: InputState
    private let d: CGFloat = 36

    var body: some View {
        ZStack {
            PadButtonView(input: input, button: .dpadUp, diameter: d)
                .position(x: 46, y: 18)
            PadButtonView(input: input, button: .dpadDown, diameter: d)
                .position(x: 46, y: 74)
            PadButtonView(input: input, button: .dpadLeft, diameter: d)
                .position(x: 18, y: 46)
            PadButtonView(input: input, button: .dpadRight, diameter: d)
                .position(x: 74, y: 46)
        }
        .frame(width: 92, height: 92)
    }
}
