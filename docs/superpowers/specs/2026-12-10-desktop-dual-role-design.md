# SideLantern 桌面端单应用双向串流详细设计（路线 A：无 Qt 原生播放器）

- **日期**：2026-12-10
- **状态**：实施中（工作区 `feat/desktop-dual-role`）
- **需求来源**：`docs/superpowers/specs/2026-12-09-desktop-dual-role-requirements.md`
- **UI 原型**：`docs/prototypes/desktop-dual-role.html`

## 1. 已拍板架构

- **单应用双角色**：macOS / Windows 共用同一个 Electron 应用，同时支持**主控（连接远程 Mac/Windows）**与**被控（允许其他设备连入本机）**。
- **零 Qt 媒体面（路线 A）**：在仓库内新增纯 C++ 原生子进程 `player/`（产物 `sidelantern-player`），直接复用仓内已有的 `third-party/moonlight-common-c`、`FFmpeg`、`Opus`、`OpenSSL` 及 `SDL2`。macOS 走 VideoToolbox 硬件解码，Windows 走 D3D11VA/DXVA2（带软解兜底）。视频帧与实时键鼠输入不经过 Electron/Web 层。
- **开放兼容**：原版 Moonlight 仍可正常配对与连接 SideLantern 主机；SideLantern 桌面主控端也必须能正常配对与连接原版 Sunshine 主机（`/sidelantern/v1/*` 端点做优雅降级）。

## 2. 跨模块契约

### 2.1 双向 `desktop/native/tsnet` NDJSON 协议

保留既有 `start` / `stop` / `login` / `logout` 命令向后兼容，扩展支持**单节点同时入站（按需）+ 出站（主控代理）**：

- **节点命名**：继续保持 `<hostname>-sl-server` 规范，确保现有 iOS / Android 客户端无需升级即可继续发现桌面端节点。
- **命令（stdin NDJSON）**：
  - `start`：`{type:"start", stateDir, hostname, basePort, hostingEnabled?: boolean}`（未传 `hostingEnabled` 时默认 `true`，兼容旧调用）
  - `set_hosting`：`{type:"set_hosting", enabled: boolean, basePort?: number}` —— 仅在「允许本机被控」开启时监听入站 6 端口白名单；关闭时立即停止入站转发但保持 Tailscale 节点在线供主控出站使用。
  - `refresh_peers`：`{type:"refresh_peers"}` —— 拉取当前 Tailnet 在线节点列表并上报。
  - `probe_host`：`{type:"probe_host", requestId, targetIp, basePort, timeoutMs}` —— 经 `tsnet` 探测远端 TCP `basePort` 可达性。
  - `select_target`：`{type:"select_target", targetIp, basePort}` —— 在本机 `127.0.0.1` 动态分配 6 个回环代理端口（`https`, `http`, `rtsp`, `video`, `control`, `audio`）转发至远端 Tailscale 主机（严禁转发管理端口 `basePort + 1`）。
  - `clear_target`：`{type:"clear_target"}` —— 关闭出站回环代理。
- **事件（stdout NDJSON）**：
  - `status`：既有字段保持不变，新增 `hostingEnabled: boolean`。
  - `peers`：`{type:"peers", peers:[{id, hostname, dnsName, ip, os, online, sideLanternHost}]}`（`sideLanternHost` 根据 `-sl-server` / `-sl-desktop` 后缀判定，同时保留全部在线 peer 供手动连接）。
  - `probe_result`：`{type:"probe_result", requestId, ok, error?}`。
  - `target_ready`：`{type:"target_ready", targetIp, basePort, localPorts:{https, http, rtsp, video, control, audio}}`。
  - `target_cleared`：`{type:"target_cleared"}`。

### 2.2 桌面客户端控制面（`desktop/lib/`）

- `client-identity.cjs`：在 `userData/client/` 生成并持久化客户端 RSA-2048 证书（`client.pem` / `client.key`）与 `uniqueid`。
- `gamestream-client.cjs`：纯 Node.js 实现 Moonlight/Sunshine GameStream 协议与 SideLantern 扩展协议：
  - `fetchServerInfo`（HTTP/HTTPS）、`pair`（完整 5 步 PIN 配对：证书交换 + AES-128-ECB 挑战 + SHA-256 签名验证 + `pairchallenge`）、`unpair`
  - `fetchAppList`、`fetchStreamModes`（`/sidelantern/v1/stream-modes`，404 优雅降级）、`launchApp` / `resumeApp` / `cancelApp`（返回 `rtspSessionUrl`、随机 `riKeyHex`、`riKeyId`）
- `lan-discovery.cjs`：纯 Node.js UDP 组播 mDNS（`224.0.0.251:5353`）发现局域网 `_nvstream._tcp.local` 主机（零额外原生依赖）。
- `client-store.cjs`：持久化远端设备列表、最近连接、客户端串流偏好（分辨率、帧率、码率、编码器、默认显示模式、捕获系统快捷键、鼠标模式、窗口模式）及本机 `allowRemoteControl` 开关（新装默认关闭；升级检测到已有 `host/config/sunshine_state.json` 时自动继承开启）。
- `player-controller.cjs`：负责拉起与托管 `sidelantern-player` 原生子进程，通过 stdin/stdout NDJSON 传递启动参数（严禁在命令行参数中暴露 `riKeyHex` 等密钥）。

### 2.3 原生播放器子进程契约（`sidelantern-player`）

- **启动方式**：Electron 主进程 `spawn(playerBinary, ['--ipc-stdio'])`，通过 stdin 发送单行 JSON 启动指令：
  - `{type:"start", hostAddress, httpPort, httpsPort, rtspSessionUrl, appVersion, gfeVersion, serverCodecModeSupport, width, height, fps, bitrateKbps, codec, riKeyHex, riKeyId, packetSize, captureSystemKeys, fullscreen, title}`
  - 运行期控制：`{type:"stop"}`、`{type:"set_capture_keys", enabled: boolean}`
- **事件输出（stdout NDJSON）**：
  - `{type:"state", phase:"connecting"|"streaming"|"stopped", message?}`
  - `{type:"error", code, message}`
  - `{type:"stats", fps, decodedFps, rttMs, width, height}`

## 3. 分阶段实施计划（在 `feat/desktop-dual-role` worktree 推进）

1. **阶段 1（双向 `tsnet` + 客户端控制面 + 双角色 Electron UI）**
   - 升级 `desktop/native/tsnet` 支持双向入站/出站与完整 Go 单测；
   - 实现 `client-identity` / `gamestream-client` / `lan-discovery` / `client-store` / `player-controller` 及完整 Node 单测；
   - 按原型与需求文档重构 Electron 双角色 UI（左侧 `远程设备 / 本机主机（含状态与配对、串流应用、虚拟显示器、主机设置）/ 客户端设置` + 底部 `应用设置`），补齐中英文 i18n 与渲染层单测。
2. **阶段 2（纯 C++ 无 Qt `sidelantern-player` + 打包接入）**
   - 在 `player/` 实现基于 `moonlight-common-c` + FFmpeg（VideoToolbox / D3D11VA / 软解）+ Opus + SDL2 的原生播放器及 C++ 单测；
   - 打通 Electron → `sidelantern-player` 端到端串流（含局域网与 Tailscale 回环代理、多屏模式与动态参数控制）；
   - 接入 `desktop/installer/macos/build.sh`、`desktop/installer/build.ps1` 与 `.github/workflows/build-windows-installer.yml`。
