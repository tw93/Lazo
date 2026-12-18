<div align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/AppIcon-dark.svg" />
    <source media="(prefers-color-scheme: light)" srcset="./assets/AppIcon.svg" />
    <img src="./assets/AppIcon.svg" alt="Lazo" width="120" />
  </picture>
  <h1>Lazo</h1>
  <p>轻量的 Mac 多机与 Coding Agent 菜单栏工具，零后台驻留，开箱直连</p>
  <p><a href="README.md">English</a> · 中文</p>
  <a href="https://github.com/tw93/Lazo/stargazers"><img src="https://img.shields.io/github/stars/tw93/Lazo?style=flat-square" alt="Stars"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue.svg?style=flat-square" alt="License"></a>
  <a href="https://github.com/tw93/Lazo/commits"><img src="https://img.shields.io/github/commit-activity/m/tw93/Lazo?style=flat-square" alt="Commits"></a>
  <a href="https://x.com/HiTw93"><img src="https://img.shields.io/badge/follow-Tw93-red?style=flat-square&logo=x" alt="Twitter"></a>
</div>

> 🚧 Lazo 目前还在持续建设中，边自用边公开迭代。现阶段暂未提供预编译 DMG 和 Homebrew 安装包，想提前试用的同学可以先通过 `make install` 从源码编译安装。

## 缘起

Lazo 在西班牙语里是“绳结、套索”的意思。它把你主力 Mac 与手边的其他机器（Mac mini、测试 Mac、Windows 电脑、Linux 主机以及接在测试机上的 USB 测试 iPhone）直接系在菜单栏和命令行里，不装远程守护进程，不走云端中继，也不在后台空转。

它和写代码的 [Kaku](https://github.com/tw93/Kaku)、清理 Mac 的 [Mole](https://github.com/tw93/Mole)、做排版的 [Kami](https://github.com/tw93/Kami) 一样，都是为日常研发顺手做的小工具。

## 快速上手

需要 macOS 15 及以上系统，以及 Xcode / Swift 6 命令行工具：

```bash
git clone https://github.com/tw93/Lazo.git
cd Lazo
make install
lazo init
open /Applications/Lazo.app
```

首次打开 `/Applications/Lazo.app` 会自动从四路来源嗅探可用设备：**Bonjour 真实解析**（拿到真实 `.local` 主机名与局域网 IPv4，兼容中文设备名）、**局域网 ARP 邻居快探**（自动发现 Windows RDP `:3389` / Mac 投屏 `:5900` / SSH `:22`）、**Tailscale** 以及 **`~/.ssh/config`**。勾选想要的机器点击加入已选即可直连，后续点顶栏 `+` 或右键设备行就能增删改，无需手写 JSON；命令行用户也可以直接跑 `lazo init` 和 `lazo doctor`。

**配合 AI Coding Agent 使用**

执行一次 `lazo connect`，自动探测本机已安装的 Claude Code、Codex、Antigravity 和 Cursor，一键写入 Lazo 技能（默认走轻量的 CLI + Skill，不给每轮对话增加常驻 MCP 上下文负担）：

```bash
lazo connect --dry-run    # 先预览将写入哪些 Agent
lazo connect              # 一键安装 Skill
lazo connect --with-mcp   # 可选：同时注册按需 stdio MCP（适合无终端的纯对话客户端）
```

也可以直接通过 `npx skills add tw93/Lazo -a claude-code codex cursor -g -y` 安装。

## 特性

- **一键原生远程桌面与 0.0% 待机 CPU**：支持 Apple 60fps 高性能屏幕共享（双 Mac 同连时可一键切回标准 RFB 避免花屏）、HiDPI Windows RDP，以及自动拉起 Kaku、Ghostty、WezTerm、iTerm2 或系统 Terminal 的 SSH。被控机零安装、无后台轮询，仅按需短探测，本地状态变更完全由内核 `DispatchSource` 驱动。
- **能力标签、红线约束与互斥组**：可为每台机器声明 `capabilities`、一句话 `constraints`、`read_only` 以及共享 `lease_group`（例如 8GB 笔记本上让 Windows 构建与 Linux VM 共享一把互斥锁），通过 `lazo guide` 和 `lazo status --json` 直接喂给 Agent。
- **跨 Agent 与跨机器独占租约**：本地 POSIX `flock` 锁配合可选的零服务端跨机 SSH 原子锁中心（`leases_remote`），带 TTL 自动过期，被他人占用时返回退出码 `3`，并支持 `lazo pick --cap linux-ci --lease 20` 一步选机加抢锁。
- **免污染远端运行、唤醒与断点续传**：`lazo run <id> -- <cmd>` 打包 `HEAD` 与本地未提交改动到远端临时目录跑完即清；`lazo wake <id>` 走 WOL / Bonjour 唤醒休眠机器；`lazo push` / `lazo pull` 封装 `rsync --partial` 自动重试；所有动作记入 `lazo history`。
- **无头 USB 手机操控与安全护栏**：`lazo phone` 经 SSH 遥控测试机上的 USB iPhone（不碰宿主机屏幕），内置智能唤醒、安全白名单关系统弹窗、`--diff` 紧凑屏幕差分、`wait-text --any/--gone/--area`、支付/删除/密码屏确定性拦截（退出码 `4`）、可选 `privacy_guard` 金融隐藏与验证码打码，以及 2ms 原生 `lazo check-shot` 防黑屏/坏图校验。
- **可选待办收件箱钩子**：未配置时界面完全隐藏，保持纯设备列表；配置外部脚本后可在菜单栏直接查看、批注，并在断网时自动入队离线重试。

完整的分层控制面、退出码契约与职责边界见 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)。

## 命令行指南

```bash
# 机群状态与 Agent 接入
lazo init [--force]                             # 扫描局域网、Tailscale 与 ~/.ssh/config 生成配置
lazo status [--json]                            # 查看各设备连通性、能力标签、约束与当前租约
lazo guide                                      # 输出 Agent 可直接读取的实时机群名册与规则
lazo pick --cap <tag> [--lease 30] [--json]     # 按能力选出最快空闲机器（可顺手原子抢锁）
lazo connect [--dry-run] [--with-mcp]           # 一键向本机 Claude/Codex/Antigravity/Cursor 安装 Skill
lazo mcp                                        # 按需启动 stdio MCP 服务（无后台常驻进程）

# 远程桌面、远端运行与文件传输
lazo open <id> [--rfb|--high-perf]              # 打开原生屏幕共享、Windows RDP 或 SSH 终端
lazo ssh <id> [-- <cmd...>]                     # 打开交互式 SSH 或直接执行远端命令
lazo run <id> -- swift test                     # 同步当前 git 快照并在远端临时目录干净执行
lazo wake <id> [--timeout 45]                   # 通过 WOL / Bonjour 唤醒休眠机器并等待就绪
lazo push <id> <src...> <remote_dest>           # 断点续传推送文件（rsync --partial 自动重试）
lazo pull <id> <remote_src...> <local_dest>     # 断点续传拉取文件（rsync --partial 自动重试）

# 设备租约锁
lazo lease ensure <id> --minutes 30 --reason "build"
lazo lease check <id>                           # 空闲或本人持有返回 0，被他人占用返回 3
lazo lease release <id>                         # 提前释放设备租约
lazo lease show [id]                            # 查看当前活跃租约

# 无头 USB 手机操控与截图校验
lazo phone ready [com.example.App]              # 仅息屏/锁屏时唤醒、白名单关系统弹窗并拉起 App
lazo phone observe -ocr [--diff]                # 读取控件树 + OCR（--diff 输出相对上次的 +/-/~ 增量）
lazo phone tap-text "设置" [--area x,y,w,h]      # 按文字点击，命中支付/删除等高危按钮返回退出码 4
lazo phone wait-text --any "完成,已保存" [--gone] [--area x,y,w,h] --timeout 15
lazo phone shot home                            # 截取真机画面并自动做防黑屏/白屏校验
lazo check-shot /path/to/shot.png               # 离线 2ms 校验 PNG/JPEG 是否黑屏、白屏或截断坏图

# 流水账、待办与体检
lazo history [--limit 20] [--device <id>]       # 查看近期多机操作流水账
lazo notify --title "构建失败" --tier act        # 向本地 inbox.json 推送一条待办
lazo inbox [--json]                             # 查看当前待办列表
lazo doctor                                     # 检查配置、终端、Screen Sharing、RDP 与 Tailscale 状态
```

**退出码契约**：`0` 成功，`1` 执行报错，`2` 参数错误，`3` 设备已被其他会话租用（不要传 `--force`，等待或换机），`4` 被手机安全护栏拦截（需人工确认后再加 `--allow-risky`）。

## 配置说明

Lazo 默认读取 `~/.config/lazo/config.json`（可通过环境变量 `LAZO_CONFIG` 覆盖）：

```json
{
  "version": 1,
  "terminal": "auto",
  "leases_dir": "~/.local/state/lazo/leases",
  "leases_remote": {
    "ssh_target": "mini",
    "dir": "~/.local/state/lazo/leases"
  },
  "probe_timeout_ms": 1200,
  "devices": [
    {
      "id": "mini",
      "name": "Mac mini",
      "subtitle": "M4 · CI & Builds",
      "icon": "macmini",
      "hosts": [
        { "label": "lan", "address": "192.0.2.10", "port": 22 },
        { "label": "tailscale", "address": "mac-mini.tailnet.ts.net", "port": 22 }
      ],
      "capabilities": ["macos-ci", "heavy-builds"],
      "constraints": "无头构建机，不做交互式鼠标 E2E",
      "remote": {
        "kind": "mac_screen",
        "username": "alice",
        "port": 5900,
        "screen_sharing_mode": "high_perf"
      },
      "ssh": { "user": "alice" },
      "probe_command": ["~/.local/bin/my-tunnel", "route", "192.0.2.10", "22"],
      "verify": { "workdir_root": "/tmp/lazo-runs" }
    },
    {
      "id": "win11",
      "name": "Windows PC",
      "subtitle": "Windows 11 · RDP",
      "icon": "pc",
      "hosts": [
        { "label": "lan", "address": "198.51.100.20", "port": 3389 }
      ],
      "lease_group": "laptop-8g",
      "capabilities": ["windows-x64"],
      "constraints": "8GB 内存：Windows 构建与 Linux VM 不可并行",
      "remote": {
        "kind": "windows_rdp",
        "username": "bob",
        "port": 3389,
        "rdp_scale_percent": 200
      }
    }
  ]
}
```

<details>
<summary><strong>可选的 USB 手机操控配置（<code>phone</code>）</strong></summary>

为了保持 Lazo 零第三方依赖，`lazo phone` 会在插着测试 iPhone 的宿主机上通过 SSH 调度现成的 `iosctl`（例如从开源项目 [DIYgod/pinky](https://github.com/DIYgod/pinky) 编译）。给对应 Mac 加上 `ios` / `phone` 能力标签，或直接补充 `"phone"` 配置块即可：

```json
"phone": {
  "tool_path": "~/bin/iosctl",
  "udid": "00008110-0000000000000000",
  "remote_shots_dir": "/tmp/lazo-shots",
  "privacy_guard": false,
  "blocked_apps": ["com.example.Banking"]
}
```

开启 `"privacy_guard": true` 后，Lazo 会在 `observe` 和 `shot` 中自动隐藏金融/密码类 App、对验证码行打码，并在截屏前后双次 `observe` 校验，防止敏感界面漏图。

</details>

<details>
<summary><strong>可选的跨主机共享租约（<code>leases_remote</code>）</strong></summary>

当你有两台控制端（例如主力 Mac 和 24h 开机的 Mac mini）同时派发 Agent 使用同一台测试 Mac 或虚拟机时，可以把另一台控制端通过 `leases_remote` 指到中心机的锁目录，零服务端共用同一把原子锁：

- **锁中心主机（如 Mac mini）**：直接用本地 `"leases_dir": "~/.local/state/lazo/leases"`，无需配 `leases_remote`。
- **其他控制端（如主力笔记本）**：配置 `"leases_remote": { "ssh_target": "mini", "dir": "~/.local/state/lazo/leases" }`，经 SSH 指向同一目录。

此后任意一端执行 `lazo lease ensure <id>`，另一端再抢同一设备（或同 `lease_group`）会立刻返回退出码 `3`，直到释放或到期。

</details>

<details>
<summary><strong>可选的 Inbox / Ack 外部钩子协议（<code>inbox</code>）</strong></summary>

不配置 `"inbox"`（或设为 `"enabled": false`）时，菜单栏只显示设备列表。如果你有自己的定时巡检或提醒脚本，只需加入 `"inbox"` 字段：

```json
"inbox": {
  "enabled": true,
  "state_file": "~/.local/state/lazo/inbox.json",
  "acks_queue_file": "~/.local/state/lazo/acks.jsonl",
  "pull_command": ["/usr/bin/python3", "~/.config/lazo/my-inbox.py", "pull"],
  "ack_command": ["/usr/bin/python3", "~/.config/lazo/my-inbox.py", "ack"],
  "flush_command": ["/usr/bin/python3", "~/.config/lazo/my-inbox.py", "flush"]
}
```

在菜单栏抽屉里点击处理或填写备注后，Lazo 会将如下 JSON 通过 `stdin` 传给 `ack_command`：

```json
{"id":"item-1","title":"CI failed","status":"done","note":"fixed","raw_keys":["item-1"],"source":"triage","acked_at":"2026-12-13T10:00:00Z"}
```

如果 `ack_command` 退出码非 0（例如远端机器暂未连通），Lazo 会自动把该条记录写入 `acks.jsonl` 并在底部显示重试条，联网后一键补推。

</details>

## 背景

我平时开发经常同时用好几台机器：一台 Mac mini 跑 CI 和定时巡检，一台备用 Mac 接 USB 测试 iPhone 做发版验收，再加上 Windows 笔记本和 Linux 主机。并行开多个 Claude Code / Codex 会话之后，三件烦心事反复出现：切屏幕共享和 RDP 窗口很碎、两个 Agent 偶尔撞在同一台测试机上，以及从主力机跨机器稳稳操作真机测试很折腾。

我不想为了这点事在每台机器上装重型控制面或常驻守护进程，也不想走云端账号。Lazo 最初只是我给自己写的一个菜单栏小工具，用顺手后把私人配置剥离干净，拆成零依赖纯 Swift 核心、原生菜单栏 App 和 CLI 开源出来，给同样有几台测试机或 Home Lab 的开发者直接拿去用。

## 协议

MIT 协议，详见 [LICENSE](LICENSE)。
