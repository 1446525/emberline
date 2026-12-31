# EMBERLINE — Port Caligo

An original, open-world crime game for iPhone (and any WebGL2 browser). You play **Rhea Calloway**, back in the fictional harbor city of **Port Caligo** to take the harbor back from the Vanta organization.

EMBERLINE is an original IP: setting, districts, characters, story, vehicles, map and every texture, model and sound are original. Models, facades, signs and audio are generated in code; the PBR surface textures are generated procedurally and bundled as PNG files in `public/textures/`. It does not use any GTA assets, names or code.

**Native iOS rebuild (in progress):** `ios-native/` is a Swift + Metal + SwiftUI version of the game for iOS 17+. Milestone 2 has a fixed, hand-built Port Caligo (16 hand-authored roads, roundabout, 190 individual buildings, 201 props), 36 drivable vehicles with their own physics specs, 56 pedestrians built from 16 body models (Rhea, the player, is one of them), six weapons, an HDR Metal renderer (MSAA, GGX, bloom, clouds) and the PS5 control scheme (touch overlay + real controller) with sensitivity settings. See [docs/NATIVE_IOS.md](docs/NATIVE_IOS.md) for status, architecture and what is still missing. The WebGL game and its `ios/` WKWebView shell are unchanged and keep working.

## Screenshots

Screenshots are not stored in this repository. The automated QA drivers (`scripts/qa-play.mjs`, `scripts/qa-touch.mjs`, `scripts/qa-deep.mjs`) capture the running build into an output folder (title screen, city street, driving, the six interiors, NPC dialogue, world map, night rain, countryside, desert, wanted level, the 844×390 iPhone touch HUD, and the deep-QA shots `d01`–`d04`: police response, armory purchase, safehouse bed, game after reload + Continue). See [docs/QA_REPORT.md](docs/QA_REPORT.md) for the captured list and what each capture shows.

## What is in the game

**World** — 14 km × 14 km (196 km²) seamless map with three regions and no loading screens between them:
- **Port Caligo city** — a 48×48 road grid with downtown towers, Little Marisol, Foundry Row, the Harbor District, a quay, piers, a tunnel through the ridge and enterable buildings, plus three newer quarters: Cinder Park (stadium and entertainment), the Old Quarter and Larkfield Campus (hospital and university).
- **Countryside** — Pinehaven, farms, forests, Lake Sable and the Sable Bridge.
- **Desert** — Rustwater, the Old Refinery, an airstrip, mesa and canyon terrain.
- Streaming chunks with high/low LOD, PBR materials with bundled procedural textures (albedo + normal + roughness PNG maps in `public/textures/`), 1024² facade textures with normal maps and emissive night windows, day/night cycle, dynamic sun/moon, shadows, fog, water, five weather states (`clear`, `overcast`, `rain`, `fog`, `sandstorm`), lightning, bloom post-processing (High/Ultra) and four quality presets (`low`, `medium`, `high`, `ultra`).

**On foot** — third-person camera with collision, walk/sprint/jump, swimming (harbor and lake), stamina, health and armor, melee and three firearms (P-9 pistol, Vespid SMG, Harbor 12 shotgun) with aiming, spread, recoil, reload, weapon switching and medkits.

**Vehicles** — 14 vehicle types: sedan, muscle car, sports car, SUV, pickup, van, box truck, taxi, police cruiser, police SUV, ambulance, fire truck, motorcycle and boat. Arcade-physics driving with grip, handbrake, slope, airtime, damage, smoke/fire wrecks, horns, sirens and headlights. Enter/exit with `F` or the touch button, carjack traffic, drive boats between piers.

**Living world** — traffic AI follows lanes, obeys signals and avoids cars; parked cars around districts; pedestrians walk sidewalks, flee from danger, chat; thugs; random street events (mugging, stranded driver); 10 hidden Ember Caches.

**Police** — 0–5 star wanted system: patrol units, dispatch chase cars, foot officers, roadblocks at 3+ stars, a helicopter at 4+ stars, search/decay timer, busted and wasted flows, hospital and precinct respawns.

**Progression** — an original six-chapter story (*Homecoming*, *Hot Cargo*, *The Ledger*, *Undertow*, *Rustwater Run*, *Emberline*) plus three side activities (*Ember Circuit* time trial, *Diner Courier*, *Docklands Bounty*). Six enterable interiors (apartment, Ironworks Armory, Harborlight Diner, Rustwater Diner, Calloway Auto, 3rd Precinct) with NPC dialogue, shops (weapons, ammo, medkits, meals, repair), a save bed, and localStorage save/load.

**Controls** — on iPhone (landscape): dynamic left joystick, drag-to-look on the right side, ATTACK / AIM / JUMP / RUN / ENTER / USE buttons, a MEDKIT / SWAP / RELOAD row, and driving pedals (GAS, BRAKE, H-BRAKE, HORN, EXIT). Settings cover quality, sensitivity, invert-Y, FOV, handedness (left/right), joystick size, UI opacity, haptics, music/SFX volume, FPS counter and auto-sprint. Desktop: WASD/arrows, mouse drag or double-click to lock the pointer, `Shift` sprint, `Space` jump, `E` interact, `F` vehicle, `J`/click attack, `G` alt attack, `Q` aim, `R` reload, `Tab`/wheel switch, `K` medkit, `H` horn, `M` map, `P`/`Esc` pause.

## Tech stack

- **Engine:** Three.js r0.180.0 (WebGL2), TypeScript, bundled by esbuild into one IIFE `app.js` (≈860 kB) + `app.css`.
- **iOS app:** a small Swift UIKit + `WKWebView` shell (`ios/Emberline`), project generated with XcodeGen (`ios/project.yml`), loading the bundled `web/index.html` offline with `loadFileURL`.
- **Native iOS app (milestone 2):** Swift 5 + Metal + SwiftUI in `ios-native/` (XcodeGen `ios-native/project.yml`, bundle id `com.portcaligo.emberline.native`, iOS 17.0+, iPhone + iPad, landscape). Swift packages `EmberCore` (math, mesh builders, OBB collision, RNG, fixed stepper), `EmberWorld` (fixed city data + queries), `EmberGame` (player, 36 vehicles, 16 character bodies and pedestrians, 6 weapons, PS5 input and settings, `GameSession`) and `EmberRender` (HDR Metal renderer: city, vehicle, character and weapon meshes, facade textures, bloom).
- **CI/CD:** GitHub Actions — `ci.yml` (typecheck, unit tests, web build on Linux), `ios.yml` (`macos-26` runner with Xcode 26.6: builds a real arm64 device app and packages an unsigned IPA; signed IPA and GitHub Release steps run only when Apple signing secrets are configured), `ios-sim.yml` (`macos-26`: builds for the iOS Simulator, boots an iPhone simulator, installs and launches the app with `-EmberlineSmokeTest 1` and uploads screenshots, app log and a pass/fail summary from `ios/simulator-smoke.py`) and `ios-native.yml` (Swift core tests on Linux + native Simulator build and smoke launch on `macos-15`).

## Run it in a browser

```bash
npm ci
npm run dev          # http://localhost:5173 (dev server with rebuild)
# or
npm run build && npm run preview   # http://localhost:3001 serving dist/
```

Requires Node 20+ and a WebGL2 browser (Safari 15+, Chrome, Firefox). `?autostart=1` skips the title screen.

## Build the iOS IPA

Full steps are in [docs/BUILD_IOS.md](docs/BUILD_IOS.md) and [docs/SIGNING.md](docs/SIGNING.md). In short:

```bash
npm ci
npm run build:ios            # builds dist/ and stages ios/Emberline/web
brew install xcodegen        # on macOS
cd ios && xcodegen generate
open Emberline.xcodeproj     # select your team, run on an iPhone
```

The GitHub workflow `iOS IPA` does the same on a `macos-26` runner (macOS 26, Xcode 26.6), runs `npm run typecheck`, `npm test`, builds the app with the device SDK, and uploads `Emberline-unsigned.ipa` as an artifact (and attaches IPAs to a GitHub Release on `v*` tags). **The unsigned IPA is not installable on an iPhone until you re-sign it** with your own certificate and provisioning profile; the workflow builds and attaches a signed IPA automatically once the secrets described in `docs/SIGNING.md` exist.

A verified unsigned build from this workflow is included in the chat workspace at [release/Emberline-unsigned.ipa](release/Emberline-unsigned.ipa) (SHA-256 `72f9ea4d6540a449a64ed5a1d127ef178c0c208b3b7023d66dac2a616b755317`, 656,293 bytes; artifact `Emberline-unsigned-ipa` from [run 52613944267](https://github.com/1446525/emberline/actions/runs/52613944267) on commit `5b0d81d`). Its bundled `web/app.js` (SHA-256 `ef49f4d9…`) is byte-identical to the build exercised by the QA runs below.

## Tests and QA

```bash
npm run typecheck
npm run gen:textures         # regenerate the bundled PNG textures in public/textures/ (optional; the files are committed)
npm test                     # 12 unit tests (world, roads, layout, districts, data, mission lifecycle)
node scripts/qa-play.mjs      # 19-step gameplay QA in headless Chromium (needs Playwright Chromium)
node scripts/qa-touch.mjs     # 6-step touch-layer QA at 844×390 (iPhone landscape)
node scripts/qa-deep.mjs      # 22-step deep QA: all 9 missions, caches, combat, shops, police, vehicles, events, save (~6 min)
```

`qa-play.mjs` drives the real production bundle: title → start → keyboard movement/sprint/jump → enter car → drive → exit → six interiors + NPC dialogue → mission start → side-mission delivery with reward → 3-star police dispatch → weather/time → map/pause/settings panels → region teleports (city/countryside/desert) → save. `qa-touch.mjs` drives synthetic touch pointers on the joystick, ATTACK, ENTER, GAS pedal, EXIT, MAP and PAUSE. `qa-deep.mjs` completes all six story missions and three side activities, collects all 10 Ember Caches, and checks melee/pistol kills, armor/medkits/wasted→hospital, 4-star police depth (helicopter, roadblock, foot officers, busted→precinct), all 14 vehicle specs, motorcycle/truck/boat driving, shop and repair purchases, the safehouse bed save, random events, and a full save → reload → Continue round-trip. All scripts exit non-zero if a step fails or the game reports a runtime error. Latest results (19/19, 6/6, 22/22) and caveats: [docs/QA_REPORT.md](docs/QA_REPORT.md).

## Repository layout

```
src/
  config.ts              game constants, vehicles, weapons, quality presets, settings
  core/rng.ts            seeded RNG, noise, math helpers
  world/                 terrain, roads, layout, collision, materials, textures, city, wild, chunks, environment, particles
  game/                  game orchestrator, UI, input, audio, vehicles, traffic, pedestrians, police, missions, interiors, map, vehicle models
  styles.css             HUD, touch controls, panels, dialogs
  main.ts                boot + window.__EMBER__ debug/QA API
ios-native/
  project.yml            XcodeGen spec for the native Swift + Metal app
  Emberline/             app target: SwiftUI views, MTKView host, Metal shaders, PBR textures, assets
  Packages/              EmberCore, EmberWorld, EmberGame (Swift packages with tests), EmberRender (Metal)
ios/
  project.yml            XcodeGen spec
  Emberline/             AppDelegate.swift, GameViewController.swift, Info.plist, Assets.xcassets, web/ (staged, git-ignored)
  simulator-smoke.py     boots an iPhone simulator, installs/launches the app and records smoke-test evidence
scripts/                 build, dev/preview servers, unit test runner, QA drivers (qa-play, qa-touch, qa-deep), icon generator
test/core.test.ts        Node unit tests
docs/                    architecture, build, signing, QA report, checklist, native iOS notes
.github/workflows/       ci.yml, ios.yml, ios-sim.yml, ios-native.yml
```

## Status and honest limitations

See [docs/QA_REPORT.md](docs/QA_REPORT.md) and [docs/CHECKLIST.md](docs/CHECKLIST.md) for the full verification record. The short version:

- The web build is typechecked, unit tested (11/11) and exercised end to end in headless Chromium with software WebGL: `qa-play` 19/19, `qa-touch` 6/6, `qa-deep` 22/22 with 0 runtime errors. The deep QA completes all nine missions, all 10 collectibles, combat (melee + pistol), health/armor/medkit/wasted, 4-star police depth (helicopter, roadblock, foot officers, busted), all 14 vehicle specs, shops/repair/bed save, random events and a save → reload → Continue round-trip.
- The Swift shell was compiled by GitHub Actions `macos-26` runners (macOS 26.7.x, Xcode 26.6): `xcodegen generate`, `xcodebuild -sdk iphoneos` (unsigned arm64 device app + IPA, run 52613944267, local copy in `release/`) and `xcodebuild -sdk iphonesimulator` (runs 52613904646, 52621453479, 52633262617) all succeeded. The Simulator launch smoke test (`ios-sim.yml` + `ios/simulator-smoke.py`) is in place, but its Simulator boot step hung on GitHub-hosted runners in three runs (52613904646, 52621453479, 52633262617 — cancelled after 18–45 min; a fourth run, 52630724922, was cancelled while queued). **The app has therefore not yet been observed running in the iOS Simulator or on a physical iPhone.** To get that evidence, run `cd ios && python3 simulator-smoke.py` on a Mac after the simulator build, or dispatch **Actions → iOS Simulator Smoke**.
- **Native iOS rebuild (milestone 1, `ios-native/`):** CI run [52674200176](https://github.com/1446525/emberline/actions/runs/52674200176) (commit `9c088d5`) passed: Swift core tests 8/8 + 5/5 + 10/10 on Linux, Simulator build on Xcode 26.6, and a Simulator smoke launch on an iPhone 17 simulator (the app launched, stayed alive and the screenshot shows the title screen over the Metal-rendered city, see [docs/images/native-title-screen.png](docs/images/native-title-screen.png)). The smoke run checked the title screen only: touch controls, gameplay input and pause were not exercised in the Simulator, no device build was made, and frame rate was not measured. Details and gaps: [docs/NATIVE_IOS.md](docs/NATIVE_IOS.md).
- **Native iOS rebuild (milestone 2, `ios-native/`):** CI run [52754434409](https://github.com/1446525/emberline/actions/runs/52754434409) (commit `7030bcd`) passed: Swift core tests on Linux (8 + 9 + 25) and the Simulator job on `macos-15`, which built the app and launched it with `-autostart` on an iPhone 17 simulator. The app log shows the city and renderer starting in 1.3 s, the first frame at 2622×1206 and gameplay at 58–60 FPS with 190 buildings, 51 vehicles and 56 pedestrians in Downtown Caligo; the screenshots show the city, the player, the HUD and the PS5 touch overlay (see [docs/images/native-gameplay.png](docs/images/native-gameplay.png)). Touch input, a real controller, driving, shooting, device builds and real-device frame rate were **not** exercised. Details and gaps: [docs/NATIVE_IOS.md](docs/NATIVE_IOS.md).
- No Apple signing credentials were available, so **no signed IPA exists yet**; the unsigned IPA only installs after you re-sign it (or build with your team in Xcode after adding secrets).
- The deep QA is scripted, not a human playthrough: missions are completed with debug teleports and direct vehicle placement, so a full manual playthrough is still recommended. Traffic AI over long periods, pedestrian fleeing, carjacking, fall damage, vehicle explosions, police search-timer decay, SMG/shotgun combat, and the Sable Bridge/tunnel drive are implemented but not asserted. There is no drowning mechanic (swimming only drains stamina). Frame rate on a real iPhone has not been measured.
- Art is stylized, not photoreal and not close to GTA V: GTA V is a AAA game with hand-made assets, a native renderer and a large art budget, while EMBERLINE uses generated models and textures. The graphics pass added bundled PBR surface textures (albedo, normal and roughness PNGs in `public/textures/`, generated by `scripts/gen-textures.mjs`), 1024² facade textures with normal maps and night emissive windows, clear-coat car paint, and bloom post-processing on High/Ultra. The high-poly asset pass rebuilds the high-LOD vehicles and human characters from rounded boxes, lofted superellipse hulls, lathed rims and torus tires; buildings and distant props stay low / mid-polygon facade-mapped geometry. All art is original; no third-party or GTA assets are used.
- The renderer is GPU-heavy for software rasterizers (≈1 fps in the QA sandbox under SwiftShader at 720p), so QA steps the simulation with `advance()` while rendering is paused for logic checks.
- GitHub-hosted macOS runners queue slowly (several minutes to ~15 minutes per job) and some queued runs were cancelled before getting a runner; re-run or use **Run workflow** (`workflow_dispatch`) if a run sits in **Queued**.

## License

MIT — see [LICENSE](LICENSE).
