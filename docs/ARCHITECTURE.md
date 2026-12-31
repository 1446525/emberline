# Architecture

EMBERLINE is a pure client-side game: one TypeScript codebase compiled to `dist/app.js` (IIFE) + `dist/app.css`, embedded unchanged inside a native iOS `WKWebView`. There is no backend, no network access at runtime and no external asset files.

## High-level flow

```
main.ts
  └─ Game (src/game/game.ts)                         orchestrator, state machine: title → loading → playing
       ├─ Renderer / Scene / Camera (three r0.180)   WebGL2, ACES tone mapping, PCF shadows
       ├─ Input (input.ts)                           keyboard, mouse, touch joystick, touch buttons, drag-look
       ├─ GameUI (ui.ts)                             DOM HUD, touch controls, panels, dialogs, toasts
       ├─ World
       │    ├─ ChunkManager (world/chunks.ts)        streams 400 m chunks around the player, high/low LOD
       │    ├─ chunk builders (world/city.ts, world/wild.ts, world/roads.ts, world/geometry.ts)
       │    ├─ GameMaterials + procedural textures   PBR MeshStandardMaterial library, canvas textures, facade maps
       │    ├─ Environment (world/environment.ts)    sky, sun/moon, fog, clouds, rain, lightning, water, lamps, headlights
       │    ├─ CollisionWorld (world/collision.ts)   static AABB spatial hash: resolveCircle + raycast
       │    └─ ParticleSystem (world/particles.ts)   smoke, sparks, splashes, dust
       └─ Gameplay
            ├─ VehicleManager + VehicleEntity       vehicle physics, damage, fire, LOD, collisions
            ├─ TrafficManager                        lane-following traffic AI, signals, parked cars
            ├─ PedManager + HumanRig                 civilians, cops, thugs, NPCs, animation rigs
            ├─ PoliceSystem                          wanted heat, patrols, pursuit, roadblocks, helicopter, busting
            ├─ InteriorManager                       six enterable interiors placed on a hub at y = 700
            ├─ MissionSystem                         9 missions (6 story + 3 side), stages, timers, rewards
            ├─ AudioSystem                           procedural WebAudio (engine, siren, ambience, SFX, jingles)
            └─ mapview.ts                            minimap / world map / interior plan renderers (canvas 2D)
```

## World generation

- `config.ts` defines `WORLD` (8000 m × 8000 m, 20 chunks per axis, 400 m chunks), city grid constants, `VEHICLE_SPECS`, `WEAPON_BY_ID`, `QUALITY_PRESETS` and `DEFAULT_SETTINGS`.
- `world/layout.ts` fixes the city grid (`CITY.lines = 48`, 8.4 km city extent −7000…1448 × −1500…6948 inside a 14 km world), special sites (`SPECIAL_SITES`: safehouse, armory, Harborlight Diner, Calloway Auto, 3rd Precinct, Meridian Spire, Rustwater Diner), points of interest (`POI`), harbor basin, lake, bridge, collectible positions and story anchors.
- `world/terrain.ts` provides analytic height (`terrainHeight`), walkable floor height including piers/bridge/tunnel/interiors (`groundHeightAt(x, z, entityY)`), region classification (`regionAt`) and surface types for footsteps/audio.
- `world/roads.ts` builds a 1,299-node / 1,926-edge road graph (city streets, rural roads, dirt tracks, the Sable Bridge, tunnel), lane polylines, traffic routing (`findRoute`, `findPointRoute`, `chooseNextEdge`), lane poses and signal phases.
- `world/chunks.ts` streams chunks by ring around the player. Each chunk is built once with a high-detail and a low-detail bucket; `applyLod` hides the bucket that is not needed. Chunks outside the radius are disposed. City chunks are built by `city.ts`, rural/desert chunks by `wild.ts`; both write colliders into `CollisionWorld` when active.
- `world/materials.ts` + `world/textures.ts` generate every texture on a 2D canvas at start-up (asphalt, sidewalks, brick/concrete/glass facades with emissive night windows, fields, roofs, container paint, vehicle paint, signs, etc.) and wrap them in `MeshStandardMaterial` / `MeshBasicMaterial` instances.

## Simulation model

- The main loop (`Game.loop`) is a `requestAnimationFrame` loop with `dt` clamped to 0.05 s. `Game.update(dt, time)` runs camera, player, weapons, missions, AI, traffic, police, vehicles, collectibles, random events, streaming, environment and HUD.
- Deterministic QA stepping: `Game.debugAdvance(seconds)` calls the same `update()` in fixed 1/30 s steps without drawing; `setRenderEnabled(false)` stops continuous rendering. This exists because software WebGL in the QA container renders at about 1 fps. On a real GPU the normal loop runs directly.
- **Player:** one `PlayerState` shared by on-foot, vehicle and interior modes. On foot: camera-relative movement, static collision via `CollisionWorld.resolveCircle`, vehicle push/run-over checks, slope stepping, swimming when water depth > 1.25 m, sprint stamina, jump. In a vehicle the player pose mirrors the `VehicleEntity`.
- **Vehicles:** `VehicleEntity` implements kinematic-arcade car physics (engine force, brake, grip, steering with speed-sensitive limits, slope gravity, handbrake, airborne state) and boat physics on water. Static collisions use three circles against `CollisionWorld` plus collider raycasts; vehicle-vs-vehicle uses oriented box overlap in `VehicleManager.update`; damage, smoke, fire and delayed explosions are handled in `vehiclePhysics.ts` and hooks in `game.ts`.
- **Traffic:** `TrafficManager` keeps a pool of traffic vehicles with `AiRoute` lane paths. `driveAI` picks throttle/brake/steer from lane look-ahead, slows for cars ahead and red signals, avoids obstacles with a feeler ray, and un-sticks by reversing or teleporting near the player. Ambient traffic spawns/despawns around the player; parked cars are placed per district.
- **Pedestrians:** `PedManager` owns `Ped` records with state machines (idle/walk/flee/fight/cower/scripted) and a shared `HumanRig` (primitive body parts with procedural walk/run/aim/hurt/attack/swim/sit/lying animations). Civilians pick sidewalk targets through `pickSidewalkTarget`; cops and thugs use ranged combat with `onEnemyShoot`; peds can be hit by bullets, melee and cars.
- **Police:** `PoliceSystem` tracks heat (0–5 stars) and a search timer. Crimes call `reportCrime`; witnessing rules and escalation live in `game.ts`/`police.ts`. Patrol cars follow routes; when wanted, dispatch spawns chase units that drive with the same lane AI plus pursuit/avoidance/reverse logic, deploy foot officers, set roadblocks at 3+ stars and a helicopter at 4+. Contact with officers drains the bust timer; losing line of sight lets heat decay.
- **Interiors:** rooms are real 3D scenes at `y = 700`, one per interior, each with walls, doorway, furniture, colliders, lights, NPCs and an exit trigger. `InteriorManager.enter/leave` toggles visibility, adds/removes room colliders from `CollisionWorld`, and spawns NPCs. While inside, world streaming is paused and exterior lights are dimmed by `Environment.update(..., interior=true)`.
- **Missions:** `MissionSystem` is engine-agnostic (tested in Node). `Game` supplies a `MissionCtx` with spawn/loot/toast/sound/heat callbacks. Each mission is a state machine over `ActiveMission` (stage, objective text, marker, timer, spawned vehicles/peds). Story missions unlock linearly; side missions are always or conditionally available. Dialogue starts for NPC-tied missions use `NPC_START_IDS`; `hotcargo` and `embercircuit` are started directly in the world.
- **Audio:** `AudioSystem` synthesizes everything with WebAudio oscillators/noise buffers: engine RPM layers, siren, tire/horn/impact/explosion/shots, footsteps by surface, ambience beds, rain, ocean, rotor, mission jingles. It starts on the first user gesture (`AudioContext` unlock).

## UI layer

`GameUI` builds the HUD and overlays as DOM above the game canvas (`#ui-root`), styled in `src/styles.css` with CSS variables and `env(safe-area-inset-*)` for notched iPhones. `ui.hud` switches between `mode-foot`, `mode-driving` and `mode-boat`, showing/hiding the action cluster and driving pedals. Touch buttons write into the same `Input` object as keyboard keys, so gameplay code reads one `InputSnapshot`. Panels (`pause`, `map`, `settings`, `controls`) set `ui.blocking`, which pauses the simulation and disables the input layer.

Saves live in `localStorage` under `emberline.save.v1` (position, time, weather, cash, health, weapons, owned weapons, completed missions, caches, best race, settings are stored separately in `emberline.settings.v1`).

## iOS shell

`ios/Emberline/GameViewController.swift` creates a `WKWebView` with inline media playback enabled, persistent default data store, JavaScript on, scrolling/zoom/bounces disabled, and loads `web/index.html` with `loadFileURL(_:allowingReadAccessTo:)`. Navigation is restricted to file/about URLs. `AppDelegate.swift` creates the window and disables the idle timer. `Info.plist` permits only landscape orientations, hides the status bar, requires full screen, forces dark appearance and declares an empty launch screen with a dark background color. `ios/project.yml` describes the app target, references `Emberline/web` as a folder resource and is turned into `Emberline.xcodeproj` by `xcodegen generate`.

## Testing hooks

`window.__EMBER__` (see `src/main.ts`) exposes `state()`, `ready()`, `start()`, `teleport()`, `setTime/Weather/Quality()`, `addCash()`, `setHeat()`, `interact()`, `startMission()`, `abortMission()`, `enterVehicle()`, `spawnVehicle()`, `setHealth()`, `hurt()`, `giveWeapon()`, `openPanel()`, `save()`, `clearSave()`, `errors()`, `advance()`, `render()`, `renderOnce()`, `press()`, `release()`, `stick()`, `look()`. The QA scripts use only this API plus keyboard events and synthetic pointer events; the game itself never depends on it.
