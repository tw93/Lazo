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

Lazo means "loop" or "tether" in Spanish. It links your main Mac to the other machines in your lab (Mac mini, test Mac, Windows PC, Linux box, and USB test iPhones) directly from the menu bar and terminal, with no remote daemon, no cloud relay, and no background polling.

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

On first launch, `Lazo.app` scans four local sources: **Bonjour** (with real mDNS host and IPv4 resolution), **LAN ARP neighbors** (detects Windows RDP `:3389`, Screen Sharing `:5900`, and SSH `:22`), **Tailscale**, and **`~/.ssh/config`**. Pick the machines you want and click Add, or click `+` in the menu bar to manage devices without touching JSON. You can also run `lazo init` and `lazo doctor` from the terminal.

**With AI coding agents**

Run `lazo connect` once to auto-detect Claude Code, Codex, Antigravity, and Cursor on your Mac and install the Lazo skill (CLI-first, zero permanent MCP prompt overhead):

```bash
lazo connect --dry-run    # Preview what will be installed
lazo connect              # Install Skill across detected agents
lazo connect --with-mcp   # Optional: also register on-demand stdio MCP (for shell-less clients)
```

Or install the skill directly via `npx skills add tw93/Lazo -a claude-code codex cursor -g -y`.

## Features

- **Native 1-click desktop & 0.0% idle CPU**: Opens Apple Screen Sharing in 60fps High-Performance mode (with a 1-click RFB toggle for dual-Mac sessions), HiDPI Windows RDP, or SSH in Kaku, Ghostty, WezTerm, iTerm2, or Terminal.app. No remote daemon and no polling timers: probes run only on demand, and local updates use kernel `DispatchSource` watchers.
- **Fleet capabilities, constraints & mutex groups**: Tag each machine with `capabilities`, one-line `constraints`, `read_only`, and a shared `lease_group` (for example, keeping a Windows host and its Linux VM mutually exclusive on an 8GB laptop), exposed via `lazo guide` and `lazo status --json`.
- **Cross-agent & cross-machine leases**: Local POSIX `flock` locks plus optional zero-daemon cross-machine SSH atomic leases (`leases_remote`) with TTL auto-expiry and `exit 3` on conflict, paired with one-step capability routing (`lazo pick --cap linux-ci --lease 20`).
- **Clean remote runs, wake & resumable transfers**: `lazo run <id> -- <cmd>` ships `HEAD` plus local uncommitted edits via `git bundle` and cleans up on exit; `lazo wake <id>` wakes sleeping boxes via WOL / Bonjour; `lazo push` and `lazo pull` wrap `rsync --partial` with retries; every action logs to `lazo history`.
- **Headless USB phone control & safety guard**: `lazo phone` drives USB test iPhones over SSH without touching the host Mac's screen, adding smart wake, safe alert dismissal, compact `--diff` screen deltas, `wait-text --any/--gone/--area`, deterministic payment/destructive/credential blocks (`exit 4`), optional `privacy_guard` OTP masking, and native ~2ms `lazo check-shot` blank/corrupt frame validation.
- **Optional Inbox hook**: Hidden completely when unconfigured. Wire any external cron or triage script via stdin JSON hooks to review and acknowledge alerts from the menu bar, with automatic offline queuing.

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the layered control plane, exit code contract, and explicit scope boundaries.

## CLI Reference

```bash
# Fleet & Agents
lazo init [--force]                             # Discover LAN + Tailscale + SSH hosts -> config.json
lazo status [--json]                            # Probe devices, capabilities, constraints, and leases
lazo guide                                      # Print agent-ready fleet roster, constraints, and rules
lazo pick --cap <tag> [--lease 30] [--json]     # Pick fastest online free device (+ optional lease)
lazo connect [--dry-run] [--with-mcp]           # Install Skill for local coding agents (+ optional MCP)
lazo mcp                                        # Run on-demand stdio MCP server (no background daemon)

# Remote Desktop, Runs & Transfers
lazo open <id> [--rfb|--high-perf]              # Open Screen Sharing, RDP, or SSH terminal
lazo ssh <id> [-- <cmd...>]                     # Open interactive SSH or execute a remote command
lazo run <id> -- swift test                     # Sync git snapshot and run cleanly on remote
lazo wake <id> [--timeout 45]                   # Wake a sleeping machine (WOL / Bonjour) and wait
lazo push <id> <src...> <remote_dest>           # Resumable rsync push with automatic retry
lazo pull <id> <remote_src...> <local_dest>     # Resumable rsync pull with automatic retry

# Exclusive Leases
lazo lease ensure <id> --minutes 30 --reason "build"
lazo lease check <id>                           # Exit 0 if free/held by self, 3 if held by another agent
lazo lease release <id>                         # Release the device early
lazo lease show [id]                            # Inspect active leases

# Headless USB Phone & Screenshot Check
lazo phone ready [com.example.App]              # Smart-wake, safely dismiss blocking alerts, launch app
lazo phone observe -ocr [--diff]                # Read tree + OCR (or compact +/-/~ diff vs last read)
lazo phone tap-text "Settings" [--area x,y,w,h] # Tap by label; exits 4 on risky payment/delete labels
lazo phone wait-text --any "Done,Saved" [--gone] [--area x,y,w,h] --timeout 15
lazo phone shot home                            # Capture screenshot + validate non-blank frame
lazo check-shot /path/to/shot.png               # Offline ~2ms blank/black/white/corrupt image check

# History, Inbox & Diagnostics
lazo history [--limit 20] [--device <id>]       # View recent fleet operations worklog
lazo notify --title "Build failed" --tier act   # Push a local item to inbox.json
lazo inbox [--json]                             # List current inbox items
lazo doctor                                     # Check config, terminal, Screen Sharing, RDP, Tailscale
```

**Exit codes**: `0` success, `1` command error, `2` usage error, `3` lease busy (never pass `--force`; wait or pick another host), `4` blocked by phone safety guard (confirm with user before `--allow-risky`).

## Configuration

Lazo reads `~/.config/lazo/config.json` (override with `LAZO_CONFIG`).

```json
{
  "version": 1,
  "terminal": "auto",
  "leases_dir": "~/.local/state/lazo/leases",
  "leases_remote": {
    "ssh_target": "mini",
    "dir": "~/.local/state/lazo/leases",
    "fallback_to_local": false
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
      "constraints": "Headless build host; no interactive mouse E2E",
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
      "constraints": "8GB RAM: never run Windows builds and Linux VM together",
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
<summary><strong>Optional USB Phone Control (<code>phone</code>)</strong></summary>

`lazo phone` keeps Lazo dependency-free by invoking `iosctl` (for example, built from open-source [DIYgod/pinky](https://github.com/DIYgod/pinky)) over SSH on the Mac where your test iPhone is plugged in. Tag that Mac with an `ios` / `phone` capability or add an optional `"phone"` block:

```json
"phone": {
  "tool_path": "~/bin/iosctl",
  "udid": "00008110-0000000000000000",
  "remote_shots_dir": "/tmp/lazo-shots",
  "privacy_guard": false,
  "blocked_apps": ["com.example.Banking"]
}
```

When `"privacy_guard": true` is enabled, Lazo hides finance and password apps from `observe` / `shot`, masks OTP codes on verification lines, and brackets screenshots fail-closed (`observe` before and after capture).

</details>

<details>
<summary><strong>Optional Multi-Host Shared Leases (<code>leases_remote</code>)</strong></summary>

When two controller machines (for example, your main laptop and an always-on Mac mini) both run agents against the same test Mac or VM, point the satellite controller at the hub host's lease directory via `leases_remote` so both share one atomic POSIX lock with zero server daemon:

- **Hub host (e.g. Mac mini)**: uses local `"leases_dir": "~/.local/state/lazo/leases"` (no `leases_remote` needed).
- **Other controllers (e.g. your laptop)**: set `"leases_remote": { "ssh_target": "mini", "dir": "~/.local/state/lazo/leases" }` pointing to the same directory over SSH.

Acquiring `lazo lease ensure <id>` on either host immediately returns exit code `3` (`BUSY`) on the other until released or expired.

</details>

<details>
<summary><strong>Optional Inbox & Ack Hook Protocol (<code>inbox</code>)</strong></summary>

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

My daily workflow runs across several machines at once: a Mac mini for CI and background checks, a spare Mac with a USB test iPhone for release QA, a Windows laptop, and a Linux box. Once I started running multiple Claude Code and Codex sessions in parallel, three annoyances kept repeating: juggling Screen Sharing / RDP windows across LAN IPs, two agents stepping on the same test Mac at once, and driving a headless test iPhone reliably from another Mac.

I did not want a heavy control plane, a cloud account, or a daemon installed on every box. Lazo started as a single-file Swift menu bar helper I wrote for myself, then split cleanly into a zero-dependency Swift core, native menu bar UI, and CLI so anyone with a multi-machine desk or home lab can drop it in and run.

## License

MIT License. See [LICENSE](LICENSE) for details.
