<div align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/AppIcon-dark.svg" />
    <source media="(prefers-color-scheme: light)" srcset="./assets/AppIcon.svg" />
    <img src="./assets/AppIcon.svg" alt="Lazo" width="120" />
  </picture>
  <h1>Lazo</h1>
  <p>A lightweight macOS menu bar app and CLI for multi-machine labs and coding agents.</p>
  <p>English · <a href="README_CN.md">中文</a></p>
  <a href="https://github.com/tw93/Lazo/stargazers"><img src="https://img.shields.io/github/stars/tw93/Lazo?style=flat-square" alt="Stars"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue.svg?style=flat-square" alt="License"></a>
  <a href="https://github.com/tw93/Lazo/commits"><img src="https://img.shields.io/github/commit-activity/m/tw93/Lazo?style=flat-square" alt="Commits"></a>
  <a href="https://x.com/HiTw93"><img src="https://img.shields.io/badge/follow-Tw93-red?style=flat-square&logo=x" alt="Twitter"></a>
</div>

> 🚧 Lazo is under active construction and currently iterated in the open from daily use. Prebuilt DMGs and Homebrew Cask will follow once the core settles; for now, build from source with `make install`.

## Why

Lazo means "loop" or "tether" in Spanish. It links your main Mac to the other machines in your lab (Mac mini, test Mac, Windows PC, Linux box) directly from the menu bar and terminal, with no remote daemon, no cloud relay, and no background polling.

It sits alongside [Kaku](https://github.com/tw93/Kaku) for coding, [Mole](https://github.com/tw93/Mole) for Mac cleanup, and [Kami](https://github.com/tw93/Kami) for documents.

## Quick Start

Requires macOS 15 or newer and Xcode / Swift 6 command line tools.

```bash
git clone https://github.com/tw93/Lazo.git
cd Lazo
make install
lazo init
open /Applications/Lazo.app
```

`open /Applications/Lazo.app` automatically scans four local sources on first launch: **Bonjour** (with real mDNS host and IPv4 resolution), **LAN ARP neighbors** (detects Windows RDP `:3389`, Screen Sharing `:5900`, and SSH `:22`), **Tailscale**, and **`~/.ssh/config`**. Check the machines you want and click Add, or click `+` in the menu bar to add/edit any machine without touching JSON. You can also run `lazo init` and `lazo doctor` from the terminal.

**With an AI coding agent**

Install the Lazo skill so Claude Code, Codex, Cursor, and other agents check machine status, respect exclusive device leases, and run remote verification cleanly:

```bash
npx skills add tw93/Lazo -a claude-code codex cursor -g -y
```

## Features

- **1-click native desktop**: Opens Apple Screen Sharing in 60fps High-Performance mode (with a 1-click toggle to standard RFB when connecting to two Macs at once), HiDPI Windows RDP, or SSH in your preferred terminal
- **Zero remote daemon**: Pure SSH, Apple Screen Sharing, RDP, Bonjour, and Tailscale. Nothing to install or maintain on remote machines
- **0.0% idle CPU**: Probes TCP only when you open the popover or run `lazo status`, and reacts to local lease or inbox updates via kernel file watchers (`DispatchSource`)
- **Cross-agent device leases**: `flock`-backed exclusive locks (`lazo lease`) with TTL auto-expiry and exit code `3` on conflict, so concurrent coding agents do not collide on the same build or test machine
- **Clean remote runs**: `lazo run <id> -- <cmd>` packs `HEAD` plus local uncommitted changes via `git bundle`, runs the command in a disposable remote temp directory, streams output live, and cleans up on exit
- **Auto-detected terminals**: Works out of the box with Kaku, Ghostty, WezTerm, iTerm2, and Terminal.app
- **Optional Inbox hook**: Hidden completely when unconfigured. Wire any external cron or triage script via stdin JSON hooks to review and acknowledge alerts straight from the menu bar, with automatic offline queuing

## CLI Reference

```bash
lazo init [--force]                             # Discover LAN + Tailscale hosts -> ~/.config/lazo/config.json
lazo status [--json]                            # Probe devices, latency, active sessions, and leases
lazo open <id> [--rfb|--high-perf]              # Open Screen Sharing, RDP, or SSH terminal
lazo ssh <id> [-- <cmd...>]                     # Open interactive SSH or execute a remote command
lazo lease ensure <id> --minutes 30 --reason "build"
lazo lease check <id>                           # Exit 0 if free or held by self, 3 if held by another agent
lazo lease release <id>                         # Release the device early
lazo lease show [id]                            # Inspect active leases
lazo run <id> -- swift test                     # Sync git snapshot and run cleanly on remote
lazo notify --title "Build failed" --tier act   # Push a local item to inbox.json
lazo inbox [--json]                             # List current inbox items
lazo doctor                                     # Check config, terminal, Screen Sharing, RDP, and Tailscale
```

## Configuration

Lazo reads `~/.config/lazo/config.json` (override with `LAZO_CONFIG`).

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
<summary><strong>Optional Inbox & Ack Hook Protocol</strong></summary>

When `"inbox"` is omitted (or `"enabled": false`), the menu bar shows only your machines. To wire an external triage or monitoring script, add an `"inbox"` block:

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

When you acknowledge an item in the popover, Lazo pipes a JSON object to `ack_command` via `stdin`:

```json
{"id":"item-1","title":"CI failed","status":"done","note":"fixed","raw_keys":["item-1"],"source":"triage","acked_at":"2026-12-13T10:00:00Z"}
```

If `ack_command` exits non-zero (for example when a remote host is offline), Lazo queues the payload to `acks.jsonl` and displays a retry bar until synced.

</details>

## Background

My daily workflow runs across several machines at once: a Mac mini handling CI and background checks, a spare Mac for release testing, and a Windows machine for cross-platform builds. Once I started running multiple Claude Code and Codex sessions in parallel, two annoyances kept repeating: juggling Screen Sharing / RDP windows across LAN IPs, and two agents accidentally stepping on the same test Mac at the same time.

I did not want a heavy control plane, a cloud account, or a daemon installed on every box. Lazo started as a single-file Swift menu bar helper I wrote for myself, then split cleanly into a small Swift core, native menu bar UI, and CLI so anyone with a multi-machine desk or home lab can drop it in and run.

## Support

- The most direct way to support me is getting [Mole for Mac](https://mole.fit), my paid Mac cleanup app
- If Lazo helped you, give it a star, [share it](https://x.com/intent/tweet?url=https://github.com/tw93/Lazo&text=Lazo%20-%20A%20lightweight%20macOS%20menu%20bar%20app%20and%20CLI%20for%20multi-machine%20labs%20and%20coding%20agents.), or open an issue or PR
- I have two cats, TangYuan and Coke, and if Lazo has been helpful to you, feel free to treat them to <a href="https://cats.tw93.fun?name=Lazo" target="_blank">canned food 🥩</a>

These lovely people already did 🐱

<a href="https://cats.tw93.fun?name=Lazo"><img src="https://raw.githubusercontent.com/tw93/sponsors/main/assets/sponsors.svg" width="1000" loading="lazy" /></a>

## License

MIT License. See [LICENSE](LICENSE) for details.
