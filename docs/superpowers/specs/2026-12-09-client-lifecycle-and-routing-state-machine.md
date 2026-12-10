# SideLantern 客户端生命周期、Tailscale 通道与路由状态流转规范

- **日期**：2026-12-09
- **适用端**：优先落地 iOS（`side-lantern-ios` + `desktop/native/tsnet-mobile`），同步作为 Android 与后续桌面双角色客户端的统一状态模型参考
- **目标**：彻底解决退后台久置回前台后“首页假在线、点击连接失败、必须杀 App 或重进 Tailscale 才能恢复”的问题，并消除首页设备列表在局域网与 Tailscale 之间的显示歧义。

---

## 1. 核心设计原则（三条铁律）

1. **状态解耦**：严格拆开 **App 生命周期**、**Tailscale 通道状态**、**主机可达性与路由** 三个状态机，禁止用单个 `StateOnline` 字段混装“局域网在线 / 假想的 127.0.0.1 在线 / 通道已死”。
2. **诚实状态（严禁假在线）**：任何探测失败的路径绝不允许强行标为 `Online`。通道正在恢复时显式展示 `Reconnecting / Checking`；恢复失败诚实降级为 `Offline` 或 `Error`。
3. **身份与路由分离**：主机以 `uuid` 为唯一身份，同时保留 `lanAddress`、`wanAddress` 和持久化的 `tailscalePeerIp`；“当前走局域网还是走 Tailscale”是动态计算的路由属性，且在 UI 上明确标出，不互相覆盖。

---

## 2. 三层状态机定义

### 2.1 App 生命周期层（iOS / Android 通用）

| 状态 | 触发事件 | 动作 |
|---|---|---|
| `ForegroundActive` | 启动完成 / `DidBecomeActive` | 允许发现与探测；若刚从后台回来则先等待通道恢复 |
| `Inactive` | `WillResignActive`（下拉控制中心、来电等） | 暂停输入；串流保持宽限计时（iOS 60s），**不销毁** Tailscale 通道 |
| `Backgrounded` | `DidEnterBackground` | 停止 mDNS/轮询发现；结束活跃串流（如平台要求）；记录 `backgroundedAt`；通知 `TailscaleManager` 标记当前本地转发与远端路径为 `stale`（**保留** `savedTargetIp / savedTargetUuid` 意图） |
| `Resuming` | `WillEnterForeground` -> `DidBecomeActive` | 先将所有当前走 Tailscale 路由的主机置为 `Checking`（禁止命中旧缓存快路径），触发通道恢复，恢复完成后再重启发现与探测 |

### 2.2 内嵌 Tailscale 通道层（`tsnet-mobile` + `TailscaleManager`）

```text
Stopped ──(enable)──► Starting ──► NeedsLogin / NeedsMachineAuth
   ▲                     │                      │
   │                     ▼                      │ (auth ok)
   │                  Running ◄─────────────────┘
   │                   │   ▲
   │   (foreground /   │   │ (rebind + loopback rebuild + health check ok)
   │    net change /   ▼   │
   │    dial fail)  Recovering ──(light recover fail)──► Full Restart (Stop→Start→SetTarget)
   │                       │                                      │
   └────(disable/logout)───┴──────────────(restart fail)────────► Error (支持一键重试)
```

**关键不变量（杜绝“死通道复用”）**：
1. **Listener 存活监测**：`LoopbackTCPForwarder` 与 `LoopbackUDPForwarder` 各自维护原子 `alive` 标记；只要 `Accept()` 或 `ReadFromUDP()` 返回退出，立刻置为 `alive = false`。
2. **`SetTarget` 绝不跳过已死的转发器**：若同 IP/同端口但存在任意 forwarder `alive == false` 或被标记 `forceRebuild == true`，必须先关闭全部旧 listener，再重新绑定 6 个 `127.0.0.1` 端口。
3. **`Resume()` 统一前台唤醒与自愈接口（新增于 `tsnet-mobile`）**：
   - 步骤 A（轻恢复）：调用 `NetMon.InjectEvent()` + `MagicSock.SetNetworkUp(true)` + `MagicSock.Rebind()` 刷新底层 UDP/DERP/控制面连接；若当前有 `targetIP`，**强制重建** `LoopbackProxy`（关闭旧 socket，重新监听 6 端口并清空 UDP 会话）。
   - 步骤 B（健康校验）：短超时（如 3~4s）查询 `lc.Status(ctx)` 确认 `BackendState == "Running"`；若已有 `targetIP`，通过 `srv.Dial` 做一次轻探活（TCP 握手或 `/serverinfo`）。
   - 步骤 C（自动回退重启）：若步骤 A/B 失败，或后台挂起时间超过阈值导致控制面僵尸，自动执行 `Stop() -> Start() -> SetTarget(savedTargetIP, savedBasePort)`，用户无需杀 App 或手动开关 Tailscale。
4. **网络变化监听（`NWPathMonitor` / Android `ConnectivityManager`）**：Wi-Fi 与蜂窝切换、路由器重拨时同样触发一次防抖后的 `Resume()`。

### 2.3 主机可达性与路由层（单台主机 `uuid`）

每台已知主机维护独立的地址槽位与当前路由判定：
- **持久化地址槽位**：`lanAddress`、`externalAddress`、`ipv6Address`、`tailscalePeerIp`（通过 `uuid <-> {tailscaleIp, peerId, lastHostname}` 持久化，不破坏原版 Moonlight CoreData 表结构）。
- **路由枚举（`HostRoute`）**：
  - `LAN`（局域网可达，默认最高优先级）
  - `TailscaleDirect`（经 Tailscale P2P 直连）
  - `TailscaleRelay`（经 Tailscale DERP 中继，附地区码）
  - `WAN`（手动外部地址/IPv6）
  - `None`（当前不可达）
- **主机状态（`HostState`）**：
  - `Checking`（正在探测或 Tailscale `Recovering`）
  - `Online`（已实测可达，必须附带明确的 `HostRoute`）
  - `Offline`（全部可用路径均不可达）

**路由裁决优先级（每次探测/连接遵循同一规则）**：
1. 先探测 `lanAddress`（超时短，局域网内几十毫秒返回）-> 通则选 `LAN`，不绕 Tailscale。
2. 局域网不通且 Tailscale 已开启：
   - 若 Tailscale 处于 `Starting / Recovering` -> 主机置为 `Checking`，等待通道就绪后自动复测。
   - 若 Tailscale 处于 `Running` 且该主机关联的 `tailscalePeerIp` 在 peer 列表中为 `online`：
     - 若该主机正是当前 `127.0.0.1` 活跃目标 -> 实测 `127.0.0.1` `/serverinfo`；失败时触发一次 `Resume()` 自愈复测，**仍失败则标为 `Offline`**（严禁写死 `StateOnline`）。
     - 若该主机不是当前 `127.0.0.1` 目标 -> 不抢占本地端口，先通过 peer 在线态或轻量 `tsnet.Probe(peerIP, basePort)` 判定为 `Online(Tailscale)`；用户点击时再按需调用 `SetTarget` 切换隧道并校验 `/serverinfo`。
3. 以上都不通，再尝试 `externalAddress / ipv6Address` -> 通则 `WAN`，否则 `Offline`。

---

## 3. 关键场景端到端流转

### 场景 A：退到后台过一段时间再切回前台（本次核心痛点）
1. 退后台：`DiscoveryManager` 停轮询；`TailscaleManager` 标记当前本地转发与远端路由为 `stale`，记录 `backgroundedAt`。
2. 切回前台：`MainFrameViewController` 先把走 Tailscale 路由的主机标为 `Checking`，**禁止此时点卡片走旧的 `appList` 快路径**。
3. `TailscaleManager` 执行 `Resume()`（`InjectEvent + Rebind + 强制重建 127.0.0.1 转发`；不通则自动 `Stop -> Start -> SetTarget`）。
4. 恢复成功后，触发 `DiscoveryWorker` 真实探测 `/serverinfo`：
   - 局域网通 -> 自动切回 `Online · 局域网`；
   - 仅 Tailscale 通 -> 确认转发通畅后标为 `Online · Tailscale (P2P/DERP)`；
   - 确实连不上 -> 诚实标为 `Offline`。
5. 如果用户在第 3 步还没完成时就点了卡片：弹出“正在恢复连接…”，复用进行中的 `Resume + EnsureRoute`，完成后直接进详情/串流，不误报连接失败。

### 场景 B：杀掉 App 后冷启动（不在局域网）
1. 启动加载本地已保存主机 + 持久化的 `uuid <-> tailscalePeerIp` 映射。
2. 若 Tailscale 开关为开启：自动启动 `tsnet`，就绪后拿到最新 peer 列表，匹配已有主机并自动更新为 `Online · Tailscale`。
3. 用户**直接点首页设备卡片**即可自动 `SetTarget(peerIP)` 建立隧道并连接，无需先点「远程」页重选。

### 场景 C：首页设备列表统一与消歧
- **首页设备列表**统一展示所有已知主机（已保存/局域网发现 + Tailscale 在线主机按设备合并去重）。
- **卡片明确展示连接方式标签**：`在线 · 局域网` / `在线 · P2P 直连` / `在线 · DERP 中继` / `重连中…` / `离线`。
- **「远程 (Tailscale)」页**回归其本身职责：管理 Tailscale 开关、登录/退出、查看本机 Tailnet IP、以及发现并添加尚未配对的新 Tailnet 主机（不再承担“每次断联后手动点一次来救活首页”的补丁角色）。

### 场景 D：Wi-Fi 与蜂窝切换 / 从公司回到家（跨网 <-> 局域网）
- 离开家（Wi-Fi 切 5G）：网络变化触发 `Resume()`，局域网探测失败后自动切到该主机的 `Tailscale` 路由。
- 回到家（5G 切家里 Wi-Fi）：`LAN` 探测恢复通过，路由自动切回 `LAN`，不再无谓走 Tailscale 转发。

### 场景 E：串流过程中退后台再回来
- `StreamFrameViewController` 退后台按现有策略安全断开串流并返回主机界面；
- 切回前台后走场景 A 自动恢复 Tailscale 与主机路由，用户再点「进入桌面」即可直接续连。

---

## 4. 跨端接口契约（供 iOS / Android / 桌面端统一复用）

`tsnet-mobile`（以及桌面端 `tsnet`）统一暴露以下能力：
- `Start() / Stop() / Login() / Logout()`
- `Resume() error`：前台/网络变化自愈（`NetMon.InjectEvent` + `MagicSock.Rebind` + 强制重建活跃 `LoopbackProxy`；失败自动回退完整重启）
- `SetTarget(targetIP, basePort) error`：检测 listener 存活，绝不对死 listener 直接返回成功
- `ProbeHost(targetIP, basePort, timeoutMs) error`：直接经 `tsnet.Server.Dial` 做 TCP 探活，不占用 `127.0.0.1` 单槽位转发端口
- `State` 快照新增 `phase: "recovering"`，并携带每个 peer 的 `online / connectionMode / relay`

---

## 5. 回归验证清单（修完必须逐项覆盖）

1. **Go 单元测试（`tsnet-mobile`）**：
   - 模拟 `127.0.0.1` listener 意外关闭后，再次 `SetTarget` 相同 IP 必须重建 listener 且转发恢复通畅。
   - 模拟 `Resume()` 轻恢复成功路径与失败回退重启路径，验证 `targetIP` 和 `targetBasePort` 不丢失。
   - 验证 `ProbeHost` 不会打断当前已建立的另一个 target 的 `127.0.0.1` 转发。
2. **iOS 单元测试**：
   - `DiscoveryWorker` 探测失败绝不再置为 `StateOnline`。
   - 退后台 -> 回前台时，Tailscale 路由主机先变 `Checking`，且 `hostClicked` 不会走过期缓存快路径。
   - 局域网恢复可达时，路由优先级自动切回 `LAN`；局域网不可达时自动切回 `Tailscale`。
3. **真机实测（iPhone / iPad）**：
   - 仅走 Tailscale（关 Wi-Fi 用蜂窝或跨网 Wi-Fi）连接主机成功 -> 退到后台锁屏 3~5 分钟 -> 切回 App -> 观察状态自动从“重连中”变回“在线 · P2P/DERP” -> 直接点卡片进桌面成功（不杀 App、不进远程页）。
   - 杀掉 App 重开（跨网环境）-> 首页直接显示“在线 · Tailscale” -> 直接点击连接成功。
   - 切回同局域网 Wi-Fi -> 首页自动切换为“在线 · 局域网”。
