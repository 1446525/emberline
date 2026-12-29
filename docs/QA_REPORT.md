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

1. **No run on iPhone, iOS Simulator or Xcode.** The Swift shell, `project.yml`, Info.plist behaviour on device (safe areas, haptics, landscape lock, WKWebView file loading/localStorage persistence, WebGL2 performance and memory) were not executed here. The macOS CI workflow compiles the project, but that run is the first real Xcode build.
2. **No signed IPA.** No Apple credentials were available. Only the unsigned workflow path is expected to produce an artifact; the signed job and export logic were not exercised.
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

On a normal desktop with a hardware GPU, simply open the game in a browser (or press **Preview** in Freebuff); the title streams the city and the game runs in real time.
