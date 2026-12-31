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
| Internal resolution | `Renderer`: scene, G-buffer, reflections, volumetrics and bloom render at an internal size from the decision (render scale 50–100%, rounded to even pixels) | Dynamic resolution via `NeuralQualityController` (GPU/CPU ms vs 16.9 ms budget, thermal state, memory footprint) when "Dynamic resolution" and "Automatic quality adjustment" are on. |
| Temporal upscaling | MetalFX `MTLFXTemporalScaler` in the renderer: LDR internal -> full-size output, depth `.depth32Float`, motion `.rgba16Float`, Halton(2,3) sub-pixel projection jitter cancelled by the scaler's jitter offset | Availability is checked at runtime (`MTLFXTemporalScalerDescriptor.supportsDevice`); when unavailable the output is resampled with the detail kernel (bilinear). The Simulator has no MetalFX module, so the snapshot uses the resample path there. |
| Motion vectors | Compute kernel `ember_neural_motion`: reconstructs world position from depth + inverse view-projection, projects with the previous frame's view-projection, outputs pixel motion + validity | Compiles in `Shaders.metal`. |
| Neural detail / super-resolution | Compute kernel `ember_neural_detail`: contrast-adaptive sharpening with noise coring and local min/max clamp; strength from the preset | A GPU shader, not a trained SR network. Candidate SR models (PiperSR, SPAN/SPAN-S, SAFMN, SwinIR-Light, Real-ESRGAN) were evaluated during development and none was deployed: their Core ML conversions did not meet the real-time / quality bar on the A18 envelope. The setting strengthens/weakens this kernel. |
| Ambient occlusion | Compute kernel `ember_neural_ao` from the previous frame's G-buffer (one frame lag), sampled by the scene shader (texture 5) | Screen-space, one frame behind by design. |
| Denoising | `NeuralDenoiser` compute kernel exists; the renderer path does not yet run a temporal denoise pass | A CNN denoiser trained during development (SGDL + supervised) never beat the noisy input, so it was not shipped. The setting is persisted and reported, but the full denoise pass is not wired into `Renderer` yet. |
| Frame generation | `NeuralFrameGeneration`: RIFE 4.25 Lite Core ML models (7 fixed-size `.mlpackage`, float16, bundled in the app) as the real backend; VideoToolbox low-latency (`VTLowLatencyFrameInterpolationConfiguration` / `VTFrameProcessor`) is compiled only with `-DENABLE_VT26` because it needs the iOS 26 SDK | The frame-generation slider 0–100% drives `shouldGenerate(intensity:)` scheduling (0 = off, 1–25 conservative, 26–50 moderate, 51–75 aggressive, 76–100 maximum). Generated frames are produced asynchronously on a background queue from two captured frames and presented directly into the swapchain via `Renderer.presentGeneratedFrame(in:pixelBuffer:)` interleaved in the MTKView render/display loop. Frame generation is off by default. |
| Ray tracing | The renderer uses the existing half-resolution screen-space reflection march; `device.supportsRaytracing` is queried and reported | Hardware ray-traced reflections are **not** implemented in the renderer yet. The setting and the capability report are real; the pipeline still uses SSR. |

## Models bundled in the app

`ios-native/Emberline/Models/rife_{192x320,256x448,320x576,384x672,448x768,512x896,576x1024}.mlpackage`
(≈85 MB total) are copied into the app bundle by XcodeGen (`project.yml`, resources build phase).
Xcode compiles each `.mlpackage` to `.mlmodelc`; `NeuralModelLocator` finds the bundled models
in either layout. RIFE is used only for frame generation, and only when frame generation is
enabled and the intensity is above 0%.

RIFE provenance: hzwer/Practical-RIFE (MIT), RIFE 4.25 Lite weights via the fastforks
`rife-4-25-lite-fp16` conversion, re-exported to Core ML with fixed input sizes, float16
inputs/outputs, spec version 9. Verified against a PyTorch reference implementation: max
difference 1.5e-8; a 12 px shift test gave a mid-frame error of 0.230 versus 0.292 for a plain
blend. These are the only bundled neural weights; no random or placeholder weights are shipped.

## Settings (persisted under `emberline.neuralGraphics.v1`)

Rendering quality: preset (Performance / Balanced / Quality / Maximum Quality), internal render
scale (50–100%), dynamic resolution, temporal upscaling, upscaler choice (Off / MetalFX Temporal /
Neural Super-Resolution), neural super-resolution (detail), neural denoising, ray tracing,
reflection quality, shadow quality, ambient occlusion.
Frame generation: on/off, intensity 0–100% with the percentage shown beside the slider, method
(Auto / VideoToolbox low-latency / RIFE 4.25 Lite / Off), quality, motion-aware interpolation,
artifact correction.
Performance: performance overlay, automatic quality adjustment, thermal-aware rendering,
reset to defaults.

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
- Ray-traced reflections, the temporal denoise pass, and the motion-aware frame-generation
  artifact correction are not wired into the renderer. Frame generation capture, inference,
  and swapchain presentation pacing are integrated in `NeuralFrameGeneration`, `Renderer`,
  and `GameEngine`.
- VideoToolbox low-latency interpolation is compiled out for the current Xcode 16.4 (iOS 18.5
  SDK) build.
