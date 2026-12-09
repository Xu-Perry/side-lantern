# SideLantern macOS Packaging & Migration

## Build Prerequisites (Apple Silicon `arm64`)

1. Build the Sunshine engine (`cmake --build cmake-build-sidelantern --target sunshine`).
2. Build the embedded Tailscale helper using the Go version in `desktop/native/tsnet/go.mod`:
   ```bash
   cd desktop/native/tsnet
   go test -mod=readonly ./...
   go build -mod=readonly -o bin/side-lantern-tsnet .
   ```
3. Install Electron (`cd desktop && npm ci`).

## Build Self-Contained `.app` and `.dmg`

Local ad-hoc build (does not require a separate Homebrew installation at runtime):

```bash
desktop/installer/macos/build.sh --skip-codesign
```

The app's declared minimum is macOS 14.0, but bundled libraries can require a newer macOS. Before distributing a build, check the minimum OS of its native dependencies and test on a clean machine running the minimum supported version. The local macOS 27.2.1 build contains a miniupnpc library targeting macOS 27.2; it is not a macOS 14-compatible release. If `hdiutil create` reports that a device could not be configured in a sandbox, build the DMG from a regular macOS terminal.

Signed & notarized distribution build:

```bash
desktop/installer/macos/build.sh \
  --sign-identity "Developer ID Application: Your Name (TEAMID)" \
  --notarize-profile "SideLanternNotary"
```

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
