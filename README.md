# SideLantern Android

English | [简体中文](README.zh-CN.md)

An Android streaming client derived from [Moonlight Android](https://github.com/moonlight-stream/moonlight-android), designed for [SideLantern](https://github.com/Xu-Perry/side-lantern) hosts and compatible with standard [Sunshine](https://github.com/LizardByte/Sunshine) and GameStream hosts.

## Ecosystem

| Component | Repository |
| --- | --- |
| Host (Windows / macOS) + `tsnet-mobile` | [Xu-Perry/side-lantern](https://github.com/Xu-Perry/side-lantern) |
| iOS / iPadOS Client | [Xu-Perry/side-lantern-ios](https://github.com/Xu-Perry/side-lantern-ios) |
| Android Client | [Xu-Perry/sidelantern-android](https://github.com/Xu-Perry/sidelantern-android) |
| Desktop Client (Windows / macOS) | [Xu-Perry/sidelatern-qt](https://github.com/Xu-Perry/sidelatern-qt) |

## Features

- **Display modes**: Primary desktop, secondary display only, and wireless extended display with automatic fallback for standard hosts.
- **Live stream controls**: Hot-switch resolution, frame rate, bitrate, and touch modes (Touchpad, Touchscreen, Native Multi-Touch) without reconnecting; supports portrait and landscape streaming.
- **Streaming keyboard & shortcuts**: Docked shortcut bar with lockable modifiers, custom shortcuts, and one-shot Show Desktop adapted to Windows and macOS hosts.
- **Optional embedded Tailscale**: Built-in userspace Tailscale (`<device>-sl-android`) with P2P/DERP path status and automatic background/network recovery; LAN and external Tailscale continue to work normally.
- **Remote lock-screen unlock & file transfer**: Unlock locked hosts remotely and transfer files with chunked resume over certificate-pinned HTTPS.
- **Localization**: English and Simplified Chinese (`zh-CN`).

## Building

### Prerequisites
- JDK 17+
- Android SDK (compileSdk 37) and Android NDK `29.0.14206865`

### Steps
1. Clone with submodules:
   ```bash
   git clone --recursive https://github.com/Xu-Perry/sidelantern-android.git
   cd sidelantern-android
   ```
2. Build APK (Gradle automatically downloads and verifies `tsnet-mobile.aar` from [SideLantern Releases](https://github.com/Xu-Perry/side-lantern/releases)):
   ```bash
   ./gradlew assembleNonRootDebug
   # or release:
   ./gradlew assembleNonRootRelease
   ```
   Pass `-x fetchTsnetMobileAar` when using a locally built `app/libs/tsnet-mobile.aar`.

## Upstream & License

Derived from [moonlight-stream/moonlight-android](https://github.com/moonlight-stream/moonlight-android) and licensed under the **GNU General Public License v3.0**. See [LICENSE.txt](LICENSE.txt).
