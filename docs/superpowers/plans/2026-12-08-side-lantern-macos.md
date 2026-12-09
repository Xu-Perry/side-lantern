# SideLantern v1 macOS Implementation Plan

**Goal:** Build the macOS (macOS 14.0+ / Apple Silicon `arm64`) SideLantern host with embedded Sunshine engine, TCC permission onboarding, `CGVirtualDisplay` wireless extend display, live manual video quality switching, and embedded `tsnet` Tailscale networking.

**Architecture:** `SideLantern.app` runs Electron inside the user's Aqua session and supervises an embedded `sunshine` engine binary via `SIDELANTERN_ENGINE_CONFIG_DIR` and authenticated loopback HTTPS, plus an optional `side-lantern-tsnet` Go helper over stdio NDJSON scoped strictly to GameStream ports.

**Spec:** [macOS v1 design](../specs/2026-12-08-side-lantern-macos-design.md)

## Tasks

### Task 0: Environment baseline & macOS engine config isolation
- [x] Initialize git submodules (`third-party/*`) and install required macOS build dependencies (`cmake`, `ninja`, `pkgconf`, `miniupnpc`, `boost`, `icu4c@78`, `openssl@4`, `opus`).
- [x] Support `SIDELANTERN_ENGINE_CONFIG_DIR` override in `platf::appdata()` (`src/platform/macos/misc.mm`).
- [x] Add regression unit test `tests/unit/platform/macos/test_appdata.cpp`.
- [x] Configure and build `sunshine` (`-DSUNSHINE_ENABLE_TRAY=OFF`) and `test_sunshine` in `cmake-build-sidelantern`, and run unit tests + `lb-update-clang-format`.

### Task 1: Electron desktop MVP on macOS
- [x] Abstract platform-specific engine staging/launch/termination in `desktop/lib/profile.cjs`, `desktop/lib/engine.cjs`, and `desktop/lib/engine-worker.cjs`.
- [x] Extend `desktop/lib/sunshine-api.cjs` with `videotoolbox`, macOS display ID validation, and `/api/permissions` + `/api/permissions/request` clients.
- [x] Add macOS PNG cover conversion (`/usr/bin/sips`) in `desktop/lib/cover-image.cjs` and generalize language preference helpers in `desktop/lib/preferences.cjs`.
- [x] Enable `darwin` in `desktop/main.cjs` with Aqua menu bar tray, Dock hide/show on window close/open, standard Edit/Quit app menu, and `openAtLogin` (`openAsHidden: true`).
- [x] Update `desktop/preload.cjs` and `desktop/renderer/*` to display macOS TCC permission status/actions, VideoToolbox encoder options, and platform-neutral wording, plus update `desktop/test/*`.
- [ ] Verify `npm test`, `npm start -- --smoke-test`, and Moonlight streaming (video, Core Audio tap, keyboard/mouse, multi-client share & unpair). CUA Driver and the iPad simulator verified LAN discovery, PIN pairing, video, keyboard/mouse input, and rejection of a revoked pairing. The host initialized the Core Audio tap and Opus; audible playback and multi-client sharing remain unverified.

### Task 2: macOS `CGVirtualDisplay` & wireless display modes
- [x] Implement `src/platform/macos/virtual_display.h` and `src/platform/macos/virtual_display.mm` using `CGVirtualDisplay` with stable display identity and resolution/refresh-rate presets.
- [x] Generalize virtual display target enumeration and `prepare_stream_display` in `src/display_device.*` (`primary` and `extend` supported; `secondary` returns `unsupported_platform`).
- [x] Enable `mode_display` and `stream_mode_list` for `__APPLE__` in `src/nvhttp.cpp`.
- [x] Expose `/api/virtual-display` management route in `src/confighttp.*` and integrate into `desktop/lib/virtual-display.cjs` and renderer UI.
- [x] Add regression tests and verify iPad simulator `primary`/`extend` end-to-end. The trayless host now processes AppKit display events. The regression test asserts actual CoreGraphics modes; CUA Driver verified independent extended desktop video, reconnection, and virtual display removal on disconnect.

### Task 3: Live manual video quality switching (`manual-video`)
- [x] Add runtime `[SCStream updateConfiguration:completionHandler:]` support in `src/platform/macos/sc_capture.{h,mm}`.
- [x] Add `VTPixelTransferSessionRef` scaling fallback in `src/platform/macos/vt_encoder.mm` for transient frame-size mismatches during encoder replacement.
- [x] Enable `supports_manual_video_settings()` and `manual_video_version="1"` for `__APPLE__` in `src/video.cpp` and `src/nvhttp.cpp`.
- [x] Add unit tests and verify live resolution/FPS/bitrate controls over Moonlight on the iPad simulator. The host reconfigured capture to 720p60 and recreated the encoder after the bitrate change; the client showed 12 Mbps. This verifies settings changes, not measured network throughput.

### Task 4: Embedded Tailscale (`side-lantern-tsnet`)
- [x] Implement `desktop/native/tsnet/` Go helper using `tailscale.com/tsnet` with stdio NDJSON control, official browser login (`BrowseToURL`), per-client local UDP sockets, L4 TCP passthrough, and strict 6-port GameStream whitelist (no `47990`).
- [x] Add Sunshine runtime Tailscale IP injection (via management API) so `nvhttp.cpp` returns the Tailscale IP in `<LocalIP>` and `<sessionUrl0>` for matching proxied requests, and clamp RTP `packetsize` in `rtsp.cpp` for 1280 MTU.
- [x] Implement `desktop/lib/tailscale.cjs` and desktop UI controls/status for Remote Access, plus unit/smoke tests.
- [ ] Verify end-to-end pairing and streaming over Tailscale without any standalone Tailscale app installed. *(Go tests passed 5/5, including listener binding to concrete Tailscale UDP addresses; an actual Tailscale login and stream still require an account and a client.)*

### Task 5: Migration, self-contained packaging & release acceptance
- [x] Implement `desktop/lib/macos-backup-storage.cjs` for migrating `~/.config/sunshine` profiles.
- [x] Build `desktop/installer/macos/` packaging script to bundle `SideLantern.app` (relocated `sunshine` + `@rpath`/`@loader_path` dylibs + `side-lantern-tsnet` + `Info.plist` + Hardened Runtime `entitlements.plist`) and create/sign/notarize `.dmg`.
- [x] Run development and packaged smoke tests for clean launch, same-profile relaunch, and forced-exit cleanup. Packaging, image verification, bundle verification, and JS tests (69/69) passed. The native permission crash regression passed; the full C++ suite reported 865 passed, 9 skipped, and the same software HEVC parameter-set test failure seen before the crash fix.
- [ ] Complete the [manual acceptance checklist](../../../desktop/installer/macos/README.md#manual-acceptance), including privacy UI on a clean account, clean install/upgrade on the minimum supported OS, and Developer ID signing/notarization. The local ad-hoc test package contains a macOS 27.2-targeted library and does not establish the 14.0 release baseline.
