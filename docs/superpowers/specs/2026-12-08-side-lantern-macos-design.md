# SideLantern v1 macOS 主机端设计

## 目标与范围

在 macOS 上通过 `SideLantern.app` 启动并管理内嵌的 Sunshine 原生串流引擎，支持原版 Moonlight 与 SideLantern 客户端配对、共享串流、扩展虚拟副屏、串流中手动画质调节，以及无需独立 Tailscale App 的内置远程组网。

- **首版基线**：macOS 14.0+ / Apple Silicon (`arm64`)。
- **不纳入首版（v1）范围**：文件传输（留到 v2）、Intel (`x86_64`) / Universal2 构建、停用 Mac 内置屏幕的 `secondary`（只连副屏）模式、自建 Headscale 自定义 Control URL UI。

## 架构与进程模型

- **无独立 root 服务，用户会话内直接托管**：macOS 的 ScreenCaptureKit、辅助功能（键鼠注入）与系统音频 Tap 的 TCC 权限按 `.app` Bundle 归属并在当前登录用户的 Aqua GUI 会话中生效。因此 `SideLantern.app`（`CFBundleIdentifier: com.sidelantern.desktop`）将签名后的 `sunshine` 引擎内嵌于 `Contents/Resources/engine/`，由 Electron 主进程拉起并监管。
- **防僵尸与零残留**：退出时优先发送 `SIGTERM`（超时升级 `SIGKILL`）；同时监控父进程存活性（IPC 断开 / stdin EOF），确保 Electron 强杀或崩溃时立即终止引擎及用户态虚拟屏。
- **数据与配置目录隔离**：
  - 用户数据目录：`~/Library/Application Support/SideLantern/`（开发模式可通过 `SIDELANTERN_DATA_DIR` 覆盖）。
  - 引擎配置目录：通过环境变量 `SIDELANTERN_ENGINE_CONFIG_DIR` 指向 `~/Library/Application Support/SideLantern/host/config`，与上游 `~/.config/sunshine` 彻底隔离。
  - 管理凭据：本机管理密码保存在仅当前用户可读写的 `host/management.secret`（`0600`），不在普通启动时访问钥匙串。导出或导入的迁移备份继续使用 macOS 钥匙串保存加密密钥。

## 音视频采集、输入与权限

- **采集与编码**：复用上游 macOS Sunshine 的 ScreenCaptureKit（macOS 14+ 含服务端光标合成，必要时回退 AVFoundation）与原生 `VTCompressionSession`（VideoToolbox H.264 / HEVC 硬件编码，无硬件时回退软件编码）。
- **系统音频**：复用 Core Audio Process Tap（macOS 14+ 免安装 BlackHole 等虚拟声卡），并支持宿主静音控制。
- **输入与手柄**：键鼠通过 CoreGraphics `CGEvent` 注入；手柄沿用上游 `libvirtualhid`，检测到 Virtual HID Broker 时自动启用，未安装时降级提示并保留键鼠和音视频能力。
- **权限引导**：复用引擎既有 `GET /api/permissions` 与 `POST /api/permissions/request`，展示录屏、辅助功能、系统音频与本地网络授权状态，支持跳转设置和拖入 App 图标。当桌面端已获授权但引擎尚未识别时，提示重启引擎。没有独立应用 bundle 的内嵌引擎不查询或请求通知权限。

## 虚拟显示器与无线副屏

- **用户态原生虚拟屏**：在 `src/platform/macos/virtual_display.{h,mm}` 中基于 `CGVirtualDisplay` 创建单一可管理的扩展虚拟显示器，生命周期绑定引擎进程，退出或崩溃后由 WindowServer 自动卸载。固定 `vendorID` / `productID` / `serialNum` 以保持稳定的显示标识与用户排列记忆。
- **无线副屏协议 (`/sidelantern/v1/stream-modes`)**：
  - `primary`：选中当前主显示器。
  - `extend`：若已有独立非主屏或 SideLantern 虚拟屏则直接使用，否则按需创建 `CGVirtualDisplay`（优先应用上次保存的桌面分辨率，默认 `1920×1080@60Hz`），并在最后一路会话结束时销毁临时创建的虚拟屏。
  - `secondary`：由于 macOS 在开盖笔记本上无安全公开接口停用内置屏，首版返回 `available="0"` 且 `reason="unsupported_platform"`。
- **桌面端控制**：通过本地管理接口查询/开关虚拟屏与切换分辨率、刷新率，并可在串流设置中选择默认来源。

## 串流中手动画质调节

- 在 macOS（ScreenCaptureKit + VideoToolbox）路径放开 `supports_manual_video_settings()` 与 `manual_video_version="1"`。
- 在 `sc_capture.mm` 中支持运行期调用 `[SCStream updateConfiguration:completionHandler:]` 动态调整输出宽高与帧率。
- 在 `vt_encoder.mm` 中增加 `VTPixelTransferSessionRef` 硬件缩放兜底，确保 `video.cpp` 替换编码器并复用 `last_image` 预热或切换瞬间残留帧尺寸不一致时平滑过渡，不中断会话和音频并立即产出 IDR 关键帧。

## 内嵌 Tailscale（`side-lantern-tsnet`）

- **纯用户态组网，零独立 App 依赖**：在 `desktop/native/tsnet/` 构建静态 `arm64` Go 辅助进程 `side-lantern-tsnet`（基于 `tailscale.com/tsnet` + gVisor netstack），打入 `SideLantern.app/Contents/Resources/engine/`。不创建系统 `utun` 网卡、无需 root / NetworkExtension、不修改系统路由表，不冲突外部 Tailscale App。
- **最小权限端口白名单**：仅在 Tailscale 节点上监听并向 `127.0.0.1` 转发 SideLantern 的 6 个 GameStream 端口：
  - TCP：`base-5` (47984 HTTPS)、`base` (47989 HTTP)、`base+21` (48010 RTSP)
  - UDP：`base+9` (47998 视频 RTP)、`base+10` (47999 控制 ENet)、`base+11` (48000 音频 RTP)
  - 严格禁止暴露 Sunshine 管理端口（`47990`），不开启 Exit Node / Subnet Router / Tailscale SSH。
- **受控通信与生命周期**：Electron 主进程通过 stdio NDJSON 与 `side-lantern-tsnet` 通信；默认关闭，仅在用户开启远程访问且串流主机运行时上线，停服、退出或父进程异常终止（stdin EOF）时自动下线；状态与密钥独立保存在 `~/Library/Application Support/SideLantern/tailscale/`。
- **登录方式**：采用官方 Tailscale 账号浏览器登录（`BrowseToURL`），支持查看节点名、Tailscale IP、直连/中继状态与一键退出登录。
- **串流协议适配**：
  - `47984/tcp` 采用 L4 透明透传，保留 Sunshine 端到端 mTLS 证书校验；
  - Sunshine 运行时注入活跃 `tailscale_ip`，当回环请求匹配该地址或 MagicDNS `Host` 时，`nvhttp` 的 `<LocalIP>` 与 `<sessionUrl0>` 返回 `tailscale_ip` 而非 `127.0.0.1`；
  - `side-lantern-tsnet` 按远端 `(tsIP, tsPort)` 维护独立本地回环 UDP socket 并调大缓冲区，支持多客户端并发识别；
  - `rtsp.cpp` 对经 Tailscale 的会话将视频 RTP `packetsize` 上限钳制在安全值（`<= 1180` 字节），适配 Tailscale 1280 MTU 防止分片丢包。

## 打包、迁移与验收

- **迁移**：提供 `desktop/lib/macos-backup-storage.cjs`（基于 Keychain/`safeStorage`），支持从 `~/.config/sunshine` 导出/导入主机身份、配对设备与应用列表。
- **分发包**：构建自包含 `SideLantern.app`（重定位所有第三方 dylib 为 `@loader_path` / `@rpath`，零 Homebrew 运行时依赖），完整配置 `Info.plist` 权限描述与 Hardened Runtime `entitlements.plist`，支持 Developer ID 签名、`.dmg` 封装与 `notarytool` 公证装订。
