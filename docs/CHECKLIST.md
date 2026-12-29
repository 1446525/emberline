# Requirements checklist

Status legend: **Done** = implemented and observed in automated QA; **Implemented** = code exists and builds/typechecks but was not exercised end-to-end; **Partial** = implemented with known limits; **Not available here** = needs external credentials/hardware.

| Requirement | Status | Where / notes |
| --- | --- | --- |
| Original open-world crime game, not GTA IP | Done | EMBERLINE / Port Caligo / Rhea Calloway / Vanta; all names, story, geometry, textures and audio are original and procedural |
| 8 km × 8 km world | Done | `WORLD.size = 8000`; unit test |
| City + countryside + desert | Done | regions visited in QA (`12-city`, `12-countryside`, `12-desert` screenshots); region labels and streaming observed |
| Seamless streaming, no region loading screens, LOD | Done | `ChunkManager` streams 400 m chunks; 25 chunks loaded around the player; high/low buckets; streaming observed across teleports |
| Roads, highways, bridges, tunnels | Done (graph) / Implemented (drive-through) | 1,299-node, 1,926-edge graph; Sable Bridge and tunnel exist and are unit-tested; bridge/tunnel driving not asserted in QA |
| Enterable buildings where practical | Done | 6 interiors entered and exited in QA |
| PBR graphics | Partial | Three.js `MeshStandardMaterial` library with procedural albedo/emissive maps, env reflections, metalness/roughness; low-poly stylized models |
| Dynamic lighting, shadows, fog, water, vegetation | Done (visual) | Observed in screenshots: sun/sky, shadow under player, fog/haze, harbor/lake water, trees/grass in countryside; night lamps/windows in night shot |
| Day/night, weather, sky/clouds | Done | time set to 22.5 + rain observed; clear/country/desert in day; 5 weather states defined; weather panel/toast shown |
| Quality presets Low/Medium/High/Ultra | Implemented | `QUALITY_PRESETS`, settings panel + title Graphics toggle; High and Low/Medium switching not measured on device |
| Third-person player: walk/sprint/jump | Done | keyboard QA: 3.6 m walk, sprint stamina drain, jump apex observed |
| Climb / swim / interact / combat | Implemented / Partial | Interact Done (doors, NPCs); swimming, melee and gunfights implemented; bullet hit and melee not asserted; no dedicated climb action (step-up handled by height checks) |
| Health / stamina | Done (stamina) / Implemented (health) | stamina observed in sprint test; damage/wasted flow implemented, not automated |
| Vehicles: cars, trucks, motorcycles, police, ambulance, fire, boats | Done (types) / Partial (driving) | 14 specs in `VEHICLE_SPECS`; sedan/taxi driving observed; other types spawned in traffic/parked lots; boat/moto/bike/emergency driving not asserted |
| Vehicle physics, damage, enter/exit | Done / Partial | driving, speed, entering and leaving observed; collision/damage/wreck code implemented, not asserted |
| Traffic AI | Partial | lane following, signals, avoidance code; parked vehicles (36) and traffic spawning observed; long-run AI behaviour not asserted |
| Pedestrians | Done (ambient) / Partial (behaviour) | 11 civilians spawned and walking in screenshots; flee/combat/thug AI implemented; not asserted |
| Police wanted levels, patrols, pursuits, search, escalation | Partial | 3-star dispatch observed (2 units approach, radio feed, stars HUD); foot officers, roadblocks, helicopter, search decay, busted flow implemented, not asserted |
| World simulation: shops, interactions, random events, ambient sound, weather/time | Partial | NPC dialogue, shops UI (armory/diner/repair/bed) present; random events and audio implemented; audio not audibly verified (WebAudio started in headless context without errors) |
| Original story + side missions + collectibles + random events | Implemented / Partial QA | 9 missions, 10 collectibles, 2 random event types; homecoming started, courier completed; other missions not played through |
| iPhone UI: landscape, joystick, camera drag, action buttons, driving pedals | Done | 844×390 touch QA: joystick, ATTACK, ENTER, GAS pedal, EXIT, MAP, PAUSE; drag-look uses the same pointer path (not separately asserted); screenshots `iphone-*.png` |
| Pause / map / settings | Done | Panels opened and rendered in desktop + touch QA |
| Configurable controls (handedness, joystick size, sensitivity, opacity, FOV, volumes, haptics, invert-Y, auto-sprint) | Done (UI) / Partial (persistence) | Settings schema rendered (`11-settings.png`), values wired in `applySettingsRuntime`; persistence not asserted |
| Engine: Three.js r0.180.0 WebGL2 + TypeScript + esbuild IIFE inside Swift WKWebView | Done (web) / Implemented (Swift) | three 0.180, esbuild IIFE 864 kB; Swift shell + XcodeGen project written, compiled for first time by CI |
| XcodeGen project | Implemented | `ios/project.yml`, verified to parse as YAML? (not run through XcodeGen here — first run in CI) |
| GitHub Actions macOS runner building IPA | Implemented (unsigned) / Not available here (signed) | `.github/workflows/ios.yml`; unsigned job runs on every main push/tag; signed job gated on Apple secrets; no signed IPA exists yet |
| GitHub repo with CI | Done | Public repo `1446525/emberline`, workflows `ci.yml` + `ios.yml` |
| Build docs | Done | `README.md`, `docs/BUILD_IOS.md`, `docs/SIGNING.md` |
| Honest feature report | Done | `docs/QA_REPORT.md` (this file and the QA report list what was and was not verified) |
| Signed IPA | Not available here | No Apple signing credentials in this environment; requires repository secrets documented in `docs/SIGNING.md` |
