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
| Internal resolution | `Renderer`: scene, G-buffer, reflections, volumetrics and bloom render at an internal size from the decision (rounded to even pixels) | MetalFX path: dynamic resolution via `NeuralQualityController` (GPU/CPU ms vs frame budget, thermal state, memory footprint). PiperSR path: the internal size is the aspect-fitted **model input content size** (see below). |
| AI super-resolution (PiperSR 2×) | `NeuralSuperResolution`: bundled Core ML model `pipersr_2x.mlpackage` (PiperSR-2x, 453K parameters, ≈928 KB, CC BY 4.0), run with `.cpuAndNeuralEngine` | Model input shapes: 640×360, 854×480, 1280×720 (and transposed portrait). Output is exactly 2× (1280×720, 1708×960, 2560×1440). The scene renders at the aspect-fitted content size inside the model input (e.g. 854×394 on a 19.5:9 phone, letterboxed in the capture texture). The renderer draws the internal LDR frame into an sRGB BGRA8 IOSurface texture, the engine converts it to an NCHW RGB float32 `MLMultiArray`, runs `MLModel.prediction` on a background queue, converts the `clip_0` output to BGRA8, and the renderer samples the newest finished frame into the output texture (cropping the letterbox bars). Inference time is measured (`neural ms`). |
| Model tiers | Preset base tier: Performance = 640×360, Balanced = 854×480, Quality / Maximum Quality = 1280×720 | When "Automatic quality adjustment" is on, the tier drops one step when the smoothed inference time is over 39.6 ms (33 ms budget × 1.2). A preset change resets the tier. The tier is the AI-mode dynamic resolution. |
| Temporal upscaling (MetalFX) | MetalFX `MTLFXTemporalScaler` in the renderer when the upscaler is "MetalFX Temporal": LDR internal -> full-size output, depth `.depth32Float`, motion `.rgba16f`, Halton(2,3) sub-pixel projection jitter cancelled by the scaler's jitter offset | Availability is checked at runtime (`MTLFXTemporalScalerDescriptor.supportsDevice`). The Simulator has no MetalFX module, so it uses the resample path there. MetalFX is no longer selected by the presets; it stays available in the Upscaler menu. |
| Motion vectors | Compute kernel `ember_neural_motion`: reconstructs world position from depth + inverse view-projection, projects with the previous frame's view-projection, outputs pixel motion + validity | Compiles in `Shaders.metal`; used by the MetalFX temporal scaler. |
| Neural detail enhancement | Compute kernel `ember_neural_detail`: contrast-adaptive sharpening with noise coring and local min/max clamp; strength from the preset | A GPU shader, not a trained SR network. It runs as a post pass when "Neural detail enhancement" is on, copies the finished frame for frame-generation capture, and is the fallback while the PiperSR model has no finished frame (first frames, or if the model cannot load). |
| Ambient occlusion | Compute kernel `ember_neural_ao` from the previous frame's G-buffer (one frame lag), sampled by the scene shader (texture 5) | Screen-space, one frame behind by design. |
| Denoising | `NeuralDenoiser` compute kernel exists; the renderer path does not yet run a temporal denoise pass | A CNN denoiser trained during development never beat the noisy input, so it was not shipped. The setting is persisted and reported, but the full denoise pass is not wired into `Renderer` yet. |
| Frame generation | `NeuralFrameGeneration`: RIFE 4.25 Lite Core ML models (7 fixed-size `.mlpackage`, float16, bundled in the app) as the real backend; VideoToolbox low-latency (`VTLowLatencyFrameInterpolationConfiguration` / `VTFrameProcessor`) is compiled only with `-DENABLE_VT26` because it needs the iOS 26 SDK | The frame-generation slider 0–100% drives `shouldGenerate(intensity:)` scheduling (0 = off, 1–25 conservative, 26–50 moderate, 51–75 aggressive, 76–100 maximum); it is not an API parameter. Generated frames are produced asynchronously on a background queue from two captured frames and presented directly into the swapchain via `Renderer.presentGeneratedFrame(in:pixelBuffer:)` interleaved in the MTKView render/display loop. Frame generation is off by default. |
| Ray tracing | The renderer uses the existing half-resolution screen-space reflection march; `device.supportsRaytracing` is queried and reported | Hardware ray-traced reflections are **not** implemented in the renderer yet. The setting and the capability report are real; the pipeline still uses SSR. |

## Models bundled in the app

All models ship in `ios-native/Emberline/Models/` and are copied into the app bundle by XcodeGen
(`project.yml`, resources build phase). Xcode compiles each `.mlpackage` to `.mlmodelc`;
`NeuralModelLocator` finds the bundled models in either layout.

**PiperSR-2x** (`pipersr_2x.mlpackage`, ≈928 KB, Core ML spec 6 = iOS 15+):
453,000-parameter convolutional network (6 residual blocks at 64 channels, BatchNorm fused,
SiLU, PixelShuffle 2×). Input `input`: float32 NCHW RGB in [0, 1] with enumerated shapes
640×360, 854×480, 1280×720 and the transposed portrait shapes. Output `clip_0`: float32 NCHW
RGB in [0, 1] at 2× width and height. Author: ModelPiper (Ben Racicot), model weights licensed
under CC BY 4.0; the licence and attribution are bundled as `PiperSR-LICENSE.txt`.
Weight SHA-256: `cadece5739d80dd17aa96ac760455cee5c9318e097057e40c69111d84de68252`.
`NeuralSuperResolution` uses `MLModelConfiguration.computeUnits = .cpuAndNeuralEngine` as the
model card specifies (all ops run on the ANE; `.all` routes work to the GPU and is slower).

**RIFE 4.25 Lite** (`rife_{192x320,256x448,320x576,384x672,448x768,512x896,576x1024}.mlpackage`,
≈85 MB total) is used only for frame generation. Provenance: hzwer/Practical-RIFE (MIT), RIFE
4.25 Lite weights via the fastforks `rife-4-25-lite-fp16` conversion, re-exported to Core ML
with fixed input sizes, float16 inputs/outputs, spec version 9. Verified against a PyTorch
reference implementation: max difference 1.5e-8; a 12 px shift test gave a mid-frame error of
0.230 versus 0.292 for a plain blend.

No random or placeholder weights are shipped.

**Not bundled:** Real-ESRGAN general x4v3 was converted and measured, but its SRVGGNetCompact
network took about 0.46 s for a 1024×768 image (20 tiles) on an M3 Pro, so it is far from
real time for a game frame on a phone. It is not in the app.

## Settings (persisted under `emberline.neuralGraphics.v1`)

Rendering quality: preset (Performance / Balanced / Quality / Maximum Quality), internal render
scale (50–100%), dynamic resolution, temporal upscaling, upscaler choice (Off / MetalFX Temporal /
PiperSR 2× (AI, Core ML)), neural detail enhancement, neural denoising, ray tracing, reflection
quality, shadow quality, ambient occlusion.
Every preset selects PiperSR 2×. Saved settings from before version 0.6.0 are moved to PiperSR 2×
once (`settingsRevision` 2); MetalFX Temporal can be selected again in the menu. The internal
render scale slider drives the MetalFX path; in PiperSR mode the internal size comes from the
model input shape, and the preset (plus automatic quality) picks the shape.
Frame generation: on/off, intensity 0–100% with the percentage shown beside the slider, method
(Auto / VideoToolbox low-latency / RIFE 4.25 Lite / Off), quality, motion-aware interpolation,
artifact correction.
Performance: max FPS (30–10000), performance overlay, automatic quality adjustment, thermal-aware
rendering, reset to defaults.

Every control is bound to the persisted model and read by `NeuralRenderingEngine.decision(...)`
each frame. Controls that depend on a capability show the capability notes under the toggles.

## Performance overlay

Shown in the HUD when "Performance overlay" is on. Values come from `NeuralPerformanceMonitor`:
render FPS, presented FPS, simulation FPS, generated frame count, frame-generation %, GPU ms
(from command-buffer `gpuStartTime`/`gpuEndTime`), CPU ms, neural ms (the measured PiperSR
inference time when the AI upscaler is active; "unavailable" otherwise), internal and output
resolution, current model, upscaler (shows "PiperSR 2× (Core ML)" when the model drives the
frame), frame-generation method, memory footprint, thermal state, quality-controller reason.

## What is not done or not verified

- No iPhone 16e was available. Nothing here was measured on hardware: PiperSR latency, frame
  rate, image quality, thermal behaviour and memory are unmeasured on the A18. The model author's
  M2 Max Neural Engine numbers are 22.5 ms (640×360 → 1280×720), 32.7 ms (854×480 → 1708×960)
  and 71.6 ms (1280×720 → 2560×1440); the A18 is expected to be slower, so the 1280×720 tier is
  likely below 30 fps. Automatic quality drops tiers above ≈40 ms of inference.
- PiperSR frames are asynchronous: the 3D view shows the newest finished model frame (one
  inference of latency; the last frame repeats while the next one runs), while the HUD and
  controls render every display tick. Until the first frame is ready the renderer falls back to
  the bilinear + detail path.
- The Simulator has no Neural Engine, so the Core ML super-resolution model is disabled there;
  the Simulator build validates compilation and the fallback pipeline only.
- Ray-traced reflections, the temporal denoise pass, and the motion-aware frame-generation
  artifact correction are not wired into the renderer.
- VideoToolbox low-latency interpolation is compiled out for the current Xcode 16.4 (iOS 18.5
  SDK) build.
