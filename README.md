# SideLantern

English | [简体中文](README.zh-CN.md)

A low-latency remote desktop and wireless secondary display host for **Windows** and **macOS**, built on [Sunshine](https://github.com/LizardByte/Sunshine) with a dedicated Electron desktop app.

Works with SideLantern clients as well as standard [Moonlight](https://moonlight-stream.org) clients.

## Ecosystem

| Component | Repository |
| --- | --- |
| Host (Windows / macOS) + `tsnet-mobile` | [Xu-Perry/side-lantern](https://github.com/Xu-Perry/side-lantern) |
| iOS / iPadOS Client | [Xu-Perry/side-lantern-ios](https://github.com/Xu-Perry/side-lantern-ios) |
| Android Client | [Xu-Perry/sidelantern-android](https://github.com/Xu-Perry/sidelantern-android) |
| Desktop Client (Windows / macOS) | [Xu-Perry/sidelatern-qt](https://github.com/Xu-Perry/sidelatern-qt) |

## Features

- **Cross-platform host**: Native capture and hardware encoding on Windows (x64, MttVDD virtual display) and macOS (ScreenCaptureKit, VideoToolbox, virtual display).
- **Display modes & live controls**: Primary desktop, secondary display only, and wireless extended display, with live resolution, frame rate, and bitrate switching.
- **Optional embedded Tailscale**: Userspace Tailscale support for remote streaming without installing system Tailscale; LAN and external Tailscale remain fully supported.
- **Lock-screen streaming**: Wakes sleeping displays on stream launch and streams the Windows or macOS lock screen directly so you can unlock with the client keyboard.
- **Bidirectional file transfer**: Browse host drives and transfer files over certificate-pinned HTTPS using existing device pairing.
- **Desktop tray app**: Manage pairing, active sessions, displays, permissions, and settings in English or Simplified Chinese with light/dark theme support.

## Quick Start

- **Desktop app development**: See [desktop/README.md](desktop/README.md).
- **Windows installer**: See [desktop/installer/README.md](desktop/installer/README.md).
- **macOS app & DMG**: See [desktop/installer/macos/README.md](desktop/installer/macos/README.md).
- **Mobile `tsnet` library**: Built from `desktop/native/tsnet-mobile/` via `./build.sh [ios|android|all]`; prebuilt archives are published under [GitHub Releases](https://github.com/Xu-Perry/side-lantern/releases).

> SideLantern uses the same default streaming ports as upstream Sunshine. Stop any existing Sunshine instance before connecting to an installed SideLantern host.

## Upstream & License

Derived from [LizardByte/Sunshine](https://github.com/LizardByte/Sunshine) and licensed under the **GNU General Public License v3.0**. See [LICENSE](LICENSE).
