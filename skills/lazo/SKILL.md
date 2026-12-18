---
name: lazo
description: Coordinate remote machines, exclusive device leases, file transfers, clean git-snapshot remote runs, headless USB phone control, and screenshot validation via the `lazo` CLI or MCP server. Use whenever multiple coding agents share build/test Macs, Windows VMs, Linux boxes, or USB test phones.
---

# Lazo Multi-Machine & Phone Skill

Use `lazo` before touching any shared remote machine or USB test phone.

## Five Rules

1. **Inspect or pick a machine**: run `lazo guide` (or `lazo status --json`) to see online machines, `capabilities`, `constraints`, `read_only` flags, and active leases. To choose and lease by capability in one step:
   ```bash
   lazo pick --cap <capability> --lease 30 --reason "short description"
   ```
2. **Respect leases (exit code 3)**: before running builds, UI tests, or interactive commands on a specific shared machine, acquire or confirm a lease:
   ```bash
   lazo lease ensure <device_id> --minutes 30 --reason "short description"
   ```
   If `lazo lease` or `lazo pick` exits with code `3`, another active agent holds that machine (or its shared `lease_group`, including across controller hosts when `leases_remote` is configured). Never pass `--force`; wait, pick another machine, or inform the user.
3. **Keep remote trees clean**: use `lazo sh <device_id> -- <command>` for quick shell checks (no repo upload), and `lazo run <device_id> -- <command>` for builds and tests (compressed `git bundle` snapshot + automatic cleanup on exit). Use `lazo wake <id>` if a target is asleep and `lazo push/pull <id>` for compressed resumable `rsync` transfers (reuse a stable remote staging directory for repeated app pushes so rsync deltas hit).
4. **Drive USB phones headlessly & safely**:
   - Start with `lazo phone ready [bundle_id]` (smart-wakes only when asleep/locked, safely dismisses blocking alerts without tapping Install/Update/Erase, launches target app).
   - Read text before images: `lazo phone observe -ocr` or `lazo phone observe -ocr --diff` (compact `+`/`-`/`~` delta).
   - Act by label and wait for state: `lazo phone tap-text "Label" [--area x,y,w,h]` and `lazo phone wait-text "Label" [--any "A,B"] [--gone] [--area x,y,w,h]`. Exit code `4` means the local safety guard blocked a payment/destructive tap or credential screen; confirm with the user before passing `--allow-risky`.
   - Validate screenshots: `lazo phone shot <name>` or `lazo check-shot <file>` rejects blank, black, white, or truncated frames.
5. **Release early & audit**: run `lazo lease release <device_id>` as soon as your step finishes. Inspect recent fleet actions with `lazo history`.
