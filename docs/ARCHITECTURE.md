# Lazo Architecture

Lazo is a native macOS menu bar app (`Lazo.app`), CLI (`lazo`), and Coding Agent skill (`skills/lazo/SKILL.md`) built for multi-machine labs and parallel AI coding agents.

## Core Design Principles

1. **Zero remote daemon**: Every host interaction runs over standard SSH, Apple Screen Sharing, Windows RDP, Bonjour, and Tailscale. Nothing runs permanently on remote machines.
2. **0.0% idle CPU**: No background polling loops. TCP probes run only when the menu bar popover opens or `lazo status` / `lazo pick` executes; local lease and inbox changes use kernel `DispatchSourceFileSystemObject` watchers.
3. **Pure Swift 6, zero third-party dependencies**: `LazoCore` imports only headless system frameworks (`Foundation`, `Darwin`, `Network`, `dnssd`, `os`, `CoreGraphics`, `ImageIO`), enforced by `testLazoCoreModuleBoundaryStaysHeadlessAndZeroThirdParty`. UI (`LazoApp`) and CLI (`LazoCLI`) both sit cleanly above `LazoCore`.
4. **CLI-first for agents, MCP opt-in**: `lazo connect` installs a compact skill across Claude Code, Codex, Antigravity, and Cursor with zero permanent per-turn MCP tool schema tokens. `lazo mcp` (stdio JSON-RPC, spawned on demand) stays available via `--with-mcp` for clients without shell access.
5. **Fail-closed coordination and safety**: Every shared resource mutation enforces deterministic exit codes rather than relying on LLM obedience.

## Layered Control Plane

| Layer | Responsibility | Key Primitives |
| --- | --- | --- |
| **1. Discovery & Probing** | Find machines on LAN, Tailscale, `~/.ssh/config`, or off-LAN tunnels | `DeviceDiscovery` (Bonjour + ARP + Tailscale + SSH), `TCPProber` (concurrent direct probes + optional `probe_command` tunnel fallback distinguishing `viaTunnel` from LAN ports) |
| **2. Fleet Routing & Leases** | Prevent concurrent agents across multiple Macs from colliding on shared hardware | `DevicePicker` (`lazo pick --cap <tag> --lease N`), `LeaseStore` (local `flock` + optional zero-daemon remote SSH `mkdir` spinlock via `leases_remote`, `lease_group` mutexes, TTL auto-expiry) |
| **3. Clean Remote Execution** | Run builds/tests and transfer artifacts without dirtying remote git trees | `RemoteRunner` (`git bundle` snapshot + base64 `/bin/bash -c` + auto-cleanup), `FileTransfer` (`rsync --partial` with retry), `WakeController` (WOL magic packet), `HistoryStore` (`history.jsonl`) |
| **4. Headless Phone Control** | Drive USB test iPhones without touching the host Mac's screen or mouse | `PhoneController` (`ready`, `observe --diff`, `tap-text`, `wait-text --any/--gone/--area`, `type`, `shot`), `PhoneSafetyGuard` (finance/password hiding, OTP masking, lock-screen typing block, payment/destructive tap guard), `ScreenshotValidator` (`ImageIO` + `CoreGraphics` blank/black/white/corrupt rejection in ~2ms) |
| **5. Menu Bar UI & Inbox** | 1-click native Screen Sharing / RDP / SSH + optional external triage inbox | `LazoApp` (`MenuBarExtra(.window)` with warm-paper Sumi tokens, top-anchored window size sync, offline-queued `InboxStore` hooks) |

## Exit Code Contract

| Code | Meaning | Agent Action |
| --- | --- | --- |
| `0` | Success | Continue workflow |
| `1` | Operational or remote command error | Inspect stderr; observe before retrying |
| `2` | Invalid CLI usage or unknown device | Fix arguments and retry |
| `3` | Lease conflict (`BUSY`) | Another agent holds this device or `lease_group`. Never pass `--force`; wait, pick another capable machine, or report to the user |
| `4` | Blocked by phone safety guard | Refused payment/destructive tap, lock/credential screen input, or blocked app. Confirm explicitly with the user before passing `--allow-risky` |

## Phone Automation Loop

1. **Smart Wake & Dismiss (`lazo phone ready [bundle_id]`)**: Observes first so an already-awake foreground app is never kicked back to Home. Sends `key home` only when locked, on the lock screen, or asleep (`<= 1` element), dismisses blocking system alerts using a strict safe-button allowlist (never tapping Install/Update/Erase), and launches the target bundle if needed.
2. **Text-First Observation (`lazo phone observe -ocr` / `--diff`)**: Reads the accessibility tree + OCR before taking screenshots. `--diff` compares against `~/.local/state/lazo/phone-last-<id>.json` and outputs compact `+`/`-`/`~` deltas within the same app (or full tree on app switch) with zero background daemon.
3. **Semantic Action & Wait (`tap-text`, `wait-text`)**: Acts by visible label rather than guessed coordinates. `wait-text` supports `--any "A,B"` (multiple targets), `--gone` (wait for spinner/modal to disappear), and `--area x,y,w,h` (ignore persistent tab bars).
4. **Validated Visual Verification (`lazo phone shot` / `lazo check-shot`)**: Captures and validates PNG/JPEG structure, dimensions, luminance range, and color buckets. When `privacy_guard: true` is enabled on a device, screenshots are bracketed fail-closed (`observe` before and after) so blocked finance/password apps can never leak into a frame.

## Explicit Boundaries (What Lazo Deliberately Does Not Build)

- **No continuous video mirroring or MP4 recording daemon**: Native Apple Screen Sharing, Windows RDP, and dedicated phone mirror tools own live interactive video. Lazo stays 0.0% idle CPU.
- **No on-phone companion APK / WDA / custom IPv6 tunnel stack inside `LazoCore`**: Keeping `LazoCore` zero-dependency Swift means Lazo orchestrates existing host tools (`iosctl`, `adb`, `ssh`, `rsync`) rather than carrying 15k+ lines of OS-version-specific mobile protocol code.
- **No cloud relay or telemetry**: All configuration, leases, and worklogs stay local or on your own SSH-reachable machines.
