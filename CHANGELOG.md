# Changelog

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
