# SideLantern Android

[English](README.md) | 简体中文

基于 [Moonlight Android](https://github.com/moonlight-stream/moonlight-android) 定制的 Android 串流客户端，专为 [SideLantern](https://github.com/Xu-Perry/side-lantern) 主机优化，同时兼容标准 [Sunshine](https://github.com/LizardByte/Sunshine) 与 GameStream 主机。

## 全端生态

| 组件 | 仓库 |
| --- | --- |
| 主机端（Windows / macOS）与 `tsnet-mobile` | [Xu-Perry/side-lantern](https://github.com/Xu-Perry/side-lantern) |
| iOS / iPadOS 客户端 | [Xu-Perry/side-lantern-ios](https://github.com/Xu-Perry/side-lantern-ios) |
| Android 客户端 | [Xu-Perry/sidelantern-android](https://github.com/Xu-Perry/sidelantern-android) |
| 桌面客户端（Windows / macOS） | [Xu-Perry/sidelatern-qt](https://github.com/Xu-Perry/sidelatern-qt) |

## 核心特性

- **多屏显示模式**：支持主屏、仅副屏和无线扩展屏，并自动兼容普通 Sunshine 主机。
- **串流中热切换**：不断流实时调整分辨率、帧率、码率和触控模式（触控板、触控屏、原生多点触控），支持横竖屏自由切换。
- **串流键盘与快捷键**：软键盘顶部快捷栏支持修饰键锁定、自定义组合键与一键显示桌面，按 Windows / macOS 主机自动适配。
- **可选内置 Tailscale**：内置用户态 Tailscale（设备名 `<设备名>-sl-android`），展示 P2P/DERP 链路状态并支持退后台与切网自动恢复；局域网与外部 Tailscale 照常可用。
- **远程锁屏解锁与文件传输**：支持远程解锁主机，并通过证书固定 HTTPS 进行支持断点续传的双向文件传输。
- **多语言**：支持简体中文与英文。

## 构建方式

### 环境要求
- JDK 17+
- Android SDK（compileSdk 37）与 Android NDK `29.0.14206865`

### 步骤
1. 拉取代码与子模块：
   ```bash
   git clone --recursive https://github.com/Xu-Perry/sidelantern-android.git
   cd sidelantern-android
   ```
2. 构建 APK（Gradle 会自动从 [SideLantern Releases](https://github.com/Xu-Perry/side-lantern/releases) 下载并校验 `tsnet-mobile.aar`）：
   ```bash
   ./gradlew assembleNonRootDebug
   # 或构建 Release：
   ./gradlew assembleNonRootRelease
   ```
   如使用本地编译的 `app/libs/tsnet-mobile.aar`，可附加 `-x fetchTsnetMobileAar`。

## 上游与协议

基于 [moonlight-stream/moonlight-android](https://github.com/moonlight-stream/moonlight-android) 开发，遵循 **GNU General Public License v3.0** 协议，详见 [LICENSE.txt](LICENSE.txt)。
