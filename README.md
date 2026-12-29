# EMBERLINE — Port Caligo

An original, open-world crime game for iPhone (and any WebGL2 browser). You play **Rhea Calloway**, back in the fictional harbor city of **Port Caligo** to take the harbor back from the Vanta organization.

EMBERLINE is an original IP: setting, districts, characters, story, vehicles, map and every texture, model and sound are generated procedurally in code. It does not use any GTA assets, names or code.

## Screenshots

Screenshots are not stored in this repository. The automated QA drivers (`scripts/qa-play.mjs`, `scripts/qa-touch.mjs`) capture the running build into an output folder (title screen, city street, driving, the six interiors, NPC dialogue, world map, night rain, countryside, desert, wanted level, and the 844×390 iPhone touch HUD). See [docs/QA_REPORT.md](docs/QA_REPORT.md) for the captured list and what each capture shows.

## What is in the game

**World** — 8 km × 8 km (64 km²) seamless map with three regions and no loading screens between them:
- **Port Caligo city** — a 25×25 road grid with downtown towers, Little Marisol, Foundry Row, the Harbor District, a quay, piers, a tunnel through the ridge and enterable buildings.
- **Countryside** — Pinehaven, farms, forests, Lake Sable and the Sable Bridge.
- **Desert** — Rustwater, the Old Refinery, an airstrip, mesa and canyon terrain.
- Streaming chunks with high/low LOD, procedural PBR materials and textures, day/night cycle, dynamic sun/moon, shadows, fog, water, five weather states (`clear`, `overcast`, `rain`, `fog`, `sandstorm`), lightning, and four quality presets (`low`, `medium`, `high`, `ultra`).

**On foot** — third-person camera with collision, walk/sprint/jump, swimming (harbor and lake), stamina, health and armor, melee and three firearms (P-9 pistol, Vespid SMG, Harbor 12 shotgun) with aiming, spread, recoil, reload, weapon switching and medkits.

**Vehicles** — 14 vehicle types: sedan, sports, SUV, pickup, van, box truck, taxi, bus, police cruiser, police SUV, ambulance, fire truck, motorcycle and boat. Arcade-physics driving with grip, handbrake, slope, airtime, damage, smoke/fire wrecks, horns, sirens and headlights. Enter/exit with `F` or the touch button, carjack traffic, drive boats between piers.

**Living world** — traffic AI follows lanes, obeys signals and avoids cars; parked cars around districts; pedestrians walk sidewalks, flee from danger, chat; thugs; random street events (mugging, stranded driver); 10 hidden Ember Caches.

**Police** — 0–5 star wanted system: patrol units, dispatch chase cars, foot officers, roadblocks at 3+ stars, a helicopter at 4+ stars, search/decay timer, busted and wasted flows, hospital and precinct respawns.

**Progression** — an original six-chapter story (*Homecoming*, *Hot Cargo*, *The Ledger*, *Undertow*, *Rustwater Run*, *Emberline*) plus three side activities (*Ember Circuit* time trial, *Diner Courier*, *Docklands Bounty*). Six enterable interiors (apartment, Ironworks Armory, Harborlight Diner, Rustwater Diner, Calloway Auto, 3rd Precinct) with NPC dialogue, shops (weapons, ammo, medkits, meals, repair), a save bed, and localStorage save/load.

**Controls** — on iPhone (landscape): dynamic left joystick, drag-to-look on the right side, ATTACK / AIM / JUMP / RUN / ENTER / USE buttons, a MEDKIT / SWAP / RELOAD row, and driving pedals (GAS, BRAKE, H-BRAKE, HORN, EXIT). Settings cover quality, sensitivity, invert-Y, FOV, handedness (left/right), joystick size, UI opacity, haptics, music/SFX volume, FPS counter and auto-sprint. Desktop: WASD/arrows, mouse drag or double-click to lock the pointer, `Shift` sprint, `Space` jump, `E` interact, `F` vehicle, `J`/click attack, `G` alt attack, `Q` aim, `R` reload, `Tab`/wheel switch, `K` medkit, `H` horn, `M` map, `P`/`Esc` pause.

## Tech stack

- **Engine:** Three.js r0.180.0 (WebGL2), TypeScript, bundled by esbuild into one IIFE `app.js` (≈860 kB) + `app.css`.
- **iOS app:** a small Swift UIKit + `WKWebView` shell (`ios/Emberline`), project generated with XcodeGen (`ios/project.yml`), loading the bundled `web/index.html` offline with `loadFileURL`.
- **CI/CD:** GitHub Actions — `ci.yml` (typecheck, unit tests, web build on Linux) and `ios.yml` (`macos-26` runner with Xcode 26.6: builds a real arm64 device app and packages an unsigned IPA; signed IPA and GitHub Release steps run only when Apple signing secrets are configured).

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

A verified unsigned build from this workflow is included in the chat workspace at [release/Emberline-unsigned.ipa](release/Emberline-unsigned.ipa) (SHA-256 `f63bba989a763756c7c4973f560aaafe48410d680935936e65e232758c89a73f`, 653,142 bytes; artifact `Emberline-unsigned-ipa` from [run 52585306116](https://github.com/1446525/emberline/actions/runs/52585306116)).

## Tests and QA

```bash
npm run typecheck
npm test                     # 11 unit tests (world, roads, layout, data, mission lifecycle)
node scripts/qa-play.mjs      # 19-step gameplay QA in headless Chromium (needs Playwright Chromium)
node scripts/qa-touch.mjs     # 6-step touch-layer QA at 844×390 (iPhone landscape)
```

`qa-play.mjs` drives the real production bundle: title → start → keyboard movement/sprint/jump → enter car → drive → exit → six interiors + NPC dialogue → mission start → side-mission delivery with reward → 3-star police dispatch → weather/time → map/pause/settings panels → region teleports (city/countryside/desert) → save. `qa-touch.mjs` drives synthetic touch pointers on the joystick, ATTACK, ENTER, GAS pedal, EXIT, MAP and PAUSE. Both scripts exit non-zero if a step fails or the game reports a runtime error. Current results and caveats: [docs/QA_REPORT.md](docs/QA_REPORT.md).

## Repository layout

```
src/
  config.ts              game constants, vehicles, weapons, quality presets, settings
  core/rng.ts            seeded RNG, noise, math helpers
  world/                 terrain, roads, layout, collision, materials, textures, city, wild, chunks, environment, particles
  game/                  game orchestrator, UI, input, audio, vehicles, traffic, pedestrians, police, missions, interiors, map, vehicle models
  styles.css             HUD, touch controls, panels, dialogs
  main.ts                boot + window.__EMBER__ debug/QA API
ios/
  project.yml            XcodeGen spec
  Emberline/             AppDelegate.swift, GameViewController.swift, Info.plist, Assets.xcassets, web/ (staged, git-ignored)
scripts/                 build, dev/preview servers, unit test runner, QA drivers, icon generator
test/core.test.ts        Node unit tests
docs/                    architecture, build, signing, QA report, checklist
.github/workflows/       ci.yml, ios.yml
```

## Status and honest limitations

See [docs/QA_REPORT.md](docs/QA_REPORT.md) and [docs/CHECKLIST.md](docs/CHECKLIST.md) for the full verification record. The short version:

- The web build is typechecked, unit tested and exercised end to end in headless Chromium with software WebGL.
- The Swift shell was compiled by the GitHub Actions `unsigned-ipa` job on a `macos-26` runner (macOS 26.7.3, Xcode 26.6, run 52585306116 on 2026-12-29): `xcodegen generate` and `xcodebuild -sdk iphoneos` succeeded, and the job uploaded `Emberline-unsigned-ipa` (real arm64 Mach-O app + icons + web bundle inside `Payload/Emberline.app`). **The app has still never been installed or launched on an iPhone or iOS Simulator**, so runtime behaviour on a device is untested.
- No Apple signing credentials were available, so **no signed IPA exists yet**; the unsigned IPA only installs after you re-sign it (or build with your team in Xcode after adding secrets).
- Automated QA covers the paths listed above; it does **not** play all nine missions to completion, and does not verify every combat, police helicopter/roadblock, boat, random-event or collectible path. Those systems are implemented but should be treated as untested on device until played.
- Art is intentionally stylized low-poly (procedural primitives and canvas textures, blocky rigs), not photoreal; the "PBR" look comes from Three.js standard materials, procedural albedo/emissive maps and lighting, without external assets.
- The renderer is GPU-heavy for software rasterizers (≈1 fps in the QA sandbox under SwiftShader at 720p), so QA steps the simulation with `advance()` while rendering is paused for logic checks. Real-device frame rate has not been measured.
- GitHub-hosted macOS runners queued slowly in this session; several queued runs never got a runner. The successful build is run 52585306116 (workflow dispatch on commit 5ebd8a5).

## License

MIT — see [LICENSE](LICENSE).
