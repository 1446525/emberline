# Native iOS rebuild — Swift + Metal + SwiftUI

`ios-native/` is a native iOS version of EMBERLINE: instead of the WebGL build inside a `WKWebView` (`ios/`, `src/`), the game logic and renderer are written in Swift and Metal, with SwiftUI for the title screen, HUD and pause panel. The existing web game and its `WKWebView` shell stay untouched and keep working.

This is **milestone 2**: a fixed, hand-built Port Caligo with a realistic road layout (ring road, roundabout, avenues, side streets), 190 individual buildings, 36 drivable vehicles with their own physics specs, 56 pedestrians using 16 different body models (Rhea, the player, is one of them), six weapons, an HDR Metal renderer (MSAA, GGX, ray-traced reflections, bloom, clouds) and the PS5 (DualSense) control scheme with sensitivity settings. It is not yet the full game (see [Not in milestone 2](#not-in-milestone-2)).

![Native gameplay in the iOS Simulator](images/native-gameplay.png)

*Gameplay in the iOS Simulator (iPhone 17, 3× 2622×1206): Rhea on foot in Downtown Caligo with the HUD and the PS5 touch overlay. The app was launched with `-autostart` by CI run [52754434409](https://github.com/1446525/emberline/actions/runs/52754434409) (`smoke-title.png`, rotated to landscape).*

![Milestone 1 title screen in the iOS Simulator](images/native-title-screen.png)

*Milestone 1 title screen (run [52674200176](https://github.com/1446525/emberline/actions/runs/52674200176)).*

## Layout

```
ios-native/
  project.yml                 XcodeGen spec (app target Emberline, iOS 17+, iPhone + iPad, landscape)
  Emberline/                  App target (SwiftUI + UIKit + Metal)
    EmberlineApp.swift        @main SwiftUI app
    GameView.swift            hosts GameViewController
    GameViewController.swift  MTKView (sRGB drawable, 1 sample; renderer owns the HDR MSAA targets) + overlay host
    MetalCanvasView.swift     MTKView subclass, calls GameEngine.draw
    GameEngine.swift          owns GameSession, Renderer, fixed 60 Hz stepper, input polling, HUD model, haptics
    ControllerInput.swift     GameController (DualSense / DualShock / Xbox) -> PS5 button mapping
    TouchInput.swift          InputState (touch + pad), ControlSettingsStore (UserDefaults), HudModel
    TouchControlsView.swift   PS5 touch layout: dynamic stick, look pad, △○✕□, L1/L2/R1/R2, D-pad, L3/R3
    GameOverlayView.swift     title + PS5 legend, HUD (district, FPS, speed/gear or weapon/ammo), pause, settings
    Shaders/Shaders.metal     GGX scene shader with G-buffer output, shadow pass, sky with clouds, reflection ray march, bloom bright / blur / composite
    Resources/Textures/       17 PBR PNGs copied from public/textures/ (folder reference)
    Assets.xcassets/          app icon + accent/launch colours
  Packages/
    EmberCore/                math, GeometryBuilder + MeshData + GeoVertex, SmoothGeometry (rounded box, loft, lathe, torus, capsule, swept tube), Reflections (reflection vector, octahedral normal packing, screen-space ray march reference), OBB (oriented boxes), RNG, config, FixedStepper
    EmberWorld/               FixedCity (types + queries) and FixedCityData (generated literal tables: 16 roads, 190 buildings, 201 props, 51 parking slots, 14 walk loops)
    EmberGame/                PlayerInput / PadButton / GameInput / ControlSettings, PlayerController, VehicleSpec (36), Vehicle (physics + suspension), Character (16 bodies + rig + pedestrians + ragdoll), Weapon (6), GameSession
    EmberRender/              Metal renderer: ShaderTypes, MeshBuilder, FacadeTextures, TextureLibrary, CityMeshes, VehicleMeshes, CharacterMeshes, WeaponMeshes, Renderer (shadow, scene + G-buffer, reflections, bloom, composite)
```

The three logic packages (`EmberCore`, `EmberWorld`, `EmberGame`) have no Apple-only imports, so `swift test` runs them on Linux in CI. `EmberRender` and the app target need Xcode.

## What milestone 2 does

- **Fixed city (no procedural generation at runtime):** `FixedCityData.swift` is a literal Swift table generated once by a design script: 16 hand-authored roads as polylines (Caligo Loop ring road with a curved seafront, Caligo Roundabout at (0, −10) with 24 m outer / 11.5 m inner radius, Grand Avenue, Marisol Avenue, the diagonal Ember Avenue, 7 cross streets, 5 horizontal streets), 190 individual buildings with footprint, yaw, height, floors, facade style, roof kind, setbacks, landmark name and a district, 201 street props (lamps, trees, benches, hydrants, containers, fountain), 51 parking slots and 14 pedestrian walk loops. City bounds x ∈ [−470, 470], z ∈ [−310, 340]; the bay water is x ∈ [−470, −150], z ∈ [278, 430]. The design script checks clearances: every building stays off the road, off other buildings, inside the bounds and out of the water.
- **Buildings and streets (rendered):** road ribbons with lane markings (dashed white lanes, yellow double centre on 4-lane roads, edge lines), zebra crossings, raised kerbs and 4 m pavements along every road, the roundabout island (kerb, lawn, fountain), a quay wall, and per-building detail: tiered setbacks, cornices, floor bands, shopfront glass and awnings on low floors, emissive signs, doors, parapets, hip / metal / flat roofs, rooftop units, water tanks, antennas and a multi-tier Spire tower. Facade tiles are 1024² albedo + emissive and 512² normal maps generated at launch for every `FacadeStyle`.
- **Vehicles:** 36 specs across 19 kinds (sedans, hatchbacks, estates, coupes, sports cars, roadster, muscle car, supercar, SUVs, crossovers, pickup and crew cab, vans, box van, box truck, flatbed, cement mixer, limo, bus, taxi, police car / SUV / van, ambulance, fire engine, four motorcycles). Each spec has its own length, width, height, mass, top speed, acceleration, braking, grip, steering rate, wheelbase, wheel radius, horsepower, paint list and emergency flag. Each vehicle has its own procedural high-polygon body mesh: a lofted lower hull with rounded shoulders, a lofted greenhouse and roof, rounded-box panels, bumpers, grille, lights, mirrors, plates and handles, torus tires with lathed rims, five or six spokes and hub caps, lathed lenses, swept tubes for exhausts, roll bars and the fire-engine ladder; light bars and beacons on emergency vehicles; bed on the pickups; racks on the van. (About 7.8–26.3 k triangles per vehicle, 568 k in total for the 36 models.) Physics: throttle / brake / reverse, speed-sensitive steering, lateral slip with grip, handbrake drift, surface grip (asphalt vs off-road), circle-vs-oriented-box collision, car-vs-car collision on the body circles (mass-weighted separation, bounce and damage on hard hits; parked cars are nudged and stay at rest), health damage on hard impacts. The body rides on springs: accelerating lifts the nose, braking dips it, cornering leans it outward and hard hits rock it (`VehicleEntity.pitch` / `roll` are part of the model matrix). A car left rolling when Rhea steps out coasts with the handbrake on until it stops and can still knock pedestrians down. A moving car knocks down any pedestrian in its footprint, shoves them clear of the body and launches them as a ragdoll (they get up after 9 s, like after a bullet knockdown). 51 cars are parked in the fixed slots; the nearest one to the spawn point is a Kestrel Cross at (7.55, 86.5).
- **Player:** Rhea Calloway is body model 0 of 16. On foot: camera-relative movement with acceleration / deceleration (walk 4.2 m/s, sprint 7.4 m/s, aim 2.4 m/s), jump, dodge roll (9.5 m/s burst, 0.34 s), aim pose with over-the-shoulder camera (3.1 m, 48° FOV), third-person camera with wall collision. Cars are solid: Rhea is pushed out of oriented car footprints and slides along the bodywork, so she can not walk through a parked car; pushing out of a car parked at the quay never puts her in the bay. Stepping out of a car pushes her clear of other cars at the door. Driving: enter / exit with △, chase camera with collision and speed-based FOV, handbrake, siren toggle on emergency vehicles, R3 recentres the camera. Rhea has an articulated rig (torso, head, upper / lower arms with hands, thighs, shins, shoes) with walk, aim, recoil, driving and knocked-down poses.
- **Characters:** 16 body models (Rhea Calloway, Marcus, Dana, Jonah, Mama Sol, Bex, Detective Hale, Ronan Vane, Patrol Officer, Sergeant, Thug, Clerk, Student, Runner, Elder, Worker) with their own height, shoulders, chest, waist, hips, leg fraction, arm length, bulk, skin / hair / clothing colours, hair style (short, buzz, long, bun, curly, cap, hardhat, bald), glasses, jacket, vest and backpack. Each part / layer pair is built as its own high-polygon mesh: lofted torso, limbs and pelvis, a lofted head with ellipsoid cranium, ears, nose, brow and chin, lathed collar and cuffs, ellipsoid shoulder, bust and knee caps, lofted hair caps with rounded bun and curly volumes, rounded shoes with sole, upper, toe cap and heel, hands with palm, fingers and a capsule thumb. (About 12.6–16.2 k triangles per body, 237 k in total for all 325 body/part/layer meshes.) 56 pedestrians walk 14 fixed sidewalk loops at their own speed and direction, with varied clothing and body models. A knocked-down pedestrian (hit by a car or shot to zero health) is a ragdoll: the body takes the car velocity plus a shove, lifts off the road, tumbles, bounces once, slides to rest with flailing limbs in flight, is pushed back by buildings and stops at the quay edge, and lies still until the 9 s timer brings them back up.
- **Weapons:** six guns with their own high-polygon models and stats: Caligo P9 (pistol), Harbor .44 (revolver), Vesper VP9 (SMG), Marisol M12 (pump shotgun, 8 pellets), Foundry AR (assault rifle), Precinct Carbine. Rounded receivers, slides and sights, lathed barrels with muzzle bores, lathed revolver cylinder, barrel shroud, scope and muzzle brake, lofted grips, magazines, pump fore-end and stocks, swept tube trigger guards and stock rails. (About 3.7–6.1 k triangles per weapon, 29 k in total.) Hip / aim spread, fire rate, magazine, reload time, recoil, range, hit-scan with wall and car blocking (bullets stop on a car body and damage it), pedestrians knocked down at zero health, muzzle flash, hit marker.
- **Renderer (Metal):** HDR `rgba16Float` scene target with 4× MSAA and resolve, GGX specular / metallic PBR with normal mapping, hemisphere ambient plus a fake environment specular and rim light, 2048² shadow map with 3×3 PCF and texel snapping (static world, vehicles and characters cast shadows), sky with gradient, sun glow, drifting fbm clouds and stars, bloom (bright pass, separable blur, composite), ACES tonemap and vignette. Draw order: sky → static world → vehicles → characters → weapon and muzzle flash. **Ray-traced reflections:** the scene pass writes two targets — the HDR colour (alpha = reflectivity weight from Fresnel, metallic and roughness) and a G-buffer (octahedral world normal in rg, roughness in b, linear view depth / far plane in a). A half-resolution pass then shoots one reflection ray per pixel: it rebuilds the world position and normal from the G-buffer, marches the ray through the depth buffer (28 steps, 0.1–38 m, exponential step growth, a front-face crossing test and 4 bisection steps), and takes the colour of the resolved HDR scene where it hits. Rays that miss or leave the screen fall back to the sky / ground environment plus a sun highlight. The composite pass adds the reflection texture before bloom and the ACES tonemap. Car paint, chrome, glass, water and the damp road (asphalt roughness 0.42) pick up reflections; there is one bounce and no recursive tracing.
- **Controls — PS5 scheme (touch and real controller):** on foot: left stick move, right stick / drag look, ✕ jump, ○ dodge, □ reload, △ enter nearest car, L1 / L3 sprint, L2 aim, R2 fire, R1 / D-pad → next weapon, D-pad ← previous weapon. Driving: R2 throttle, L2 brake / reverse, left stick steer, R1 handbrake, L1 siren (emergency vehicles), △ exit, R3 recentre camera. Options pauses. The touch overlay draws these buttons in the PS5 layout; `ControllerInput` maps a connected `GCExtendedGamepad` (DualSense, DualShock, Xbox) to the same buttons.
- **Settings:** look sensitivity 0.3–3.0, aim sensitivity 0.2–2.0, steering sensitivity 0.4–2.0, right-stick look speed 0.8–6.0, invert-Y, auto-recentre driving camera, vibration. Saved in `UserDefaults`; available from the title screen and the pause menu.
- **HUD:** district, FPS, weapon name / class / ammo / reloading / aim tag on foot; vehicle name, class, speed in km/h and gear while driving; "△ Drive the …" prompt near a car; pause button.

## Not in milestone 2

- No AI traffic, no drive-by shooting, no police pursuit, missions, interiors, audio, saves, swimming / boats, weather, day / night cycle, blood or damage models on characters. Knocked-down pedestrians use a rigid-body ragdoll (one tumbling body, no joint limits, no limb collision, no body-vs-body contact); a car does not hit a pedestrian who is already down, and the player has no ragdoll. Bullets only knock pedestrians down (they get up again after 9 s).
- Vehicle wheels do not spin or steer visually (the wheel meshes are fixed to the body). Motorcycle riders are not shown; the driver is drawn on foot only.
- There are no LODs: every vehicle, character part and weapon draws its full high-polygon mesh at any distance, and each vehicle, character body and weapon is one draw call per material part.
- Buildings are boxes with facade textures and detail meshes; there are no enterable interiors and no LODs. Distant traffic does not exist, so the city is quiet.
- The touch layout is fixed for landscape and has no repositioning or per-button size options. Haptics use `UIImpactFeedbackGenerator` only.
- Reflections are ray-marched in screen space, not hardware ray tracing (iPhones have no ray-tracing hardware): a reflection ray only finds geometry that is on screen in the same frame, off-screen objects fall back to the sky / ground environment, and there is one bounce with no recursion. Reflections render at half resolution, so their edges are softer than the scene, and MSAA resolve averages the G-buffer and reflectivity at silhouettes.
- The graphics are an original stylised look; they are not photoreal and not comparable to GTA V. Vehicles, characters and weapons use smooth-shaded high-polygon geometry (lofts, lathed surfaces, tori, capsules, rounded boxes), while buildings are still boxes with facade textures.
- Swift 6 strict concurrency is not enabled yet (Swift 5 language mode, `SWIFT_STRICT_CONCURRENCY: minimal`).

## Build and run (macOS)

Requirements: Xcode 26 or newer (iOS 17+ deployment target), [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
brew install xcodegen
cd ios-native
xcodegen generate
open Emberline.xcodeproj        # choose a simulator or device, Run
```

Or from the command line:

```bash
cd ios-native
xcodegen generate
xcodebuild -project Emberline.xcodeproj -scheme Emberline -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO build
```

Logic tests without Xcode (Linux or macOS):

```bash
cd ios-native/Packages/EmberCore  && swift test
cd ios-native/Packages/EmberWorld && swift test
cd ios-native/Packages/EmberGame  && swift test
```

## CI

`.github/workflows/ios-native.yml` runs on pushes touching `ios-native/**` and on manual dispatch:

- **core** (ubuntu-latest): `swift test` in `EmberCore` (22 tests), `EmberWorld` (9 tests) and `EmberGame` (36 tests).
- **simulator** (macos-15): installs XcodeGen, runs `xcodegen generate`, builds the app for `generic/platform=iOS Simulator`, then boots an iPhone simulator, installs and launches the app with `-autostart` (starts gameplay directly). It takes `smoke-early.png` after 12 s and `smoke-title.png` after 30 s, saves the app log as `smoke.log` and uploads all of them with `build-sim.log` as `ios-native-build-log`. The app logs a status line every 5 s (`EMBERLINE native: ...`).
- **device** (macos-15): builds the app for `iphoneos` (arm64, Release, unsigned) and packages it as `Emberline-native-unsigned.ipa` plus a SHA-256 file, uploaded as `Emberline-native-unsigned-ipa`. When the workflow is dispatched with a `release_tag` input, a final **release** job (ubuntu-latest) attaches the IPA and checksum to that GitHub release.
- The three logic packages (and the app) are compiled with `-O` even in Debug, so a Simulator launch is fast. macOS runners often queue for 10–15 minutes and GitHub cancels queued jobs after 15 minutes; if the simulator job is cancelled while queued, re-run the failed jobs or dispatch the workflow again.

## Verification status

- **Local (Swift 6.0.3, Linux):** `swift test` passes in `EmberCore` (22 tests), `EmberWorld` (9 tests) and `EmberGame` (36 tests).
- **Collision pass** (player vs cars, cars vs pedestrians, car vs car, bullets vs cars): local `swift test` passes in all three packages (`EmberGame` 30 tests, 5 of them new); the Swift core tests job of iOS Native run [52831134867](https://github.com/1446525/emberline/actions/runs/52831134867) passed on remote `main` (`92dcc2b`). Not viewed in the Simulator or on a device; the macOS jobs of that run stayed queued.
- **Physics pass** (pedestrian ragdolls, vehicle suspension tilt, coasting cars): local `swift test` passes in `EmberGame` (36 tests, 6 of them new). Not yet viewed in the Simulator or on a device; the tilt and ragdoll motion are covered only by unit tests.
- **CI run [52754434409](https://github.com/1446525/emberline/actions/runs/52754434409)** (commit `7030bcd`; code `cff2e05`): both jobs passed.
  - `core` (ubuntu-latest): the three test suites passed.
  - `simulator` (macos-15, XcodeGen, iOS Simulator): `xcodegen generate` and `xcodebuild ... build` → `** BUILD SUCCEEDED **`; the smoke step booted an iPhone 17 simulator, installed and launched the app with `-autostart` and uploaded artifact `ios-native-build-log`.
  - `smoke.log` shows: `viewDidLoad`, `init city 0.00s renderer 1.31s`, `overlay attached`, `first draw call size=2622x1206`, and then the status line every 5 s: `started=yes pos=(12.6, 0.0, 84.0) fps=60 buildings=190 vehicles=51 peds=56 mode=foot weapon=Caligo P9 ammo=15/15 district=Downtown Caligo` (58–60 FPS in the Simulator). No renderer error or crash appears in the log.
  - `smoke-early.png` (12 s) and `smoke-title.png` (30 s) both show the game in gameplay: Rhea (seen from behind) on the pavement of a wide avenue in Downtown Caligo, other pedestrians walking, a parked car on the left, high-rise towers with lit windows, a shop row with awnings, street lamps, trees, sky with clouds, the HUD (district, FPS, weapon panel, "△ Drive the Kestrel Cross" prompt) and the PS5 touch overlay. See [docs/images/native-gameplay.png](images/native-gameplay.png).
- **Follow-up commit `2524c34`** (brighter sky-fill ambient, tinted sign emissive, HUD spacing): CI run [52758830449](https://github.com/1446525/emberline/actions/runs/52758830449) built it (`Build app for Simulator` succeeded on attempt 3), but the smoke step hung during the Simulator boot on that runner, so no screenshot or log was captured for it. The screenshots and log above are from `cff2e05`.
- **Ray-traced reflections:** local `swift test` passes in `EmberCore` (22 tests, 7 of them new in `ReflectionTests.swift`: reflection vector on floor, ceiling, wall and grazing rays; octahedral normal round trip; screen projection; the ray march hitting a plane and an offset wall edge; rejecting sky, back faces and surfaces behind the camera; stopping off screen and at the maximum distance and reaching a far wall with a longer reach). `Reflections.swift` is the CPU reference that mirrors `ember_ssr_fragment` step for step. The Metal shader, the renderer and the app were not compiled for iOS (no Metal toolchain in this environment; the macOS CI runners did not start): `swiftc -parse` accepts `Renderer.swift`, `ShaderTypes.swift` and `CityMeshes.swift`, a script check confirms balanced braces / parentheses / brackets and all shader entry point names, and `ReflectionUniforms` is 32 bytes in Swift (two `float4`s in Metal). Not viewed in the Simulator or on a device: the look of the reflections is unverified.
- **High-poly models** (smooth primitives, vehicle / character / weapon mesh builders): local `swift test` passes in `EmberCore` (15 tests, 7 of them new: winding, normals, indices, UVs, bounds, torus / capsule / tube surface distance and polygon count of the new primitives). `EmberRender` needs Metal and Xcode, so the three mesh builders were only type-checked and run on Linux through a temporary stub harness (no Metal): all 36 vehicles, all 16 bodies × parts/layers (325 meshes) and 6 weapons build with unit-length normals, finite positions, no out-of-range indices and the expected bounds, and the triangle counts rose from 30.5 k to 568.5 k for vehicles (444–1,464 → 7,824–26,348 each), from 32.2 k to 236.9 k for characters (1,816–2,168 → 12,576–16,168 per body) and from 1.7 k to 29.1 k for weapons (204–332 → 3,688–6,072 each). Not built for iOS, not viewed in the Simulator or on a device: the look of the new models is unverified.
- **Not verified:** touch input (stick, drag-to-look, buttons), a real PS5 / DualSense controller, the settings panel, driving, shooting, pause, an arm64 device build and frame rate on a real iPhone. Those paths are covered only by the `EmberGame` unit tests and by reading the code.
- **Known visual limits seen in the screenshot** (taken before the high-poly models): the graphics are a stylised look (flat box buildings with generated facade textures, simple articulated characters), not photoreal; characters seen from behind are dark because Rhea's jacket and trousers are charcoal and slate; vehicle wheels do not turn.

See also the top entries of [CHANGELOG.md](../CHANGELOG.md).
