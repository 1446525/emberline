# Building EMBERLINE for iPhone

There are three ways to get EMBERLINE onto an iPhone. Read [SIGNING.md](SIGNING.md) before choosing one if you are not familiar with Apple code signing.

| Path | Needs | Result |
| --- | --- | --- |
| GitHub Actions unsigned job | nothing (runs on `macos-15`) | `Emberline-unsigned.ipa` — real arm64 app, **not signed**, cannot install until re-signed |
| GitHub Actions signed job | 5 repository secrets (Apple Developer account) | `Emberline-signed.ipa` — signed IPA you can install/upload |
| Local Xcode | macOS 14+, Xcode 15+, XcodeGen, an Apple ID team | Run on a connected iPhone or archive/export from Xcode |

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

`build:ios` runs the normal production build (`dist/`) and copies it to `ios/Emberline/web/` (`index.html`, `app.js`, `app.css`, `version.json`, `assets/`). The folder is git-ignored and is bundled into the app as a folder reference named `web`.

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

`.github/workflows/ios.yml` runs on pushes to `main`, on `v*` tags and by manual dispatch (`workflow_dispatch`):

1. **unsigned-ipa** (always): `npm ci` → `npm run typecheck` → `npm test` → `npm run build:ios` → `xcodegen generate` → `xcodebuild` for `iphoneos` with code signing disabled → copies `Emberline.app` into `Payload/` and zips it into `Emberline-unsigned.ipa` → uploads the IPA, its SHA-256 and the build log as the artifact `Emberline-unsigned-ipa`. The job fails if `Emberline.app/web/index.html` is missing.
2. **signed-ipa** (only when the signing secrets exist; otherwise every step is skipped and the job is green with no artifact): imports the `.p12` certificate into a temporary keychain, installs the `.mobileprovision` profile, archives with `DEVELOPMENT_TEAM` and `PROVISIONING_PROFILE_SPECIFIER`, exports with the method in `IOS_EXPORT_METHOD` (default `app-store-connect`) and uploads `Emberline-signed-ipa`.
3. **release** (tags `v*` only): downloads whichever IPA artifacts exist and attaches them to the GitHub Release with a note explaining the unsigned build.

To cut a release: `git tag v1.0.0 && git push origin v1.0.0`.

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

This repository was prepared on a Linux cloud runner without macOS, Xcode, XcodeGen or an Apple device. Therefore:

- The web bundle, typecheck, unit tests and Playwright QA runs are executed and passing (see `docs/QA_REPORT.md`).
- The Swift sources, `project.yml`, `Info.plist` and workflows were written to standard APIs but **have not been compiled or run in Xcode on this machine**. The first real compile happens in the GitHub `iOS IPA` workflow (`unsigned-ipa` job) or on your Mac.
- No signed IPA was produced here because no Apple signing credentials exist in this environment.
