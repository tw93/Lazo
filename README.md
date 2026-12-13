# Lazo

Lightweight macOS menu bar app and CLI for personal multi-machine labs and Coding Agents.

- **Zero remote daemon**: pure SSH, Apple Screen Sharing, Windows RDP, Bonjour, and Tailscale.
- **0.0% idle CPU**: probes TCP only when opened; reacts to local file changes via `DispatchSource`.
- **1-click native desktop**: high-performance Apple Screen Sharing (with 1-click switch to standard RFB) and HiDPI Windows RDP.
- **Cross-agent device leases**: `flock`-backed exclusive locks (`lazo lease`) with TTL expiry and exit code `3` on conflict so multiple Claude / Codex / Antigravity sessions do not stomp on the same test machine.
- **Clean remote runs**: `lazo run <device> -- <cmd>` packs `HEAD` + local dirty changes via `git bundle`, executes in a remote temp workspace, streams output, and cleans up on exit.
- **Optional Inbox hook**: hidden when unconfigured; wire any external triage/cron script via `inbox.*_command` in `~/.config/lazo/config.json`.

## Quick Start

```bash
make test
make install
lazo init
open /Applications/Lazo.app
```

## CLI

```bash
lazo init                           # Discover LAN (Bonjour) + Tailscale hosts -> ~/.config/lazo/config.json
lazo status [--json]                # Check online status, latency, and active leases
lazo open <id> [--rfb|--high-perf]  # Open Screen Sharing, RDP, or SSH terminal
lazo ssh <id> [-- <cmd...>]         # Open interactive SSH or run a command
lazo lease ensure <id> --minutes 30 --reason "build"
lazo lease release <id>
lazo run <id> -- swift test         # Sync git snapshot and run cleanly on remote
```

See [skills/lazo/SKILL.md](skills/lazo/SKILL.md) to teach your Coding Agent to respect Lazo leases automatically.

## License

MIT
