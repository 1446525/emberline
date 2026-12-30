# Native iOS rebuild — Swift + Metal + SwiftUI

`ios-native/` is a native iOS version of EMBERLINE: instead of the WebGL build inside a `WKWebView` (`ios/`, `src/`), the game logic and renderer are written in Swift and Metal, with SwiftUI for the title screen, HUD and pause panel. The existing web game and its `WKWebView` shell stay untouched and keep working.

This is **milestone 1**: an on-foot slice that shows the generated city of Port Caligo and lets you walk, sprint, jump and look around with touch controls. It is not yet the full game (see [Not in milestone 1](#not-in-milestone-1)).

![Native title screen in the iOS Simulator](images/native-title-screen.png)

*Title screen in the iOS Simulator (iPhone 17): SwiftUI overlay over the Metal-rendered city. Captured by CI run 52674200176 (`smoke-title.png`, rotated to landscape).*

## Layout

```
ios-native/
  project.yml                 XcodeGen spec (app target Emberline, iOS 17+, iPhone + iPad, landscape)
  Emberline/                  App target (SwiftUI + UIKit + Metal)
    EmberlineApp.swift        @main SwiftUI app
    GameView.swift            hosts GameViewController
    GameViewController.swift  MTKView setup (sRGB, 4× MSAA, 120 Hz) + SwiftUI overlay host
    MetalCanvasView.swift     MTKView subclass, calls GameEngine.draw
    GameEngine.swift          owns city, player, renderer, fixed 60 Hz stepper, HUD model
    GameOverlayView.swift     title screen, HUD (FPS, district), pause panel, error banner
    TouchControlsView.swift   LookPad, JoystickPad, HoldButton (RUN / JUMP)
    TouchInput.swift          TouchInput state + HudModel (@Published HUD fields)
    Shaders/Shaders.metal     scene, shadow and sky shaders
    Resources/Textures/       17 PBR PNGs copied from public/textures/ (folder reference)
    Assets.xcassets/          app icon + accent/launch colours
  Packages/
    EmberCore/                math (Mat4, Vec3 = SIMD3<Float>, AABB, segmentAABB), RNG/noise, config, FixedStepper
    EmberWorld/               city layout + generator (same hash seeds and formulas as src/world/layout.ts + city.ts)
    EmberGame/                PlayerInput, PlayerController (movement, collision, third-person camera)
    EmberRender/              Metal renderer: MeshBuilder, StaticWorldMesh, FacadeTextures, TextureLibrary, Renderer
```

The three logic packages (`EmberCore`, `EmberWorld`, `EmberGame`) have no Apple-only imports, so `swift test` runs them on Linux in CI. `EmberRender` and the app target need Xcode.

## What milestone 1 does

- **City:** 8 districts (Downtown, Midtown, Little Marisol, Harbor, Foundry Row, Vesper Hills, Northgate, Caligo Heights), the 25×25 road grid, 7 special sites, block surfaces (plaza / lawn / asphalt yard), district-specific building rules and heights, rooftop blocks, harbor containers and building colliders. Generated in Swift from the same seeds as the web build, so the street layout matches `src/world/layout.ts`.
- **Renderer (Metal):** one merged static vertex/index buffer per material (about 20 draw calls), PBR-lite fragment shader (albedo + normal map, Blinn-Phong specular with roughness, hemisphere ambient, directional golden-hour sun, exponential fog, ACES tonemap), 2048² shadow map with 3×3 PCF and texel snapping, full-screen sky shader, 4× MSAA, sRGB drawable. Facade textures for the 16 `FacadeStyle`s are drawn at runtime with Core Graphics (512² albedo + emissive window map, 4 bays × 4 floors). The 17 PBR PNGs from `public/textures/` are loaded from the bundle `Textures/` folder; a missing file falls back to a flat colour.
- **Player:** third-person camera with wall collision (pulls in when blocked, full 5.6 m in the open), walk 4.4 m/s, sprint 7.6 m/s, jump (5.5 m/s take-off, gravity 16 m/s²), camera-relative steering, circle-vs-AABB push-out sliding along walls, world bounds and harbor water block. Fixed 60 Hz simulation; rendering runs at up to 120 Hz.
- **Controls / UI:** SwiftUI overlay — title screen with START, HUD (FPS, district name), pause button and resume/restart panel, error banner if Metal setup fails. Touch: dynamic joystick in the left part of the screen, drag-to-look anywhere else, RUN and JUMP hold buttons.

## Not in milestone 1

- No vehicles, traffic, pedestrians, police, missions, interiors, audio, saves, weapon/combat, swimming, stamina or health.
- No countryside/desert terrain, water surface, day/night cycle, weather, bloom or particles.
- Park blocks, storage tanks/silos, street props, signs, gantries, doors and lane markings from the web city are not generated yet; only the city grid is drawn (the world outside the grid is empty ground).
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

- **core** (ubuntu-latest): `swift test` in `EmberCore` (8 tests), `EmberWorld` (5 tests) and `EmberGame` (10 tests).
- **simulator** (macos-26, Xcode 26.6): installs XcodeGen, runs `xcodegen generate`, builds the app for `generic/platform=iOS Simulator`, then boots an iPhone simulator, installs and launches the app, saves a title-screen screenshot and uploads `ios-native-build-log` (build log + screenshot).

## Verification status

- **CI run [52674200176](https://github.com/1446525/emberline/actions/runs/52674200176)** on commit `9c088d5` (push to main): both jobs passed.
  - `core` (ubuntu-26.04, Swift 6.4.3): `EmberCore` 8/8, `EmberWorld` 5/5, `EmberGame` 10/10 tests passed. Earlier run [52672093799](https://github.com/1446525/emberline/actions/runs/52672093799) on `e9de7e7` gave the same results.
  - `simulator` (macos-26, XcodeGen 2.49.1, Xcode 26.6, iPhoneSimulator 26.5 SDK): `xcodegen generate` and `xcodebuild ... build` finished with `** BUILD SUCCEEDED **`; the smoke step booted the iPhone 17 simulator (1 min 33 s), installed and launched the app (`com.portcaligo.emberline.native: 14452`), the process was still running 20 s later, and the screenshot was uploaded as artifact `ios-native-build-log` (build log + `smoke-title.png`, 4,105,630 bytes).
  - The screenshot ([docs/images/native-title-screen.png](images/native-title-screen.png)) shows the SwiftUI title screen over the 3D city: a stucco facade with windows, sidewalk slabs, asphalt street, distant blocks and the sky gradient. The raw `simctl` screenshot is a portrait buffer (1206×2622) with the landscape app drawn rotated; the docs copy is rotated to 2622×1206.
- **Not verified:** touch input (joystick, drag-to-look, RUN / JUMP), the START → gameplay → pause flow, player movement in the Simulator, an arm64 device build, and frame rate. Movement, collision, jumping and the camera are covered only by the `EmberGame` unit tests.

See also the top entry of [CHANGELOG.md](../CHANGELOG.md).
