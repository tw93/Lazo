import Foundation

public enum FleetGuide {
    public static let embeddedSkillMarkdown = """
    ---
    name: lazo
    description: Coordinate remote machines, exclusive device leases, file transfers, and clean git-snapshot remote runs via the `lazo` CLI or MCP server. Use whenever multiple coding agents share build/test Macs, Windows VMs, or Linux boxes.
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
       If `lazo lease` or `lazo pick` exits with code `3`, another active agent holds that machine (or its shared `lease_group`). Never pass `--force`; wait, pick another machine, or inform the user.
    3. **Keep remote trees clean**: use `lazo sh <device_id> -- <command>` for quick shell checks (no repo upload), and `lazo run <device_id> -- <command>` for builds and tests (compressed `git bundle` snapshot + automatic cleanup on exit). Use `lazo wake <id>` if a target is asleep and `lazo push/pull <id>` for compressed resumable `rsync` transfers (reuse a stable remote staging directory for repeated app pushes so rsync deltas hit).
    4. **Drive USB phones headlessly & safely**:
       - Start with `lazo phone ready [bundle_id]` (smart-wakes only when asleep/locked, safely dismisses blocking alerts without tapping Install/Update/Erase, launches target app).
       - Read text before images: `lazo phone observe -ocr` or `lazo phone observe -ocr --diff` (compact `+`/`-`/`~` delta).
       - Act by label and wait for state: `lazo phone tap-text "Label" [--area x,y,w,h]` and `lazo phone wait-text "Label" [--any "A,B"] [--gone] [--area x,y,w,h]`. Exit code `4` means the local safety guard blocked a payment/destructive tap or credential screen; confirm with the user before passing `--allow-risky`.
       - Validate screenshots: `lazo phone shot <name>` or `lazo check-shot <file>` rejects blank, black, white, or truncated frames.
    5. **Release early & audit**: run `lazo lease release <device_id>` as soon as your step finishes. Inspect recent fleet actions with `lazo history`.
    """

    public static func render(
        config: LazoConfig,
        probes: [String: ProbeResult],
        leases: [String: LeaseRecord],
        recentHistory: [HistoryEntry] = []
    ) -> String {
        var lines: [String] = [
            "# Lazo Fleet Guide",
            "",
            "## Rules",
            "1. Check status and constraints before touching a remote machine.",
            "2. Run `lazo lease ensure <id> --minutes 30 --reason \"...\"` first. Exit code 3 means busy: do not override.",
            "3. Prefer `lazo run <id> -- <cmd>` so remote checkouts stay clean.",
            "4. Never write to `read_only` machines. Release leases early with `lazo lease release <id>`.",
            "",
            "## Fleet Roster",
        ]

        if config.devices.isEmpty {
            lines.append("(No devices configured yet. Run `lazo init` or add machines in Lazo.app.)")
        } else {
            for d in config.devices {
                let p = probes[d.id] ?? ProbeResult()
                let status = p.isOnline ? "online (\(p.reachableHost ?? ""), \(p.latencyMs.map { "\($0)ms" } ?? "?"))" : "offline"
                var tags: [String] = [d.remote.kind.rawValue]
                if d.isReadOnly { tags.append("read_only") }
                if let group = d.leaseGroup, !group.isEmpty { tags.append("mutex:\(group)") }
                if let caps = d.capabilities, !caps.isEmpty { tags.append(contentsOf: caps) }

                var line = "- **\(d.id)** (\(d.name)): \(status) | \(tags.joined(separator: ", "))"
                if let l = leases[d.id] {
                    let mins = max(1, l.remainingSeconds() / 60)
                    line += " | LEASED by \(l.holder) (\(mins)m left: \(l.reason))"
                }
                lines.append(line)
                if let constraint = d.constraints, !constraint.isEmpty {
                    lines.append("  constraint: \(constraint)")
                }
            }
        }

        if !recentHistory.isEmpty {
            lines.append("")
            lines.append("## Recent Activity")
            for h in recentHistory.prefix(5) {
                let rc = h.exitCode.map { " exit=\($0)" } ?? ""
                lines.append("- \(h.timestamp) [\(h.device)] \(h.action)\(rc) \(h.detail)")
            }
        }

        return lines.joined(separator: "\n") + "\n"
    }
}
