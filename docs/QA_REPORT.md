# QA report

Date: 2026-12-29. Environment: Linux container, Node.js 24, headless Chromium (Playwright 1.66) with **software WebGL** (ANGLE + SwiftShader). No physical iPhone, Xcode or iOS Simulator was available.

## What was run and what passed

### Static checks

| Check | Command | Result |
| --- | --- | --- |
| TypeScript typecheck | `npx tsc --noEmit` | pass (0 errors) |
| Unit tests | `npm test` (esbuild + `node --test`) | **11 / 11 pass** |
| Production build | `npm run build` | pass — `dist/app.js` ≈ 864 kB, `dist/app.css` ≈ 25 kB |
| iOS staging | `npm run build:ios` | pass — `ios/Emberline/web/{index.html,app.js,app.css,version.json,assets}` |
| Info.plist validation | `python3 plistlib.load` | pass |
| App icon generation | `python3 scripts/make-icon.py` | 1024×1024 RGB PNG (no alpha), 110 kB |
| Unsigned iOS build (GitHub Actions, `macos-26` runner, macOS 26.7.3, Xcode 26.6) | `ios.yml` → `unsigned-ipa` job, [run 52585306116](https://github.com/1446525/emberline/actions/runs/52585306116) (commit `5ebd8a5`, 2026-12-29 18:40–18:41 UTC) | **pass** — all 11 executed steps succeeded: `xcodegen generate`, `xcodebuild -sdk iphoneos` (log: `** BUILD SUCCEEDED **`), packaged `Emberline-unsigned.ipa` (653,142 bytes, SHA-256 `f63bba989a763756c7c4973f560aaafe48410d680935936e65e232758c89a73f`), uploaded artifact `Emberline-unsigned-ipa` (id 18170644995, 660,108 bytes, digest `3c3063cf…`) |
| Inspect unsigned IPA | unzip + `file` + `plistlib` | pass — `Payload/Emberline.app/Emberline` is a Mach-O 64-bit arm64 executable; Info.plist: `com.portcaligo.emberline`, `DTPlatformName=iphoneos`, `DTSDKName=iphoneos26.5`, `MinimumOSVersion=15.0`, landscape-only, `UIRequiredDeviceCapabilities=[arm64]`; contains `AppIcon60x60@2x.png`, `AppIcon76x76@2x~ipad.png`, `Assets.car`, `Info.plist`, `PkgInfo` and `web/{index.html,app.js,app.css,version.json}`. The artifact ZIP SHA-256 matches the GitHub digest, and the extracted IPA SHA-256 matches the workflow's `.sha256` file. |

Unit tests (`test/core.test.ts`): world size 8 km × 8 km, region classification, harbor water/block rules, Lake Sable + Sable Bridge deck, piers and tunnel height, connected road graph across all regions, bridge lane geometry, special sites sitting on lots, game data sanity, mission data (9 missions, linear story chain, Vanta yard coordinates, weapons), and a Node-side mission lifecycle test (gating, courier delivery + $280 reward, homecoming timeout failure).

### Gameplay QA in desktop headless Chromium (`scripts/qa-play.mjs`)

Viewport 1280×720. Because SwiftShader renders this scene at about 1 fps, the script turns continuous rendering off, steps the real simulation deterministically with `__EMBER__.advance()` (the same `update()` used by the live loop), and draws single frames for screenshots with `renderOnce()`. Keyboard checks use real `page.keyboard` events while the rAF loop is running. Result: **19 / 19 steps passed, 0 game errors, 0 page errors**.

| # | Step | Observed result |
| --- | --- | --- |
| 1 | Title screen + start | Title DOM built, `#title-start` clicked, `ready()` true |
| 2 | Ambient peds | 11 civilians present after 1 s of simulation |
| 3 | Walk forward (keyboard `W`, 1.1 s real time) | moved 3.5–3.7 m from spawn |
| 4 | Sprint + jump (`Shift` + `W` + `Space`) | stamina dropped to ≈0.90, y rose to ≈0.85 m mid-jump |
| 5 | Enter vehicle (spawned sedan + `F`) | mode `driving`, vehicle id assigned |
| 6 | Drive forward (`W` 2.2 s sim) | 61 km/h, car moved ≈40 m, health 100 |
| 7 | Exit vehicle (`F`) | mode `foot` (bug found: F re-entered the same car on the same frame; fixed) |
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

Bugs found by QA during this session and fixed: unknown materials (`stucco_coral`, `adobe`, `deco_stone`) crashing the title; class-field syntax error in `ui.ts`; private `Input.enabled` accesses; mission toast signature; police module compile errors; `F` not entering vehicles on foot; `F` re-entering the vehicle on the exit frame; touch EXIT button missing `data-touch="enter"`; interior camera spawning against the front wall and showing the skybox through the doorway; washed-out terrain vertex colours (now converted sRGB → linear); duplicated mission-start toast; missing ambient ped spawning (sidewalk picker fallback); HUD utility row overlapping the minimap; camera collapsing into the player when touching walls.

### Touch-layer QA (`scripts/qa-touch.mjs`)

Context: 844×390 (iPhone landscape logical size), `hasTouch`, `isMobile`, DPR 1. Result: **6 / 6 steps passed, 0 errors**.

| Step | Observed result |
| --- | --- |
| Touch joystick drag on `#stick-zone` | player moved 3.6 m in 1.4 s sim |
| `ATTACK` button | pistol magazine 12 → 11 |
| `ENTER` button + `GAS` pedal hold | entered spawned taxi, reached 59 km/h, touch driving HUD shown |
| `EXIT` button | left vehicle, mode `foot` |
| `MAP` + `PAUSE` system buttons (real taps) | panels open |
| Runtime errors | none |

Screenshots from these runs (`01-title`, `02-spawn`, `04-driving`, `05-interior-*`, `05b-interior-diner-dialog`, `07-police`, `08-night-rain`, `09-map`, `11-settings`, `12-city`, `12-countryside`, `12-desert`, and the touch-run `t01`–`t05`) are written to the QA output folder given on the command line (`/tmp/ember/qa` and `/tmp/ember/touch` in this run) and are not committed to the repository.

## What was NOT verified

Be aware of these gaps before treating the game as finished:

1. **No run on iPhone or iOS Simulator.** The Swift shell, `project.yml` and Info.plist were compiled and packaged by Xcode 26.6 on the GitHub `macos-26` runner (run 52585306116, see the table above), but the resulting app was never installed or launched on a device or simulator. Runtime behaviour on iOS (safe areas, haptics, landscape lock, WKWebView `loadFileURL`/localStorage persistence, WebGL2 performance and memory) is therefore untested. GitHub-hosted macOS runners also queued slowly during this session: several queued runs were cancelled before getting a runner, and only a few jobs actually executed.
2. **No signed IPA.** No Apple credentials were available. The workflow produced an unsigned arm64 device build (artifact `Emberline-unsigned-ipa`) that must be re-signed before it installs on an iPhone; the `signed-ipa` job and the export logic were not exercised (without secrets every step of that job is skipped).
3. **Real-device performance is unmeasured.** Software rendering in the QA sandbox runs at ≈1 fps at 720p, which is why logic is stepped without drawing. Draw calls observed: ≈430–600 calls and ≈116k triangles in the spawn district at `high` quality.
4. **Mission coverage is partial.** `homecoming` was started and `courier` completed; the remaining seven missions (chapter chain `hotcargo → ledger → undertow → rustwater → emberline`, `embercircuit`, `bounty`) were not played end to end by automation. Their code paths, spawn coordinates and stage logic exist and start correctly in isolation tests/unit tests, but expect to debug them during a first full playthrough (boat barge, race checkpoints, finale, Vane boss fight).
5. **Combat and damage were only partially exercised.** Firing a shot decrements ammo; hitting and killing peds, melee, shotgun/SMG, friendly fire, player damage (gunfire, falls, drowning), medkits, wasted → hospital flow, busted → precinct flow, and vehicle explosion chains were not asserted automatically.
6. **Police depth is untested.** Dispatch of chase units was verified; foot officer deployment/arrests, roadblocks at 3+ stars, helicopter at 4+ stars, search/decay timer expiry and losing the wanted level were not observed in QA.
7. **Boats, swimming, motorcycles, emergency vehicles, carjacking traffic, traffic AI over time, random events, collectibles, all six interiors' shops/purchases, save reload round-trip and settings persistence** were not individually asserted (most are implemented; only the parts listed in the tables above were observed).
8. **Visuals are stylized low-poly.** Characters and vehicles are assembled from primitives; some interiors show simple blocky furniture; traffic/ped models are basic. Lighting, weather, fog, night windows and reflections use PBR materials but the result is arcade-stylized rather than photoreal.
9. **Screenshots use software rendering.** Anti-aliasing/shadows look pixelated or stepped in some captures compared with a real GPU.

## How to reproduce

```bash
npm ci
npm run typecheck
npm test
npm run build
node scripts/serve-dist.mjs &            # http://127.0.0.1:3001
node scripts/qa-play.mjs /tmp/ember/qa  http://127.0.0.1:3001/
node scripts/qa-touch.mjs /tmp/ember/touch http://127.0.0.1:3001/
```

To rebuild the unsigned iOS IPA on GitHub (no Mac needed): open **Actions → iOS IPA → Run workflow** (or push to `main`). The job runs on `macos-26` and uploads the artifact `Emberline-unsigned-ipa` (`Emberline-unsigned.ipa`, `.sha256`, `build-unsigned.log`); the same artifact is attached to a GitHub Release when a `v*` tag is pushed. A local copy of the verified artifact from run 52585306116 is in the chat workspace under `release/`.

On a normal desktop with a hardware GPU, simply open the game in a browser (or press **Preview** in Freebuff); the title streams the city and the game runs in real time.
