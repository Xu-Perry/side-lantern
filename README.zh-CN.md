# SideLantern

[English](README.md) | 简体中文

面向 **Windows** 和 **macOS** 的低延迟远程桌面与无线副屏串流主机，基于 [Sunshine](https://github.com/LizardByte/Sunshine) 内核，并配备独立的 Electron 桌面管理端。

支持 SideLantern 各端客户端，同时也兼容原版 [Moonlight](https://moonlight-stream.org)。

## 全端生态

| 组件 | 仓库 |
| --- | --- |
| 主机端（Windows / macOS）与 `tsnet-mobile` | [Xu-Perry/side-lantern](https://github.com/Xu-Perry/side-lantern) |
| iOS / iPadOS 客户端 | [Xu-Perry/side-lantern-ios](https://github.com/Xu-Perry/side-lantern-ios) |
| Android 客户端 | [Xu-Perry/sidelantern-android](https://github.com/Xu-Perry/sidelantern-android) |
| 桌面客户端（Windows / macOS） | [Xu-Perry/sidelatern-qt](https://github.com/Xu-Perry/sidelatern-qt) |

## 核心特性

- **双平台主机**：Windows（x64 + MttVDD 虚拟屏）与 macOS（ScreenCaptureKit + VideoToolbox + 虚拟屏）原生采集与硬件编码。
- **多屏模式与热切换**：支持主屏、仅副屏、无线扩展屏，以及串流中实时切换分辨率、帧率和码率。
- **可选内置 Tailscale**：支持用户态 Tailscale 远程直连/中继，不强依赖系统 Tailscale；局域网与外部 Tailscale 照常可用。
- **锁屏直连解锁**：发起串流前自动唤醒休眠屏幕并直接串流 Windows / macOS 锁屏界面，通过客户端键盘即可直接输入密码解锁。
- **双向文件传输**：复用设备配对证书，通过 HTTPS 浏览主机目录并双向收发文件。
- **托盘桌面管理**：管理 PIN 配对、活跃会话、显示器、权限引导与偏好设置，支持中英文和浅色/深色主题。

## 快速开始

- **桌面端开发**：见 [desktop/README.md](desktop/README.md)
- **Windows 安装包**：见 [desktop/installer/README.md](desktop/installer/README.md)
- **macOS 应用与 DMG**：见 [desktop/installer/macos/README.md](desktop/installer/macos/README.md)
- **移动端 `tsnet` 库**：位于 `desktop/native/tsnet-mobile/`，执行 `./build.sh [ios|android|all]` 构建；预编译产物发布在 [GitHub Releases](https://github.com/Xu-Perry/side-lantern/releases)

> 安装版默认使用与原版 Sunshine 相同的串流端口；连接 SideLantern 前请先停止已运行的 Sunshine 服务。

## 上游与协议

基于 [LizardByte/Sunshine](https://github.com/LizardByte/Sunshine) 开发，遵循 **GNU General Public License v3.0** 协议，详见 [LICENSE](LICENSE)。
