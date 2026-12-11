# SideLantern 桌面端单应用双向串流需求记录

- **日期**：2026-12-09
- **状态**：已拍板路线 A（仓内纯 C++ 无 Qt 播放器 `sidelantern-player`），在 `feat/desktop-dual-role` worktree 分阶段实施；详细契约见 `docs/superpowers/specs/2026-12-10-desktop-dual-role-design.md`
- **参考原型**：`docs/prototypes/desktop-dual-role.html`

## 1. 产品目标

- 整个 SideLantern 产品按平台只提供 **4 个 App**：
  - **macOS / Windows**：每台电脑只安装 1 个 SideLantern 应用，同时具备**主控（连接远程电脑）**与**被控（允许其他设备连入）**双角色，支持 Mac 与 Windows 互串，不再分开安装 Server 和 Client。
  - **iOS / Android**：保持纯客户端，支持连接 Mac 和 Windows 主机（不做手机被控）。
- **保持开放兼容**：原版 Moonlight 仍可独立连接 SideLantern 主机，不做强绑定。
- **性能底线**：Electron 只负责控制面 UI（设备列表、配对、设置、主机管理），串流画面与键鼠输入由原生播放器窗口处理，视频帧不经过 Electron/Web 层。

## 2. 架构方向与 Review 结论

### 核心架构边界
- **控制面（Electron + 双向 `tsnet`）**：统一承载设备发现（mDNS）、Tailscale 单节点组网、配对、远端应用/副屏选择、主控设置与被控主机管理。
- **被控引擎**：继续复用现有 Sunshine 原生主机引擎。
- **媒体面（`sidelantern-player` 原生播放器子进程）**：由 SideLantern 主进程传参直接拉起原生 SDL/Metal/D3D11 串流窗口，不经过 Moonlight 首页。

### 已识别的关键风险（动手前必须解决）
1. **彻底“去 Qt 拆播放器”耦合较深**：`sidelatern-qt` 的 `app/streaming` 和 `app/backend` 含 146 处 `#include <Q...>`，直接依赖 `QCoreApplication`/`QGuiApplication`/`QThreadPool`/`QScreen`/`QSvgRenderer` 以及 QtNetwork/mDNS。建议先定死“主进程 -> `sidelantern-player`”的 CLI/IPC 协议，第一版裁剪 QML 只留播放器内核，后续再平滑替换掉 `QtCore`，避免从零重写硬解/渲染/手柄管线。
2. **Tailscale 双向合一与 Windows 主机端补齐**：目前主机端 `desktop/native/tsnet` 仅接入 macOS（入站、后缀 `-sl-server`），客户端 `tsnet` 仅做出站（后缀 `-sl-macos` / `-sl-windows`）。合并为单应用后需整合为**同一个双向 `tsnet` 守护进程**（单次登录、单节点同时支持出站拨号与按需入站监听），并补齐 Windows 主机端支持，同时统一节点命名与可被控探测机制。
3. **补齐应用/副屏选择与串流中控制条**：除「进入桌面」外，需保留远端应用列表、主屏/扩展副屏选择，以及串流窗口内的悬浮控制条（切屏幕、调画质/码率、切换系统快捷键捕获、断开）。

### 原型（`docs/prototypes/desktop-dual-role.html`）待补齐项
对照现有 `desktop/renderer/index.html`，正式界面需补回并理清：
- 保留**串流应用管理**与**虚拟显示器管理**（收进「本机主机」子标签）。
- 拆清**客户端设置**（分辨率、帧率、渲染器/Metal、系统快捷键捕获、鼠标模式）与**主机编码设置**（编码器、码率上限、HEVC/AV1、主机声音）。
- 在「本机主机」补齐**已配对设备列表与撤销配对**。
- 保留左下角**应用设置**（语言、主题、开机自启、日志目录、版本）。
- 完善 **Tailscale 卡片状态**（未登录/浏览器登录/节点 IP/退出登录/错误提示）与手动添加时的**自定义端口**。
- **“允许本机被控”状态持久化与升级迁移**：新装默认关闭，升级老主机时继承原开启状态，并提示关闭窗口会驻留托盘保持被控。

## 3. 启动前待拍板事项

1. **播放器落地策略**：第一版接受“主进程去 Qt + 子进程裁剪复用 `sidelatern-qt` 播放器内核、后续再剥离 `QtCore`”，还是一步到位重写无 Qt 播放器。
2. **最终导航结构**：左侧 `远程设备 / 本机主机（含子标签：状态与配对、串流应用、虚拟显示器、主机设置） / 客户端设置` + 底部 `应用设置`。
