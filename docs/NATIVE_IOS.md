# Native iOS rebuild — Swift + Metal + SwiftUI

`ios-native/` is a native iOS version of EMBERLINE: instead of the WebGL build inside a `WKWebView` (`ios/`, `src/`), the game logic and renderer are written in Swift and Metal, with SwiftUI for the title screen, HUD and pause panel. The existing web game and its `WKWebView` shell stay untouched and keep working.

This is **milestone 2**: a fixed, hand-built Port Caligo with a realistic road layout (ring road, roundabout, avenues, side streets), 190 individual buildings, 36 drivable vehicles with their own physics specs, 56 pedestrians using 16 different body models (Rhea, the player, is one of them), six weapons, an HDR Metal renderer (MSAA, GGX, bloom, clouds) and the PS5 (DualSense) control scheme with sensitivity settings. It is not yet the full game (see [Not in milestone 2](#not-in-milestone-2)).

![Native title screen in the iOS Simulator](images/native-title-screen.png)

*Title screen in the iOS Simulator (iPhone 17): SwiftUI overlay over the Metal-rendered city. Captured by CI run 52674200176 (`smoke-title.png`, rotated to landscape).*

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
    Shaders/Shaders.metal     GGX scene shader, shadow pass, sky with clouds, bloom bright / blur / composite
    Resources/Textures/       17 PBR PNGs copied from public/textures/ (folder reference)
    Assets.xcassets/          app icon + accent/launch colours
  Packages/
    EmberCore/                math, GeometryBuilder + MeshData + GeoVertex, OBB (oriented boxes), RNG, config, FixedStepper
    EmberWorld/               FixedCity (types + queries) and FixedCityData (generated literal tables: 16 roads, 190 buildings, 201 props, 51 parking slots, 14 walk loops)
    EmberGame/                PlayerInput / PadButton / GameInput / ControlSettings, PlayerController, VehicleSpec (36), Vehicle, Character (16 bodies + rig + pedestrians), Weapon (6), GameSession
    EmberRender/              Metal renderer: ShaderTypes, MeshBuilder, FacadeTextures, TextureLibrary, CityMeshes, VehicleMeshes, CharacterMeshes, WeaponMeshes, Renderer
```

The three logic packages (`EmberCore`, `EmberWorld`, `EmberGame`) have no Apple-only imports, so `swift test` runs them on Linux in CI. `EmberRender` and the app target need Xcode.

## What milestone 2 does

- **Fixed city (no procedural generation at runtime):** `FixedCityData.swift` is a literal Swift table generated once by a design script: 16 hand-authored roads as polylines (Caligo Loop ring road with a curved seafront, Caligo Roundabout at (0, −10) with 24 m outer / 11.5 m inner radius, Grand Avenue, Marisol Avenue, the diagonal Ember Avenue, 7 cross streets, 5 horizontal streets), 190 individual buildings with footprint, yaw, height, floors, facade style, roof kind, setbacks, landmark name and a district, 201 street props (lamps, trees, benches, hydrants, containers, fountain), 51 parking slots and 14 pedestrian walk loops. City bounds x ∈ [−470, 470], z ∈ [−310, 340]; the bay water is x ∈ [−470, −150], z ∈ [278, 430]. The design script checks clearances: every building stays off the road, off other buildings, inside the bounds and out of the water.
- **Buildings and streets (rendered):** road ribbons with lane markings (dashed white lanes, yellow double centre on 4-lane roads, edge lines), zebra crossings, raised kerbs and 4 m pavements along every road, the roundabout island (kerb, lawn, fountain), a quay wall, and per-building detail: tiered setbacks, cornices, floor bands, shopfront glass and awnings on low floors, emissive signs, doors, parapets, hip / metal / flat roofs, rooftop units, water tanks, antennas and a multi-tier Spire tower. Facade tiles are 1024² albedo + emissive and 512² normal maps generated at launch for every `FacadeStyle`.
- **Vehicles:** 36 specs across 19 kinds (sedans, hatchbacks, estates, coupes, sports cars, roadster, muscle car, supercar, SUVs, crossovers, pickup and crew cab, vans, box van, box truck, flatbed, cement mixer, limo, bus, taxi, police car / SUV / van, ambulance, fire engine, four motorcycles). Each spec has its own length, width, height, mass, top speed, acceleration, braking, grip, steering rate, wheelbase, wheel radius, horsepower, paint list and emergency flag. Each vehicle has its own procedural body mesh (cabin glass, roof, wheel arches, bumpers, grille, lights, mirrors, plates, exhaust; light bars and beacons on emergency vehicles; ladder on the fire engine; bed on the pickups; racks on the van). Physics: throttle / brake / reverse, speed-sensitive steering, lateral slip with grip, handbrake drift, surface grip (asphalt vs off-road), circle-vs-oriented-box collision, vehicle-vs-vehicle push, health damage on hard impacts. 51 cars are parked in the fixed slots; the nearest one to the spawn point is a Kestrel Cross at (7.55, 86.5).
- **Player:** Rhea Calloway is body model 0 of 16. On foot: camera-relative movement with acceleration / deceleration (walk 4.2 m/s, sprint 7.4 m/s, aim 2.4 m/s), jump, dodge roll (9.5 m/s burst, 0.34 s), aim pose with over-the-shoulder camera (3.1 m, 48° FOV), third-person camera with wall collision. Driving: enter / exit with △, chase camera with collision and speed-based FOV, handbrake, siren toggle on emergency vehicles, R3 recentres the camera. Rhea has an articulated rig (torso, head, upper / lower arms with hands, thighs, shins, shoes) with walk, aim, recoil, driving and knocked-down poses.
- **Characters:** 16 body models (Rhea Calloway, Marcus, Dana, Jonah, Mama Sol, Bex, Detective Hale, Ronan Vane, Patrol Officer, Sergeant, Thug, Clerk, Student, Runner, Elder, Worker) with their own height, shoulders, chest, waist, hips, leg fraction, arm length, bulk, skin / hair / clothing colours, hair style (short, buzz, long, bun, curly, cap, hardhat, bald), glasses, jacket, vest and backpack. Each part / layer pair is built as its own mesh (face with nose, ears, brow and chin; hair shapes; hands with thumb; shoes with sole and toe). 56 pedestrians walk 14 fixed sidewalk loops at their own speed and direction, with varied clothing and body models.
- **Weapons:** six guns with their own models and stats: Caligo P9 (pistol), Harbor .44 (revolver), Vesper VP9 (SMG), Marisol M12 (pump shotgun, 8 pellets), Foundry AR (assault rifle), Precinct Carbine. Hip / aim spread, fire rate, magazine, reload time, recoil, range, hit-scan with wall blocking, pedestrians knocked down at zero health, muzzle flash, hit marker.
- **Renderer (Metal):** HDR `rgba16Float` scene target with 4× MSAA and resolve, GGX specular / metallic PBR with normal mapping, hemisphere ambient plus a fake environment specular and rim light, 2048² shadow map with 3×3 PCF and texel snapping (static world, vehicles and characters cast shadows), sky with gradient, sun glow, drifting fbm clouds and stars, bloom (bright pass, separable blur, composite), ACES tonemap and vignette. Draw order: sky → static world → vehicles → characters → weapon and muzzle flash.
- **Controls — PS5 scheme (touch and real controller):** on foot: left stick move, right stick / drag look, ✕ jump, ○ dodge, □ reload, △ enter nearest car, L1 / L3 sprint, L2 aim, R2 fire, R1 / D-pad → next weapon, D-pad ← previous weapon. Driving: R2 throttle, L2 brake / reverse, left stick steer, R1 handbrake, L1 siren (emergency vehicles), △ exit, R3 recentre camera. Options pauses. The touch overlay draws these buttons in the PS5 layout; `ControllerInput` maps a connected `GCExtendedGamepad` (DualSense, DualShock, Xbox) to the same buttons.
- **Settings:** look sensitivity 0.3–3.0, aim sensitivity 0.2–2.0, steering sensitivity 0.4–2.0, right-stick look speed 0.8–6.0, invert-Y, auto-recentre driving camera, vibration. Saved in `UserDefaults`; available from the title screen and the pause menu.
- **HUD:** district, FPS, weapon name / class / ammo / reloading / aim tag on foot; vehicle name, class, speed in km/h and gear while driving; "△ Drive the …" prompt near a car; pause button.

## Not in milestone 2

- No AI traffic, no drive-by shooting, no police pursuit, missions, interiors, audio, saves, swimming / boats, weather, day / night cycle, ragdoll physics, blood or damage models on characters. Bullets only knock pedestrians down (they get up again after 9 s).
- Vehicle wheels do not spin or steer visually (the wheel meshes are fixed to the body). Motorcycle riders are not shown; the driver is drawn on foot only.
- Buildings are boxes with facade textures and detail meshes; there are no enterable interiors and no LODs. Distant traffic does not exist, so the city is quiet.
- The touch layout is fixed for landscape and has no repositioning or per-button size options. Haptics use `UIImpactFeedbackGenerator` only.
- The graphics are an original low-poly / stylised look; they are not photoreal and not comparable to GTA V.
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

- **core** (ubuntu-latest): `swift test` in `EmberCore` (8 tests), `EmberWorld` (9 tests) and `EmberGame` (25 tests).
- **simulator** (macos-26, Xcode 26.6): installs XcodeGen, runs `xcodegen generate`, builds the app for `generic/platform=iOS Simulator`, then boots an iPhone simulator, installs and launches the app with `-autostart` (starts gameplay directly), saves a screenshot and uploads `ios-native-build-log` (build log + screenshot). The app logs a status line every 5 s (`EMBERLINE native: ...`).

## Verification status

- **CI run [52674200176](https://github.com/1446525/emberline/actions/runs/52674200176)** on commit `9c088d5` (push to main): both jobs passed.
  - `core` (ubuntu-26.04, Swift 6.4.3): `EmberCore` 8/8, `EmberWorld` 5/5, `EmberGame` 10/10 tests passed. Earlier run [52672093799](https://github.com/1446525/emberline/actions/runs/52672093799) on `e9de7e7` gave the same results.
  - `simulator` (macos-26, XcodeGen 2.49.1, Xcode 26.6, iPhoneSimulator 26.5 SDK): `xcodegen generate` and `xcodebuild ... build` finished with `** BUILD SUCCEEDED **`; the smoke step booted the iPhone 17 simulator (1 min 33 s), installed and launched the app (`com.portcaligo.emberline.native: 14452`), the process was still running 20 s later, and the screenshot was uploaded as artifact `ios-native-build-log` (build log + `smoke-title.png`, 4,105,630 bytes).
  - The screenshot ([docs/images/native-title-screen.png](images/native-title-screen.png)) shows the SwiftUI title screen over the 3D city: a stucco facade with windows, sidewalk slabs, asphalt street, distant blocks and the sky gradient. The raw `simctl` screenshot is a portrait buffer (1206×2622) with the landscape app drawn rotated; the docs copy is rotated to 2622×1206.
- **Not verified:** touch input (joystick, drag-to-look, RUN / JUMP), the START → gameplay → pause flow, player movement in the Simulator, an arm64 device build, and frame rate. Movement, collision, jumping and the camera are covered only by the `EmberGame` unit tests.

See also the top entry of [CHANGELOG.md](../CHANGELOG.md).
