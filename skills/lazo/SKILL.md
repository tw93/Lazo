---
name: lazo
description: Coordinate remote machines, exclusive device leases, and clean git-snapshot remote runs via the `lazo` CLI. Use whenever multiple coding agents share build/test Macs, Windows VMs, or Linux boxes.
---

# Lazo Multi-Machine & Lease Skill

Use `lazo` before touching any shared remote machine.

## Four Rules

1. **Check status first**: run `lazo status --json` to see which machines are online, read-only, or already leased by another agent.
2. **Respect leases (exit code 3)**: before running builds, UI tests, or interactive commands on a shared machine, acquire or confirm a lease:
   ```bash
   lazo lease ensure <device_id> --minutes 30 --reason "short description"
   ```
   If `lazo lease` exits with code `3`, another active agent holds that machine. Do **not** pass `--force`; either wait, pick another machine, or notify the user.
3. **Prefer `lazo run` for builds & tests**: keep remote working trees clean by running verification in a disposable snapshot:
   ```bash
   lazo run <device_id> -- swift test
   ```
   `lazo run` acquires a lease, ships `HEAD` plus local uncommitted changes via `git bundle`, executes the command, streams output, and removes the temporary remote workspace on exit.
4. **Release early when done**:
   ```bash
   lazo lease release <device_id>
   ```
