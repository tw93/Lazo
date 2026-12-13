---
name: lazo
description: Coordinate remote machines, exclusive device leases, file transfers, and clean git-snapshot remote runs via the `lazo` CLI or MCP server. Use whenever multiple coding agents share build/test Macs, Windows VMs, or Linux boxes.
---

# Lazo Multi-Machine & Lease Skill

Use `lazo` before touching any shared remote machine.

## Four Rules

1. **Inspect the fleet first**: run `lazo guide` or `lazo status --json` to see online machines, `capabilities`, `constraints`, `read_only` flags, and active leases.
2. **Respect leases (exit code 3)**: before running builds, UI tests, or interactive commands on a shared machine, acquire or confirm a lease:
   ```bash
   lazo lease ensure <device_id> --minutes 30 --reason "short description"
   ```
   If `lazo lease` exits with code `3`, another active agent holds that machine (or its shared `lease_group`). Never pass `--force`; wait, pick another machine, or inform the user.
3. **Keep remote trees clean**: use `lazo run <device_id> -- <command>` for builds and tests (`git bundle` snapshot + automatic cleanup on exit). Use `lazo wake <id>` if a target is asleep and `lazo push/pull <id>` for resumable `rsync` transfers.
4. **Release early & audit**: run `lazo lease release <device_id>` as soon as your step finishes. Inspect recent fleet actions with `lazo history`.
