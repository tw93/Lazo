# Lazo Agent Guide

Lazo is a public MIT open-source macOS menu bar app (`Lazo.app`), CLI (`lazo`), and Coding Agent skill (`skills/lazo/SKILL.md`) for personal multi-machine labs.

## Architecture & Invariants

- **Single Swift 6 package, zero third-party dependencies** (`Package.swift`, macOS 15+):
  - `Sources/LazoCore/`: pure Foundation + Network + headless CoreGraphics/ImageIO library shared by the app and CLI (no AppKit/SwiftUI).
  - `Sources/LazoApp/`: `MenuBarExtra(.window)` app with Sumi warm-paper tokens and `en` / `zh-Hans` `.lproj` strings.
  - `Sources/LazoCLI/`: `lazo` executable (`init`, `status`, `guide`, `pick`, `connect`, `mcp`, `open`, `ssh`, `wake`, `push`, `pull`, `lease`, `run`, `phone`, `check-shot`, `history`, `notify`, `inbox`, `doctor`).
- See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the layered design, exit codes (`3` lease conflict, `4` phone safety block), and explicit scope boundaries.
- **0.0% idle CPU**: never add background polling timers. Probe TCP only when the popover opens or `lazo status` runs; react to local file changes via `DispatchSourceFileSystemObject`.
- **Zero remote daemon**: everything runs over SSH, Apple Screen Sharing, Windows RDP, Bonjour, and Tailscale.
- **No inline shell escaping over SSH**: remote runner scripts (`RemoteRunner.swift`) and external Inbox hooks (`InboxStore.swift`) pass payloads via base64 / `stdin` JSON, never interpolated shell strings. Keep SSH `stdin` free for `payload.tar` by invoking `/bin/bash -c "$(...)"` rather than piping script text into `/bin/bash -s`.
- **Optional Inbox**: when `inbox` is omitted or `enabled: false` in `~/.config/lazo/config.json`, render zero Inbox chrome.

## Strict Privacy Boundary

This repository is **public**. Personal machine IPs, usernames, home paths (`/Users/<name>`), private tunnels, Notion URLs, and personal sidecar adapters live exclusively in `~/.config/lazo/` outside the repo.

- Tests must use RFC 5737 documentation IPs (`192.0.2.x`, `198.51.100.x`, `203.0.113.x`) and placeholder users (`alice`, `bob`).
- Always run `make check` before committing or pushing.

## Commands

```bash
make check          # Privacy check + .strings plutil lint + swift test
make check-privacy  # Reject private paths, RFC 1918 LAN IPs, private IPv6 ULAs, Notion URLs
make test           # swift test
make install        # Release build + bundle /Applications/Lazo.app + install ~/.local/bin/lazo
```

## Localization

Update both `assets/l10n/en.lproj/Localizable.strings` and `assets/l10n/zh-Hans.lproj/Localizable.strings` together whenever changing UI copy, then verify with `make check`.
