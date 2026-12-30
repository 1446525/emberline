# Building EMBERLINE for iPhone

There are three ways to get EMBERLINE onto an iPhone. Read [SIGNING.md](SIGNING.md) before choosing one if you are not familiar with Apple code signing.

| Path | Needs | Result |
| --- | --- | --- |
| GitHub Actions unsigned job | nothing (runs on `macos-26`: macOS 26, Xcode 26.6) | `Emberline-unsigned.ipa` — real arm64 app, **not signed**, cannot install until re-signed |
| GitHub Actions signed job | 5 repository secrets (Apple Developer account) | `Emberline-signed.ipa` — signed IPA you can install/upload |
| GitHub Actions Simulator smoke job (`ios-sim.yml`) | nothing (runs on `macos-26`) | Builds for the iOS Simulator, boots an iPhone simulator, installs and launches the app, uploads screenshots + app log + pass/fail summary (no IPA) |
| Local Xcode | macOS 14+, Xcode 15+, XcodeGen, an Apple ID team | Run on a connected iPhone or simulator, or archive/export from Xcode |

## 1. Prerequisites

- Node.js 20 or newer (CI uses 22).
- macOS 14+ with Xcode 15 or newer and command line tools selected (`sudo xcode-select -s /Applications/Xcode.app`).
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`.
- An iPhone running iOS 15 or newer (iOS 16+ recommended) and a free USB or Wi-Fi connection to Xcode, or a registered device for ad-hoc/development distribution.
- An Apple Developer account (free personal team works for 7-day local installs; paid account needed for TestFlight/App Store/ad-hoc).

## 2. Stage the web bundle

```bash
npm ci
npm run build:ios
```

`build:ios` runs the normal production build (`dist/`) and copies it to `ios/Emberline/web/` (`index.html`, `app.js`, `app.css`, `version.json`, `textures/` with the 17 bundled texture PNGs, `assets/`). The folder is git-ignored and is bundled into the app as a folder reference named `web`.

Verify the bundle works in a browser first:

```bash
npm run preview          # http://localhost:3001
```

## 3. Generate and open the Xcode project

```bash
cd ios
xcodegen generate        # creates ios/Emberline.xcodeproj from ios/project.yml
open Emberline.xcodeproj
```

In Xcode:

1. Select the **Emberline** target → **Signing & Capabilities**.
2. Tick **Automatically manage signing** and choose your **Team**.
3. If needed, change the bundle identifier `com.portcaligo.emberline` in `ios/project.yml` (or in Xcode) to something unique to your team; Apple requires globally unique bundle IDs.
4. Connect an iPhone (Developer Mode on, trust the computer), select it as the run destination, press **Run**.
5. First launch on a device with a free team: on the iPhone open **Settings → General → VPN & Device Management** and trust your developer certificate.

Re-run `npm run build:ios` from the repository root whenever the web code changes; the Xcode project references the `web` folder, so rebuilding the web bundle is enough (no need to regenerate the project unless `project.yml` changed).

### Command line build (unsigned)

```bash
cd ios
xcodebuild -project Emberline.xcodeproj -scheme Emberline -configuration Release -sdk iphoneos \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build
```

### Command line build (signed, with your team)

```bash
cd ios
xcodebuild -project Emberline.xcodeproj -scheme Emberline -configuration Release -sdk iphoneos \
  -archivePath build/Emberline.xcarchive DEVELOPMENT_TEAM=YOURTEAMID CODE_SIGN_STYLE=Automatic archive
xcodebuild -exportArchive -archivePath build/Emberline.xcarchive -exportPath build/export \
  -exportOptionsPlist ExportOptions.plist
```

See `docs/SIGNING.md` for an `ExportOptions.plist` example and for the GitHub Actions secret layout.

## 4. GitHub Actions pipeline

`.github/workflows/ios.yml` runs on pushes to `main`, on `v*` tags and by manual dispatch (`workflow_dispatch`) on `macos-26` runners (macOS 26, Xcode 26.6):

1. **unsigned-ipa** (always): `npm ci` → `npm run typecheck` → `npm test` → `npm run build:ios` → `xcodegen generate` → `xcodebuild` for `iphoneos` with code signing disabled → copies `Emberline.app` into `Payload/` and zips it into `Emberline-unsigned.ipa` → uploads the IPA, its SHA-256 and the build log as the artifact `Emberline-unsigned-ipa`. The job fails if `Emberline.app/web/index.html` is missing.
2. **signed-ipa** (only when the signing secrets exist; otherwise every step is skipped and the job is green with no artifact): imports the `.p12` certificate into a temporary keychain, installs the `.mobileprovision` profile, archives with `DEVELOPMENT_TEAM` and `PROVISIONING_PROFILE_SPECIFIER`, exports with the method in `IOS_EXPORT_METHOD` (default `app-store-connect`) and uploads `Emberline-signed-ipa`.
3. **release** (tags `v*` only): downloads whichever IPA artifacts exist and attaches them to the GitHub Release with a note explaining the unsigned build.

To cut a release: `git tag v1.0.0 && git push origin v1.0.0`.

### Simulator smoke pipeline (`ios-sim.yml`)

`.github/workflows/ios-sim.yml` runs on pushes to `main` that touch `ios/`, `src/`, `public/`, `scripts/build.mjs`, `package.json`, `package-lock.json` or the workflow itself, and by manual dispatch. It installs XcodeGen, runs `npm ci` and `npm run build:ios`, generates the Xcode project, builds the app with `-sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -derivedDataPath build-sim CODE_SIGNING_ALLOWED=NO`, and then runs `python3 simulator-smoke.py` from `ios/`.

`ios/simulator-smoke.py` picks the newest available iPhone simulator runtime, boots it (`simctl boot` + `bootstatus -b`), installs `build-sim/Build/Products/Debug-iphonesimulator/Emberline.app`, and launches `com.portcaligo.emberline` with `-EmberlineSmokeTest 1`. In that mode `GameViewController.swift` logs `[EMBERLINE] didFinish:` and, every 2 seconds, `[EMBERLINE] smoke N: {tick, ember, ready, state, phase, errors, fatal}` where `ember` means `window.__EMBER__` exists and `ready` means the world loaded and a new game was started. After six screenshots (≈92 s of runtime) the script writes `simulator-smoke-summary.txt`, `simulator-log.txt` and `simulator-01..06.png`, and exits non-zero unless the app process is still running and the log shows `"ember":true` and `"ready":true`. The workflow uploads all of it as the artifact `Emberline-simulator-smoke` (`if: always()`).

To run the same check locally on a Mac: `cd ios && xcodegen generate && xcodebuild -project Emberline.xcodeproj -scheme Emberline -configuration Debug -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -derivedDataPath build-sim CODE_SIGNING_ALLOWED=NO build && python3 simulator-smoke.py`.

### Installing the unsigned IPA

An unsigned IPA cannot be installed by dragging it onto an iPhone. Use one of these:

- **Re-sign it** with your own certificate/profile: `zsign`, `fastlane sigh resign`, `ldid` + `codesign` on macOS, or a signing service such as AltStore/Sideloadly (which sign with your Apple ID on your computer). This is the intended use of the unsigned artifact.
- **Or** run the signed workflow by adding the secrets in `docs/SIGNING.md`.

### Settings you may need to change

- **Bundle identifier:** change `PRODUCT_BUNDLE_IDENTIFIER` in `ios/project.yml` and commit. Keep it consistent with your App ID and provisioning profile.
- **Display name / version:** `CFBundleDisplayName` in `ios/Emberline/Info.plist` and `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` in `ios/project.yml`.
- **Export method:** set the secret `IOS_EXPORT_METHOD` to `app-store-connect` (default, App Store Connect/TestFlight), `release-testing` (TestFlight internal), `debugging` (development/ad-hoc style for registered devices) or the legacy `ad-hoc`/`development` values, depending on the profile type you uploaded. The ExportOptions generated by the workflow uses `signingStyle = automatic`; an App Store distribution profile with automatic signing works with Xcode 15+ when `-allowProvisioningUpdates` and an App Store Connect API key are available. If your organisation uses manual signing, replace the export step with your own `ExportOptions.plist` (see `SIGNING.md`).

## 5. Troubleshooting

- **Black screen / "Web bundle missing":** `ios/Emberline/web/index.html` was absent when Xcode built the app. Run `npm run build:ios`, then `xcodegen generate` (so the folder reference is added), clean the build folder and rebuild.
- **`xcodegen: command not found`:** `brew install xcodegen`.
- **Signing errors:** make sure the bundle ID matches your App ID, the provisioning profile includes the device UDID (development/ad-hoc) and the certificate is in the keychain. For CI, see `docs/SIGNING.md`.
- **Game runs in the browser but not on device:** check the device is iOS 15+ (WebGL2 required) and that the app was built from the staged `web` folder. `GameViewController` shows an in-app error page if the bundle fails to load.
- **Performance:** quality defaults to `high`. Open **Pause → Settings → Quality** and choose `low` or `medium` on older devices. The setting is stored in `localStorage`.

## 6. What is verified here

This repository was prepared on a Linux cloud runner without macOS, Xcode or an Apple device. Therefore:

- The web bundle, typecheck, unit tests and Playwright QA runs are executed and passing (see `docs/QA_REPORT.md`).
- The Swift sources, `ios/project.yml` and `Info.plist` were compiled by the GitHub Actions `unsigned-ipa` job on `macos-26` runners (Xcode 26.6, 2026-12-29): `xcodegen generate` succeeded, `xcodebuild -sdk iphoneos` reported `** BUILD SUCCEEDED **`, and the job uploaded the artifact `Emberline-unsigned-ipa`. Latest verified artifact: [run 52613944267](https://github.com/1446525/emberline/actions/runs/52613944267) on commit `5b0d81d` — `Emberline-unsigned.ipa` (656,293 bytes, SHA-256 `72f9ea4d6540a449a64ed5a1d127ef178c0c208b3b7023d66dac2a616b755317`), its `.sha256` and `build-unsigned.log` (an earlier build from run [52585306116](https://github.com/1446525/emberline/actions/runs/52585306116) was verified the same way).
- The IPA was inspected after download: `Payload/Emberline.app/Emberline` is a Mach-O 64-bit arm64 executable; the bundle contains `Info.plist`, the app icons, `Assets.car`, `PkgInfo` and `web/{index.html,app.js,app.css,version.json}`; the bundled `web/app.js` (SHA-256 `ef49f4d9…`) is identical to the `dist/app.js` that passed QA.
- Graphics-pass IPA (run 52660008756, commit `ccc7789`, release v0.2.0): 8,392,623 bytes, 31 files (9,216,442 bytes unzipped). It adds `web/textures/` with the 17 bundled PNGs (7.4 MB); the bundled `web/app.js` (916,323 bytes, SHA-256 `10114680…`) matches the QA-tested `dist/app.js`, and every bundled PNG is byte-identical to `public/textures/`.
- The app was also built for the iOS Simulator by the `ios-sim.yml` workflow (run [52613904646](https://github.com/1446525/emberline/actions/runs/52613904646), commit `45364eb`): `xcodebuild -sdk iphonesimulator` succeeded, as it did in runs 52621453479 and 52633262617. The launch smoke script (`ios/simulator-smoke.py`) has not yet produced a passing run: its Simulator boot step hung on GitHub-hosted runners in three attempts (runs 52613904646, 52621453479, 52633262617 — cancelled after 18–45 min; run 52630724922 was cancelled while queued), so **the app is not yet confirmed running in the Simulator**. To get the evidence, run `python3 simulator-smoke.py` from `ios/` on a Mac after the simulator build, or dispatch the workflow on a runner where CoreSimulator boots normally.
- The app has **not been installed or launched on a physical iPhone**, so behaviour on a real device (safe areas, haptics, performance, memory) is untested.
- No signed IPA exists: no Apple signing credentials were available, and the `signed-ipa` job (archive/export with your certificate and profile) was not executed. It stays skipped until the secrets in `docs/SIGNING.md` exist.
- GitHub-hosted macOS runners queued slowly during this session; several queued runs (`macos-15`, `macos-latest`, some pushes) were cancelled before a runner was assigned, so if a run sits in **Queued** for a long time, re-run the workflow later or use **Run workflow** (`workflow_dispatch`).
