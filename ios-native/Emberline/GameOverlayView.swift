import SwiftUI

/// Root overlay: title screen, in-game HUD, touch controls and the pause panel.
struct GameOverlayView: View {
    @ObservedObject var hud: HudModel
    let engine: GameEngine

    var body: some View {
        ZStack {
            if hud.started {
                TouchControlsView(input: engine.input)
                hudChrome
            } else {
                TitleView(engine: engine)
            }
            if hud.paused {
                PauseView(engine: engine)
            }
            if let message = hud.errorMessage {
                VStack(spacing: 10) {
                    Text("EMBERLINE")
                        .font(.system(size: 30, weight: .heavy, design: .rounded))
                        .foregroundStyle(Color(red: 1.0, green: 0.54, blue: 0.16))
                    Text(message)
                        .font(.system(size: 15, weight: .medium, design: .rounded))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                }
                .padding(24)
                .background(RoundedRectangle(cornerRadius: 18).fill(Color.black.opacity(0.85)))
                .padding(40)
            }
        }
        .ignoresSafeArea()
    }

    private var hudChrome: some View {
        VStack {
            HStack(spacing: 12) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(Color(red: 1.0, green: 0.54, blue: 0.16))
                        .frame(width: 8, height: 8)
                    Text(hud.location)
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Capsule().fill(Color.black.opacity(0.42)))

                Spacer()

                Text("\(hud.fps) FPS")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.88))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(Color.black.opacity(0.42)))

                Button {
                    engine.togglePause()
                } label: {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(Color.black.opacity(0.42)))
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.3), lineWidth: 1.5))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 54)
            .padding(.top, 14)
            Spacer()
        }
    }
}

private struct TitleView: View {
    let engine: GameEngine

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color.black.opacity(0.82), Color.black.opacity(0.25), Color.black.opacity(0.74)],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 12) {
                Text("EMBERLINE")
                    .font(.system(size: 62, weight: .black, design: .rounded))
                    .kerning(10)
                    .foregroundStyle(LinearGradient(
                        colors: [Color(red: 1.0, green: 0.74, blue: 0.36), Color(red: 1.0, green: 0.40, blue: 0.10)],
                        startPoint: .top, endPoint: .bottom
                    ))
                    .shadow(color: Color.black.opacity(0.6), radius: 12, y: 4)
                Text("PORT CALIGO · NATIVE")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .kerning(5)
                    .foregroundStyle(.white.opacity(0.86))
                Text("Left side: move   ·   Right side: drag to look")
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.8))
                    .padding(.top, 6)
                Button {
                    engine.startGame()
                } label: {
                    Text("START")
                        .font(.system(size: 20, weight: .heavy, design: .rounded))
                        .kerning(2)
                        .foregroundStyle(Color(red: 0.08, green: 0.06, blue: 0.05))
                        .padding(.horizontal, 42)
                        .padding(.vertical, 14)
                        .background(Capsule().fill(LinearGradient(
                            colors: [Color(red: 1.0, green: 0.68, blue: 0.30), Color(red: 0.95, green: 0.42, blue: 0.10)],
                            startPoint: .top, endPoint: .bottom
                        )))
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
                Text("Milestone 1 · Port Caligo on foot: city layout, Metal renderer, touch controls")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.55))
                    .padding(.top, 4)
            }
            .padding(24)
        }
    }
}

private struct PauseView: View {
    let engine: GameEngine

    var body: some View {
        ZStack {
            Color.black.opacity(0.62).ignoresSafeArea()
            VStack(spacing: 16) {
                Text("PAUSED")
                    .font(.system(size: 34, weight: .black, design: .rounded))
                    .kerning(6)
                    .foregroundStyle(Color(red: 1.0, green: 0.60, blue: 0.24))
                Button {
                    engine.togglePause()
                } label: {
                    Text("RESUME")
                        .font(.system(size: 18, weight: .heavy, design: .rounded))
                        .kerning(1)
                        .foregroundStyle(Color(red: 0.08, green: 0.06, blue: 0.05))
                        .padding(.horizontal, 36)
                        .padding(.vertical, 12)
                        .background(Capsule().fill(Color(red: 1.0, green: 0.56, blue: 0.18)))
                }
                .buttonStyle(.plain)
            }
            .padding(30)
            .background(RoundedRectangle(cornerRadius: 22).fill(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.92)))
            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
        }
    }
}
