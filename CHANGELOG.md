# Changelog

## 2027-01-02 — super-resolution restored and fixed, temporal and camera fixes (native iOS, v0.8.0)

### Fixed

- **Neural Super-Resolution (PiperSR 2×, Core ML) is back and rebuilt (`NeuralSuperResolution.swift`, `NeuralRenderingEngine.swift`, `NeuralRenderHook.swift`, `Renderer.swift`, `Shaders.metal`, `ShaderTypes.swift`):** the v0.6.0 super-resolution path was slow (one capture in flight: the GPU waited for the Core ML result, then main-thread hops serialized the next capture, giving roughly 10 model frames per second), and it showed a stale model frame (up to 0.5 s old) mixed with fresh low-resolution frames, so the player and cars jumped back and forth through the world. It also aspect-fitted the 2.16:1 drawable into the model's 16:9 input, which left black bars above and below the picture; PiperSR bleeds padded black borders into the output, which made dark smears on the ground. The model was removed again in v0.7.0. It is restored with a new pipeline: the scene is rendered at the model's full 16:9 input with the vertical FOV widened so the visible phone frame is a centred crop (no black bars, same visible FOV); two capture buffers let the GPU draw the next frame while Core ML works on the previous one; tensor conversion uses vImage instead of Swift pixel loops; three output textures are tracked until the GPU has finished reading them; the newest completed result is shown on every frame (no switching back to a fresh low-resolution frame while the model is busy); the tier starts at 640×360 and only rises when inference is fast; if even 640×360 takes over 34 ms the model pauses and MetalFX takes over for 8 s; no sharpening runs on top of the model output; frame generation is off while the model produces the frame.
- **MetalFX temporal jitter (`NeuralTemporalReconstruction.swift`, `Renderer.swift`):** the projection jitter and the `jitterOffsetX/Y` sent to the scaler did not match Apple's MetalFX convention (the x sign was inverted and the scaler offset was twice the applied jitter), which makes static geometry shift and fine lines (road markings, kerbs, grates) crawl and blur. Jitter is now Halton(2,3) with 32 phases in input pixels: the projection gets an NDC offset of −2·jitter/size and the scaler gets `(jitter.x, −jitter.y)`, as in Apple's "Applying temporal antialiasing and upscaling using MetalFX" sample.
- **Temporal history on cuts (`Renderer.swift`):** the MetalFX history is reset after a camera cut (more than 2 m move or 53° turn in one frame, for example entering or leaving a car) and after any frame in which the scaler did not run, so the old view is not blended into the new one.
- **MetalFX texture formats (`Renderer.swift`, `Shaders.metal`):** motion vectors use `rg16Float` (the format Apple's sample uses) with render-target/shader-read/shader-write usage; the scaler output texture also has render-target usage.
- **Ground ambient occlusion (`Renderer.swift`):** removed the neural AO that sampled the previous frame's G-buffer. It lagged the camera by one frame (dark contact shadows that swam over the ground when moving) and it was applied in addition to the screen-space AO. Ambient occlusion is now the same-frame half-resolution SSAO only, and the "Ambient occlusion" switch now really disables it.
- **Camera clipping (`PlayerController.swift`, `GameSession.swift`):** on foot the camera had a fixed 1.3 m minimum distance that pushed it through a wall or a parked car directly behind the player; it now stays on the near side of what it hits, nearby cars are included in the camera collision test, and the player's own model is hidden when the camera is squeezed within 0.95 m of the head. The driving chase camera no longer drops to 2.2 m (inside the car body) when a wall is behind: it stays outside the car, or moves above the roof when there is no room behind, and other cars also block it.
- **Performance:** the full-resolution per-frame neural AO compute pass is gone, SSAO is skipped when ambient occlusion is off, and the super-resolution path no longer stalls the GPU while Core ML runs.

### Not verified

- No iPhone was available in this pass. Compilation and the core Swift tests are checked by the v0.8.0 GitHub Actions workflow; on-device frame rate, PiperSR latency, ANE behaviour and visual quality (including whether the ground, AO and camera fixes look right) were not measured or viewed on hardware. The vImage channel order and the MetalFX jitter convention follow the SDK headers and Apple's sample and were reviewed by reading the code only.

## 2026-12-31 — presentation queue and short interpolation grace (native iOS, v0.7.3)

### Fixed

- **Frame-generation slowdown and flicker (`NeuralFramePresentation.swift`, `NeuralRenderingEngine.swift`, `GameEngine.swift`, `Renderer.swift`, `NeuralFrameGeneration.swift`):** v0.7.2 presented frames through the renderer's own queue, where a real frame's copy sat behind the next off-screen render (up to a whole frame time late), and it waited up to 0.15–0.4 s for a late interpolated frame while the two-slot queue blocked further rendering. Real frames are now copied to the drawable on the dedicated presentation queue, only after their GPU render has completed (a completion callback marks each queued frame ready); the renderer cycles three output slots; and an interpolated frame gets at most one display tick of grace after its real frame is ready before it is dropped. RIFE inference now runs with `computeUnits = .cpuAndNeuralEngine` so it no longer competes with GPU rendering.

### Not verified

- No iPhone was available in this pass; the changes were compiled by the v0.7.3 GitHub Actions device build and checked by reading the code. On-device smoothness, presented frame rate and RIFE latency remain unmeasured.

## 2026-12-31 — frame-generation render-ahead queue (native iOS, v0.7.2)

### Fixed

- **Frame-generation stutter and remaining flash (`Renderer.swift`, `GameEngine.swift`, `NeuralFramePresentation.swift`, `NeuralFrameGeneration.swift`, `NeuralRenderingEngine.swift`):** v0.7.1 held the next 3D render until the interpolated frame was ready and the held real frame had been presented, leaving the GPU idle during RIFE inference and presenting generated frames only one tick apart from the real frame. The renderer now double-buffers its LDR/final output slots and exposes an off-screen draw path; the engine keeps a queue of up to two rendered frames and renders the next frame while earlier frames are presented, so the GPU stays continuously busy.
- **Per-frame interpolation tokens:** each rendered frame carries its own token (RIFE results and MetalFX outputs are queued by token rather than a single "latest" slot). Presentation shows the interpolated frame only immediately before its own real frame, strictly in order; interpolated frames that are late or cannot be paired are dropped instead of shown out of order, removing the remaining back-and-forth flash and the frame-rate drop with frame generation on.

### Not verified

- No iPhone was available in this pass; the changes were compiled by the v0.7.2 GitHub Actions device build and checked by reading the code. Presented frame rate, RIFE latency and how smooth the output looks on a real device remain unmeasured.

## 2026-12-31 — full-screen upscale and frame-generation pacing fix (native iOS, v0.7.1)

### Fixed

- **Top-left-corner 3D view / black borders (`Renderer.swift`):** the renderer never loaded the `ember_neural_detail`, `ember_neural_motion` and `ember_neural_ao` compute kernels from the shader library, so `detailPipeline`, `motionPipeline` and `aoPipeline` were nil. With no motion texture MetalFX temporal upscaling was skipped and the bilinear fallback became a plain blit of the internal 720p frame into the top-left of the 1080p `NeuralFinal` texture (the rest black) — the game filled only about two thirds of the screen. The compute functions are now loaded, the resample fallback works, and every copy between different texture sizes goes through a full-screen scaled copy pass (`copyTexture` / `copyPipeline`).
- **Frame-generation flashing (`NeuralFramePresentation.swift`, `GameEngine.swift`, `Renderer.swift`):** the interpolated frame between rendered frame N-1 and N was presented *after* N had already been shown, so the picture jumped back an in-between frame on every generated frame. `Renderer.draw` can now render off-screen and return its final texture (`deferPresentation: true`), and `NeuralRenderingEngine.frameGenTick` holds that real frame until the interpolated frame for it has been presented, then shows the real frame and starts the next off-screen render in the same tick. Displayed frames now run in order (…, interpolated, real, …) without flicker, for both RIFE and MetalFX.
- **MetalFX motion vectors (`Renderer.swift`, `NeuralFramePresentation.swift`):** the motion kernel writes `(current - previous)` in pixels; the temporal scalers were additionally multiplying by the input width/height. Both temporal scalers now use a `-1` pixel scale (previous - current), matching MetalFX. MetalFX frame interpolation now uses the internal-resolution colour input (matching depth and motion textures) with separate input/output history and output texture sizes, and frame generation receives the internal LDR colour while targeting the full output size.

### Not verified

- No iPhone was available in this pass; the fixes were compiled by the v0.7.1 GitHub Actions device build and verified by reading the code. On-device frame rate, the look of the MetalFX temporal upscale and RIFE interpolation quality remain unmeasured.

## 2026-12-31 — MetalFX frame interpolator for frame generation

### Changed

- **Frame-generation backend (`NeuralFrameGeneration.swift`, `NeuralFramePresentation.swift`, `NeuralDeviceCapabilities.swift`, `NeuralGraphicsSettings.swift`):** `FrameGenMethod` gains `MetalFX Frame Interpolator` and `Auto` now prefers it. The backend uses Apple's `MTLFXFrameInterpolator` (iOS 26+ / Apple 5 GPU, enabled with the Xcode 26 SDK through `#if compiler(>=6.2)`), creating the interpolator lazily for the actual internal depth/motion size and output colour size. `NeuralFramePresentation` copies the current frame into a ping-pong history texture, configures the interpolator with the previous/current colour, resolved depth, motion vectors, vertical FOV, near/far planes and frame delta time (and the unjittered view/projection matrices on SDKs that expose them, iOS 27+), and writes the in-between frame into a rotating output ring; a shared-event signal lets the next display tick present it only after the GPU finished. RIFE 4.25 Lite Core ML and VideoToolbox remain fallbacks, and capability reporting checks `MTLFXFrameInterpolatorDescriptor.supportsDevice`.
- **Renderer frame inputs (`Renderer.swift`, `ShaderTypes.swift`, `NeuralRenderHook.swift`):** `NeuralRenderHooks` gains `neuralFrameGenInputs(_:commandBuffer:)` carrying the final LDR colour, single-sample resolved depth, motion vectors, camera matrices, FOV, near/far planes and frame delta time; `NeuralRenderParams` gains `useFrameGen`. The renderer now resolves MSAA depth into a single-sample `.depth32Float` target used for motion and MetalFX inputs, and computes motion vectors whenever frame generation is active (including a zero-motion first frame).
- `docs/NEURAL_GRAPHICS.md`: frame-generation row, models, settings and limits updated.

### Not verified

- Swift / Metal builds and a device run were not possible in this chat (no shell); MetalFX frame interpolation needs an iOS 26 device with an Apple 5 GPU or later, and the Xcode 16.4 CI build compiles it out and falls back to RIFE.

## 2026-12-31 — fix rapid screen flashing with frame generation on

### Fixed

- **Frame-generation pacing (`ios-native/Emberline/Neural/NeuralFramePresentation.swift`, `NeuralFrameGeneration.swift`, `NeuralRenderingEngine.swift`, `ios-native/Emberline/GameEngine.swift`):** the interpolated frame was presented one or more display ticks after newer 3D frames had already been drawn, so the screen jumped back and forth between the newest image and a stale interpolated one — rapid flashing, worst on 120 Hz displays and with MetalFX. When the cadence asks for an interpolated frame after a rendered frame, `GameEngine` now holds the next 3D render until that frame has been presented (bounded by a short timeout: the frame's own GPU time for MetalFX, the GPU capture plus a couple of display ticks for RIFE) instead of rendering ahead of it; a frame that arrives late is dropped rather than shown out of order. Generated frames carry a token so a late result can never be presented for a newer pair, a RIFE frame is only consumed after `present` actually succeeded, and pending generation is cleared on pause and when frame generation is reconfigured.
- `docs/NEURAL_GRAPHICS.md`: frame-generation notes updated for the in-order pacing.

### Not verified

- Swift / Metal builds and a device run were not possible in this chat; the pacing change was checked by reading the code only.

## 2026-12-31 — MetalFX temporal denoised upscaler

### Changed

- **Renderer (`ios-native/Packages/EmberRender/Sources/EmberRender/Renderer.swift`, `ios-native/Emberline/Shaders/Shaders.metal`):** the MetalFX upscaler now uses `MTLFXTemporalDenoisedScaler` when the device supports it (`MTLFXTemporalDenoisedScalerDescriptor.supportsDevice`, iOS 26+ with the Xcode 26 SDK, compiled with `#if compiler(>=6.2)`), keeping the existing `MTLFXTemporalScaler` path as the fallback and the bilinear resample as the last resort. The denoised scaler gets diffuse/specular albedo from the LDR colour buffer, depth `.depth32Float`, motion `.rgba16Float`, and guide textures generated by the new `ember_metalfx_guides` compute kernel (signed world-space normals decoded from the G-buffer octahedral encoding into `.rgba16Float`, linear roughness into `.r8Unorm`). The unjittered view and projection matrices are saved each frame for `worldToViewMatrix` / `viewToClipMatrix`, history reset is handled per scaler (`shouldResetHistory`), and the guide textures are sized to the internal render resolution.
- **Capabilities and UI (`NeuralTemporalReconstruction.swift`, `NeuralDeviceCapabilities.swift`, `NeuralGraphicsSettings.swift`, `NeuralRenderingEngine.swift`, `GameOverlayView.swift`):** capability checks and status text report `MTLFXTemporalDenoisedScaler` when available (falling back to the temporal scaler label), the upscaler choice is labelled "MetalFX Temporal Denoised", the performance overlay reports the active model name, and the capability notes show the denoiser status.
- `docs/NEURAL_GRAPHICS.md`: temporal upscaling row and upscaler settings wording updated.

### Not verified

- Swift / Metal builds and a device run were not possible in this chat (no shell); the edits were checked against Apple's MetalFX documentation and by reading the code only.

## 2026-12-31 — simple graphics menu

### Changed

- **Native iOS settings (`ios-native/Emberline/GameOverlayView.swift`):** the dense "Neural Graphics" list is now a plain-language Graphics screen: the four presets sit in a 2×2 grid with a one-line explanation of the active preset and a "Custom tuning is on" note when the detailed settings differ, followed by a "Smooth motion (extra frames)" switch with Light / Normal / High amount buttons (frame generation) and a "Show performance stats" switch. All technical controls moved into a collapsible "Advanced graphics" section (Resolution & sharpness, Lighting & effects, Frame generation, Performance) with clearer labels; dynamic resolution and automatic quality share one switch because the engine combines them. Every value is still the same persisted setting, and the panel now opens with Graphics above Controls (pause button says "SETTINGS"; control reset renamed "RESET CONTROLS TO DEFAULTS").
- **Web settings (`src/game/ui.ts`, `src/styles.css`):** the Graphics section's quality preset is labelled "Graphics quality" and shows a one-line explanation of the selected preset.
- `docs/NEURAL_GRAPHICS.md`: settings section updated for the new layout.

### Not verified

- Swift / Metal builds, Swift tests and the web `npm run typecheck` / `npm test` / `npm run build` were not run in this pass (no shell available); the edits were checked by reading the code only.

## 2026-12-31 — 1080p output cap with 720p internal render

### Changed

- **Output resolution cap (`MetalCanvasView.swift`, `GameViewController.swift`):** the MTKView drawable is sized to the view's native pixels capped at 1080p (1080 lines on the short side, aspect preserved, even dimensions) with `autoResizeDrawable = false`; the layer stretches the drawable to the screen.
- **Internal 720p render and upscale (`NeuralRenderingEngine.swift`):** the internal render target is capped at 720p (720 lines at the output aspect ratio, rounded to even pixels, never larger than the output) and everything smaller than the output is upscaled into it — MetalFX temporal when available and selected, otherwise the resample fallback. Dynamic resolution can still lower the scale below 720p; the render scale setting no longer pushes the internal render above 720p.
- `docs/NEURAL_GRAPHICS.md`: resolution rows and settings description updated.

### Not verified

- Swift / Metal builds and a device run were not possible in this chat; build, quality of the 720p → 1080p upscale and memory/frame times need an iOS build and device test.

## 2026-12-31 — Expanded Port Caligo (14 km world, 48×48 city, three new districts)

### Added / Changed

- **World and city size (`src/config.ts`, `src/world/layout.ts`):** `WORLD.size` is now 14,000 m (28×28 500 m chunks). Port Caligo is a 48×48 block grid at the same 176 m pitch spanning x −7000…1448 and z −1500…6948, about four times the old area. Countryside sits north of z = −1500 and the desert east of x = 1448; Lake Sable, Sable Bridge, Pinehaven, farms, Old Mill Road and the overlook were moved into the new countryside band, and Rustwater, the airstrip, the refinery, Quarry Road and the Frontier Tunnel were moved into the wider desert band.
- **Three new districts (`src/world/city.ts`):** `cinder` (Cinder Park — stadium with a 100 m pitch, stands, floodlights and arch, plus neon-fronted venues, marquees and parking), `oldtown` (Old Quarter — narrow gabled rows, mews well, gas lamp, market stalls and a church with bell tower square) and `larkfield` (hospital campus with St. Orra Memorial Hospital and helipad, Larkfield University hall, sports field, dorms and campus greens). The eight existing districts were re-anchored by city-relative coordinates.
- **Wider harbor:** Caligo Bay now runs 5.6 km along the southern edge with 14 harbor piers (plus the lake pier), more quay, and harbor district blocks behind the warehouses. Special sites were re-anchored (apartment, armory, diner, garage, precinct, spire, Rustwater Diner) and the player still starts in Little Marisol by the apartment.
- **Map, missions, collectibles, traffic and police:** the full map and HUD minimap labels, static POI dots, map title (14 × 14 km) and region names were updated; mission targets, thug/ledger/boat/race checkpoints, Ember Cache positions, POI vehicles, roadside pedestrian anchors, location names and hospital respawn follow the new layout; traffic and police dispatch now pick candidate edges through `ROADS.edgesNear` so spawning stays reliable on the larger road graph; hotcargo and courier timers were lengthened for the longer drives.
- **Tests / QA:** `test/core.test.ts` was updated for the 14 km world, new harbor node/block rows, new lake/bridge/piers/tunnel coordinates, route targets, new district coverage (including cinder, oldtown, larkfield) and new Vanta yard coordinates. `scripts/qa-play.mjs` and `scripts/qa-deep.mjs` were re-pointed at the new city, towns, refinery, circuit and caches.

### Not verified

- `npm run typecheck`, `npm test`, `npm run build` and the Playwright QA scripts were not run in this pass (no shell available); the edits were checked by reading the code only.

## 2026-12-31 — display AI-generated frames between rendered frames

### Changed

- **Frame capture and presentation (`Renderer.swift`, `NeuralFramePresentation.swift`, `GameEngine.swift`, `Shaders.metal`):** the renderer now composites into an LDR texture and calls the new `NeuralRenderHooks.neuralCaptureFrame` hook with the exact final frame texture before commit. `NeuralFramePresentation` encodes a scaled GPU copy into a BGRA CVPixelBuffer at the selected RIFE model resolution; once the GPU completes, the capture is queued with the previous rendered frame and adjacent pairs are submitted to RIFE when the cadence allows. When a generated frame arrives and is still fresh, `GameEngine.draw` presents it into the MTKView drawable on that display tick (via the full-screen `ember_frame_copy_fragment` pass) and skips the 3D render for that tick.
- **Frame generation backend (`NeuralFrameGeneration.swift`, `NeuralRenderingEngine.swift`):** frame-gen quality now selects the RIFE model resolution (fast 256×448, balanced 320×576, quality 448×768), `.mlpackage` models are compiled on first load when needed, settings changes include quality in the reconfigure key, and generated frames carry a timestamp so stale frames are dropped. The overlay's "Generated frames" count reports frames actually presented, and display-link ticks feed the presented-FPS metric.
- `docs/NEURAL_GRAPHICS.md`: frame generation row and limits updated.

### Not verified

- Swift / Metal builds and a device run were not possible in this chat; RIFE inference latency, capture/present pacing and the new shader pass need an iOS build and device test.

## 2026-12-31 — GTA V–style graphics pass (lighting, weather, post FX, culling)

### Added / Changed

- **Cascaded soft shadows (`Renderer.swift`, `Shaders.metal`):** a second tight near shadow cascade (1024², ±16 m around the camera target) complements the 2048² far cascade (±70 m); the scene shader picks the near cascade with 3×3 PCF when the fragment is inside its box and falls back to the far cascade. `FrameUniforms` gains `nearLightViewProjection` and `weather`.
- **SSAO (`ember_ssao_fragment`):** new half-resolution screen-space ambient-occlusion pass sampling the G-buffer depth and octahedral normals (8 directions × 4 steps); the composite applies it to contact areas.
- **Day/night cycle and weather (`Renderer.makeFrame`):** a 40-minute day/night cycle drives sun/moon direction, light colour/intensity, sky, ground bounce, fog colour/density and exposure; a slow weather wave brings rain and wetness (0 at start). Night boosts emissive windows, signs, lamps and vehicle lights. Wet surfaces darken and smooth, and puddles form on upward-facing ground via noise masks.
- **Water and surface detail (`Shaders.metal`, `CityMeshes.swift`):** bay and fountain water (`baseColor.a = 0`) get animated ripple normals, deep tint, Fresnel weight and SSR; all materials get a world-space grime layer; glossy metallic/painted surfaces get a clearcoat GGX lobe; the sky gets a solar disc, horizon haze band, night-lit clouds and bright night stars.
- **Post-processing (`ember_bloom_composite`):** depth of field around the camera focus, light camera motion blur, screen-space rain streaks, sun glare and lens ghosts (only when the sun/moon is visible on screen and not occluded), filmic contrast/saturation/split-tone grade and fine film grain, on top of the existing bloom, SSR, volumetrics, ACES and vignette.
- **Culling and LODs (`Renderer.swift`):** vehicles and characters are sphere-culled against the camera frustum before both shadow and scene passes; characters shed eyes/hair-side/accent/hat layers with distance and vehicles beyond 95 m skip trim/chrome/cargo/sign/stripe parts. Distant shadow casters are dropped from the shadow cascades.
- **Web parity (`src/world/postfx.ts`, `src/game/game.ts`):** new display-space film grade pass (contrast, saturation, split tone, vignette, animated grain) after `OutputPass`; GTAO pass added to the composer and enabled by the Ultra preset’s `ao` flag (with safe fallback if unavailable).
- `docs/NATIVE_IOS.md`: renderer and limitation notes updated.

### Not verified

- Swift tests, the `EmberRender` / iOS Simulator / device builds, and the web `npm run typecheck` / `npm test` / `npm run build` were not run in this pass. The new two-cascade shadows, SSAO, composite effects, day/night/weather and web GTAO/grade pass are unverified at runtime; tune intensities after seeing frames.

## 2026-12-31 — incredibly high-poly assets

### Changed

- **Smooth geometry subdivision (`ios-native/Packages/EmberCore/Sources/EmberCore/SmoothGeometry.swift`):** `addLoft` gains `subdivisions` (cubic Hermite interpolation inserts densely spaced intermediate rings between cross-sections), `addLathe` gains `profileSubdivisions` (gentle bends under 60° become curved, densely sampled profiles while sharper corners stay crisp) and `addTube` gains `pathSubdivisions` (bent paths are resampled with a cubic spline into many rings). The defaults stay 1, so existing callers and tests are unchanged.
- **Native asset tessellation (`ios-native/Packages/EmberRender/Sources/EmberRender/VehicleMeshes.swift`, `CharacterMeshes.swift`, `WeaponMeshes.swift`):** every vehicle, character and weapon primitive now builds at several times the previous density. Rounded boxes use 2–3× the fillet segments and 2× the face segments; lofts use 2–3× the ring segments with 4–5 subdivisions; lathes use 2–3× the radial segments with 4–5 profile subdivisions; tori use 2× both angular counts; swept tubes use 2× radial segments with 4–5 path subdivisions; capsules use 10–14 cap rings; ellipsoids use 2× both angular resolutions; hubs and spokes are likewise denser.
- **Native street props and landmarks (`ios-native/Packages/EmberRender/Sources/EmberRender/CityMeshes.swift`):** street lamps are lathed fluted posts with swept swan-neck arms and rounded luminaires; trees have a lathed root-flared trunk, five swept branches and sixteen 24×14 foliage clumps; benches use rounded cast-iron frames, tube arm rests and rounded wooden slats; hydrants are lathed with rounded outlets and pumper nozzles; containers are rounded shells with side and roof corrugation ribs, corner castings and locking rods; the fountain is a 96-segment lathed three-tier basin with 128-segment water surfaces; roundabout kerb / lawn and the 144-segment ring are denser; rooftop water tanks are lathed and masts are 24-segment cylinders. The muzzle flash sphere is 32×16.
- **Web high-poly hero assets (`src/world/geometry.ts`, `src/game/vehicleModel.ts`, `src/game/characters.ts`):** new `roundedBoxGeo` / `rboxC` (fillet-grid rounded boxes), `loftFrustumGeo` (superellipse lofted hulls, 96 segments × 8 rings), `latheGeo` and `torusGeo` primitives. Every high-LOD vehicle body, cabin, windscreen and boat hull is now a lofted superellipse hull; body panels, bumpers, trim, lights, mirrors, ladders and motorcycle forks are rounded boxes; wheels are torus tires with lathed rim dishes, domed hubs and five rounded spokes (spinning and steering as before). Human rig parts (torso, limbs, head, hair, shoes, eyes and held weapons) use filleted rounded boxes instead of 12-triangle cubes.
- `docs/NATIVE_IOS.md` and `README.md`: asset notes and limits updated.

### Not verified

- Swift tests (`EmberCore`, including the new `testHighPolySubdivisionMultipliesGeometryDensity`, `EmberWorld`, `EmberGame`), the `EmberRender` / iOS Simulator / device builds, the web `npm run typecheck`, `npm test` and `npm run build` were not run in this pass. Triangle counts and in-engine frame rate / memory use of the denser meshes are unmeasured.

## 2026-12-31 — on-device neural graphics engine (native iOS)

### Added

- **Neural pipeline (`ios-native/Emberline/Neural/`, `EmberRender/Renderer.swift`):** `NeuralRenderingEngine` coordinates internal-resolution rendering, MetalFX temporal upscaling (runtime `supportsDevice` check, Halton jitter, motion vectors from depth + inverse view-projection), a neural detail/sharpening kernel, a screen-space ambient-occlusion kernel, dynamic resolution (`NeuralQualityController`), real performance metrics (`NeuralPerformanceMonitor`), and frame generation (`NeuralFrameGeneration`). See [docs/NEURAL_GRAPHICS.md](docs/NEURAL_GRAPHICS.md).
- **Bundled models:** seven RIFE 4.25 Lite Core ML packages (`rife_*.mlpackage`, ≈85 MB, float16, fixed sizes) in `ios-native/Emberline/Models/`, compiled into the IPA by XcodeGen. Provenance: hzwer/Practical-RIFE (MIT).
- **Settings (`GameOverlayView.swift`, `NeuralGraphicsSettings.swift`):** Neural Graphics section with presets (Performance / Balanced / Quality / Maximum Quality), render scale, dynamic resolution, temporal upscaling, upscaler choice, neural detail, denoising, ray tracing, reflection/shadow quality, ambient occlusion, frame generation on/off and a 0–100% intensity slider with the percentage shown, method, quality, motion-aware interpolation, artifact correction, performance overlay, automatic quality and thermal-aware toggles, reset. Persisted under `emberline.neuralGraphics.v1`.
- **Performance overlay:** render / presented / simulation FPS, generated frames, frame-generation %, GPU / CPU / neural ms, internal and output resolution, model, upscaler, frame-generation method, memory, thermal state, quality reason.

### Fixed (build)

- `import MetalFX` and the MetalFX scalers are guarded with `#if os(iOS) && !targetEnvironment(simulator)`; the iOS 26 VideoToolbox low-latency interpolation path is compiled only with `-DENABLE_VT26` (the project builds with Xcode 16.4 / iOS 18.5 SDK).

### Not verified / limits

- No iPhone 16e was available: frame rate, MetalFX quality, RIFE latency, thermals and memory were not measured on hardware.
- Ray-traced reflections, the temporal denoise pass, motion-aware frame-generation artifact correction and presenting generated frames between rendered frames are not wired into the renderer. Hardware ray tracing is queried and reported but the renderer still uses screen-space reflections.
- The Simulator has no MetalFX or Neural Engine; the Simulator build checks compilation and the plain pipeline only.

 — control fixes (look direction, faster controls, scrollable settings)

### Fixed

- **Inverted look (`PlayerController.swift`, `TouchInput.swift`, `GameSession.swift`):** drag look and stick look both follow the finger / stick on both axes (at yaw 0, a drag to the right now turns right), with the invert-Y option consistent for touch look, stick look and driving.
- **Angled walls (`PlayerController.swift`):** the player push-out now resolves the box face with a fixed tie-break (the X axis wins only when its overlap is strictly smaller), so a hit exactly on a 45-degree building corner slides the same way on every platform instead of snapping to the box side. The 45-degree slide test passes again.
- **Settings panel (`GameOverlayView.swift`):** the controls panel scrolls (`ScrollView`, max height 430) so every control fits on small screens; the stick look speed slider range is now 0.8...8.0.

### Changed

- **More responsive controls (`PlayerInput.swift`, `TouchControlsView.swift`, `GameSession.swift`, `Vehicle.swift`):** default touch look scale 0.0034 -> 0.0060 (clamp 0.002...0.02), stick look speed 2.9 -> 4.2 (clamp 0.8...8.0), ground acceleration 42 -> 55 and ground deceleration 36 -> 48, vehicle steer smoothing `dt * 12`, joystick radius 48 with a 46 point knob. Control settings are stored under the new key `emberline.controlSettings.v2` (the old v1 key is removed on save).
- The AI upscaling / frame generation code and their settings were dropped again; the renderer, shaders, engine and overlay are back to the v0.3.1 code.

### Verified

- EmberGame `swift test` on the Ubuntu CI runner (debug workflow `52882545516`, log job `163714561276`): 36 tests, 0 failures, including the 45-degree wall slide test, the look direction tests and the sensitivity settings tests.
- Remote `main` (`fe3f7ed2`) file contents match the local control-fix files; the temporary debug workflow is removed.

### Not verified / limits

- Not run on a real iPhone or in the Simulator here: the feel of the look speed, the panel layout on a small screen and the ESign install are unverified.

## 2026-12-31 — ESign-compatible IPA packaging

### Changed

- **IPA packager (`ios-native/tools/package_ipa.py`, new; `.github/workflows/ios-native.yml`):** the `Package unsigned IPA` step no longer uses macOS `zip -qry`. The script builds the IPA with Python's `zipfile` from `Payload/`: no ZIP extra fields (macOS `zip` wrote 24-byte timestamp / owner-ID fields in every entry), no data descriptors, CRC and sizes in every local file header, Unix mode bits kept (main executable 0755), `Info.plist`, the executable and `PkgInfo` first, and a SHA-256 file. It validates the archive after writing and fails if the central directory exceeds 32 KiB, the limit reported for ESign 5.0.2. ESign had reported an unzip failure for the v0.3.0 IPA even though that archive was valid; Python `zipfile` repacking was reported to fix ESign's unzip failure on another valid unsigned IPA.
- `docs/NATIVE_IOS.md`: layout, device workflow, verification status and limits updated.

### Verified

- Local repack of the v0.3.0 release IPA's `Payload/` with `package_ipa.py`: 71 entries, all 68 files with identical SHA-256 content, 0 extra-field bytes, flag bits 0, compressed sizes match, central directory 6,614 bytes, executable mode 0755, executable local-header CRC / sizes equal to the central directory, and `unzip -t` passes.
- CI run [52873985850](https://github.com/1446525/emberline/actions/runs/52873985850) (commit `240829da`, dispatched with `release_tag=v0.3.1`): `core` passed, the `device` job built the app and packaged it with `tools/package_ipa.py`, and the `release` job published [release v0.3.1](https://github.com/1446525/emberline/releases/tag/v0.3.1) — `Emberline-native-unsigned.ipa` 21,278,153 bytes, SHA-256 `2478d65e75a327c7be7bd315b68fa7d373f7fde754f52756981d3fd77e1584ae`, `.sha256` and `build-device.log` (the Simulator job stayed queued). The downloaded IPA matches its checksum: 71 entries, 0 extra-field bytes, flag bits 0, central directory 6,614 bytes, executable mode 0755, local-header CRC / sizes equal to the central directory, 61 texture files, arm64 Mach-O executable, and 68 file contents identical to v0.3.0.

### Not verified / limits

- ESign was not available here: whether the repacked IPA now unzips and signs in ESign is unverified. If ESign still fails, the next suspects are the download path (file size must be 21,278,153 bytes and the SHA-256 must match) and the ESign version.

## 2026-12-30 — native photoreal textures (CC0 PBR scans, ORM pipeline)

### Added

- **CC0 photoreal texture pack (`ios-native/Emberline/Resources/Textures/`, `ios-native/tools/fetch_photoreal_textures.py`):** 20 Poly Haven texture sets (60 maps, 20.4 MB) replace the 17 procedural PNGs that were copied from the web build. Twelve 1024² world sets: `asphalt` (`asphalt_02`), `sidewalk` (`concrete_pavement_02`), `plaza` (`concrete_pavement_03`), `ground` (`grass_ground`), `lawn` (`leafy_grass`), `concrete` (`concrete_wall_008`), `brick` (`red_brick_03`), `stucco` (`white_stucco`), `rooftile` (`clay_roof_tiles_02`), `roofmetal` (`corrugated_iron_03`), `wood` (`oak_wood_planks`) and `bark` (`pine_bark`). Eight 512² tintable detail sets: `paint` (`blue_metal_plate`), `rubber` (`rubber_tiles`), `polymer` (`rubberized_track`), `fabric` (`denim_fabric`), `cotton` (`cotton_jersey`), `leather` (`brown_leather`), `metal` (`metal_plate_02`) and `gunwood` (`rosewood_veneer1`). Each set has albedo, OpenGL normal and packed ORM (AO in r, roughness in g, metalness in b). Detail albedo maps are grayscale linear-luminance detail (mean ~0.92) for per-part tinting and `detail_paint` roughness is rescaled around 0.30; detail ORM maps are PNG so metalness is exact 0 / 1 and world ORM maps are 4:4:4 JPEG at quality 96. `CREDITS.md` lists every asset, author and the CC0 licence.
- **Shader and uniforms (`Shaders.metal`, `ShaderTypes.swift`):** `DrawUniforms` gains `extra` (x = UV tiling, y = normal strength, z = AO strength, w = hasORM; struct now 128 bytes). `ember_scene_fragment` samples the ORM texture at `texture(4)`: AO scales ambient diffuse and (at 60 %) ambient specular, roughness is `clamp(pbr.z * orm.g)`, metalness is `clamp(pbr.w + orm.b)`; albedo, normal and emissive sample at `uv * tiling`, and the normal map is scaled by the normal strength.
- **Texture library (`TextureLibrary.swift`):** `MaterialDescriptor` adds `orm`, `hasORM`, `tiling`, `normalStrength`, `aoStrength`; `surface()` returns albedo + normal + ORM; `detail()` loads the `detail_*` sets. The loader accepts JPEG (PNG fallback) with mipmaps, sRGB albedo and linear normal / ORM. `Renderer.draw` binds ORM at texture index 4 and fills `extra`; vehicle, character and weapon descriptors now receive the texture library.
- **World materials (`CityMeshes.swift`):** roads (asphalt with roughness multiplier 0.58 on the scanned map, about 0.45 on average for the damp street reflection), pavements, plaza, ground, lawn, concrete curbs / trim / roofs / fountain, clay roof tiles, corrugated metal roofs, oak benches and doors, pine-bark trunks, leafy canopy and containers use scanned maps with per-material UV tiling (e.g. asphalt 3×, ground 8×, roofs 4–5×). Awnings use cotton weave, hydrants and lamp poles use painted / metal detail maps.
- **Vehicles, characters, weapons:** car paint, trim, tires, chrome, cargo boxes and stripes use scanned detail sets with tiling and tuned normal / roughness; character tops (cotton), accents and trousers (denim), shoes (leather) and hats (cotton or painted hardhat) use cloth / leather / paint detail tinted by the body colours; gunmetal, polymer, rosewood grips and brass accents use metal, polymer and full-colour rosewood scans.
- **Facades (`FacadeTextures.swift`):** non-glass facade tiles draw the real brick scan (brick styles, 5×5 tiles, tinted per brick style) or real plaster scan (other styles, 4×4 tiles, tinted to the style wall colour) as a base under the procedural windows / trim; normal maps are derived from the textured albedo. Glass curtain walls keep the flat backing.
- **Validator (`ios-native/tools/validate_textures.py`):** checks that every surface / detail set referenced in Swift exists, has the expected 1024 / 512 size and RGB channels, non-flat albedo, valid tangent-space normals, sensible AO / roughness / metalness, grayscale detail albedo and complete credits rows.
- `docs/NATIVE_IOS.md`: layout, materials, limits and verification status updated.

### Verified

- `python3 ios-native/tools/validate_textures.py`: passes for all 10 world sets (36 maps) and 8 detail sets (24 maps); credits complete.
- Local `swift test` (Swift 6.0.3, Linux): `EmberCore` 29/29, `EmberWorld` 9/9, `EmberGame` 36/36.
- Temporary Linux stub harness (no Metal): `CityMeshes`, `VehicleMeshes`, `CharacterMeshes`, `WeaponMeshes` and `ShaderTypes` compile; 42 world descriptors (21 with ORM), 12 vehicle parts (6 with ORM), 4 weapon parts (all with ORM) and 144 character descriptors (80 with ORM) build with the expected tiling and flags, and `WorldMeshBuilder` still builds 53 static batches.
- `swiftc -parse` accepts the eight modified `EmberRender` Swift files; a script check found balanced braces / parentheses / brackets, all eleven shader entry points and `texture(4)` in `Shaders.metal`; `DrawUniforms` is 128 bytes in Swift.
- Remote sync and CI: commit `5cda1c72` on `main` (74 files matched the local hashes, 17 old PNGs removed, temporary sync workflow deleted). CI runs [52862281460](https://github.com/1446525/emberline/actions/runs/52862281460) and [52864584412](https://github.com/1446525/emberline/actions/runs/52864584412): `core` passed; the macOS jobs stayed queued and were cancelled after 15 minutes.
- **Simulator build and smoke run** ([52867419190](https://github.com/1446525/emberline/actions/runs/52867419190)): `core` passed; the `device` job was cancelled while queued; the `simulator` job ran `xcodegen generate` and `xcodebuild` → `** BUILD SUCCEEDED **`, booted an iPhone 17 simulator, launched the app with `-autostart` and passed the smoke step. `smoke.log`: `init city 0.01s renderer 2.85s`, `first draw call size=2622x1206`, 58–60 FPS in the status lines, no renderer error. `smoke-early.png` and `smoke-title.png` (viewed) show gameplay with textured concrete pavement, scanned facade bases under the windows, a red car with reflections, lit towers, the HUD and the PS5 overlay.
- **Device build, IPA and release** (run [52869890568](https://github.com/1446525/emberline/actions/runs/52869890568), dispatched with `release_tag=v0.3.0`): `core` passed, the `device` job built the app for iphoneos arm64 unsigned (`Build app for device` succeeded), packaged the IPA, and the `release` job published release [EMBERLINE Native v0.3.0 — unsigned iOS build (milestone 2)](https://github.com/1446525/emberline/releases/tag/v0.3.0) with `Emberline-native-unsigned.ipa` (21,272,498 bytes, SHA-256 `dbcafd09e6ff5746908c4bb9beaed89cec0dfc2d92c3a6d2114925de3c2804c4`), `Emberline-native-unsigned.ipa.sha256` and `build-device.log`. The downloaded IPA matches the published checksum, contains 61 texture files (60 maps + `CREDITS.md`, no old procedural PNGs) and a Mach-O 64-bit arm64 executable. `Shaders.metal`, `TextureLibrary.swift`, `Renderer.swift` and `FacadeTextures.swift` compile and link for Simulator and device.

### Not verified / limits

- Verified in the Simulator only: the app was not installed or launched on a real iPhone. Frame rate and texture memory on device are unmeasured; the pack adds roughly 190 MB of world textures and 25 MB of detail textures with mipmaps on top of the facade tiles (estimate), and there is no texture streaming. The look was checked only in two gameplay screenshots from the spawn area: normal-map orientation, facades and vehicle / character detail up close, motion and other districts are unverified.
- Detail albedo maps are grayscale tinted detail (no colour variation besides the tint) except the rosewood grips; glass, water, lane markings, signs, skin and hair stay untextured solids. There are no displacement / parallax maps, no decals, no wetness / snow / mud masks and no clearcoat layer; facade windows are still drawn procedurally over the scans.

## 2026-12-30 — native volumetric lighting (shadow-map fog march)

### Added

- **Volumetric light pass (`ember_volumetric_fragment`, `volumetricPipeline`):** a half-resolution pass marches 32 steps along each view ray from the eye to the scene depth (from the G-buffer alpha, clamped to 90 m; sky pixels march the full distance) and samples the sun shadow map (one compare tap, bias 0.0015, 1 = lit outside the ±70 m shadow box) at every step. Each step integrates single scattering of sunlight by height fog: density `0.006 /m` at street level falling as `exp(-0.035 * max(y, 0))`, Henyey-Greenstein phase function (`g = 0.6`, forward scattering), and energy-conserving exponential transmittance (`scatter += T * (1 - exp(-sigma * ds)) * visibility * phase * sun`, `T *= exp(-sigma * ds)`). Air in shadow scatters nothing, so the lit air around buildings and vehicles forms visible light shafts around the low sun; the first step is jittered with interleaved gradient noise. A `VolumetricUniforms` struct (intensity, max distance, density, height falloff, anisotropy, steps, far plane, target size; 48 bytes) carries the constants.
- **Composite (`ember_bloom_composite`):** reads the volumetric target (`texture(3)`) and adds it to the scene colour and the reflection texture before bloom, exposure, vignette and the ACES tonemap.
- **Renderer (`Renderer.swift`):** `volumetricTarget` (half resolution, `rgba16Float`), `ember_volumetric_fragment` added to the pipeline list, pass 2c encoded between the reflections and the bloom bright pass; `VolumetricUniforms` set from the `VolumetricLight` constants in `EmberCore`.
- **Reference math and tests (`EmberCore` `Volumetrics.swift`, `VolumetricsTests.swift`):** `VolumetricLight.phase` (Henyey-Greenstein), `.density(atHeight:)` and `.march` (the same constants, step pattern, transmittance and early-out as the shader). 7 new `EmberCore` tests (29 total): phase function values and symmetry, density falloff, the march against the analytic single-scattering result, forward versus backward scattering and radiance scaling, occlusion (dark air, half visibility, a shadow over the first half of the ray), height falloff and the distance clamp, and jitter / step-count invariance.
- `docs/NATIVE_IOS.md`: renderer and layout descriptions, the volumetric limits, test counts and verification status updated.

### Verified

- Local `swift test` (Swift 6.0.3, Linux): `EmberCore` 29/29, `EmberWorld` 9/9, `EmberGame` 36/36.
- `swiftc -parse` accepts `Renderer.swift` and `ShaderTypes.swift`; `VolumetricUniforms` is 48 bytes (three `float4`s) in Swift; a script check found balanced braces, parentheses and brackets in `Shaders.metal` and all eleven shader entry point names required by the renderer.
- CI run [52847748766](https://github.com/1446525/emberline/actions/runs/52847748766) (commit `b6f7a708`): the ubuntu job "Swift core tests" passed, and the macOS `device` job (XcodeGen + `xcodebuild` for iphoneos arm64, unsigned) succeeded: `Shaders.metal` (with `ember_volumetric_fragment` and the composite change, and the reflections pass from the previous section), `Renderer.swift`, `ShaderTypes.swift` and the app compile and link for iOS and the unsigned IPA was packaged.

### Not verified / limits

- The Simulator job of run 52847748766 stayed queued, so the app was **not launched and not viewed** in the Simulator or on a device; the device build proves the shader and the renderer compile, not how the light shafts look. The shader and the encoder setup were checked by the compiler and by hand.
- The look of the light shafts (brightness, noise from the 32 jittered steps at half resolution, the haze on the horizon and on dark facades) and the frame cost of the extra shadow-map march are unmeasured. The density, intensity and phase constants are first estimates.
- Single scattering only, sun only: no ambient or sky in-scattering, no local light sources (street lamps, muzzle flash), one fog layer with height falloff. The shadow map covers a ±70 m box around the camera target, so beyond it the air always counts as lit. The march stops at the depth buffer, so fog in front of the visible surface only.

## 2026-12-30 — native ray-traced reflections (screen-space ray march)

### Added

- **G-buffer and reflectivity in the scene pass (`Shaders.metal`, `Renderer.swift`):** the scene pass now renders into two targets: the HDR colour (alpha carries the per-pixel reflectivity weight from Fresnel, metallic and roughness) and a G-buffer (`colorAttachments[1]`, octahedral world normal in rg, roughness in b, linear view depth / far plane in a; MSAA with resolve, cleared to normal +Z / depth 1). The sky shader writes both targets (alpha 0, depth 1). The scene shader keeps only 30 % of its fake environment specular so the reflection pass can supply the rest (the same environment on a miss, the traced colour on a hit).
- **Reflection pass (`ember_ssr_fragment`, `ssrPipeline`):** a half-resolution pass shoots one reflection ray per pixel: it rebuilds the world position and normal from the G-buffer, reflects the view ray, and marches through the depth buffer with 28 exponential steps from 0.1 m to 38 m (thickness 0.18 m + 0.16 per metre of view depth). A hit is a front-face crossing (previous sample in front, current sample behind within the thickness; the ray direction must oppose the hit normal); four bisection steps refine the crossing and the hit colour is read from the resolved HDR scene. Screen-edge and distance fades soften hits; rays that miss, leave the screen or start on the sky fall back to the sky / ground gradient plus a sun highlight on the reflection ray. The same fog as the scene pass is applied to the reflection. A `ReflectionUniforms` struct (intensity, max distance, thickness base / growth, target size, far plane, max steps; 32 bytes) carries the constants; the first step is jittered with interleaved gradient noise.
- **Composite (`ember_bloom_composite`):** reads the reflection texture (texture index 2) at full resolution and adds it to the scene colour before bloom, exposure, vignette and the ACES tonemap; bloom still reads the resolved scene.
- **Damp street materials (`CityMeshes.swift`):** lower roughness so the streets reflect: asphalt 0.62 → 0.42, sidewalk 0.82 → 0.68, curb 0.8 → 0.72, plaza 0.84 → 0.72, lane markings 0.65 → 0.5, crosswalks 0.7 → 0.55.
- **Reference math and tests (`EmberCore` `Reflections.swift`, `ReflectionTests.swift`):** `OctahedralNormal.encode` / `decode`, `ReflectionTrace.reflect`, `.project` and `.trace` (the same constants, step pattern, crossing test and bisection as the shader), `ReflectionHit`. 7 new `EmberCore` tests (22 total): reflection vectors (floor, ceiling, wall, diagonal, grazing), octahedral round trip over 12 directions, screen projection (centre, right, above, behind the camera), a ray hitting a plane in front, an offset wall edge, misses on sky / back faces / negative depth, and stopping off screen or at the maximum distance (with a long-reach hit at 57 m).
- `Renderer`: `farPlane` (3500) shared by the projection and the reflection constants; targets `GBufferMSAA`, `GBufferResolved` and `Reflections` (half resolution) recreated with the drawable size; `ember_ssr_fragment` added to the pipeline list.
- `docs/NATIVE_IOS.md`: renderer and layout descriptions, the screen-space limits and test counts updated.

### Verified

- Local `swift test` (Swift 6.0.3, Linux): `EmberCore` 22/22, `EmberWorld` 9/9, `EmberGame` 36/36.
- `swiftc -parse` accepts `Renderer.swift`, `ShaderTypes.swift` and `CityMeshes.swift`; `ReflectionUniforms` is 32 bytes (two `float4`s) in Swift; a script check found balanced braces, parentheses and brackets in `Shaders.metal` and all ten shader entry point names required by the renderer.

### Not verified / limits

- `Shaders.metal`, `Renderer.swift` and the app were **not compiled for iOS** and not viewed in the Simulator or on a device: there is no Metal compiler in this environment and the macOS CI runners did not start. The shader and the encoder setup were reviewed by hand only; the first build and smoke run must happen on a Mac or on a macOS CI runner.
- The reflection look (banding, edge fades at silhouettes, reflection strength on paint / glass / wet road) and the frame cost of the extra G-buffer, half-resolution ray march and resolve are unmeasured.
- Screen-space only: rays cannot see off-screen or occluded geometry and fall back to the sky / ground environment; one bounce, no recursive reflections; half resolution, so reflected edges are softer than the scene. MSAA resolve averages the G-buffer and the reflectivity at silhouettes. Thickness grows with view depth, so reflections of thin objects can sit slightly behind them.

## 2026-12-30 — native high-poly models (vehicles, characters, weapons)

### Added

- **Smooth primitives (`EmberCore` `SmoothGeometry.swift`):** platform-neutral high-polygon geometry on `GeometryBuilder`: `addRoundedBox` (filleted box with smooth edge and corner normals), `addLoft` (closed hull through superellipse cross-sections along +Z), `addLathe` (surface of revolution around X, Y or Z with smooth bends and crisp steps), `addTorus`, `addCapsule`, `addTube` (swept round tube through a polyline with caps). `GeometryBuilder.vertices` / `indices` are now `public internal(set)` so the extension can append. `LoftSection` and `LathePoint` are public value types.
- **7 new `EmberCore` tests** (15 total, `SmoothGeometryTests.swift`): triangle winding, unit normals, index range and UV range for every new primitive; bounds of rounded box, loft, lathe, torus, capsule and tube; surface distance of torus, capsule and tube points; polygon count of the smooth primitives against plain boxes.
- **High-poly vehicles (`EmberRender` `VehicleMeshes.swift`):** all 36 vehicles rebuilt from lofted lower hulls and greenhouses (rounded shoulders, raked windscreen, crowned roof), rounded-box bumpers, grille, mirrors, handles, lights, plates, beacons and light bars, torus tires with lathed rims, five or six spokes, hub caps and a lathed rim dish, lathed headlight lens and van/truck details, swept tubes for roll bars, roof rails, exhausts, fire-engine ladder and chrome pipes, and lofted motorcycle tank, cowl and swept twin exhaust. 568,544 triangles in total (7,824–26,348 per vehicle), up from 30,492 (444–1,464).
- **High-poly characters (`EmberRender` `CharacterMeshes.swift`):** all 16 bodies × 9 rig parts × layers rebuilt with lofted torso, pelvis, neck-to-ankle limbs, lofted head with ellipsoid cranium, ellipsoid ears, shoulder / bust / elbow / knee / hip caps, lathed collar and cuffs, rounded nose, chin, brow, glasses and hair caps, lofted long hair, rounded shoes with sole, upper, ellipsoid toe cap and heel counter, hands with palm, fingers and capsule thumb. 236,936 triangles over 325 meshes (12,576–16,168 per body), up from 32,188 (1,816–2,168).
- **High-poly weapons (`EmberRender` `WeaponMeshes.swift`):** all 6 guns rebuilt with rounded receivers, slides, frames, sights and pads, lathed barrels with a tapered muzzle and a bore, lathed revolver cylinder, flutes, barrel shroud, muzzle brake, scope tube and lens, lofted raked grips, curved magazines, pump fore-end and stocks, swept tube trigger guards and stock rails, capsule bead sight. 29,100 triangles in total (3,688–6,072 per weapon), up from 1,724 (204–332).
- `docs/NATIVE_IOS.md`: model descriptions, polygon counts, the no-LOD limit, test counts and verification status updated.

### Verified

- Local `swift test` (Swift 6.0.3, Linux): `EmberCore` 15/15, `EmberWorld` 9/9, `EmberGame` 36/36.
- `EmberRender` needs Metal and Xcode, so the three mesh builders were type-checked and run on Linux through a temporary stub harness (no Metal, no rendering): all 36 vehicle specs, all 16 bodies × parts/layers (325 meshes) and all 6 weapons build; every vertex has a unit-length normal and finite position, every index is in range, vehicle bounds stay inside the spec length / width / height (plus bumpers, push bars and the fire-engine ladder at +0.34 m), and weapon bounds match the old models.

### Not verified / limits

- Not built for iOS and not viewed in the Simulator or on an iPhone: the look of the new models, the triangle rate on a real device and the shadow / draw-call cost are unverified. CI's macOS Simulator job did not run for this change.
- There are no LODs: every vehicle, character part and weapon draws its full high-polygon mesh at any distance.
- Winding of the pre-existing `addEllipsoid` and X-axis `addCylinder` triangles is opposite to their vertex normals; the renderer uses `cullMode = .none`, so this does not change what is drawn, and the new primitives wind CCW around their normals.
- Wheels still do not spin or steer visually; the models are static with respect to their body.

## 2026-12-30 — native physics pass (pedestrian ragdolls, vehicle suspension, coasting cars)

### Added

- **Pedestrian ragdolls (`Character.swift`, `GameSession.swift`):** a knocked-down pedestrian (hit by a moving car or shot to zero health) is now a rigid body instead of a static lying pose. `PedestrianSim.knockDown` launches it with velocity: a car hit passes on 90 % of the car velocity plus a shove out of the body, a lift of 1.6–5.5 m/s and a tumble of up to 10 rad/s away from the car; a bullet knockdown falls back along the shot (3.2 m/s, 2.2 m/s lift). `PedestrianSim.ragdollStep` runs gravity (22 m/s²), tumble in flight, one bounce at 30 % of the landing speed, sliding friction, and settles the body flat on the pavement. Buildings and props push the body back at 30 % of its speed; the bay blocks it at the quay edge. Limbs flail in flight (`RigPose.ragdoll`) and go slack at rest. The body gets up after 9 s with full health, as before.
- **Vehicle suspension (`Vehicle.swift`):** cars now tilt on their springs from weight transfer. `VehicleEntity.pitch` lifts the nose under acceleration and dips it under braking; `VehicleEntity.roll` leans the body outward in a corner; hard wall hits rock the body. A spring-damper (k 120, c 15) settles the car back to level, and `modelMatrix` now includes pitch and roll, so the renderer draws the tilt without any renderer change.
- **Coasting cars (`GameSession.coastFreeVehicles`):** when Rhea steps out of a moving car, the car keeps its speed and coasts with the handbrake on until it stops, with the same building, bay, car-vs-car and pedestrian rules. Before, the car froze with a non-zero speed, which would have kept knocking pedestrians down beside a stopped car.
- **6 new `EmberGame` tests** (36 total): body tilt under throttle, brake, cornering and settling plus the model matrix; a ragdoll flies, bounces once, settles and gets up; a ragdoll bounces off a wall and stops at the quay edge; a car hit launches a pedestrian ragdoll into the air; a bullet knockdown starts a ragdoll; an exited moving car coasts to a stop.

### Verified

- Local `swift test` (Swift 6.0.3, Linux): `EmberCore` 8/8, `EmberWorld` 9/9, `EmberGame` 36/36.

### Not verified / limits

- The physics pass is covered only by the Linux unit tests. It was not viewed in the iOS Simulator or on an iPhone, and the app was not built for iOS after this change.
- Ragdolls are rigid single bodies: no joint limits, no limb collision and no body-vs-body contact.
- A car does not hit a pedestrian who is already down, and the player on foot has no ragdoll (there is no AI traffic and no player health).
- Suspension tilt is visual only: it does not change grip or collision.

## 2026-12-30 — native collision pass (player vs cars, cars vs pedestrians, car vs car, bullets vs cars)

### Added

- **Cars are solid for the player (`PlayerController`, `GameSession`):** the on-foot player is pushed out of the oriented footprint of every nearby car (circle vs box, three passes together with the building colliders) and slides along the bodywork, so Rhea can no longer walk through a parked car. The push is re-checked against the bay so a car at the quay cannot shove her into the water. Stepping out of a car also pushes her clear of other cars parked beside the door.
- **Moving cars knock pedestrians down (`GameSession.checkVehiclePedHits`):** a car moving faster than 2.5 m/s knocks down any pedestrian inside its footprint (plus 0.35 m), shoves them out through the nearest edge and costs the car 3.5–16 % of its speed. Pedestrians get up after 9 s, the same rule as after a bullet knockdown. The hit sets off the impact flash and haptic.
- **Car-vs-car collision now follows the car footprint (`VehiclePhysics.resolveVehicleCollisions`):** the old two-circle test (based on length only) pushed parked cars apart even when they did not touch and let cars merge sideways; it is replaced by the same row of body circles used against walls (three per car, one per motorcycle), mass-weighted separation, a bounce impulse along the contact normal, and damage plus impact flash on hard hits. Parked cars are nudged and stay at rest; only the driven car keeps velocity.
- **Bullets stop at cars (`GameSession.fireShot`):** each pellet now ray-tests the nearby cars as oriented boxes (30 cm taller than the roof so a level shot still clips a low car). A car in front of a pedestrian blocks the shot and takes damage (90 % of weapon damage, 60 % for shotgun pellets); the nearest of wall, car and pedestrian wins.
- **5 new `EmberGame` tests** (30 total): player blocked by and sliding along a car box; walking into a parked car in the session; driving into a pedestrian knocks them down and out of the footprint; car-vs-car side-by-side has no false push and a rear-end bounces; a bullet stops at a car and damages it. `testEnterDriveAndExitCar` now moves the car to the open road first, because the parked car 9.5 m ahead of the spawn slot is solid now.

### Verified

- Local `swift test` (Swift 6.0.3, Linux): `EmberCore` 8/8, `EmberWorld` 9/9, `EmberGame` 30/30.

### Not verified / limits

- The collision changes are covered only by the Linux unit tests. They were not viewed in the iOS Simulator or on an iPhone, and the app was not built for iOS after this change.
- No AI traffic exists, so no moving car can hit the on-foot player; cars only block and slide. There is no player health or damage from cars.
- Parked cars do not roll when pushed, and a car at 0 health still drives (with lower grip).

## 2026-12-30 — native iOS rebuild, milestone 2 (fixed city, 36 vehicles, 16 body models, 6 weapons, PS5 controls)

### Added

- **Fixed, hand-authored city replaces the procedural grid (`EmberWorld`).** `FixedCityData.swift` is a literal table generated once by a design script: 16 hand-authored roads as polylines (Caligo Loop ring road with a curved seafront, Caligo Roundabout at (0, −10), Grand Avenue, Marisol Avenue, diagonal Ember Avenue, 7 cross streets, 5 horizontal streets), **190 individual buildings** (footprint, yaw, height, floors, facade style, roof kind, setbacks, landmark name, district), **201 props** (lamps, trees, benches, hydrants, containers, fountain), **51 parking slots** and **14 pedestrian walk loops**. Nothing is generated procedurally at runtime. City bounds x ∈ [−470, 470], z ∈ [−310, 340]; bay water x ∈ [−470, −150], z ∈ [278, 430].
- **Streets and buildings rendered (`EmberRender`):** road ribbons with lane markings (dashed lanes, yellow double centre, edge lines), zebra crossings, raised kerbs and 4 m pavements, the roundabout island with lawn and fountain, a quay wall; buildings with setbacks, cornices, floor bands, shopfront glass and awnings, tinted emissive signs, doors, parapets, hip / metal / flat roofs, rooftop units, water tanks and antennas. 1024² facade albedo + emissive tiles and 512² normal maps per facade style.
- **36 drivable vehicles across 19 kinds** (`EmberGame` `VehicleCatalog`, `EmberRender` `VehicleMeshes`): sedan, hatchback, estate, coupe, sports car, roadster, muscle car, supercar, SUVs, crossovers, pickups, van, box van, box truck, flatbed, cement mixer, limo, bus, taxi, police car / SUV / van, ambulance, fire engine and four motorcycles. Each spec has its own length, width, height, mass, top speed, acceleration, braking, grip, steering rate, wheelbase, wheel radius, horsepower, paint list and emergency flag; each has its own body mesh. Physics: throttle / brake / reverse, speed-sensitive steering, lateral slip with grip, handbrake drift, surface grip, circle-vs-OBB collision, vehicle-vs-vehicle push, impact damage.
- **Player and 16 character body models:** Rhea Calloway is body model 0; the other 15 are named characters and NPC types with their own height, shoulders, chest, waist, hips, leg fraction, arm length, bulk, colours, hair style, glasses, jacket, vest and backpack. Articulated rig (torso, head, arms, hands, thighs, shins, shoes) with walk, aim, recoil, driving and knocked-down poses. **56 pedestrians** walk the 14 loops with varied bodies and clothes.
- **6 weapons with models and stats:** Caligo P9, Harbor .44, Vesper VP9, Marisol M12 (pump shotgun, 8 pellets), Foundry AR, Precinct Carbine — hip / aim spread, fire rate, magazine, reload, recoil, range, hit-scan with wall blocking, muzzle flash, hit marker.
- **HDR Metal renderer:** offscreen `rgba16Float` MSAA 4× scene → resolve → bloom (bright pass, separable blur, composite) → `bgra8Unorm_srgb` drawable with ACES tonemap and vignette; GGX PBR with normal mapping, hemisphere ambient, fake environment specular, rim light; 2048² shadow map with 3×3 PCF and texel snapping for the world, vehicles and characters; sky with gradient, sun glow, fbm clouds and stars; per-spec vehicle meshes, per-(body, part, layer) character meshes and per-weapon meshes cached on demand.
- **PS5 control scheme (touch overlay + real controller):** on foot: left stick move, right stick / drag look, ✕ jump, ○ dodge, □ reload, △ enter car, L1 / L3 sprint, L2 aim, R2 fire, R1 / D-pad next and previous weapon; driving: R2 throttle, L2 brake / reverse, left stick steer, R1 handbrake, L1 siren, △ exit, R3 recentre; Options pauses. `ControllerInput` maps any `GCExtendedGamepad` (DualSense, DualShock, Xbox) to the same buttons.
- **Sensitivity settings** (persisted in `UserDefaults`): look 0.3–3.0, aim 0.2–2.0, steer 0.4–2.0, stick look speed 0.8–6.0, invert-Y, auto-recentre, vibration; reachable from the title screen and the pause menu.
- **Launch timing logs** (`EMBERLINE native: init city … renderer …`, `first draw call …`) and debug `-O` for the packages; CI smoke step now saves `smoke-early.png` (12 s), `smoke-title.png` (30 s) and `smoke.log`.
- Version `0.4.0` (`ios-native/project.yml`); `docs/NATIVE_IOS.md` updated; `docs/images/native-gameplay.png` added.

### Verified

- Local `swift test` (Swift 6.0.3, Linux): `EmberCore` 8/8, `EmberWorld` 9/9, `EmberGame` 25/25.
- CI run [52754434409](https://github.com/1446525/emberline/actions/runs/52754434409) (commit `7030bcd`; app code `cff2e05`): both jobs passed.
  - `core` (ubuntu-latest): `EmberCore`, `EmberWorld` and `EmberGame` test suites passed.
  - `simulator` (macos-15): `xcodegen generate` OK, `xcodebuild ... build` → `** BUILD SUCCEEDED **`; smoke step booted an iPhone 17 simulator, installed and launched `com.portcaligo.emberline.native` with `-autostart`; artifact `ios-native-build-log` (7,166,662 bytes) holds `build-sim.log`, `smoke-early.png` (3,572,109 bytes), `smoke-title.png` (3,573,001 bytes) and `smoke.log`.
  - `smoke.log`: `viewDidLoad` → `init city 0.00s renderer 1.31s` → `overlay attached` → `first draw call size=2622x1206` → status lines every 5 s: `started=yes pos=(12.6, 0.0, 84.0) fps=60 buildings=190 vehicles=51 peds=56 mode=foot weapon=Caligo P9 ammo=15/15 district=Downtown Caligo` (fps 58–60). No renderer error, crash or assertion in the log.
  - Both screenshots show live gameplay: Rhea from behind on a Downtown avenue, 56 pedestrians walking, parked car, high-rise towers with lit windows, shop row with awnings, street lamps, trees, cloudy sky, HUD (district, FPS, weapon panel, car prompt) and the PS5 touch overlay.
- Earlier run [52749385977](https://github.com/1446525/emberline/actions/runs/52749385977) (commit `1c02460`) also passed both jobs; its screenshot was still the dark launch screen after 25 s because the packages built unoptimised in Debug — fixed by building them with `-O` and by exposing the timing logs above.

### Not verified / limits

- Follow-up commit `2524c34` (brighter ambient, tinted sign emissive, HUD spacing): CI run [52758830449](https://github.com/1446525/emberline/actions/runs/52758830449) built it (Simulator build succeeded, attempt 3) but the smoke step hung during Simulator boot, so it has no screenshot or log yet.
- Touch input, a real DualSense controller, the settings panel, driving, shooting and pause were not exercised in the Simulator; they are covered only by unit tests and code review.
- No arm64 device build was made; frame rate was measured only in the iOS Simulator (58–60 FPS on the iPhone 17 simulator), not on a real iPhone.
- Still missing: AI traffic, drive-by shooting, police, missions, interiors, audio, saves, swimming / boats, weather, day / night cycle, ragdoll, visual wheel spin / steer, motorcycle riders, blood or damage models. The look is stylised low-poly, not photoreal.

## 2026-12-30 — native iOS rebuild, milestone 1 (Swift + Metal + SwiftUI)

### Added

- **Native app in `ios-native/`** (XcodeGen `project.yml`, bundle id `com.portcaligo.emberline.native`, iOS 17.0+, iPhone + iPad, landscape, up to 120 Hz). SwiftUI hosts an `MTKView` (`bgra8Unorm_srgb`, 4× MSAA, depth32Float) under a SwiftUI overlay. The existing WebGL game and `ios/` WKWebView shell are unchanged.
- **Swift packages:** `EmberCore` (Mat4 / Vec3 math, AABB and segment tests, seeded RNG/noise matching `src/core/rng.ts`, fixed 60 Hz stepper), `EmberWorld` (Port Caligo city generator: 8 districts, 25×25 road grid, 7 special sites, block surfaces, district building rules, containers, colliders), `EmberGame` (on-foot player: walk 4.4 m/s, sprint 7.6 m/s, jump, circle-vs-AABB sliding collision, harbor water and world bounds, third-person camera with wall collision), `EmberRender` (Metal renderer).
- **Metal renderer:** merged static mesh per material (about 20 draw calls), PBR-lite shader (albedo + normal map, Blinn-Phong specular with roughness, hemisphere ambient, golden-hour sun, exponential fog, ACES tonemap), 2048² shadow map with 3×3 PCF and texel snapping, sky shader, runtime Core Graphics facade textures for 16 facade styles, and the 17 PBR PNGs from `public/textures/` bundled and loaded from `Textures/`.
- **Touch controls and overlay:** dynamic joystick, drag-to-look, RUN / JUMP hold buttons, title screen with START, HUD (FPS, district), pause panel, error banner.
- **Tests:** 8 `EmberCore` + 5 `EmberWorld` + 10 `EmberGame` XCTest cases; they also run on Linux with `swift test`.
- **CI `.github/workflows/ios-native.yml`:** `core` job on ubuntu-latest runs the three Swift package test suites; `simulator` job on macos-26 runs `xcodegen generate`, builds for `generic/platform=iOS Simulator`, then boots an iPhone simulator, installs and launches the app, takes a screenshot and uploads `ios-native-build-log`.
- `docs/NATIVE_IOS.md`, `docs/images/native-title-screen.png`, README updates.

### Verified

- Run [52674200176](https://github.com/1446525/emberline/actions/runs/52674200176) (commit `9c088d5`): both jobs passed.
  - `core` (ubuntu-26.04, Swift 6.4.3): `EmberCore` 8/8, `EmberWorld` 5/5, `EmberGame` 10/10 tests passed (same result in run [52672093799](https://github.com/1446525/emberline/actions/runs/52672093799) on `e9de7e7`).
  - `simulator` (macos-26, XcodeGen 2.49.1, Xcode 26.6, iPhoneSimulator 26.5 SDK): `xcodegen generate` OK, `xcodebuild ... build` → `** BUILD SUCCEEDED **`; smoke step booted the iPhone 17 simulator (1 min 33 s), installed and launched the app (`com.portcaligo.emberline.native: 14452`), the process was still running 20 s later, and the artifact `ios-native-build-log` (4,105,630 bytes) contains the build log and `smoke-title.png`.
  - The screenshot shows the SwiftUI title screen (“EMBERLINE — PORT CALIGO · NATIVE”, START button) over the Metal-rendered city: stucco facade with windows, sidewalk slabs, asphalt street, distant blocks, sky gradient.
- Earlier compile fixes found and fixed by CI: `Double` → `Float` in `CityGenerator`, `EmberCore.normalize/cross` qualified in `Renderer.swift` (clash with `simd`), camera no longer pulls in 0.3 m in the open, and two test expectations (`FixedStepper`, slide direction) corrected.

### Not yet

- Milestone 1 is an on-foot slice only: no vehicles, traffic, pedestrians, police, missions, interiors, audio, saves, combat, swimming, day/night, weather, bloom or water. Countryside and desert terrain are absent; park blocks, tanks, street props, signs, gantries, doors and lane markings are not generated yet.
- The Simulator smoke run verified the title screen and process liveness only. Touch input, the START → gameplay → pause flow, player movement in the Simulator, an arm64 device build and frame rate were **not** exercised.

## 2026-12-30 — graphics pass (v0.2.0)

### Added

- **Bundled PBR texture set (17 PNG files, 7.4 MB, in `public/textures/`).** `scripts/gen-textures.mjs` (pure Node: PNG encoder + seamless noise; no browser and no third-party art) generates 1024² asphalt (albedo, normal, roughness), sidewalk (albedo, normal) and ground-detail (albedo, normal) maps, plus 512² concrete, brick, clay roof tile, standing-seam roof metal and wood plank albedo + normal maps. `npm run build` copies them to `dist/textures/`; `npm run build:ios` stages them into the iOS bundle (`web/textures/`), so every build ships its textures. `src/world/textureAssets.ts` preloads them before materials are built; a missing file falls back to the old procedural canvas texture.
- **New facade generator (`src/world/facadeTex.ts`).** 1024² facades (up from 512²): per-brick and per-block relief, bevelled frames, sills with cast shadows, mullions, blinds, curtains, silhouettes, wall AC units, rain streaks, floor string courses and stronger ground grime. Each facade gets a tangent-space normal map (from a height pass) and keeps its emissive window map for night lighting.
- **Post-processing (`src/game/game.ts`).** `EffectComposer` (4× multisampled half-float HDR target) → `UnrealBloomPass` (strength 0.4, radius 0.7, threshold 0.86) → `OutputPass` (ACES + sRGB), active on the High and Ultra presets; Low and Medium render directly as before. Resized with the canvas and on quality changes.
- **Material and lighting upgrades (`src/world/materials.ts`, `src/world/environment.ts`).** Normal maps and roughness map on asphalt, sidewalk, ground, concrete and rock; normal maps on roofs, wood and all facades; clear-coat `MeshPhysicalMaterial` car paint; brighter glass/rim/chrome; slightly brighter night ambient and IBL.
- `npm run gen:textures`; boot timing log (`[EMBERLINE] boot: textures … ms, game … ms`).

### Verified

- `npm run typecheck` clean; `npm test` 11/11; `npm run build` OK (`dist/app.js` 916,323 bytes, SHA-256 `10114680d0f419134a76bfa2c27e257dc29404292e98b6a94b5b3afd6c753209`, plus 17 texture PNGs in `dist/textures/`). In-page boot: textures 96 ms, game 810 ms (software Chromium VM).
- `qa-play.mjs` 19/19, `qa-touch.mjs` 6/6, `qa-deep.mjs` 22/22 (run 7), 0 runtime errors — the same results as before the graphics pass.
- Visual review of captured frames (title, day, night, rain, driving, deep-QA shots): textured facades with visible brick/block relief and window detail, textured pavement and asphalt with wet reflections, street shadows, glowing night windows and headlights.

### Shipped

- `ios.yml` run 52660008756 (commit `ccc7789`): unsigned arm64 IPA 8,392,623 bytes, SHA-256 `a09117275c18a181749582bfbd984669db692191193ba785c3de108d8e3cd722`. Unzipped it has 31 files (9,216,442 bytes): the Swift shell, icons, `Info.plist`, `PkgInfo`, `web/{index.html,app.js,app.css,version.json}` and `web/textures/` with all 17 PNGs. The bundled `web/app.js` (916,323 bytes, SHA-256 `10114680…`) is identical to the QA-tested `dist/app.js`, and all 17 bundled PNGs are byte-identical to `public/textures/`. Published as release [v0.2.0](https://github.com/1446525/emberline/releases/tag/v0.2.0); the asset was downloaded again and its SHA-256 matched.
- The IPA is unsigned and cannot be installed on an iPhone until it is re-signed (`docs/SIGNING.md`); it was not run on a device or in the Simulator.

### Notes

- EMBERLINE is still a stylized low-poly WebGL game. The graphics pass narrows the gap but does not reach GTA V: GTA V uses hand-made art, native code and a large art budget. Real iPhone frame rate with bloom on High/Ultra is still unmeasured.

## 2026-12-29 — verification pass (after 1.0.0)

### Added

- **Deep QA driver (`scripts/qa-deep.mjs`)** — 22 steps against the production bundle: all six story missions and three side activities completed, 10 Ember Caches, melee and pistol kills, armor/medkits/wasted → hospital, 4-star police depth (helicopter, roadblock, foot officers, busted → precinct), all 14 vehicle specs, motorcycle/truck/boat driving, armory + diner + repair + bed save, random event payout, and a settings save → page reload → Continue round-trip. Final result: 22/22, 0 runtime errors.
- **iOS Simulator smoke pipeline** — `.github/workflows/ios-sim.yml`, `ios/simulator-smoke.py`, and an `-EmberlineSmokeTest 1` launch hook in `GameViewController.swift` (plus `[EMBERLINE] didFinish:` logging). The workflow builds for `iphonesimulator` on `macos-26`, boots an iPhone simulator, installs and launches the app, and uploads `Emberline-simulator-smoke` (six screenshots, app log, summary, build log); it fails unless the process stays alive and the game logs `"ember":true` and `"ready":true`. Simulator launch smoke test: **not verified** — the boot step hung on GitHub-hosted runners in runs 52613904646, 52621453479 and 52633262617 (all cancelled); no passing Simulator launch yet.
- `docs/QA_REPORT.md`, `docs/CHECKLIST.md`, `README.md` and `docs/BUILD_IOS.md` updated with the deep QA results, the Simulator pipeline and a shorter list of remaining gaps.

### Fixed

- **Random street events rarely spawned.** `pickCitySidewalkSpot` returned candidates up to 7 blocks away (~90 % farther than the 92 m event radius) and `startRandomEvent` then rejected them, so most event timers expired without an event. The picker now takes `maxDist` and skips far candidates, and `startRandomEvent` retries up to 5 times within 38–92 m (`src/game/game.ts`).

### Verified

- `npm run typecheck` clean, `npm test` 11/11, `npm run build` OK (`dist/app.js` 884,870 bytes).
- `qa-play.mjs` 19/19, `qa-touch.mjs` 6/6, `qa-deep.mjs` 22/22, 0 runtime errors.
- `ios.yml` run [52613944267](https://github.com/1446525/emberline/actions/runs/52613944267) (commit `5b0d81d`): unsigned arm64 IPA 656,293 bytes, SHA-256 `72f9ea4d6540a449a64ed5a1d127ef178c0c208b3b7023d66dac2a616b755317`; bundled `web/app.js` identical to the QA-tested `dist/app.js`.
- `ios-sim.yml` run [52613904646](https://github.com/1446525/emberline/actions/runs/52613904646) (commit `45364eb`): Simulator build succeeded; the launch smoke step hung in the Simulator boot phase (runs 52613904646, 52621453479, 52633262617, cancelled), so a Simulator launch is **not verified**.

## 1.0.0 — 2026-12-29

First complete build of EMBERLINE.

### Added

- **World:** 8 km × 8 km seamless map (Port Caligo city, countryside around Pinehaven and Lake Sable, Rustwater desert), 400 m streamed chunks with high/low LOD, road graph, Sable Bridge, tunnel, harbor, piers, procedural PBR material and texture library, day/night cycle, weather (clear, overcast, rain, fog, sandstorm), lightning, water, clouds, shadows and particle effects.
- **Gameplay:** third-person Rhea Calloway with walk/sprint/jump/swim, stamina, health/armor, melee, pistol/SMG/shotgun, medkits; 14 vehicle types with arcade physics, damage, fire, wrecks, sirens and headlights; enter/exit/carjack; lane-following traffic AI and parked cars; civilian/cop/thug pedestrians and procedural rig animations; 0–5 star police system with dispatch, pursuit units, foot officers, roadblocks, helicopter, search decay, busted/wasted flows; random street events; 10 Ember Caches.
- **Story and activities:** six-chapter campaign (Homecoming, Hot Cargo, The Ledger, Undertow, Rustwater Run, Emberline) plus Ember Circuit, Diner Courier and Docklands Bounty; six enterable interiors (apartment, armory, Harborlight Diner, Rustwater Diner, Calloway Auto, 3rd Precinct) with NPC dialogue, shops, vehicle repair and a save bed.
- **UI:** HUD for foot/driving/boat modes, minimap and interior plans, world map with region art and mission list, touch joystick, drag-look, action buttons, driving pedals, pause/map/settings/controls panels, dialogue, toasts, subtitles, banners, wasted/busted overlay; configurable handedness, joystick size, sensitivity, FOV, invert-Y, opacity, haptics, volumes, FPS and auto-sprint.
- **Audio:** fully procedural WebAudio engine, sirens, ambience, rain, ocean, rotor, weapons, impacts, footsteps and mission jingles.
- **Saves:** localStorage save/load for progress and settings.
- **iOS:** Swift UIKit + WKWebView shell (`AppDelegate.swift`, `GameViewController.swift`, `Info.plist`), generated app icon, XcodeGen `project.yml`, landscape-only full-screen configuration.
- **Tooling and CI:** esbuild build, dev/preview servers, unit tests, headless QA drivers (`qa-play.mjs`, `qa-touch.mjs`), icon generator, GitHub Actions workflows `ci.yml` and `ios.yml` (unsigned IPA on macOS; conditional signed IPA + release on tags).
- **Docs:** README, architecture, iOS build guide, signing guide, QA report, requirements checklist.

### Fixed during QA

- Missing interior materials (`stucco_coral`, `adobe`, `deco_stone`) crashed startup.
- `ui.ts` invalid comma-separated field declaration and private `Input.enabled` accesses.
- Mission toast arity mismatch, police module type errors, `AiRoute` export, `Unit.officersSpawned` fields, collision raycast result handling.
- `F` did not enter a vehicle on foot; once added, it immediately re-entered the car on the exit frame.
- Vehicle touch EXIT button missed its `data-touch` binding.
- Entering an interior spawned the player at the front wall (camera clipped through the back of the character, skybox visible through the doorway); fixed spawn depth/facing, added wall above the door, vestibule backdrop, fill/point light boost and lighter floor.
- Washed-out terrain colours (vertex colours are now converted from sRGB to linear).
- Ambient pedestrian spawner could not find sidewalks near the spawn point; added a wider search and open-spot fallback plus periodic spawning.
- HUD utility buttons overlapped the minimap; camera collapsed into the player near walls; duplicate mission-start toasts; radio feed emoji rendered as tofu on Linux.
