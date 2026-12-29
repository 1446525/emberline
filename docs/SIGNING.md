# Code signing and secrets

Apple requires every app installed on an iPhone to be signed with a certificate that matches a provisioning profile containing the device (development/ad-hoc) or distribution entitlements (TestFlight/App Store). This repository does **not** contain any Apple credentials, and none were used while building it.

The `iOS IPA` workflow has two build jobs:

- `unsigned-ipa` always produces an unsigned arm64 device build (`Emberline-unsigned.ipa`). It is useful for inspection and for re-signing tools, but iOS will refuse to install it as-is.
- `signed-ipa` runs automatically **only when all required secrets below exist**. Without them, its steps are skipped.

## Required GitHub secrets (repository → Settings → Secrets and variables → Actions)

| Secret | Required | Description |
| --- | --- | --- |
| `IOS_CERT_P12_BASE64` | yes | Base64 of your Apple signing certificate exported as `.p12` (Apple Development for devices or Apple Distribution for TestFlight/App Store). |
| `IOS_CERT_P12_PASSWORD` | yes (can be empty only if the p12 has no password) | Password used when exporting the `.p12`. |
| `IOS_MOBILEPROVISION_BASE64` | yes | Base64 of the `.mobileprovision` file matching the certificate and bundle ID `com.portcaligo.emberline` (or your own bundle ID if you changed `ios/project.yml`). |
| `APPLE_TEAM_ID` | yes | Your 10-character Apple Developer Team ID (see Apple Developer account → Membership). |
| `IOS_PROFILE_SPECIFIER` | no | Name of the provisioning profile as shown in Xcode/Apple Developer. If omitted, the workflow reads the `Name` field from the uploaded profile file. |
| `IOS_EXPORT_METHOD` | no | `app-store-connect` (default), `release-testing`, `debugging`, or legacy `ad-hoc` / `development` / `app-store`. Must match the profile type. |

Create them on macOS/Linux with:

```bash
base64 -i Certificates.p12 | pbcopy            # macOS  → IOS_CERT_P12_BASE64
base64 -i Emberline.mobileprovision | pbcopy   # macOS  → IOS_MOBILEPROVISION_BASE64
# Linux: base64 -w0 Certificates.p12 > cert.b64
```

Freebuff users: add them under **Settings → Project settings → Secrets** so they reach the workflow and never appear in a commit or chat message.

## How to obtain the files

1. Enroll in the Apple Developer Program (paid) or use a free personal team for local Xcode runs only.
2. Register the App ID `com.portcaligo.emberline` (or your own) in the Apple Developer portal, or let Xcode create it automatically with automatic signing.
3. **Certificate:** on your Mac open Keychain Access → Certificate Assistant, or in the Apple Developer portal → Certificates → `+`:
   - *Apple Development* for installing directly on registered devices.
   - *Apple Distribution* for TestFlight/App Store.
   Download the `.cer`, double-click to add it to your login keychain, then export the certificate **with its private key** as `Certificates.p12` (set a password).
4. **Provisioning profile:** in the Apple Developer portal → Profiles → `+`:
   - *iOS App Development* (choose your certificate and register your test devices), or
   - *App Store Connect* / *Ad Hoc* distribution profile (choose your distribution certificate).
   Download the `.mobileprovision`. For the bundle ID to match, either use `com.portcaligo.emberline` or change `PRODUCT_BUNDLE_IDENTIFIER` in `ios/project.yml` before the workflow runs.
5. Add the secrets above to the repository.

## What the workflow does with them

From `.github/workflows/ios.yml`, job `signed-ipa`:

1. Decodes the p12 and mobileprovision from base64 into `$RUNNER_TEMP`.
2. Creates a temporary keychain, imports the p12, allows `codesign` access and installs the profile into `~/Library/MobileDevice/Provisioning Profiles`.
3. Reads the profile name (or uses `IOS_PROFILE_SPECIFIER`).
4. `xcodebuild archive` for `iphoneos` with `DEVELOPMENT_TEAM`, `CODE_SIGN_STYLE=Automatic`, `PROVISIONING_PROFILE_SPECIFIER` and `-allowProvisioningUpdates`.
5. Writes `ExportOptions.plist` with the selected method and `teamID`, then runs `xcodebuild -exportArchive`.
6. Uploads `Emberline-signed.ipa` + SHA-256 as artifact `Emberline-signed-ipa`; the `release` job attaches it to the GitHub Release for `v*` tags.

### Notes for manual signing teams

If your team uses manual signing (common for enterprise or ad-hoc profiles), skip automatic signing and supply an explicit `ExportOptions.plist`:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>ad-hoc</string>
  <key>teamID</key><string>YOURTEAMID</string>
  <key>signingStyle</key><string>manual</string>
  <key>provisioningProfiles</key>
  <dict>
    <key>com.portcaligo.emberline</key>
    <string>Emberline AdHoc Profile</string>
  </dict>
  <key>compileBitcode</key><false/>
  <key>stripSwiftSymbols</key><true/>
</dict>
</plist>
```

and pass `CODE_SIGN_IDENTITY="Apple Distribution: …"` plus `PROVISIONING_PROFILE_SPECIFIER` to `xcodebuild archive`.

### App Store Connect API key (optional)

For automatic signing on CI, Apple sometimes requires an App Store Connect API key (`-authenticationKeyPath`, `-authenticationKeyID`, `-authenticationKeyIssuerID`) so `-allowProvisioningUpdates` can create/update profiles. Add the key as secrets and append those flags to the `archive` and `-exportArchive` commands if your first run reports that it cannot authenticate. The current workflow is set up for the simple case where the App ID, certificate and profile already exist.

## Re-signing the unsigned IPA without secrets

You can install `Emberline-unsigned.ipa` with a personal Apple ID using free tools on your own computer:

- **Sideloadly / AltStore / SideStore** (Windows/macOS): drop the IPA in, sign in with your Apple ID, sign and install.
- **macOS command line:** unzip, `codesign -f -s "Apple Development: you@example.com" --entitlements app.entitlements Emberline.app`, embed your `.mobileprovision` as `Payload/Emberline.app/embedded.mobileprovision`, re-zip as `Payload/` + `.ipa` and install with `ios-deploy` / Apple Configurator / Xcode Devices.
- Free personal teams expire after 7 days; re-sign to renew.

## Honest status

No signing credentials are available in the build environment used to create this repository, so **the signed job and the signed IPA export have not been executed or verified**. Treat the signed workflow as a ready-to-use starting point: run it once with your secrets and check the archive/export logs; adjust `IOS_EXPORT_METHOD` or add the App Store Connect API key flags as described above if Apple's export step asks for them.
