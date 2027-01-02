import Foundation
import SwiftUI
import EmberGame

/// Root overlay: title screen with the PS5 control legend, in-game HUD + touch controls,
/// pause panel and the settings panel (graphics presets plus controls, sensitivity and switches).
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
                SettingsSheet(hud: hud) {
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
                        Text(showSettings ? "HIDE SETTINGS" : "SETTINGS")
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
                    SettingsPanel(hud: engine.hud)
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
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.66).ignoresSafeArea()
            VStack(spacing: 12) {
                SettingsPanel(hud: hud)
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

/// Graphics and control options, bound directly to the persisted settings.
private struct SettingsPanel: View {
    @ObservedObject var hud: HudModel

    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 10) {
            NeuralSettingsSection(model: hud.neural)

            Text("CONTROLS")
                .font(.system(size: 13, weight: .heavy, design: .rounded))
                .kerning(2)
                .foregroundStyle(Color(red: 1.0, green: 0.62, blue: 0.26))
                .padding(.top, 8)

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

            Button {
                hud.resetSettings()
            } label: {
                Text("RESET CONTROLS TO DEFAULTS")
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


/// Graphics settings. The main screen shows only the preset choice and the switches most players
/// need; the technical options live under "Advanced graphics" with plain-language labels. Every
/// control is bound to the persisted settings and drives the real pipeline (see
/// NeuralRenderingEngine / Renderer).
private struct NeuralSettingsSection: View {
    @ObservedObject var model: NeuralGraphicsModel
    @State private var showAdvanced = false
    private let accent = Color(red: 1.0, green: 0.54, blue: 0.16)
    private let dark = Color(red: 0.08, green: 0.06, blue: 0.05)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("GRAPHICS")
                .font(.system(size: 13, weight: .heavy, design: .rounded))
                .kerning(2)
                .foregroundStyle(Color(red: 1.0, green: 0.62, blue: 0.26))

            // Presets, two per row so every label fits on a phone screen.
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                ForEach(GraphicsPreset.allCases) { p in
                    presetButton(p)
                }
            }

            hint(presetSummary)

            if isCustomized {
                hint("Custom tuning is on. Pick a preset to reset the main quality levels.")
            }

            toggle("Smooth motion (extra frames)", frameGenEnabled)
            if frameGenEnabled.wrappedValue {
                hint("Adds frames between real ones so movement looks smoother.")
                HStack(spacing: 6) {
                    amountButton("Light", 25)
                    amountButton("Normal", 50)
                    amountButton("High", 80)
                }
            }

            toggle("Show performance stats", $model.settings.performanceOverlay)

            Button {
                showAdvanced.toggle()
            } label: {
                HStack {
                    Text("ADVANCED GRAPHICS")
                        .font(.system(size: 11, weight: .heavy, design: .rounded)).kerning(1.5)
                        .foregroundStyle(.white.opacity(0.6))
                    Spacer()
                    Image(systemName: showAdvanced ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white.opacity(0.6))
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showAdvanced {
                advancedControls
            }
        }
    }

    @ViewBuilder
    private var advancedControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            resolutionControls
            lightingControls
            frameGenControls
            performanceControls
        }
    }

    @ViewBuilder
    private var resolutionControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            groupTitle("RESOLUTION & SHARPNESS")

            sliderRow("Render resolution", value: Binding(
                get: { Double(model.settings.renderScale) },
                set: { model.settings.renderScale = Float($0) }
            ), range: 0.5...1.0, format: "%.0f%%", scale: 100)
            hint("Lower is faster, higher is sharper.")

            toggle("Upscale low-resolution frames", $model.settings.temporalUpscaling)
            picker("Upscaling method", selection: $model.settings.upscaler, options: UpscalerChoice.allCases, title: { $0.title })
            toggle("Neural sharpening", $model.settings.neuralDetailEnhancement)
            toggle("Noise reduction", $model.settings.neuralDenoising)
        }
    }

    @ViewBuilder
    private var lightingControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            groupTitle("LIGHTING & EFFECTS")

            toggle("Ray tracing", $model.settings.rayTracing)

            sliderRow("Reflection detail", value: Binding(
                get: { Double(model.settings.reflectionQuality) },
                set: { model.settings.reflectionQuality = Float($0) }
            ), range: 0...1, format: "%.0f%%", scale: 100)

            sliderRow("Shadow detail", value: Binding(
                get: { Double(model.settings.shadowQuality) },
                set: { model.settings.shadowQuality = Float($0) }
            ), range: 0...1, format: "%.0f%%", scale: 100)

            toggle("Ambient occlusion (contact shadows)", $model.settings.ambientOcclusion)
        }
    }

    @ViewBuilder
    private var frameGenControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            groupTitle("FRAME GENERATION")

            sliderRow("Amount", value: Binding(
                get: { Double(model.settings.frameGenIntensity) },
                set: { model.settings.frameGenIntensity = Int($0.rounded()) }
            ), range: 0...100, format: "%.0f%%")

            picker("Method", selection: $model.settings.frameGenMethod, options: FrameGenMethod.allCases, title: { $0.title })
            picker("Quality", selection: $model.settings.frameGenQuality, options: NeuralGraphicsQuality.allCases, title: { $0.title })
            toggle("Motion-aware interpolation", $model.settings.motionAwareInterpolation)
            toggle("Artifact correction", $model.settings.artifactCorrection)
        }
    }

    @ViewBuilder
    private var performanceControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            groupTitle("PERFORMANCE")

            toggle("Adjust quality automatically", adaptiveQuality)
            hint("Lowers resolution when the frame rate drops.")
            toggle("Cool down when the phone gets hot", $model.settings.thermalAware)

            if model.capabilities.supportsRayTracing == false || !model.capabilities.metalFXTemporal {
                Text(capabilityNotes)
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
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

    private var presetSummary: String {
        switch model.settings.preset {
        case .performance: return "Fastest and coolest. Lower detail and fewer effects, best for battery life."
        case .balanced: return "Smooth frame rate with good detail. Recommended for most phones."
        case .quality: return "Sharper picture with more effects and detail."
        case .maximum: return "Best picture and effects. Uses the most battery."
        }
    }

    /// True when the detailed settings no longer match the chosen preset.
    private var isCustomized: Bool {
        var probe = model.settings
        let base = probe.preset
        probe.apply(base)
        return probe != model.settings
    }

    /// Frame generation only works with a positive amount; turning it on keeps the stored amount.
    private var frameGenEnabled: Binding<Bool> {
        Binding(
            get: { model.settings.frameGeneration && model.settings.frameGenIntensity > 0 },
            set: { on in
                model.settings.frameGeneration = on
                if on && model.settings.frameGenIntensity <= 0 { model.settings.frameGenIntensity = 50 }
            }
        )
    }

    /// One switch for the two fields the engine combines (dynamic resolution needs automatic quality).
    private var adaptiveQuality: Binding<Bool> {
        Binding(
            get: { model.settings.dynamicResolution && model.settings.automaticQuality },
            set: { on in
                model.settings.dynamicResolution = on
                model.settings.automaticQuality = on
            }
        )
    }

    private var frameGenAmount: Int {
        let v = model.settings.frameGenIntensity
        if v <= 37 { return 25 }
        if v <= 65 { return 50 }
        return 80
    }

    private func presetButton(_ p: GraphicsPreset) -> some View {
        let selected = !isCustomized && model.settings.preset == p
        return Button {
            model.setPreset(p)
        } label: {
            Text(p.title)
                .font(.system(size: 12, weight: .heavy, design: .rounded))
                .foregroundStyle(selected ? dark : Color.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .background(Capsule().fill(selected ? accent : Color.white.opacity(0.12)))
        }
        .buttonStyle(.plain)
    }

    private func amountButton(_ title: String, _ value: Int) -> some View {
        let selected = frameGenAmount == value
        return Button {
            model.settings.frameGenIntensity = value
        } label: {
            Text(title)
                .font(.system(size: 11, weight: .heavy, design: .rounded))
                .foregroundStyle(selected ? dark : Color.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(Capsule().fill(selected ? accent : Color.white.opacity(0.12)))
        }
        .buttonStyle(.plain)
    }

    private func groupTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .heavy, design: .rounded)).kerning(1.5)
            .foregroundStyle(.white.opacity(0.6))
            .padding(.top, 4)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(.white.opacity(0.62))
            .fixedSize(horizontal: false, vertical: true)
    }

    private var capabilityNotes: String {
        var lines: [String] = []
        let c = model.capabilities
        lines.append("Device: \(c.deviceName) · GPU cores: \(c.gpuCores)")
        lines.append("Ray tracing: \(c.supportsRayTracing ? "supported" : "unsupported (SSR fallback)")")
        lines.append("MetalFX upscaler: \(c.metalFXTemporal ? c.metalFXStatus : "unavailable (bilinear fallback)")")
        lines.append("Neural super-resolution: \(c.srStatus)")
        lines.append("MetalFX frame interpolation: \(c.metalFXFrameInterpolator ? "supported" : "unavailable (RIFE fallback)")")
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
