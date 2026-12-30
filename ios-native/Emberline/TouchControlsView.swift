import SwiftUI

/// Touch controls: dynamic left joystick, right-side drag look, RUN and JUMP buttons.
/// Every control writes the shared TouchInput object; the game rules never see SwiftUI.
struct TouchControlsView: View {
    let input: TouchInput

    var body: some View {
        GeometryReader { geo in
            ZStack {
                LookPad(input: input)
                    .ignoresSafeArea()
                HStack(spacing: 0) {
                    JoystickPad(input: input)
                        .frame(width: geo.size.width * 0.44)
                    Spacer(minLength: 0)
                }
                .ignoresSafeArea()
                VStack {
                    Spacer()
                    HStack(spacing: 16) {
                        Spacer()
                        HoldButton(title: "RUN", diameter: 70) { held in
                            input.sprintHeld = held
                        }
                        HoldButton(title: "JUMP", diameter: 86) { held in
                            if held { input.jumpQueued = true }
                        }
                    }
                    .padding(.trailing, 46)
                    .padding(.bottom, 22)
                }
            }
        }
    }
}

/// Drag anywhere on the right side to look around. Deltas are accumulated in points
/// and applied once per frame by the engine.
private struct LookPad: View {
    let input: TouchInput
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
                        input.lookDelta.x += Float(dx)
                        input.lookDelta.y += Float(dy)
                    }
                    .onEnded { _ in
                        last = .zero
                    }
            )
    }
}

/// Dynamic joystick: the base appears where the thumb lands inside the left zone.
private struct JoystickPad: View {
    let input: TouchInput
    @State private var anchor: CGPoint?
    @State private var knob: CGSize = .zero
    private let radius: CGFloat = 64

    var body: some View {
        GeometryReader { geo in
            let idle = CGPoint(x: 124, y: geo.size.height - 118)
            ZStack {
                if let a = anchor {
                    Circle()
                        .strokeBorder(Color.white.opacity(0.5), lineWidth: 2)
                        .frame(width: radius * 2, height: radius * 2)
                        .position(a)
                    Circle()
                        .fill(Color(red: 1.0, green: 0.54, blue: 0.16).opacity(0.88))
                        .frame(width: 54, height: 54)
                        .position(x: a.x + knob.width, y: a.y + knob.height)
                } else {
                    Circle()
                        .strokeBorder(Color.white.opacity(0.28), lineWidth: 2)
                        .frame(width: radius * 2, height: radius * 2)
                        .position(idle)
                    Circle()
                        .fill(Color.white.opacity(0.32))
                        .frame(width: 46, height: 46)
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
                        input.move = SIMD2<Float>(Float(dx / radius), Float(-dy / radius))
                    }
                    .onEnded { _ in
                        anchor = nil
                        knob = .zero
                        input.move = .zero
                    }
            )
        }
    }
}

/// Round press-and-hold button.
private struct HoldButton: View {
    let title: String
    var diameter: CGFloat = 74
    let onChange: (Bool) -> Void
    @State private var held = false

    var body: some View {
        Text(title)
            .font(.system(size: 14, weight: .heavy, design: .rounded))
            .kerning(0.5)
            .foregroundStyle(.white)
            .frame(width: diameter, height: diameter)
            .background(
                Circle().fill(held ? Color(red: 1.0, green: 0.54, blue: 0.16).opacity(0.78) : Color.black.opacity(0.34))
            )
            .overlay(Circle().strokeBorder(Color.white.opacity(held ? 0.9 : 0.36), lineWidth: 2))
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if !held {
                            held = true
                            onChange(true)
                        }
                    }
                    .onEnded { _ in
                        held = false
                        onChange(false)
                    }
            )
    }
}
