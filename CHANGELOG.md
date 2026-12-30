# Changelog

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
