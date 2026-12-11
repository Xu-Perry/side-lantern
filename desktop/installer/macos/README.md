# SideLantern macOS Packaging & Migration

## Build Prerequisites (Apple Silicon `arm64`)

Export `MACOSX_DEPLOYMENT_TARGET=15.0` consistently across native builds so compiled binaries match `LSMinimumSystemVersion` and upstream Sunshine / `LizardByte/build-deps` prebuilt FFmpeg (`desktop/installer/macos/build.sh` also defaults `MACOSX_DEPLOYMENT_TARGET` to `15.0`):

1. Build the Sunshine engine (`MACOSX_DEPLOYMENT_TARGET=15.0` and `-DCMAKE_OSX_DEPLOYMENT_TARGET=15.0`, then `cmake --build cmake-build-sidelantern --target sunshine`).
2. Build the native player (`sidelantern-player`):
   ```bash
   MACOSX_DEPLOYMENT_TARGET=15.0 cmake -S player -B cmake-build-player -G Ninja \
     -DCMAKE_BUILD_TYPE=Release \
     -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0
   cmake --build cmake-build-player
   ctest --test-dir cmake-build-player --output-on-failure
   ```
3. Build the embedded Tailscale helper using the Go version in `desktop/native/tsnet/go.mod`:
   ```bash
   cd desktop/native/tsnet
   go test -mod=readonly -race ./...
   CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 MACOSX_DEPLOYMENT_TARGET=15.0 \
     go build -mod=readonly -trimpath -ldflags='-s -w' -o bin/side-lantern-tsnet .
   ```
4. Install Electron (`cd desktop && npm ci`).

## Build Self-Contained `.app` and `.dmg`

Local ad-hoc build (does not require a separate Homebrew installation at runtime):

```bash
desktop/installer/macos/build.sh --skip-codesign
```

The app's declared minimum is macOS 15.0 (matching upstream Sunshine and `LizardByte/build-deps` prebuilt FFmpeg), but bundled Homebrew libraries inherit the build host's macOS version when built on a newer macOS release. `build.sh` prints a warning if any relocated binary, helper, or dylib exceeds `MACOSX_DEPLOYMENT_TARGET`. For genuine `macOS 15.0+` release builds, use the GitHub Actions workflow `.github/workflows/build-macos-installer.yml`, which builds on a `macos-15` runner and verifies every bundled binary, Electron helper, and dylib slice with `otool -arch all -l` (`minos <= 15.0`). If `hdiutil create` reports that a device could not be configured in a sandbox, build the DMG from a regular macOS terminal.

Signed & notarized distribution build:

```bash
desktop/installer/macos/build.sh \
  --sign-identity "Developer ID Application: Your Name (TEAMID)" \
  --notarize-profile "SideLanternNotary"
```

### GitHub Actions Release Build (`macos-15`)

Trigger `.github/workflows/build-macos-installer.yml` via `workflow_dispatch` (with optional `skip_notarization` boolean input):

- Without signing secrets, the workflow builds an ad-hoc signed DMG (`--skip-codesign`), runs all unit tests, verifies Mach-O `minos` compatibility (`<= 15.0` across all slices), generates `SHA256SUMS-macos.txt`, and uploads the artifact.
- Configure `MACOS_CERT_P12_BASE64` and `MACOS_CERT_PASSWORD` (plus optional `MACOS_CODESIGN_IDENTITY`, either name or 40-character SHA-1 hash) to sign with a Developer ID Application certificate imported into an ephemeral keychain.
- Configure either App Store Connect API key secrets (`APPLE_API_KEY_P8_BASE64`, `APPLE_API_KEY_ID`, `APPLE_API_ISSUER_ID`) or Apple ID secrets (`APPLE_ID`, `APPLE_APP_PASSWORD`, `APPLE_TEAM_ID`) to notarize and staple the DMG automatically.

## Profile Migration (`~/.config/sunshine`)

Export existing Sunshine identity, paired Moonlight devices, and application covers (protected by a key stored in macOS Keychain):

```bash
/Applications/SideLantern.app/Contents/MacOS/SideLantern --export-profile "$HOME/.config/sunshine" "$HOME/Desktop/sunshine.slbak"
```

Import into SideLantern's isolated profile:

```bash
/Applications/SideLantern.app/Contents/MacOS/SideLantern --import-profile "$HOME/Desktop/sunshine.slbak"
```

## Automated Smoke Check

```bash
desktop/test/macos-smoke.sh --packaged \
  --app desktop/dist/macos/SideLantern.app/Contents/MacOS/SideLantern \
  --output-dir /tmp/sidelantern-smoke
```

The smoke test uses temporary profiles. It checks a clean launch, a second launch preserving the management credentials and host certificate, and engine cleanup after a forced desktop exit. It does not grant privacy permissions or establish a real stream.

## Manual Acceptance

- Launch from a clean macOS account. Drag the app icon into Screen & System Audio Recording and Accessibility, then use the restart action if prompted. Confirm the permissions update and the next ordinary launch does not request Keychain access.
- For an ad-hoc build, grants can be tied to the build's code hash and stop matching after a rebuild. Drag the currently running bundle from the permission card into System Settings and enable its switch. A grant for another copy with the same name, or under System Audio Recording Only, does not grant this copy screen access. Use a consistent Developer ID identity for distributed builds.
- Pair a Moonlight client and check audio, video, keyboard and mouse, sharing, and unpairing. On iPad, check both main and extended display modes and change resolution, frame rate, and bitrate during a stream.
- On a host without the standalone Tailscale app, sign in from SideLantern and pair and stream from a client on another network. Confirm stopping the host takes the embedded node offline.
- Before release, verify a clean install and existing-profile upgrade on the oldest supported macOS; use a Developer ID identity and validate notarization on a separate machine.
