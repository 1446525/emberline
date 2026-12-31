import Foundation
import SwiftUI
import EmberGame
import EmberCore
import EmberRender

/// Root overlay: title screen with the PS5 control legend, in-game HUD + touch controls,
/// pause panel and the settings panel (sensitivity sliders, invert-Y, vibration).
struct GameOverlayView: View {
    @ObservedObject var hud: HudModel
    let engine: GameEngine
    @State private var showSettingsFromTitle = false

    var body: some View {
        ZStack {
            if hud.started {
                TouchControlsView(input: engine.input)
                    .allowsHitTesting(!hud.paused)
                hudChrome
            } else {
                TitleView(engine: engine, showSettings: $showSettingsFromTitle)
            }
            if hud.paused {
                PauseView(engine: engine)
            }
            if !hud.started && showSettingsFromTitle {
                SettingsSheet(hud: hud, engine: engine) {
                    showSettingsFromTitle = false
                }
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
        let info = hud.info
        return ZStack {
            // Top bar: district, prompt, FPS and pause.
            VStack(spacing: 6) {
                HStack(spacing: 12) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(Color(red: 1.0, green: 0.54, blue: 0.16))
                            .frame(width: 8, height: 8)
                        Text(info.district)
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(Color.black.opacity(0.45)))

                    Spacer()

                    Text("\(hud.fps) FPS")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.88))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Color.black.opacity(0.45)))

                    Button {
                        engine.togglePause()
                    } label: {
                        Image(systemName: "pause.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(Color.black.opacity(0.45)))
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.3), lineWidth: 1.5))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .padding(.horizontal, 54)
            .padding(.top, 12)

            if hud.neural.settings.performanceOverlay {
                VStack {
                    HStack {
                        NeuralPerformanceOverlay(snapshot: hud.neuralOverlay)
                        Spacer()
                    }
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.top, 64)
                .allowsHitTesting(false)
            }

            // Prompt above the bottom edge.
            VStack {
                Spacer()
                if let prompt = info.prompt {
                    Text(prompt)
                        .font(.system(size: 15, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(Color.black.opacity(0.62)))
                        .overlay(Capsule().strokeBorder(Color(red: 1.0, green: 0.54, blue: 0.16).opacity(0.85), lineWidth: 1.5))
                        .padding(.bottom, 96)
                }
            }

            // Bottom centre: vehicle or weapon readout.
            VStack {
                Spacer()
                if info.onFoot {
                    weaponPanel(info)
                } else {
                    vehiclePanel(info)
                }
            }
            .padding(.bottom, 16)

            // Hit marker: a short flash after a successful hit.
            if engine.hitFlash > 0.05 {
                Image(systemName: "xmark")
                    .font(.system(size: 26, weight: .black))
                    .foregroundStyle(.white.opacity(Double(min(1, engine.hitFlash))))
                    .shadow(color: .black.opacity(0.6), radius: 2)
            }
        }
    }

    private func weaponPanel(_ info: HudInfo) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .trailing, spacing: 2) {
                Text(info.weaponName)
                    .font(.system(size: 15, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                Text(info.weaponClass.uppercased())
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.65))
            }
            Text(info.reloading ? "RELOADING" : "\(info.ammo) / \(info.magazine)")
                .font(.system(size: 20, weight: .heavy, design: .monospaced))
                .foregroundStyle(info.reloading ? Color(red: 1.0, green: 0.72, blue: 0.32) : .white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Capsule().fill(Color.black.opacity(0.50)))
            if info.aiming {
                Text("AIM")
                    .font(.system(size: 10, weight: .heavy, design: .rounded))
                    .foregroundStyle(Color(red: 0.08, green: 0.06, blue: 0.05))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color(red: 1.0, green: 0.60, blue: 0.24)))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.black.opacity(0.34)))
    }

    private func vehiclePanel(_ info: HudInfo) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(info.vehicleName)
                    .font(.system(size: 15, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                Text(info.vehicleClass.uppercased())
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.65))
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("\(info.speedKmh)")
                    .font(.system(size: 24, weight: .heavy, design: .monospaced))
                    .foregroundStyle(.white)
                Text("KM/H")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.65))
            }
            Text(info.gear)
                .font(.system(size: 18, weight: .heavy, design: .rounded))
                .foregroundStyle(Color(red: 0.08, green: 0.06, blue: 0.05))
                .frame(width: 30, height: 30)
                .background(Circle().fill(Color(red: 1.0, green: 0.60, blue: 0.24)))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.black.opacity(0.40)))
    }
}

// MARK: - Title

private struct TitleView: View {
    let engine: GameEngine
    @Binding var showSettings: Bool

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color.black.opacity(0.86), Color.black.opacity(0.30), Color.black.opacity(0.82)],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()

            HStack(alignment: .center, spacing: 34) {
                VStack(spacing: 10) {
                    Text("EMBERLINE")
                        .font(.system(size: 58, weight: .black, design: .rounded))
                        .kerning(9)
                        .foregroundStyle(LinearGradient(
                            colors: [Color(red: 1.0, green: 0.74, blue: 0.36), Color(red: 1.0, green: 0.40, blue: 0.10)],
                            startPoint: .top, endPoint: .bottom
                        ))
                        .shadow(color: Color.black.opacity(0.6), radius: 12, y: 4)
                    Text("PORT CALIGO · NATIVE · MILESTONE 2")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .kerning(4)
                        .foregroundStyle(.white.opacity(0.86))
                    Text("Rhea Calloway, on foot or behind the wheel")
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.76))

                    HStack(spacing: 14) {
                        Button {
                            engine.startGame()
                        } label: {
                            Text("START")
                                .font(.system(size: 20, weight: .heavy, design: .rounded))
                                .kerning(2)
                                .foregroundStyle(Color(red: 0.08, green: 0.06, blue: 0.05))
                                .padding(.horizontal, 40)
                                .padding(.vertical, 13)
                                .background(Capsule().fill(LinearGradient(
                                    colors: [Color(red: 1.0, green: 0.68, blue: 0.30), Color(red: 0.95, green: 0.42, blue: 0.10)],
                                    startPoint: .top, endPoint: .bottom
                                )))
                        }
                        .buttonStyle(.plain)

                        Button {
                            showSettings = true
                        } label: {
                            Text("SETTINGS")
                                .font(.system(size: 16, weight: .heavy, design: .rounded))
                                .kerning(1.5)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 26)
                                .padding(.vertical, 12)
                                .background(Capsule().fill(Color.white.opacity(0.14)))
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.4), lineWidth: 1.5))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 6)
                }

                // PS5 control legend.
                VStack(alignment: .leading, spacing: 5) {
                    Text("PS5 CONTROLS")
                        .font(.system(size: 12, weight: .heavy, design: .rounded))
                        .kerning(2)
                        .foregroundStyle(Color(red: 1.0, green: 0.62, blue: 0.26))
                        .padding(.bottom, 2)
                    legend("On foot", [
                        ("Left stick", "Move"),
                        ("Right stick / drag", "Look"),
                        ("✕", "Jump"),
                        ("○", "Dodge roll"),
                        ("△", "Enter nearest car"),
                        ("□", "Reload"),
                        ("L1 / L3", "Sprint"),
                        ("L2 (hold) / R2", "Aim / fire"),
                        ("R1, D-pad → ←", "Next / previous weapon"),
                    ])
                    legend("Driving", [
                        ("R2 / L2", "Throttle / brake + reverse"),
                        ("Left stick", "Steer"),
                        ("R1", "Handbrake / siren (emergency)"),
                        ("R3", "Recentre camera"),
                        ("△", "Exit vehicle"),
                        ("Options", "Pause"),
                    ])
                }
                .padding(16)
                .frame(width: 300, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 16).fill(Color.black.opacity(0.50)))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
            }
            .padding(.horizontal, 26)
        }
    }

    private func legend(_ title: String, _ rows: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .heavy, design: .rounded))
                .foregroundStyle(.white.opacity(0.55))
                .padding(.top, 2)
            ForEach(rows.indices, id: \.self) { i in
                HStack(spacing: 8) {
                    Text(rows[i].0)
                        .font(.system(size: 11, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                        .frame(width: 112, alignment: .leading)
                    Text(rows[i].1)
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.72))
                }
            }
        }
    }
}

// MARK: - Pause

private struct PauseView: View {
    let engine: GameEngine
    @State private var showSettings = false

    var body: some View {
        ZStack {
            Color.black.opacity(0.66).ignoresSafeArea()
            HStack(spacing: 0) {
                VStack(spacing: 14) {
                    Text("PAUSED")
                        .font(.system(size: 32, weight: .black, design: .rounded))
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
                    Button {
                        showSettings.toggle()
                    } label: {
                        Text(showSettings ? "HIDE SETTINGS" : "CONTROLS & SENSITIVITY")
                            .font(.system(size: 13, weight: .heavy, design: .rounded))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 9)
                            .background(Capsule().fill(Color.white.opacity(0.14)))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.35), lineWidth: 1.2))
                    }
                    .buttonStyle(.plain)
                }
                .frame(width: 300)
                if showSettings {
                    SettingsPanel(hud: engine.hud, engine: engine)
                        .frame(width: 380)
                }
            }
            .padding(26)
            .background(RoundedRectangle(cornerRadius: 22).fill(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.94)))
            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
        }
    }
}

private struct SettingsSheet: View {
    @ObservedObject var hud: HudModel
    let engine: GameEngine
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.66).ignoresSafeArea()
            VStack(spacing: 12) {
                SettingsPanel(hud: hud, engine: engine)
                Button(action: onClose) {
                    Text("DONE")
                        .font(.system(size: 16, weight: .heavy, design: .rounded))
                        .kerning(1)
                        .foregroundStyle(Color(red: 0.08, green: 0.06, blue: 0.05))
                        .padding(.horizontal, 36)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Color(red: 1.0, green: 0.56, blue: 0.18)))
                }
                .buttonStyle(.plain)
            }
            .padding(22)
            .background(RoundedRectangle(cornerRadius: 22).fill(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.95)))
            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        }
    }
}

/// Sensitivity sliders and toggles, bound directly to the persisted settings.
private struct SettingsPanel: View {
    @ObservedObject var hud: HudModel
    let engine: GameEngine

    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 10) {
            Text("CONTROLS & SENSITIVITY")
                .font(.system(size: 13, weight: .heavy, design: .rounded))
                .kerning(2)
                .foregroundStyle(Color(red: 1.0, green: 0.62, blue: 0.26))

            slider("Look sensitivity (camera / touch pad)", value: Binding(
                get: { Double(hud.settings.lookSensitivity) },
                set: { hud.settings.lookSensitivity = Float($0) }
            ), range: 0.3...3.0, format: "%.2f")

            slider("Aim sensitivity (while holding L2)", value: Binding(
                get: { Double(hud.settings.aimSensitivity) },
                set: { hud.settings.aimSensitivity = Float($0) }
            ), range: 0.2...2.0, format: "%.2f")

            slider("Steering sensitivity (vehicles)", value: Binding(
                get: { Double(hud.settings.steerSensitivity) },
                set: { hud.settings.steerSensitivity = Float($0) }
            ), range: 0.4...2.0, format: "%.2f")

            slider("Stick look speed (right stick)", value: Binding(
                get: { Double(hud.settings.stickLookSpeed) },
                set: { hud.settings.stickLookSpeed = Float($0) }
            ), range: 0.8...8.0, format: "%.1f")

            Toggle(isOn: Binding(
                get: { hud.settings.invertY },
                set: { hud.settings.invertY = $0 }
            )) {
                Text("Invert vertical look")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
            }
            .toggleStyle(SwitchToggleStyle(tint: Color(red: 1.0, green: 0.54, blue: 0.16)))

            Toggle(isOn: Binding(
                get: { hud.settings.autoRecenterCamera },
                set: { hud.settings.autoRecenterCamera = $0 }
            )) {
                Text("Auto-recentre driving camera")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
            }
            .toggleStyle(SwitchToggleStyle(tint: Color(red: 1.0, green: 0.54, blue: 0.16)))

            Toggle(isOn: Binding(
                get: { hud.settings.vibration },
                set: { hud.settings.vibration = $0 }
            )) {
                Text("Vibration / haptics")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
            }
            .toggleStyle(SwitchToggleStyle(tint: Color(red: 1.0, green: 0.54, blue: 0.16)))

            NeuralSettingsSection(model: hud.neural)
                .padding(.top, 6)

            WorldSettingsSection(engine: engine)
                .padding(.top, 6)

            Button {
                hud.resetSettings()
            } label: {
                Text("RESET TO DEFAULTS")
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                    .kerning(1)
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(Color.white.opacity(0.12)))
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
        }
        .frame(maxHeight: 430)
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.black.opacity(0.45)))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, format: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.88))
                Spacer()
                Text(String(format: format, value.wrappedValue))
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color(red: 1.0, green: 0.62, blue: 0.26))
            }
            Slider(value: value, in: range)
                .tint(Color(red: 1.0, green: 0.54, blue: 0.16))
        }
    }
}


/// Neural graphics settings: every control is bound to the persisted settings and drives the
/// real pipeline (see NeuralRenderingEngine / Renderer).
private struct NeuralSettingsSection: View {
    @ObservedObject var model: NeuralGraphicsModel
    private let accent = Color(red: 1.0, green: 0.54, blue: 0.16)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("NEURAL GRAPHICS")
                .font(.system(size: 13, weight: .heavy, design: .rounded))
                .kerning(2)
                .foregroundStyle(Color(red: 1.0, green: 0.62, blue: 0.26))

            // Presets
            HStack(spacing: 6) {
                ForEach(GraphicsPreset.allCases) { p in
                    Button {
                        model.setPreset(p)
                    } label: {
                        Text(p.title)
                            .font(.system(size: 11, weight: .heavy, design: .rounded))
                            .foregroundStyle(model.settings.preset == p ? Color(red: 0.08, green: 0.06, blue: 0.05) : .white)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Capsule().fill(model.settings.preset == p ? accent : Color.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                }
            }

            Text("RENDERING QUALITY")
                .font(.system(size: 11, weight: .heavy, design: .rounded)).kerning(1.5)
                .foregroundStyle(.white.opacity(0.6))

            sliderRow("Internal render scale", value: Binding(
                get: { Double(model.settings.renderScale) },
                set: { model.settings.renderScale = Float($0) }
            ), range: 0.5...1.0, format: "%.0f%%", scale: 100)

            toggle("Dynamic resolution", $model.settings.dynamicResolution)
            toggle("Temporal upscaling", $model.settings.temporalUpscaling)

            picker("Upscaler", selection: $model.settings.upscaler, options: UpscalerChoice.allCases, title: { $0.title })
            toggle("Neural super-resolution (detail)", $model.settings.neuralDetailEnhancement)
            toggle("Neural denoising", $model.settings.neuralDenoising)
            toggle("Ray tracing (hardware, hybrid)", $model.settings.rayTracing)

            sliderRow("Reflection quality", value: Binding(
                get: { Double(model.settings.reflectionQuality) },
                set: { model.settings.reflectionQuality = Float($0) }
            ), range: 0...1, format: "%.0f%%", scale: 100)

            sliderRow("Shadow quality", value: Binding(
                get: { Double(model.settings.shadowQuality) },
                set: { model.settings.shadowQuality = Float($0) }
            ), range: 0...1, format: "%.0f%%", scale: 100)

            toggle("Ambient occlusion", $model.settings.ambientOcclusion)

            Text("FRAME GENERATION")
                .font(.system(size: 11, weight: .heavy, design: .rounded)).kerning(1.5)
                .foregroundStyle(.white.opacity(0.6))

            toggle("Frame generation", $model.settings.frameGeneration)

            sliderRow("Frame-generation intensity", value: Binding(
                get: { Double(model.settings.frameGenIntensity) },
                set: { model.settings.frameGenIntensity = Int($0.rounded()) }
            ), range: 0...100, format: "%.0f%%")

            picker("Frame-generation method", selection: $model.settings.frameGenMethod, options: FrameGenMethod.allCases, title: { $0.title })
            picker("Frame-generation quality", selection: $model.settings.frameGenQuality, options: NeuralGraphicsQuality.allCases, title: { $0.title })
            toggle("Motion-aware interpolation", $model.settings.motionAwareInterpolation)
            toggle("Artifact correction", $model.settings.artifactCorrection)

            Text("PERFORMANCE")
                .font(.system(size: 11, weight: .heavy, design: .rounded)).kerning(1.5)
                .foregroundStyle(.white.opacity(0.6))

            sliderRow("Max FPS", value: Binding(
                get: { Double(model.settings.maxFPS) },
                set: { model.settings.maxFPS = Int($0.rounded()) }
            ), range: Double(NeuralGraphicsSettings.minFPS)...Double(NeuralGraphicsSettings.maxAllowedFPS), format: "%.0f FPS")

            HStack(spacing: 6) {
                ForEach([60, 120, 240, 1000, 10000], id: \.self) { cap in
                    Button {
                        model.settings.maxFPS = cap
                    } label: {
                        Text(cap == 10000 ? "10K" : "\(cap)")
                            .font(.system(size: 10, weight: .heavy, design: .rounded))
                            .foregroundStyle(model.settings.maxFPS == cap ? Color(red: 0.08, green: 0.06, blue: 0.05) : .white)
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .background(Capsule().fill(model.settings.maxFPS == cap ? accent : Color.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                }
            }

            toggle("Performance overlay", $model.settings.performanceOverlay)
            toggle("Automatic quality adjustment", $model.settings.automaticQuality)
            toggle("Thermal-aware rendering", $model.settings.thermalAware)

            if model.capabilities.supportsRayTracing == false || !model.capabilities.metalFXTemporal {
                Text(capabilityNotes)
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.55))
            }

            Button {
                model.reset()
            } label: {
                Text("RESET GRAPHICS TO DEFAULTS")
                    .font(.system(size: 11, weight: .heavy, design: .rounded)).kerning(1)
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 16).padding(.vertical, 7)
                    .background(Capsule().fill(Color.white.opacity(0.12)))
            }
            .buttonStyle(.plain)
        }
    }

    private var capabilityNotes: String {
        var lines: [String] = []
        let c = model.capabilities
        lines.append("Device: \(c.deviceName) · GPU cores: \(c.gpuCores)")
        lines.append("Ray tracing: \(c.supportsRayTracing ? "supported" : "unsupported (SSR fallback)")")
        lines.append("MetalFX temporal: \(c.metalFXTemporal ? "supported" : "unavailable (bilinear fallback)")")
        lines.append("Frame generation: \(c.rifeStatus)")
        if let modelInfo = c.notes.last { lines.append(modelInfo) }
        return lines.joined(separator: "\n")
    }

    private func toggle(_ title: String, _ binding: Binding<Bool>) -> some View {
        Toggle(isOn: binding) {
            Text(title).font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(.white)
        }
        .toggleStyle(SwitchToggleStyle(tint: accent))
    }

    private func picker<T: Hashable & Identifiable>(_ title: String, selection: Binding<T>, options: [T], title titleOf: @escaping (T) -> String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.88))
            Picker(title, selection: selection) {
                ForEach(options) { o in Text(titleOf(o)).tag(o) }
            }
            .pickerStyle(.menu)
            .tint(accent)
        }
    }

    private func sliderRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, format: String, scale: Double = 1) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.88))
                Spacer()
                Text(String(format: format, value.wrappedValue * scale))
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color(red: 1.0, green: 0.62, blue: 0.26))
            }
            Slider(value: value, in: range).tint(accent)
        }
    }
}

/// Time of day, weather and post-processing toggles. Values live in the engine (not persisted).
private struct WorldSettingsSection: View {
    let engine: GameEngine
    @State private var hours: Double = 17.2
    @State private var speed: Double = 2
    @State private var weather: WeatherKind = .clear
    @State private var fx = RenderSettings()
    private let accent = Color(red: 1.0, green: 0.54, blue: 0.16)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header("WORLD")
            sliderRow("Time of day", value: Binding(
                get: { hours },
                set: { hours = $0; engine.setTimeOfDay(Float($0)) }
            ), range: 0...23.99, text: String(format: "%02d:%02d", Int(hours) % 24, Int((hours - floor(hours)) * 60)))
            sliderRow("Time speed (game minutes per second)", value: Binding(
                get: { speed },
                set: { speed = $0; engine.setTimeSpeed(minutesPerSecond: Float($0)) }
            ), range: 0...60, text: speed < 0.05 ? "paused" : String(format: "%.1f", speed))
            VStack(alignment: .leading, spacing: 3) {
                Text("Weather").font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.88))
                Picker("Weather", selection: Binding(
                    get: { weather },
                    set: { weather = $0; engine.setWeather($0) }
                )) {
                    ForEach(WeatherKind.allCases, id: \.self) { w in Text(w.label).tag(w) }
                }
                .pickerStyle(.segmented)
            }

            header("POST-PROCESSING")
            fxToggle("Auto exposure (eye adaptation)", \.autoExposure)
            fxToggle("Colour grading", \.colorGrading)
            fxToggle("Motion blur", \.motionBlur)
            fxToggle("Depth of field", \.depthOfField)
            fxToggle("Lens flare", \.lensFlare)
            fxToggle("Film grain", \.filmGrain)
            fxToggle("Chromatic aberration", \.chromaticAberration)
            fxToggle("Rain on lens", \.rainOverlay)

            header("RENDERING FEATURES")
            fxToggle("Contact shadows", \.contactShadows)
            fxToggle("Parallax occlusion mapping", \.parallax)
            fxToggle("Reflection probe", \.probes)
            fxToggle("Volumetric street lights", \.volumetricLocal)
            fxToggle("GPU-driven shadow culling", \.gpuCulling)
        }
        .onAppear {
            hours = Double(engine.environment.hours)
            speed = Double(engine.environment.minutesPerSecond)
            weather = engine.environment.weather
            fx = engine.renderSettings
        }
    }

    private func header(_ t: String) -> some View {
        Text(t)
            .font(.system(size: 11, weight: .heavy, design: .rounded)).kerning(1.5)
            .foregroundStyle(.white.opacity(0.6))
    }

    private func fxToggle(_ title: String, _ key: WritableKeyPath<RenderSettings, Bool>) -> some View {
        Toggle(isOn: Binding(
            get: { fx[keyPath: key] },
            set: { fx[keyPath: key] = $0; engine.renderSettings = fx }
        )) {
            Text(title).font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(.white)
        }
        .toggleStyle(SwitchToggleStyle(tint: accent))
    }

    private func sliderRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.88))
                Spacer()
                Text(text)
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color(red: 1.0, green: 0.62, blue: 0.26))
            }
            Slider(value: value, in: range).tint(accent)
        }
    }
}

/// Real-time performance overlay. Every value comes from the NeuralPerformanceMonitor; values
/// that cannot be measured are shown as "unavailable".
private struct NeuralPerformanceOverlay: View {
    let snapshot: OverlaySnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            row("Render FPS", String(format: "%.1f", snapshot.renderFPS))
            row("Presented FPS", String(format: "%.1f", snapshot.presentedFPS))
            row("Simulation FPS", String(format: "%.0f", snapshot.simFPS))
            row("Generated frames", "\(snapshot.generatedFrames)")
            row("Frame-gen %", "\(snapshot.frameGenPercent)%")
            row("GPU ms", String(format: "%.2f", snapshot.gpuMs))
            row("CPU ms", String(format: "%.2f", snapshot.cpuMs))
            row("Neural ms", snapshot.neuralMs > 0 ? String(format: "%.2f", snapshot.neuralMs) : "unavailable")
            row("Internal", "\(snapshot.internalW)×\(snapshot.internalH)")
            row("Output", "\(snapshot.outputW)×\(snapshot.outputH)")
            row("Model", snapshot.model)
            row("Upscaler", snapshot.upscaler)
            row("Frame gen", snapshot.frameGenMethod)
            row("Memory", String(format: "%.0f MB", snapshot.memoryMB))
            row("Thermal", snapshot.thermal)
            row("Quality", snapshot.qualityReason)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.55)))
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack(spacing: 8) {
            Text(k).font(.system(size: 9, weight: .semibold, design: .monospaced)).foregroundStyle(.white.opacity(0.6))
            Spacer(minLength: 4)
            Text(v).font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundStyle(.white.opacity(0.92))
        }
        .frame(minWidth: 200)
    }
}
