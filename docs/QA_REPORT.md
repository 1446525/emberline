# QA report

Date: 2026-12-29. Environment: Linux container, Node.js 24, headless Chromium (Playwright 1.66) with **software WebGL** (ANGLE + SwiftShader). No physical iPhone and no Mac were available locally; iOS builds and the iOS Simulator smoke test ran on GitHub Actions `macos-26` runners (macOS 26.7.x, Xcode 26.6).

## Result summary

| Area | Tool / workflow | Result |
| --- | --- | --- |
| TypeScript typecheck | `npx tsc --noEmit` | pass (0 errors) |
| Unit tests | `npm test` | **11 / 11 pass** |
| Production build | `npm run build` | pass — `dist/app.js` 916,323 bytes (SHA-256 `10114680…`), `dist/app.css` 25,606 bytes, 17 texture PNGs in `dist/textures/` (7.4 MB) — 2026-12-30 graphics pass build |
| Gameplay QA (desktop, 1280×720) | `scripts/qa-play.mjs` | **19 / 19 steps**, 0 runtime errors (2026-12-30 graphics pass build; 19/19 on the earlier build too) |
| Touch-layer QA (844×390 iPhone landscape) | `scripts/qa-touch.mjs` | **6 / 6 steps**, 0 runtime errors (2026-12-30 graphics pass build) |
| Deep gameplay QA | `scripts/qa-deep.mjs` | **22 / 22 steps**, 0 runtime errors (2026-12-30, run 7, graphics pass build; the earlier build passed 22/22 in run 6) |
| Unsigned iOS device build (IPA) | `ios.yml` run [52660008756](https://github.com/1446525/emberline/actions/runs/52660008756), commit `ccc7789` (graphics pass) | **pass** — IPA 8,392,623 bytes with 17 bundled PNG textures in `web/textures/`, SHA-256 `a09117275c18a181749582bfbd984669db692191193ba785c3de108d8e3cd722`; published as release [v0.2.0](https://github.com/1446525/emberline/releases/tag/v0.2.0) (earlier build: run [52613944267](https://github.com/1446525/emberline/actions/runs/52613944267), commit `5b0d81d`, IPA 656,293 bytes, SHA-256 `72f9ea4d…`) |
| iOS Simulator build | `ios-sim.yml` run [52613904646](https://github.com/1446525/emberline/actions/runs/52613904646), commit `45364eb` | **pass** — `xcodebuild -sdk iphonesimulator` succeeded |
| iOS Simulator launch smoke test | `ios/simulator-smoke.py` (runs 52613904646, 52621453479, 52633262617) | **not verified** — every attempt hung in the Simulator boot step on GitHub-hosted runners and was cancelled; the app was not observed running in the Simulator (see below) |
| Signed IPA | `ios.yml` → `signed-ipa` job | **not available** — no Apple signing credentials; every step of the job is skipped |

## Graphics pass (2026-12-30)

Changes (see `CHANGELOG.md` for details):

- **Bundled PBR texture set** — `scripts/gen-textures.mjs` (pure Node, original procedural art) generates 17 seamless PNG files into `public/textures/` (7.4 MB): 1024² asphalt (albedo, normal, roughness), sidewalk (albedo, normal) and ground detail (albedo, normal); 512² concrete, brick, clay roof tile, standing-seam roof metal and wood planks (albedo + normal each). The build copies them to `dist/textures/` and the iOS build stages them into `web/textures/`, so the IPA carries the textures. `src/world/textureAssets.ts` preloads them before materials are built; missing files fall back to procedural canvas textures.
- **Facades** (`src/world/facadeTex.ts`) — 1024² (was 512²), more detailed walls, frames, sills, blinds, curtains, AC units, rain streaks and grime; every facade has a tangent-space normal map and keeps its emissive night-window map.
- **Post-processing** (`src/game/game.ts`) — multisampled half-float HDR target → `UnrealBloomPass` (strength 0.4, radius 0.7, threshold 0.86) → `OutputPass` (ACES + sRGB) on the High and Ultra presets; Low and Medium render directly. Bloom was visible in night/rain frames (glowing lit windows and headlights).
- **Materials / lighting** — normal maps and roughness map wired into asphalt, sidewalk, ground, concrete and rock; normal maps on roofs, wood and facades; clear-coat `MeshPhysicalMaterial` car paint; brighter glass, rims, chrome; higher night ambient and IBL.

Verification on this build:

- `npm run typecheck` clean; `npm test` 11/11; `npm run build` OK (`dist/app.js` 916,323 bytes, SHA-256 `10114680d0f419134a76bfa2c27e257dc29404292e98b6a94b5b3afd6c753209`, plus 17 PNGs).
- `qa-play.mjs` 19/19, `qa-touch.mjs` 6/6, `qa-deep.mjs` 22/22 (run 7, log `docs/screenshots/deep/qa-deep-run7.log`, report `docs/screenshots/deep/report.json`, shots `d01`–`d04`), 0 runtime errors.
- Boot timing logged inside the page under software Chromium: bundled textures 96 ms, game construction 810 ms (the rest of the ~20 s page start in this sandbox is SwiftShader/Chromium startup, not game code).
- `ios.yml` run [52660008756](https://github.com/1446525/emberline/actions/runs/52660008756) (commit `ccc7789`): unsigned arm64 IPA 8,392,623 bytes, SHA-256 `a0911727…`; the unzipped bundle has 31 files (9,216,442 bytes), including `web/textures/` (17 PNGs, byte-identical to `public/textures/`) and `web/app.js` identical to the QA-tested `dist/app.js`. The IPA and its `.sha256` are attached to release [v0.2.0](https://github.com/1446525/emberline/releases/tag/v0.2.0); the release asset was downloaded again and its SHA-256 matched.
- Visual review of the fresh captures (`.tmp/qa-play/*.png`, `.tmp/shots/*.png`, `docs/screenshots/deep/d0*.png`): brick/stone/clapboard facades with visible relief and window detail, textured pavement and asphalt with wet sun reflections in rain, peds/cars casting shadows, glowing lit windows and car headlights at night, clear daytime and golden-hour lighting, dust/rain weather and fog.
- **Not verified:** frame rate on a real iPhone with bloom enabled (High/Ultra) is unmeasured; the iOS Simulator/device runtime is still unverified (see below). The look is still stylized low-poly and far from GTA V: GTA V is a AAA game with hand-made art, native code and a large art budget. This pass adds generated textures, normal maps and bloom on top of the same low-poly geometry; it does not reach GTA V quality.

## 1. Static checks, unit tests and iOS builds

Unit tests (`test/core.test.ts`): world size 14 km × 14 km, region classification, harbor water/block rules, Lake Sable + Sable Bridge deck, piers and tunnel height, connected road graph across all regions, bridge lane geometry, special sites sitting on lots, city district coverage including the three new quarters, game data sanity, mission data (9 missions, linear story chain, Vanta yard coordinates, weapons), and a Node-side mission lifecycle test (gating, courier delivery + $280 reward, homecoming timeout failure).

Info.plist validation (`plistlib.load`), app icon generation (`python3 scripts/make-icon.py`, 1024×1024 RGB PNG, no alpha) and iOS staging (`npm run build:ios`) pass.

### Unsigned iOS build

`.github/workflows/ios.yml` → `unsigned-ipa` job ([run 52613944267](https://github.com/1446525/emberline/actions/runs/52613944267), commit `5b0d81d`, 2026-12-29 21:06–21:08 UTC; the same job also succeeded earlier in [run 52585306116](https://github.com/1446525/emberline/actions/runs/52585306116) on commit `5ebd8a5`):

- Steps: `npm ci`, `typecheck` + `npm test`, `npm run build:ios`, `xcodegen generate`, `xcodebuild -sdk iphoneos` (arm64, unsigned), package IPA, upload artifact — all succeeded.
- Artifact `Emberline-unsigned-ipa` (id 18183853710, 663,280 bytes ZIP) contains `Emberline-unsigned.ipa` (656,293 bytes, SHA-256 `72f9ea4d6540a449a64ed5a1d127ef178c0c208b3b7023d66dac2a616b755317`), its `.sha256` and `build-unsigned.log`.
- Inspection of the downloaded IPA: `Payload/Emberline.app/Emberline` is a Mach-O 64-bit arm64 executable; the bundle contains `Info.plist`, `Assets.car`, `AppIcon60x60@2x.png`, `AppIcon76x76@2x~ipad.png`, `PkgInfo` and `web/{index.html,app.js,app.css,version.json}`. The bundled `web/app.js` has SHA-256 `ef49f4d90c356fcd00e7ef7dacceb53156833b19e36928b93c90654692fc4d06`, identical to the `dist/app.js` exercised by the QA runs below.
- Local copy: `release/Emberline-unsigned.ipa`, `release/Emberline-unsigned.ipa.sha256`, `release/build-unsigned.log`.
- The `signed-ipa` job ran with all steps skipped (no secrets) and the `release` job was skipped (not a tag). **The unsigned IPA cannot be installed on an iPhone until it is re-signed.**

Graphics-pass build (2026-12-30): `ios.yml` run [52660008756](https://github.com/1446525/emberline/actions/runs/52660008756) on commit `ccc7789` succeeded. Artifact `Emberline-unsigned-ipa` (id 18201629935, 8,400,145 bytes ZIP) contains `Emberline-unsigned.ipa` (8,392,623 bytes, SHA-256 `a09117275c18a181749582bfbd984669db692191193ba785c3de108d8e3cd722`, 31 files, 9,216,442 bytes unzipped): the Swift shell (Mach-O arm64), icons, `Info.plist`, `PkgInfo`, `web/{index.html,app.js,app.css,version.json}` and `web/textures/` with the 17 texture PNGs. `web/app.js` SHA-256 `10114680d0f419134a76bfa2c27e257dc29404292e98b6a94b5b3afd6c753209` equals the QA-tested `dist/app.js`, and every bundled PNG is byte-identical to `public/textures/`. The IPA and its checksum are attached to release [v0.2.0](https://github.com/1446525/emberline/releases/tag/v0.2.0) (asset downloaded again: SHA-256 matched). A first run on the same commit (52657784243) was cancelled by GitHub after 15 minutes in the queue, and another queued attempt hit the same runner shortage before 52660008756 got a runner.

### iOS Simulator smoke test

`ios-sim.yml` (run [52613904646](https://github.com/1446525/emberline/actions/runs/52613904646), commit `45364eb`, `macos-26` runner) builds the app for `iphonesimulator` with `-EmberlineSmokeTest 1` support in `GameViewController.swift`, then runs `ios/simulator-smoke.py`. The script boots the newest available iPhone simulator, installs `Emberline.app`, launches `com.portcaligo.emberline` with `-EmberlineSmokeTest 1`, takes six screenshots over ~92 s, checks the process with `launchctl list`, collects the app log, and exits non-zero unless the process is alive and the game logs `"ember":true` (web bundle booted) and `"ready":true` (world loaded, new game started through `window.__EMBER__`). Build step: **success** (`xcodebuild -sdk iphonesimulator`, also succeeded in runs 52621453479 and 52633262617). Smoke result: **not verified.** Three attempts to run the smoke step on GitHub-hosted `macos-26` runners never finished: run 52613904646 (push, commit `45364eb`, first script) stayed in the boot step for about 45 minutes; run 52621453479 (workflow dispatch, script v2 with process-group timeouts) stayed for about 45 minutes; run 52633262617 (workflow dispatch, script v3: fresh device via `simctl create`, headless, short timeouts, `timeout-minutes: 14` on the step) was still in the boot step about 18 minutes after the step started (past its 14-minute limit) and was force-cancelled. A fourth run (52630724922) was cancelled by GitHub while still queued. Force-cancelled runs produced no step log or artifact, so the exact stalled command is unknown; CoreSimulator never reached a usable state on these runners. The scripts are covered by local stub tests (fresh-device pass path, fallback pass path, boot failure, log redaction failure, and a stuck-child timeout that is killed at its limit). To get real evidence, run `python3 simulator-smoke.py` from `ios/` on a Mac after the simulator build, or dispatch **Actions → iOS Simulator Smoke** on a runner where CoreSimulator boots normally.

## 2. Gameplay QA in desktop headless Chromium (`scripts/qa-play.mjs`)

Viewport 1280×720. Because SwiftShader renders this scene at about 1 fps, the script turns continuous rendering off, steps the real simulation deterministically with `__EMBER__.advance()` (the same `update()` used by the live loop), and draws single frames for screenshots with `renderOnce()`. Keyboard checks use real `page.keyboard` events while the rAF loop is running. Result: **19 / 19 steps passed, 0 game errors, 0 page errors**.

| # | Step | Observed result |
| --- | --- | --- |
| 1 | Title screen + start | Title DOM built, `#title-start` clicked, `ready()` true |
| 2 | Ambient peds | 11 civilians present after 1 s of simulation |
| 3 | Walk forward (keyboard `W`, 1.1 s real time) | moved 3.5–3.7 m from spawn |
| 4 | Sprint + jump (`Shift` + `W` + `Space`) | stamina dropped to ≈0.90, y rose to ≈0.85 m mid-jump |
| 5 | Enter vehicle (spawned sedan + `F`) | mode `driving`, vehicle id assigned |
| 6 | Drive forward (`W` 2.2 s sim) | 61 km/h, car moved ≈40 m, health 100 |
| 7 | Exit vehicle (`F`) | mode `foot` |
| 8 | Enter safehouse via interact | prompt `door:safehouse`, `insideInterior = safehouse`, y = 700 |
| 9 | Interiors tour + NPC dialogue | entered and exited armory, Harborlight Diner, Rustwater Diner, Calloway Auto and 3rd Precinct; talking to Jonah opened the dialogue panel with a mission option |
| 10 | Start story mission `homecoming` | active, objective “Drive to Pier 4…”, marker (−2760, 3470), 175 s timer |
| 11 | Side mission `courier` completed on delivery | completed set includes `courier`, cash increased by exactly $280, active mission cleared |
| 12 | Wanted level 3 → police dispatch | 3 stars, 2 chase units spawned, nearest unit closed to 22.7 m of the player; radio feed messages shown |
| 13 | Night + rain | time 22.5, weather `rain` |
| 14 | Map panel | opens, world map + mission list drawn, closes |
| 15 | Pause + settings panels | open and close |
| 16 | Region teleports (city / countryside / desert / coast) | region labels city/countryside/desert, chunks loaded 25/25/20, screenshots captured |
| 17 | Save | `save()` wrote to localStorage without error |
| 18 | Runtime errors | `__EMBER__.errors()` empty, no page errors |

## 3. Deep gameplay QA (`scripts/qa-deep.mjs`)

Same headless setup (1280×720, software WebGL, rendering off while `advance()` steps the real `update()`). The driver plays all nine missions to completion and then exercises combat, damage, shops, collectibles, vehicle types, police depth, random events and save/settings persistence against the production bundle. Mission and vehicle positioning uses debug teleports and direct vehicle placement so the test is deterministic; dialog buttons, commerce, weapons, police AI, interiors and save/reload go through the real game code paths. Result of the final run (2026-12-29, 22 steps): **22 / 22 passed, 0 runtime errors**. Log and report: `docs/screenshots/deep/qa-deep-run6.log`, `docs/screenshots/deep/report.json` (git-ignored, kept in the chat workspace).

| # | Step | Observed result |
| --- | --- | --- |
| 1 | Mission `homecoming` | reached Pier 4 marker (−2760, 3470) and completed, +$300 |
| 2 | Mission `hotcargo` | stole the van (heat rose to 2 stars), delivered to Calloway Auto, +$500 |
| 3 | Mission `ledger` | 4 Vanta thugs defeated, ledger collected, returned to Bex, +$650 |
| 4 | Mission `undertow` | swam 3.1 m, boarded the skiff, drove the boat 13.7 m at 43 km/h to the barge, then to the pier, +$800 |
| 5 | Mission `rustwater` | picked up the crate and delivered it to the Old Refinery, +$950 |
| 6 | Mission `emberline` | Vane (240 HP) and 6 crew spawned and were defeated, returned to the precinct, +$1500 |
| 7 | Mission `bounty` | 3 Docklands thugs defeated, collected the reward at the precinct, +$350 |
| 8 | Mission `embercircuit` | 8 checkpoints passed by car, best race time recorded (2.8 s in the scripted run), +$420 |
| 9 | Mission `courier` | timer expiry failed the run, retry delivered the package, +$280 |
| 10 | Mission chain | 6 story chapters + bounty + courier in `completed`, `embercircuit` best time set — all 9 mission definitions exercised |
| 11 | Collectibles | all 10 Ember Caches picked up (+$150 each, +$1500 total) |
| 12 | Combat | melee: first punch 100 → 40 HP, ped dead after 3 swings; P-9 pistol: 4 shots, 3 hits, target 70 → 44 → 18 → −28.8 HP, magazine 12 → 9 |
| 13 | Health, armor, medkit, wasted | armor absorbed part of a hit (health 92, armor 38); medkit healed to 95; WASTED card shown; $200 hospital fee; respawn at the hospital (0 m) |
| 14 | Police depth | 4 wanted stars: helicopter active, 1 roadblock, 8 officers and 4 units observed; BUSTED card shown; 10% bail ($788); released 1.4 m from the 3rd Precinct door |
| 15 | Vehicles | all 14 specs spawned; motorcycle reached 87 km/h and box truck 32 km/h in driving mode (sedan, taxi, boat and race car were driven in missions/touch QA) |
| 16 | Armory | SMG bought for $480 and medkit for $60 through dialog buttons; owned weapons `fists, pistol, smg` |
| 17 | Rustwater Diner | meal bought for $25, health 40 → 90 |
| 18 | Calloway Auto | nearest car repaired for $100, health 55/100 → 100/100 |
| 19 | Safehouse | bed dialog saved the game, restored health 100 / armor 25, set the clock to 07:12; save present in localStorage |
| 20 | Random event | a `stranded` event started within 62 s of simulation; helping the driver through interact paid +$60 (a `mugging` event, thug kill = +$120 reward + $40 loot, was exercised in an earlier run of the same driver) |
| 21 | Save / settings round-trip | toggled the FPS setting, saved, reloaded the page, pressed Continue: cash, 10 caches, 8 completed missions, owned weapons and the setting were restored with the player at the saved position |
| 22 | Runtime errors | `__EMBER__.errors()` empty, no page errors |

Bugs found by this QA pass and fixed in the game code:

- **Random events were almost unreachable.** `pickCitySidewalkSpot` picked candidates up to 7 blocks away (~90 % beyond the 92 m event radius) and `startRandomEvent` then rejected any result with `d > 92`, so most event timers expired without spawning anything. Fixed in `src/game/game.ts`: the picker takes a `maxDist` and skips candidates outside it, and `startRandomEvent` retries the pick up to 5 times within 38–92 m. Before the fix the deep QA event step timed out; after it, events spawn in all later runs.
- The QA driver itself was corrected where it was wrong (not game bugs): the Calloway Auto check now clears other cars from the garage lot so the damaged test car is the nearest one, the mugging payout expects the thug's $40 loot on top of the $120 reward, and the event step clears leaked blocking overlays before waiting.

Bugs found by earlier QA passes and fixed (kept for the record): unknown interior materials crashing the title; class-field syntax error in `ui.ts`; private `Input.enabled` accesses; mission toast signature; police module compile errors; `F` not entering vehicles on foot; `F` re-entering the vehicle on the exit frame; touch EXIT button missing `data-touch="enter"`; interior camera spawning against the front wall and showing the skybox through the doorway; washed-out terrain vertex colours (now converted sRGB → linear); duplicated mission-start toast; missing ambient ped spawning (sidewalk picker fallback); HUD utility row overlapping the minimap; camera collapsing into the player when touching walls.

## 4. Touch-layer QA (`scripts/qa-touch.mjs`)

Context: 844×390 (iPhone landscape logical size), `hasTouch`, `isMobile`, DPR 1. Result: **6 / 6 steps passed, 0 errors**.

| Step | Observed result |
| --- | --- |
| Touch joystick drag on `#stick-zone` | player moved 3.6 m in 1.4 s sim |
| `ATTACK` button | pistol magazine 12 → 11 |
| `ENTER` button + `GAS` pedal hold | entered spawned taxi, reached 59 km/h, touch driving HUD shown |
| `EXIT` button | left vehicle, mode `foot` |
| `MAP` + `PAUSE` system buttons (real taps) | panels open |
| Runtime errors | none |

Screenshots from the QA runs (`01-title`, `02-spawn`, `04-driving`, `05-interior-*`, `05b-interior-diner-dialog`, `07-police`, `08-night-rain`, `09-map`, `11-settings`, `12-city`, `12-countryside`, `12-desert`, the touch-run `t01`–`t05`, and the deep-run `d01-police-response`, `d02-armory-purchase`, `d03-safehouse-bed`, `d04-after-continue`) are written to the QA output folder given on the command line and are **not committed** to the repository (they are kept in the chat workspace under `docs/screenshots/`).

## 5. What was NOT verified

Be aware of these gaps before treating the game as finished:

1. **No observed run on an iPhone or in the iOS Simulator.** The app was built for the device (unsigned arm64 IPA) and for the Simulator, but it was never seen running: in three CI attempts the Simulator boot/smoke step hung on GitHub-hosted runners and was cancelled (details in the Simulator section above). Runtime behaviour on iOS (safe areas, haptics, landscape lock, WKWebView `loadFileURL`/localStorage persistence, WebGL2 performance and memory) is therefore untested.
2. **No signed IPA.** No Apple credentials were available. The workflow produces an unsigned arm64 device build (`Emberline-unsigned-ipa`) that must be re-signed before it installs on an iPhone; the `signed-ipa` job and the export logic were not exercised (without secrets every step of that job is skipped).
3. **Real-device performance is unmeasured.** Software rendering in the QA sandbox runs at ≈1 fps at 720p, which is why logic is stepped without drawing. Draw calls observed: ≈430–600 calls and ≈116k triangles in the spawn district at `high` quality. Frame rate on an iPhone or on a desktop GPU has not been measured.
4. **The deep QA is scripted, not a human playthrough.** Missions are completed by teleporting the player to objective locations and placing mission vehicles directly; driving legs are steered through the game's normal input path only in the race, boat and courier checks. Traffic AI over long periods, pedestrian fleeing, carjacking, fall damage, vehicle explosions, police search-timer expiry after losing line of sight, the shotgun and SMG in combat, and buying ammo/meals at the Harborlight Diner were not asserted. There is **no drowning mechanic** in the game: swimming only drains stamina and slows movement.
5. **Visuals are stylized low-poly.** Characters and vehicles are assembled from primitives; interiors show simple blocky furniture. Lighting, weather, fog, night windows and reflections use PBR materials, but the result is arcade-stylized rather than photoreal. Screenshots use software rendering, so anti-aliasing and shadows look stepped in some captures.

## 6. How to reproduce

```bash
npm ci
npm run typecheck
npm test
npm run build
node scripts/serve-dist.mjs &              # http://127.0.0.1:3001
node scripts/qa-play.mjs  /tmp/ember/qa    http://127.0.0.1:3001/
node scripts/qa-touch.mjs /tmp/ember/touch http://127.0.0.1:3001/
node scripts/qa-deep.mjs  /tmp/ember/deep  http://127.0.0.1:3001/   # ~6 minutes, 22 steps
```

`qa-deep.mjs` needs Playwright Chromium (already a dev dependency: `npx playwright install chromium`). It prints one line per step and `DONE steps=22 failed=0`, writes `report.json` and four screenshots to the output folder, and exits non-zero on any failed step or runtime error.

iOS builds on GitHub (no Mac needed): **Actions → iOS IPA → Run workflow** (or push to `main`) runs `ios.yml` and uploads `Emberline-unsigned-ipa`; the same artifact is attached to a GitHub Release when a `v*` tag is pushed. **Actions → iOS Simulator Smoke → Run workflow** runs `ios-sim.yml`: it builds for the Simulator and runs `ios/simulator-smoke.py`, which uploads the evidence folder `Emberline-simulator-smoke` (`simulator-01..06.png`, `simulator-log.txt`, `simulator-smoke-summary.txt`, `build-simulator.log`). On a machine with Xcode you can run the same script locally from `ios/` after `xcodebuild -sdk iphonesimulator ... -derivedDataPath build-sim build`:

```bash
cd ios && python3 simulator-smoke.py
```

Local copies of the verified artifacts are in the chat workspace: `release/Emberline-unsigned.ipa` (run 52613944267) and `docs/screenshots/deep/` (deep QA log, report, screenshots). On a normal desktop with a hardware GPU, open the game in a browser (or press **Preview** in Freebuff); the title streams the city and the game runs in real time.
