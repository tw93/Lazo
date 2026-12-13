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

Lazo 在西班牙语里是“绳结、套索”的意思。它把你主力 Mac 与手边的其他机器（Mac mini、测试 Mac、Windows 电脑、Linux 主机）直接系在菜单栏和命令行里，不装远程守护进程，不走云端中继，也不在后台空转。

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

首次打开 `/Applications/Lazo.app` 会自动从四路来源嗅探可用设备：**Bonjour 真实解析**（拿到真实 `.local` 主机名与局域网 IPv4，兼容中文设备名）、**局域网 ARP 邻居快探**（自动发现 Windows RDP `:3389` / Mac 投屏 `:5900` / SSH `:22`）、**Tailscale** 以及 **`~/.ssh/config`**。勾选想要的机器点「加入已选」即可直连，后续点顶栏 `+` 或右键设备行就能增删改，无需手写 JSON；命令行用户也可以直接跑 `lazo init` 和 `lazo doctor`。

**配合 AI Coding Agent 使用**

安装 Lazo 技能后，Claude Code、Codex、Cursor 等 Agent 在操作共享机器前会自动检查在线状态、遵守设备租约锁，并用干净的远程快照跑构建测试：

```bash
npx skills add tw93/Lazo -a claude-code codex cursor -g -y
```

## 特性

- **一键原生远程桌面**：支持 Apple 60fps 高性能屏幕共享（同时连两台 Mac 时可一键切到标准 RFB 避免花屏）、HiDPI Windows RDP，以及自动拉起本机终端的 SSH
- **被控机零安装**：纯 SSH、原生 Screen Sharing、RDP、Bonjour 和 Tailscale，不在远程机器上塞任何 agent 或守护进程
- **常驻 0.0% CPU**：仅在点开菜单栏或执行 `lazo status` 时做短 TCP 探测，本地状态变更完全靠内核文件监听（`DispatchSource`）驱动
- **跨 Agent 设备租约锁**：基于 POSIX `flock` 的独占锁（`lazo lease`），自带 TTL 过期清理，被其他会话占用时返回退出码 `3`，避免多个并发 Agent 同时踩坏同一台测试机
- **免污染远程构建**：`lazo run <id> -- <cmd>` 自动用 `git bundle` 打包 `HEAD` 和本地未提交改动，传到远端临时目录执行并实时流式输出，退出即清场
- **终端自动适配**：开箱自动识别 Kaku、Ghostty、WezTerm、iTerm2 与系统 Terminal
- **可选待办收件箱钩子**：未配置时界面完全隐藏，保持纯设备列表；配置外部脚本后可在菜单栏直接查看、批注并支持断网离线重试队列

## 命令行指南

```bash
lazo init [--force]                             # 扫描局域网与 Tailscale 并生成 ~/.config/lazo/config.json
lazo status [--json]                            # 查看各设备连通性、延迟、已连会话与当前租约
lazo open <id> [--rfb|--high-perf]              # 打开原生屏幕共享、Windows RDP 或 SSH 终端
lazo ssh <id> [-- <cmd...>]                     # 打开交互式 SSH 或直接执行远端命令
lazo lease ensure <id> --minutes 30 --reason "build"
lazo lease check <id>                           # 空闲或本人持有返回 0，被他人占用返回 3
lazo lease release <id>                         # 提前释放设备租约
lazo lease show [id]                            # 查看当前活跃租约
lazo run <id> -- swift test                     # 同步当前 git 快照并在远端临时目录干净执行
lazo notify --title "构建失败" --tier act        # 向本地 inbox.json 推送一条待办
lazo inbox [--json]                             # 查看当前待办列表
lazo doctor                                     # 检查配置、终端、Screen Sharing、RDP 与 Tailscale 状态
```

## 配置说明

Lazo 默认读取 `~/.config/lazo/config.json`（可通过环境变量 `LAZO_CONFIG` 覆盖）：

```json
{
  "version": 1,
  "terminal": "auto",
  "leases_dir": "~/.local/state/lazo/leases",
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
      "remote": {
        "kind": "mac_screen",
        "username": "alice",
        "port": 5900,
        "screen_sharing_mode": "high_perf"
      },
      "ssh": { "user": "alice" },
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
<summary><strong>可选的 Inbox / Ack 外部钩子协议</strong></summary>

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

我平时开发经常同时用好几台机器：一台 Mac mini 跑 CI 和定时巡检，一台备用 Mac 做发版测试，再加上一台 Windows 电脑跑跨平台构建。并行开多个 Claude Code / Codex 会话之后，最烦的两件事反复出现：切屏幕共享和 RDP 窗口很碎，以及两个 Agent 偶尔同时抢同一台测试机。

我不想为了这点事在每台机器上装重型控制面或常驻守护进程，也不想走云端账号。Lazo 最初只是我给自己写的一个菜单栏小工具，用顺手后把私人配置剥离干净，拆成纯 Swift 核心、菜单栏 App 和 CLI 开源出来，给同样有几台测试机或 Home Lab 的开发者直接拿去用。

## 支持

- 最直接的支持方式是购买我制作的 Mac 付费清理工具 [Mole for Mac](https://mole.fit)
- 如果 Lazo 对你有帮助，欢迎给它一个 Star、[分享推荐](https://x.com/intent/tweet?url=https://github.com/tw93/Lazo&text=Lazo%20-%20A%20lightweight%20macOS%20menu%20bar%20app%20and%20CLI%20for%20multi-machine%20labs%20and%20coding%20agents.)，或提交 Issue 与 PR
- 我养了两只猫，汤圆和可乐，如果 Lazo 让你觉得好用，欢迎投喂她们一顿 <a href="https://cats.tw93.fun?name=Lazo" target="_blank">罐头 🥩</a>

这些可爱的小伙伴已经投喂过了 🐱

<a href="https://cats.tw93.fun?name=Lazo"><img src="https://raw.githubusercontent.com/tw93/sponsors/main/assets/sponsors.svg" width="1000" loading="lazy" /></a>

## 协议

MIT 协议，详见 [LICENSE](LICENSE)。
