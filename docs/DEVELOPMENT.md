# TeachLens — Developer Guide

Building, testing, signing and releasing TeachLens. For installation and usage see the [README](../README.md).

## Architecture

| Folder | What it does |
|---|---|
| `Sources/TeachLensCore/App, Core, Overlay, Annotations, Capture, Settings, Hotkeys` | Inherited from ZoomIt for Mac: zoom, live zoom, drawing, snip/OCR, recording, panorama, break timer, DemoType/DemoMirror |
| `Sources/TeachLensCore/Keystroke/` | Swift port of Keyviz: event tap, key maps, Keyviz state machine, pill HUD (Liquid Glass on macOS 26), Windows equivalents, settings pane |
| `Sources/TeachLensCore/Spotlight/` | Spotlight, cursor highlight |
| `Sources/TeachLensCore/Captions/` | Live captions (Speech framework), transcript and SRT/VTT export |
| `Sources/TeachLensCore/Modes/` | Course-mode presets |
| `Sources/TeachLensCore/SelfTest/` | `swift run TeachLensSelfTest` checks (no window server needed for most); compiled in debug builds only, so none of it ships |
| `Legacy/keyviz/` | Original Keyviz (Tauri) source kept as the porting reference |

## CI and releases

- `.github/workflows/build.yml` runs on every push/PR on macos-15 and macos-26: build, self-test, release build + DMG, then an install smoke test (install to /Applications, launch, single-instance check, logs, crash reports, screenshot).
- `.github/workflows/release.yml`: change `VERSION` on main (or push a tag `vX.Y.Z`) to build a universal `TeachLens.app` and publish `TeachLens-X.Y.Z.dmg` on GitHub Releases.

## Build, Test, Run

```sh
swift build
swift run TeachLensSelfTest
swift run TeachLens
```

The self-test covers viewport math, annotation lifecycle/rendering, settings persistence, and panorama stitcher regressions.

Run the sandbox product-surface tests with the App Store compiler condition:

```sh
swift run -Xswiftc -DTEACHLENS_APP_STORE TeachLensSelfTest
```

Launch at login requires running TeachLens as an app bundle so macOS attributes the login item to TeachLens instead of the host process used for development. Build the bundle with:

```sh
zsh Scripts/build-app.sh
open ".build/TeachLens (Dev).app"
```

The contributor build is named `TeachLens (Dev).app` (bundle id `io.github.fw1201.teachlens.dev`) so it stays distinct from an installed official `TeachLens.app` in the Screen Recording list. See [Bundle identity](#bundle-identity-dev-vs-official) below.

## Distributing To Testers

Testers should run the bundled app, not `swift run`. Build a release app bundle:

```sh
zsh Scripts/build-app.sh release
```

Local bundles default to version `1.0`. Set `TEACHLENS_VERSION` to stamp a
specific version. `CFBundleShortVersionString` gets its numeric part, and
`CFBundleVersion` a build number that grows with every release, pre-releases
included (`1.3.0-beta.10` is `10300.210`, `1.3.0` is `10300.900`):

```sh
TEACHLENS_VERSION=1.2.0 zsh Scripts/build-app.sh release
defaults read "$PWD/.build/TeachLens (Dev).app/Contents/Info" CFBundleShortVersionString
defaults read "$PWD/.build/TeachLens (Dev).app/Contents/Info" CFBundleVersion
```

GitHub Actions supplies `TEACHLENS_VERSION` from `VERSION`, a release tag, or
the manual workflow input. Values must contain two or three numeric components,
such as `1.2` or `1.2.0`; malformed values fail before compilation or signing.

## Signing and notarization (prepared, not in use yet)

Releases are ad-hoc signed until the Developer ID Application certificate
exists. Only the account holder can create it.

On the owner's Mac, once the certificate is in the keychain:

1. Store the sign-in for Apple's notary service once. It asks for an
   app-specific password: `xcrun notarytool store-credentials teachlens`
2. Build with `TEACHLENS_SIGN_IDENTITY="Developer ID Application: … (TEAMID)"`,
   `TEACHLENS_VERSION="$(cat VERSION)"` and `zsh Scripts/build-app.sh release`.
   The bundle id stays `io.github.fw1201.teachlens`.
3. With the same identity and `TEACHLENS_NOTARY_PROFILE=teachlens`:
   `zsh Scripts/notarize.sh .build/TeachLens.app "TeachLens X" .build/TeachLens-X.dmg`.
   It checks the signature, notarizes and staples both the app and the DMG.

On GitHub, set the repository variable `TEACHLENS_NOTARIZE` to `true` and add
the secrets `DEVELOPER_ID_IDENTITY`, `DEVELOPER_ID_CERTIFICATE_BASE64`,
`DEVELOPER_ID_CERTIFICATE_PASSWORD`, `APPLE_ID`, `APPLE_TEAM_ID` and
`APPLE_APP_PASSWORD`. With the first notarized release, replace step 3 of the
install section in the README, its first FAQ entry, and the requirements table
with the text in `docs/plans/2026-12-30-release-readiness.md`.

The release workflow skips a version that is already published, so a release
made by hand is not built again.

## Build Variants

The script supports an unsandboxed build and an experimental sandboxed build.
The project distributes through GitHub Releases; the `appstore` flag does not
mean that an App Store release exists.

| Variant | Product surface |
| --- | --- |
| `homebrew` (script default) | Unsandboxed, including DemoType; this name is a build flag, not a published Homebrew distribution |
| `appstore` | Experimental App Sandbox surface; DemoType is compiled out |

`TEACHLENS_DISTRIBUTION` selects the build surface and defaults to `homebrew`, preserving
the existing local build command. `TEACHLENS_BUILD_NUMBER` independently stamps a
numeric `CFBundleVersion` when a specific local value is needed.

```sh
# Existing contributor/Homebrew behavior
zsh Scripts/build-app.sh release

# Explicit Homebrew variant
TEACHLENS_DISTRIBUTION=homebrew TEACHLENS_BUILD_NUMBER=101 \
  zsh Scripts/build-app.sh release

# Sandboxed local prototype (still uses the separate contributor identity)
TEACHLENS_DISTRIBUTION=appstore TEACHLENS_BUILD_NUMBER=101 \
  zsh Scripts/build-app.sh release
```

The App Store variant uses security-scoped bookmarks for the selected break
sound, break background, and automatic snip folder. Re-select a resource in
Settings if macOS reports that its authorization can no longer be restored.
Screen recording remains controlled by macOS privacy consent and has no app
entitlement. 

By default this produces `.build/TeachLens (Dev).app` with the app icon, bundled resources, and an `Info.plist` declaring the microphone, Speech Recognition, and camera usage descriptions. `release` builds are **Universal** (Apple Silicon + Intel) by default; `debug` builds are native to the build machine for speed. Override the architectures with `TEACHLENS_ARCHS` (e.g. `TEACHLENS_ARCHS=arm64`). A Universal build routes through Xcode's build system, so it requires a **full Xcode** install — with only the Command Line Tools the script warns and falls back to a native build. The build summary prints the resulting architectures.

### Create and install a local development DMG

Build the Universal development app, stage it with an Applications shortcut, and create a compressed disk image using macOS's built-in `hdiutil`:

```sh
zsh Scripts/build-app.sh release

STAGE="$(mktemp -d)"
ditto ".build/TeachLens (Dev).app" "$STAGE/TeachLens (Dev).app"
ln -s /Applications "$STAGE/Applications"
hdiutil create \
  -volname "TeachLens Dev" \
  -srcfolder "$STAGE" \
  -ov -format UDZO \
  ".build/TeachLens-Dev.dmg"
rm -rf "$STAGE"

hdiutil verify ".build/TeachLens-Dev.dmg"
open ".build/TeachLens-Dev.dmg"
```

Drag **TeachLens (Dev)** to the Applications shortcut in the mounted image, then launch the installed copy:

```sh
open "/Applications/TeachLens (Dev).app"
```

A `.dmg` is a disk image, not an executable; use `open path/to/file.dmg` rather than invoking the path directly. Keep local builds under the development name and bundle ID so they do not collide with the GitHub release's privacy (TCC) grants.

### Bundle identity: dev vs. official

`Scripts/build-app.sh` normally picks the bundle identity from the signing identity. The GitHub release workflow explicitly overrides the name and bundle ID while using the default ad-hoc signature, so the currently published release is not Developer ID signed or notarized. Privacy (TCC) grants depend on the bundle id **and** code-signing requirement; an ad-hoc rebuild may require permissions to be granted again.

- **Contributor / ad-hoc build (default):** app bundle `TeachLens (Dev).app`, bundle id `io.github.fw1201.teachlens.dev`, display name “TeachLens (Dev)”, ad-hoc signed. Both the distinct file name and bundle id keep it separate from an installed official `TeachLens.app`, so its Screen Recording grant is its own row in System Settings and the two never clobber each other.
- **Optional Developer ID build:** pass a real Developer ID identity to use the canonical `io.github.fw1201.teachlens` id with that signature:

  ```sh
  TEACHLENS_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
    zsh Scripts/build-app.sh release
  ```

Override fields with `TEACHLENS_SIGN_IDENTITY`, `TEACHLENS_BUNDLE_ID`, and `TEACHLENS_DISPLAY_NAME`. A consistent Developer ID signature can provide a stable designated requirement across updates; the current ad-hoc GitHub release does not have that property.

### Entitlements (camera, microphone, and Speech Recognition)

`build-app.sh` signs with camera and audio-input entitlements. The restricted `com.apple.developer.speech-recognition` entitlement needs a provisioning profile, so it is removed from ad-hoc builds (otherwise macOS refuses to launch the app); outside the sandbox, speech recognition only needs the Info.plist usage description. Screen Recording is pure TCC and needs no entitlement. Verify on the first signed build with `codesign -d --entitlements :- TeachLens.app`.

### Signing options

- **Distributing widely (recommended):** sign with a Developer ID Application certificate, notarize with Apple, and staple the ticket, then zip or wrap the app in a `.dmg`:

  ```sh
  TEACHLENS_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
    zsh Scripts/build-app.sh release
  ditto -c -k --keepParent .build/TeachLens.app TeachLens.zip
  xcrun notarytool submit TeachLens.zip --apple-id you@example.com \
    --team-id TEAMID --password APP_SPECIFIC_PASSWORD --wait
  xcrun stapler staple .build/TeachLens.app
  ```

  A notarized app opens with a normal double-click and keeps its Screen Recording permission across updates.

- **Quick internal testing (unsigned/ad-hoc):** use the development identity and `TeachLens-Dev.dmg` procedure above. If another Mac downloads the unnotarized DMG, Gatekeeper may block it. After copying the app to `/Applications`, testers can clear the quarantine flag:

  ```sh
  xattr -dr com.apple.quarantine "/Applications/TeachLens (Dev).app"
  open "/Applications/TeachLens (Dev).app"
  ```

  Note that rebuilding an ad-hoc/unsigned app can reset its Screen Recording permission, so testers may need to re-grant it after an update.

### First run

1. Move `TeachLens (Dev).app` (local testing) or `TeachLens.app` (official release) to `/Applications` and open it. It runs as a menu-bar item (no Dock icon).
2. macOS prompts for **Screen Recording** the first time a capture feature is used; enable the matching **TeachLens (Dev)** or **TeachLens** row in System Settings ▸ Privacy & Security ▸ Screen Recording, then relaunch that same app.
3. **Microphone** and **Speech Recognition** are requested when snip dictation is enabled; **Microphone** and **Camera** are otherwise requested only when their recording options are enabled.
4. Use the menu-bar icon or the default hotkeys above to drive the app, and the Settings dialog to customize shortcuts and behavior.

### Clear stale Screen Recording permissions

macOS privacy permissions (TCC) are tied to both an app's bundle identifier and its code-signing requirement. After replacing an ad-hoc build, System Settings can show **TeachLens** as enabled while macOS rejects the newly installed build. Typical symptoms are:

- `Control+1` repeatedly opens Screen Recording settings even though TeachLens is enabled.
- Closing the permission dialog and pressing `Control+1` again does nothing.
- A newly installed, correctly signed build still cannot capture the screen.

Reset only the Screen Recording record for the identity you are running. This removes the stale grant; it does not uninstall the app or clear TeachLens settings.

For the GitHub release `/Applications/TeachLens.app`:

```sh
pkill -f "/Applications/TeachLens.app/Contents/MacOS/TeachLens" 2>/dev/null || true
tccutil reset ScreenCapture io.github.fw1201.teachlens

LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
"$LSREGISTER" -f "/Applications/TeachLens.app"
open "/Applications/TeachLens.app"
```

For the local **development** `/Applications/TeachLens (Dev).app`:

```sh
pkill -f "/Applications/TeachLens (Dev).app/Contents/MacOS/TeachLens" 2>/dev/null || true
tccutil reset ScreenCapture io.github.fw1201.teachlens.dev

LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
"$LSREGISTER" -f "/Applications/TeachLens (Dev).app"
open "/Applications/TeachLens (Dev).app"
```

After relaunching:

1. Press `Control+1` once to request Screen Recording access.
2. Enable the matching **TeachLens** or **TeachLens (Dev)** row in System Settings.
3. Use macOS's **Quit & Reopen** button, or quit and reopen that same app manually.
4. Press `Control+1` again.

Static zoom requires **Screen Recording** only. Microphone and Camera permissions are unrelated unless their optional recording features are enabled. If the problem immediately returns after the reset, verify that the installed app has the expected identity:

```sh
codesign -dv --verbose=2 "/Applications/TeachLens.app" 2>&1 \
  | grep -E "Identifier=|Authority=Developer ID Application|TeamIdentifier="
```

The GitHub release should report identifier `io.github.fw1201.teachlens`; the current workflow signs ad hoc, so a Developer ID authority is not expected. Keep local builds separate as `TeachLens (Dev).app` with identifier `io.github.fw1201.teachlens.dev`.
