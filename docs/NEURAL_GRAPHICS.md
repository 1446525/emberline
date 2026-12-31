# Neural graphics engine (native iOS)

The `ios-native/` app has an on-device graphics enhancement pipeline. Everything runs on the
phone: no cloud, no downloads, no API keys, no network. The code lives in
`ios-native/Emberline/Neural/` (coordinator and settings) and
`ios-native/Packages/EmberRender/Sources/EmberRender/Renderer.swift` (render passes).
Settings and the performance overlay are in `Emberline/GameOverlayView.swift`.

## What runs, and where

| Feature | Implementation | Notes |
| --- | --- | --- |
| Coordinator | `NeuralRenderingEngine` (+ `NeuralRenderHook.swift`) | Decides the per-frame pipeline from the settings, device capabilities and measured times; implements `NeuralRenderHooks` called by the renderer. |
| Internal resolution | `MetalCanvasView` caps the drawable (output) at 1080p; `Renderer`: scene, G-buffer, reflections, volumetrics and bloom render at an internal size from the decision, capped at 720p (720 lines at the output aspect ratio, rounded to even pixels) | Dynamic resolution via `NeuralQualityController` (GPU/CPU ms vs 16.9 ms budget, thermal state, memory footprint) when "Dynamic resolution" and "Automatic quality adjustment" are on. |
| Temporal upscaling | MetalFX `MTLFXTemporalDenoisedScaler` in the renderer: LDR internal -> full-size output, depth `.depth32Float`, motion `.rgba16Float`, diffuse/specular albedo from the colour buffer, and G-buffer guide textures (signed world normals in `.rgba16Float`, roughness in `.r8Unorm`) produced by the `ember_metalfx_guides` compute kernel; Halton(2,3) sub-pixel projection jitter cancelled by the scaler's jitter offset, with the unjittered view/projection matrices supplied for reprojection | Uses the denoised scaler where supported (`MTLFXTemporalDenoisedScalerDescriptor.supportsDevice`, iOS 26+ / Xcode 26 SDK) and falls back to `MTLFXTemporalScaler` (`MTLFXTemporalScalerDescriptor.supportsDevice`), then to the detail-kernel resample (bilinear) when MetalFX is unavailable. The Simulator has no MetalFX module, so the snapshot uses the resample path there. |
| Motion vectors | Compute kernel `ember_neural_motion`: reconstructs world position from depth + inverse view-projection, projects with the previous frame's view-projection, outputs pixel motion + validity | Compiles in `Shaders.metal`. |
| Neural detail / super-resolution | Compute kernel `ember_neural_detail`: contrast-adaptive sharpening with noise coring and local min/max clamp; strength from the preset | A GPU shader, not a trained SR network. Candidate SR models (PiperSR, SPAN/SPAN-S, SAFMN, SwinIR-Light, Real-ESRGAN) were evaluated during development and none was deployed: their Core ML conversions did not meet the real-time / quality bar on the A18 envelope. The setting strengthens/weakens this kernel. |
| Ambient occlusion | Compute kernel `ember_neural_ao` from the previous frame's G-buffer (one frame lag), sampled by the scene shader (texture 5) | Screen-space, one frame behind by design. |
| Denoising | `NeuralDenoiser` compute kernel exists; the renderer path does not yet run a temporal denoise pass | A CNN denoiser trained during development (SGDL + supervised) never beat the noisy input, so it was not shipped. The setting is persisted and reported, but the full denoise pass is not wired into `Renderer` yet. |
| Frame generation | `NeuralFrameGeneration` prefers Apple's MetalFX frame interpolator (`MTLFXFrameInterpolator`, iOS 26+ / Apple 5 GPU or later, compiled with `#if compiler(>=6.2)` / Xcode 26 SDK), then VideoToolbox low-latency (`VTLowLatencyFrameInterpolationConfiguration` / `VTFrameProcessor`, compiled only with `-DENABLE_VT26`), then the bundled RIFE 4.25 Lite Core ML models (7 fixed-size `.mlpackage`, float16) as the fallback. `NeuralFramePresentation` encodes `MTLFXFrameInterpolator` on the renderer's own command buffer from the final LDR colour, resolved depth and motion vectors, with vertical FOV, near/far planes and frame delta time (plus the unjittered view/projection matrices where the SDK exposes them, iOS 27+); the interpolated output is signalled with a shared event and presented into the MTKView drawable between rendered frames. For the RIFE fallback it captures each resolved frame into a BGRA CVPixelBuffer at the model resolution and presents the generated frame the same way | The frame-generation slider 0–100% drives `shouldGenerate(intensity:)` scheduling (0 = off, 1–25 conservative, 26–50 moderate, 51–75 aggressive, 76–100 maximum); it is not an API parameter. On display ticks `GameEngine` presents an awaited generated frame and holds the next 3D render for a bounded pacing window until that frame is presented, so it lands in order between the two rendered frames it was computed from. The performance overlay counts generated frames that were actually displayed. Frame generation is off by default. |
| Ray tracing | The renderer uses the existing half-resolution screen-space reflection march; `device.supportsRaytracing` is queried and reported | Hardware ray-traced reflections are **not** implemented in the renderer yet. The setting and the capability report are real; the pipeline still uses SSR. |

## Models bundled in the app

`ios-native/Emberline/Models/rife_{192x320,256x448,320x576,384x672,448x768,512x896,576x1024}.mlpackage`
(≈85 MB total) are copied into the app bundle by XcodeGen (`project.yml`, resources build phase).
Xcode compiles each `.mlpackage` to `.mlmodelc`; `NeuralModelLocator` finds the bundled models
in either layout. RIFE is the fallback frame-generation backend (used when MetalFX frame
interpolation and VideoToolbox are unavailable, or on a build made with an SDK older than
iOS 26), and only when frame generation is enabled and the intensity is above 0%.

RIFE provenance: hzwer/Practical-RIFE (MIT), RIFE 4.25 Lite weights via the fastforks
`rife-4-25-lite-fp16` conversion, re-exported to Core ML with fixed input sizes, float16
inputs/outputs, spec version 9. Verified against a PyTorch reference implementation: max
difference 1.5e-8; a 12 px shift test gave a mid-frame error of 0.230 versus 0.292 for a plain
blend. These are the only bundled neural weights; no random or placeholder weights are shipped.

## Settings (persisted under `emberline.neuralGraphics.v1`)

The Settings panel shows a simple Graphics screen: four presets (Performance / Balanced / Quality /
Maximum Quality) with a one-line explanation of the selected preset, a "Smooth motion (extra
frames)" switch with Light / Normal / High amount buttons, and a "Show performance stats" switch.
Everything else is folded under "Advanced graphics" with plain-language labels and grouped into
Resolution & sharpness, Lighting & effects, Frame generation and Performance, followed by the
capability notes and Reset graphics to defaults.

Advanced controls: preset, internal render scale (50–100%, capped at a 720p internal render upscaled to the 1080p-capped output), dynamic
resolution, temporal upscaling, upscaler choice (Off / MetalFX Temporal Denoised /
Neural Super-Resolution), neural super-resolution (detail), neural denoising, ray tracing,
reflection quality, shadow quality, ambient occlusion.
Frame generation: on/off, intensity 0–100% with the percentage shown beside the slider, method
(Auto / MetalFX Frame Interpolator / VideoToolbox low-latency / RIFE 4.25 Lite / Off), quality,
motion-aware interpolation, artifact correction.
Performance: performance overlay, automatic quality adjustment, thermal-aware rendering,
reset to defaults. Dynamic resolution and automatic quality adjustment share one switch because
the engine only uses them together.

Every control is bound to the persisted model and read by `NeuralRenderingEngine.decision(...)`
each frame. Controls that depend on a capability show the capability notes under the toggles.

## Performance overlay

Shown in the HUD when "Performance overlay" is on. Values come from `NeuralPerformanceMonitor`:
render FPS, presented FPS, simulation FPS, generated frame count, frame-generation %, GPU ms
(from command-buffer `gpuStartTime`/`gpuEndTime`), CPU ms, neural ms (shown as "unavailable"
when not measured), internal and output resolution, current model, upscaler, frame-generation
method, memory footprint, thermal state, quality-controller reason.

## What is not done or not verified

- No iPhone 16e was available. Nothing here was measured on a device: frame rate, MetalFX
  quality, RIFE latency, thermal behaviour and memory are unmeasured on hardware.
- The Simulator has no MetalFX and no Neural Engine; the Simulator build validates compilation
  and the plain pipeline only.
- Ray-traced reflections and the temporal denoise pass are not wired into the renderer. Generated
  frames are captured and presented between rendered frames (`NeuralFramePresentation` +
  the renderer's `neuralFrameGenInputs` hook + `GameEngine` display ticks); MetalFX frame
  interpolation and RIFE latency/pacing are unmeasured on a real device.
- MetalFX frame interpolation (`MTLFXFrameInterpolator`) requires the iOS 26 SDK (Xcode 26,
  Swift 6.2) and an Apple 5 GPU or later; the current Xcode 16.4 CI build compiles that path
  out (`#if compiler(>=6.2)`) and falls back to RIFE. VideoToolbox low-latency interpolation
  is also compiled out unless `-DENABLE_VT26` is set.
