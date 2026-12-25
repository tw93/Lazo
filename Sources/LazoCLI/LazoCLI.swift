import Darwin
import Foundation
import LazoCore

private let lazoVersion = "0.2.0"

@main
struct LazoCLI {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let cmd = args.first else {
            printUsage()
            exit(0)
        }
        let rest = Array(args.dropFirst())

        do {
            let code = try await dispatch(command: cmd, args: rest)
            exit(code)
        } catch {
            fputs("lazo: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func dispatch(command: String, args: [String]) async throws -> Int32 {
        switch command {
        case "-h", "--help", "help":
            printUsage()
            return 0
        case "-v", "--version", "version":
            print("lazo \(lazoVersion)")
            return 0
        case "init":
            return try await runInit(args: args)
        case "status":
            return try await runStatus(args: args)
        case "open":
            return try await runOpen(args: args)
        case "ssh":
            return try await runSSH(args: args)
        case "sh":
            return try await runShell(args: args)
        case "lease":
            return try runLease(args: args)
        case "run":
            return try await runRemote(args: args)
        case "notify":
            return try runNotify(args: args)
        case "inbox":
            return try runInbox(args: args)
        case "guide":
            return try await runGuide()
        case "pick":
            return try await runPick(args: args)
        case "connect":
            return runConnect(args: args)
        case "mcp":
            await MCPServer.serveStdio(version: lazoVersion)
            return 0
        case "history":
            return try runHistory(args: args)
        case "wake":
            return try await runWake(args: args)
        case "push":
            return try await runTransfer(direction: .push, args: args)
        case "pull":
            return try await runTransfer(direction: .pull, args: args)
        case "phone":
            return try await runPhone(args: args)
        case "check-shot":
            return runCheckShot(args: args)
        case "doctor":
            return runDoctor()
        default:
            fputs("lazo: unknown command '\(command)'\n", stderr)
            printUsage()
            return 2
        }
    }

    // MARK: - init

    private static func runInit(args: [String]) async throws -> Int32 {
        let force = args.contains("--force")
        let timeout = doubleFlag("--timeout", in: args) ?? 2.5
        let configURL = LazoPaths.defaultConfigURL

        if FileManager.default.fileExists(atPath: configURL.path) && !force {
            fputs("lazo: config already exists at \(configURL.path) (pass --force to overwrite)\n", stderr)
            return 1
        }

        print("Scanning local network (Bonjour) and Tailscale...")
        let discovered = await DeviceDiscovery.discoverAll(bonjourSeconds: timeout)
        let config = DeviceDiscovery.buildStarterConfig(from: discovered)
        try LazoConfigLoader.save(config, to: configURL)

        if discovered.isEmpty {
            print("Wrote starter config to \(configURL.path) (no remote hosts discovered yet; add entries under \"devices\").")
        } else {
            print("Discovered \(discovered.count) device(s) -> \(configURL.path):")
            for d in config.devices {
                let host = d.hosts.first?.address ?? "-"
                print("  - \(d.id)  (\(d.name))  \(d.remote.kind.rawValue)  \(host)")
            }
        }
        return 0
    }

    // MARK: - status

    private static func runStatus(args: [String]) async throws -> Int32 {
        let jsonOut = args.contains("--json")
        let config = try LazoConfigLoader.load()
        let probes = await TCPProber.probeAll(devices: config.devices, timeoutMs: config.probeTimeoutMs)
        let leases = LeaseStore(config: config).activeLeases(for: config.devices)
        let activeRemote = ActiveSessionDetector.activeRemoteHosts()

        if jsonOut {
            struct DeviceStatusJSON: Codable {
                let id: String
                let name: String
                let kind: String
                let online: Bool
                let reachable_host: String?
                let route: String?
                let latency_ms: Int?
                let connected: Bool
                let read_only: Bool
                let lease_group: String?
                let capabilities: [String]?
                let constraints: String?
                let lease: LeaseRecord?
            }
            struct StatusJSON: Codable {
                let devices: [DeviceStatusJSON]
                let inbox_open: Int
            }
            let inboxOpen: Int = {
                guard let inboxCfg = config.inbox, inboxCfg.enabled else { return 0 }
                return InboxStore(config: inboxCfg).load().items.filter { $0.status == .open }.count
            }()
            let rows = config.devices.map { d -> DeviceStatusJSON in
                let p = probes[d.id] ?? ProbeResult()
                let isConn = (p.reachableHost.map { activeRemote.contains($0) } ?? false) ||
                    d.hosts.contains { activeRemote.contains($0.address) }
                return DeviceStatusJSON(
                    id: d.id,
                    name: d.name,
                    kind: d.remote.kind.rawValue,
                    online: p.isOnline,
                    reachable_host: p.reachableHost,
                    route: p.reachableLabel,
                    latency_ms: p.latencyMs,
                    connected: isConn,
                    read_only: d.isReadOnly,
                    lease_group: d.leaseGroup,
                    capabilities: d.capabilities,
                    constraints: d.constraints,
                    lease: leases[d.id]
                )
            }
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try enc.encode(StatusJSON(devices: rows, inbox_open: inboxOpen))
            if let s = String(data: data, encoding: .utf8) { print(s) }
            return 0
        }

        for d in config.devices {
            let p = probes[d.id] ?? ProbeResult()
            let stateStr = p.isOnline
                ? "\(p.reachableLabel ?? "online") \(p.latencyMs.map { "\($0)ms" } ?? "") (\(p.reachableHost ?? ""))"
                : "offline"
            let leaseStr: String
            if let l = leases[d.id] {
                let mins = max(1, l.remainingSeconds() / 60)
                leaseStr = " [leased: \(l.reason.isEmpty ? l.holder : l.reason), \(mins)m left]"
            } else {
                leaseStr = ""
            }
            print("\(pad(d.id, 12)) \(pad(d.name, 14)) \(stateStr)\(leaseStr)")
        }
        return 0
    }

    // MARK: - open

    private static func runOpen(args: [String]) async throws -> Int32 {
        guard let devId = args.first(where: { !$0.hasPrefix("-") }) else {
            fputs("Usage: lazo open <device_id> [--rfb | --high-perf]\n", stderr)
            return 2
        }
        let config = try LazoConfigLoader.load()
        guard let device = config.device(id: devId) else {
            fputs("lazo: unknown device '\(devId)'\n", stderr)
            return 2
        }

        let probe = await TCPProber.probeDevice(device, timeout: Double(config.probeTimeoutMs) / 1000.0)
        guard let host = probe.reachableHost ?? device.hosts.first?.address else {
            throw LaunchError.noHostConfigured(device.id)
        }

        switch device.remote.kind {
        case .macScreen:
            let highPerf: Bool
            if args.contains("--rfb") {
                highPerf = false
            } else if args.contains("--high-perf") {
                highPerf = true
            } else {
                highPerf = (device.remote.screenSharingMode ?? .highPerf) == .highPerf
            }
            try ScreenSharingLauncher.open(
                host: host,
                port: device.remote.effectivePort,
                username: device.remote.username,
                highPerformance: highPerf
            )
            print("Opened Screen Sharing -> \(device.name) (\(host), \(highPerf ? "high-perf" : "standard RFB"))")
            return 0

        case .windowsRDP:
            try RDPLauncher.open(
                host: host,
                port: device.remote.effectivePort,
                username: device.remote.username,
                scalePercent: device.remote.effectiveRDPScale
            )
            print("Opened RDP -> \(device.name) (\(host))")
            return 0

        case .sshOnly:
            let argv = try SSHCommandBuilder.buildArgv(for: device, reachableHost: probe.reachableHost)
            try TerminalLauncher.launch(
                command: SSHCommandBuilder.shellCommandString(from: argv),
                preference: config.terminal
            )
            print("Opened SSH terminal -> \(device.name)")
            return 0
        }
    }

    // MARK: - ssh

    private static func runSSH(args: [String]) async throws -> Int32 {
        guard let devId = args.first(where: { !$0.hasPrefix("-") }) else {
            fputs("Usage: lazo ssh <device_id> [-- <command...>]\n", stderr)
            return 2
        }
        let config = try LazoConfigLoader.load()
        guard let device = config.device(id: devId) else {
            fputs("lazo: unknown device '\(devId)'\n", stderr)
            return 2
        }

        let remoteCmd: [String]?
        if let sep = args.firstIndex(of: "--") {
            let tail = Array(args[(sep + 1)...])
            remoteCmd = tail.isEmpty ? nil : tail
        } else {
            remoteCmd = nil
        }

        let probe = await TCPProber.probeDevice(device, timeout: Double(config.probeTimeoutMs) / 1000.0)
        let argv = try SSHCommandBuilder.buildArgv(
            for: device,
            reachableHost: probe.reachableHost,
            remoteCommand: remoteCmd
        )

        if remoteCmd == nil && isatty(STDIN_FILENO) == 0 {
            try TerminalLauncher.launch(
                command: SSHCommandBuilder.shellCommandString(from: argv),
                preference: config.terminal
            )
            return 0
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: argv[0])
        proc.arguments = Array(argv.dropFirst())
        proc.standardInput = FileHandle.standardInput
        proc.standardOutput = FileHandle.standardOutput
        proc.standardError = FileHandle.standardError
        try proc.run()
        proc.waitUntilExit()
        return proc.terminationStatus
    }

    // MARK: - lease

    private static func runLease(args: [String]) throws -> Int32 {
        guard let action = args.first else {
            fputs("Usage: lazo lease <claim|ensure|check|release|show> [device_id] [--minutes N] [--reason TEXT] [--holder ID] [--force] [--local-lease-fallback] [--json]\n", stderr)
            return 2
        }
        let rest = Array(args.dropFirst())
        let config = LazoConfigLoader.loadOrEmpty().config
        let localFallback = rest.contains("--local-lease-fallback")
        let store = LeaseStore(config: config, allowLocalFallback: localFallback ? true : nil)
        let jsonOut = rest.contains("--json")
        let force = rest.contains("--force")
        let minutes = intFlag("--minutes", in: rest) ?? 30
        let reason = stringFlag("--reason", in: rest) ?? ""
        let explicitHolder = stringFlag("--holder", in: rest)
        let holder = LeaseStore.resolveHolder(explicit: explicitHolder)

        let positional = positionalArgs(from: rest, valueFlags: ["--minutes", "--reason", "--holder"])
        let devId = positional.first

        if action == "show" && devId == nil {
            let active = store.activeLeases(for: config.devices)
            if jsonOut {
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                let data = try enc.encode(active)
                if let s = String(data: data, encoding: .utf8) { print(s) }
                return 0
            }
            if active.isEmpty {
                print("No active leases.")
            } else {
                for (id, rec) in active.sorted(by: { $0.key < $1.key }) {
                    let mins = max(1, rec.remainingSeconds() / 60)
                    print("\(pad(id, 12)) holder=\(rec.holder)  remaining=\(mins)m  reason=\(rec.reason)")
                }
            }
            return 0
        }

        guard let target = devId else {
            fputs("lazo lease \(action): missing <device_id>\n", stderr)
            return 2
        }

        let matchedDevice = config.device(id: target)
            ?? config.devices.first(where: { ($0.leaseNames ?? []).contains(target) })
        let leaseKey = matchedDevice?.primaryLeaseKey ?? target
        let historyDevice = matchedDevice?.id ?? target
        let historyStore = HistoryStore(fileURL: config.expandedHistoryFileURL)

        switch action {
        case "show":
            if let rec = store.show(device: leaseKey) {
                try printLeaseRecord(rec, json: jsonOut)
            } else {
                print(jsonOut ? "null" : "\(target): free")
            }
            return 0

        case "check":
            let outcome = try store.check(device: leaseKey, holder: holder)
            return try reportLeaseOutcome(outcome, device: historyDevice, json: jsonOut)

        case "claim":
            let outcome = try store.claim(device: leaseKey, holder: holder, reason: reason, minutes: minutes, force: force)
            let code = try reportLeaseOutcome(outcome, device: historyDevice, json: jsonOut)
            historyStore.append(HistoryEntry(action: "lease.claim", device: historyDevice, holder: holder, detail: reason, exitCode: code))
            return code

        case "ensure":
            let outcome = try store.ensure(device: leaseKey, holder: holder, reason: reason, minutes: minutes)
            let code = try reportLeaseOutcome(outcome, device: historyDevice, json: jsonOut)
            if case .acquired = outcome {
                historyStore.append(HistoryEntry(action: "lease.ensure", device: historyDevice, holder: holder, detail: reason, exitCode: 0))
            } else if case .conflict = outcome {
                historyStore.append(HistoryEntry(action: "lease.conflict", device: historyDevice, holder: holder, detail: reason, exitCode: 3))
            }
            return code

        case "release":
            let outcome = try store.release(device: leaseKey, holder: holder, force: force)
            let code = try reportLeaseOutcome(outcome, device: historyDevice, json: jsonOut)
            if case .released(let wasHeld) = outcome, wasHeld {
                historyStore.append(HistoryEntry(action: "lease.release", device: historyDevice, holder: holder, exitCode: 0))
            }
            return code

        default:
            fputs("lazo lease: unknown action '\(action)'\n", stderr)
            return 2
        }
    }

    private static func reportLeaseOutcome(_ outcome: LeaseOutcome, device: String, json: Bool) throws -> Int32 {
        switch outcome {
        case .acquired(let rec):
            if json { try printLeaseRecord(rec, json: true) }
            else { print("leased \(device) for \(rec.minutes ?? 30)m (holder: \(rec.holder))") }
            return 0
        case .alreadyHeldBySelf(let rec):
            if json { try printLeaseRecord(rec, json: true) }
            else { print("already held by self: \(device) (\(max(1, rec.remainingSeconds() / 60))m left)") }
            return 0
        case .free:
            print(json ? "{\"status\":\"free\"}" : "\(device): free")
            return 0
        case .released(let wasHeld):
            print(json ? "{\"status\":\"released\",\"was_held\":\(wasHeld)}" : (wasHeld ? "released \(device)" : "\(device): already free"))
            return 0
        case .conflict(let rec):
            let mins = max(1, rec.remainingSeconds() / 60)
            if json {
                try printLeaseRecord(rec, json: true)
            } else {
                fputs("BUSY: \(device) is leased by \(rec.holder) (\(mins)m remaining)\n", stderr)
                if !rec.reason.isEmpty { fputs("  reason: \(rec.reason)\n", stderr) }
                if let cwd = rec.cwd { fputs("  cwd:    \(cwd)\n", stderr) }
            }
            return 3
        }
    }

    private static func printLeaseRecord(_ rec: LeaseRecord, json: Bool) throws {
        if json {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try enc.encode(rec)
            if let s = String(data: data, encoding: .utf8) { print(s) }
        } else {
            let mins = max(1, rec.remainingSeconds() / 60)
            print("\(rec.device): holder=\(rec.holder) remaining=\(mins)m reason=\(rec.reason)")
        }
    }

    // MARK: - sh (lightweight remote shell command without git snapshot upload)

    private static func runShell(args: [String]) async throws -> Int32 {
        let head: [String]
        let command: [String]
        if let sep = args.firstIndex(of: "--") {
            head = Array(args[..<sep])
            command = Array(args[(sep + 1)...])
        } else {
            // Parse leading flags and device_id, then treat everything after device_id as the remote command.
            var idx = 0
            var parsedHead: [String] = []
            var foundDevice = false
            while idx < args.count {
                let a = args[idx]
                if a == "--lease" || a == "--reason" {
                    parsedHead.append(a)
                    if idx + 1 < args.count {
                        parsedHead.append(args[idx + 1])
                        idx += 2
                    } else {
                        idx += 1
                    }
                    continue
                }
                if a == "--force" || a == "--no-lease" || a == "--local-lease-fallback" {
                    parsedHead.append(a)
                    idx += 1
                    continue
                }
                if !foundDevice && !a.hasPrefix("-") {
                    parsedHead.append(a)
                    foundDevice = true
                    idx += 1
                    break
                }
                break
            }
            head = parsedHead
            command = Array(args[idx...])
        }

        let positional = positionalArgs(from: head, valueFlags: ["--lease", "--reason"])
        guard let devId = positional.first, !command.isEmpty else {
            fputs("Usage: lazo sh <device_id> [--lease N] [--force] [--] <command...>\n", stderr)
            return 2
        }

        let config = try LazoConfigLoader.load()
        guard let device = config.device(id: devId) else {
            fputs("lazo: unknown device '\(devId)'\n", stderr)
            return 2
        }

        let force = head.contains("--force")
        let localFallback = head.contains("--local-lease-fallback")
        let leaseMinutes = intFlag("--lease", in: head)
        let reason = stringFlag("--reason", in: head) ?? "lazo sh: \(command.joined(separator: " "))"
        let leaseStore = LeaseStore(config: config, allowLocalFallback: localFallback ? true : nil)
        let historyStore = HistoryStore(fileURL: config.expandedHistoryFileURL)
        let leaseKey = device.primaryLeaseKey
        let holder = LeaseStore.resolveHolder()
        var acquiredHere = false

        if let leaseMinutes {
            let outcome = try leaseStore.ensure(device: leaseKey, holder: holder, reason: reason, minutes: leaseMinutes)
            switch outcome {
            case .acquired:
                acquiredHere = true
            case .alreadyHeldBySelf:
                break
            case .conflict(let existing):
                _ = try reportLeaseOutcome(.conflict(existing), device: device.id, json: false)
                historyStore.append(HistoryEntry(action: "sh.conflict", device: device.id, holder: holder, detail: command.joined(separator: " "), exitCode: 3))
                return 3
            default:
                break
            }
        }
        defer {
            if acquiredHere {
                _ = try? leaseStore.release(device: leaseKey, holder: holder)
            }
        }

        let start = Date()
        let probe = await TCPProber.probeDevice(device, timeout: Double(config.probeTimeoutMs) / 1000.0)
        let rc = try RemoteRunner.run(
            device: device,
            command: command,
            reachableHost: probe.reachableHost,
            options: RemoteRunner.Options(syncRepo: false, forceReadOnly: force)
        )
        let durationMs = max(1, Int(Date().timeIntervalSince(start) * 1000))
        historyStore.append(HistoryEntry(
            action: "sh",
            device: device.id,
            holder: holder,
            detail: command.joined(separator: " "),
            exitCode: rc,
            durationMs: durationMs
        ))
        return rc
    }

    // MARK: - run

    private static func runRemote(args: [String]) async throws -> Int32 {
        guard let sep = args.firstIndex(of: "--") else {
            fputs("Usage: lazo run <device_id> [--lease N | --no-lease] [--no-sync] [--force] -- <command...>\n", stderr)
            return 2
        }
        let head = Array(args[..<sep])
        let command = Array(args[(sep + 1)...])
        let positional = positionalArgs(from: head, valueFlags: ["--lease", "--reason"])
        guard let devId = positional.first, !command.isEmpty else {
            fputs("Usage: lazo run <device_id> [--lease N | --no-lease] [--no-sync] [--force] -- <command...>\n", stderr)
            return 2
        }

        let config = try LazoConfigLoader.load()
        guard let device = config.device(id: devId) else {
            fputs("lazo: unknown device '\(devId)'\n", stderr)
            return 2
        }

        let noLease = head.contains("--no-lease")
        let noSync = head.contains("--no-sync")
        let force = head.contains("--force")
        let localFallback = head.contains("--local-lease-fallback")
        let leaseMinutes = intFlag("--lease", in: head) ?? 30
        let reason = stringFlag("--reason", in: head) ?? "lazo run: \(command.joined(separator: " "))"

        let leaseStore = LeaseStore(config: config, allowLocalFallback: localFallback ? true : nil)
        let historyStore = HistoryStore(fileURL: config.expandedHistoryFileURL)
        let leaseKey = device.primaryLeaseKey
        let holder = LeaseStore.resolveHolder()
        var acquiredHere = false

        if !noLease {
            let outcome = try leaseStore.ensure(device: leaseKey, holder: holder, reason: reason, minutes: leaseMinutes)
            switch outcome {
            case .acquired:
                acquiredHere = true
            case .alreadyHeldBySelf:
                break
            case .conflict(let existing):
                _ = try reportLeaseOutcome(.conflict(existing), device: devId, json: false)
                historyStore.append(HistoryEntry(action: "run.conflict", device: devId, holder: holder, detail: command.joined(separator: " "), exitCode: 3))
                return 3
            default:
                break
            }
        }
        defer {
            if acquiredHere {
                _ = try? leaseStore.release(device: leaseKey, holder: holder)
            }
        }

        let start = Date()
        let probe = await TCPProber.probeDevice(device, timeout: Double(config.probeTimeoutMs) / 1000.0)
        let rc = try RemoteRunner.run(
            device: device,
            command: command,
            reachableHost: probe.reachableHost,
            options: RemoteRunner.Options(syncRepo: !noSync, forceReadOnly: force)
        )
        let durationMs = max(1, Int(Date().timeIntervalSince(start) * 1000))
        historyStore.append(HistoryEntry(
            action: "run",
            device: devId,
            holder: holder,
            detail: command.joined(separator: " "),
            exitCode: rc,
            durationMs: durationMs
        ))
        return rc
    }

    // MARK: - notify & inbox

    private static func runNotify(args: [String]) throws -> Int32 {
        guard let title = stringFlag("--title", in: args), !title.isEmpty else {
            fputs("Usage: lazo notify --title <text> [--id <id>] [--tier act|decide] [--summary <text>] [--detail <text>] [--url <url>] [--device <id>]\n", stderr)
            return 2
        }
        let id = stringFlag("--id", in: args) ?? "local:\(UUID().uuidString.prefix(8))"
        let tier = InboxTier(rawValue: stringFlag("--tier", in: args) ?? "act") ?? .act
        let summary = stringFlag("--summary", in: args) ?? ""
        let detail = stringFlag("--detail", in: args) ?? ""
        let url = stringFlag("--url", in: args)
        let deviceId = stringFlag("--device", in: args)

        let cfg = LazoConfigLoader.loadOrEmpty().config
        let inboxCfg = cfg.inbox ?? InboxConfig(enabled: true)
        let store = InboxStore(config: inboxCfg)
        try store.upsertItem(InboxItem(
            id: id,
            tier: tier,
            status: .open,
            title: title,
            summary: summary,
            detail: detail,
            source: "local",
            url: url,
            deviceId: deviceId
        ))
        print("Queued inbox item: \(id)")
        return 0
    }

    private static func runInbox(args: [String]) throws -> Int32 {
        let jsonOut = args.contains("--json")
        let cfg = LazoConfigLoader.loadOrEmpty().config
        let inboxCfg = cfg.inbox ?? InboxConfig(enabled: false)
        let store = InboxStore(config: inboxCfg)
        let doc = store.load()
        if jsonOut {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try enc.encode(doc)
            if let s = String(data: data, encoding: .utf8) { print(s) }
            return 0
        }
        if doc.items.isEmpty {
            print("Inbox is empty.")
        } else {
            for item in doc.items {
                print("[\(item.tier.rawValue)/\(item.status.rawValue)] \(item.title)  (\(item.id))")
            }
        }
        return 0
    }

    // MARK: - guide, connect, history, wake, push/pull

    private static func runGuide() async throws -> Int32 {
        let config = LazoConfigLoader.loadOrEmpty().config
        let probes = await TCPProber.probeAll(devices: config.devices, timeoutMs: config.probeTimeoutMs)
        let leases = LeaseStore(config: config).activeLeases(for: config.devices)
        let history = HistoryStore(fileURL: config.expandedHistoryFileURL).recent(limit: 5)
        print(FleetGuide.render(config: config, probes: probes, leases: leases, recentHistory: history), terminator: "")
        return 0
    }

    private static func runPick(args: [String]) async throws -> Int32 {
        let config = try LazoConfigLoader.load()
        let jsonOut = args.contains("--json")
        let writableOnly = args.contains("--writable")
        let leaseMinutes = intFlag("--lease", in: args)
        let reason = stringFlag("--reason", in: args) ?? "lazo pick"
        let holder = LeaseStore.resolveHolder(explicit: stringFlag("--holder", in: args))

        var caps: [String] = []
        var idx = 0
        while idx < args.count {
            if args[idx] == "--cap", idx + 1 < args.count {
                let parts = args[idx + 1].split(separator: ",").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                caps.append(contentsOf: parts.filter { !$0.isEmpty })
                idx += 2
            } else {
                idx += 1
            }
        }

        let result = try await DevicePicker.pick(
            config: config,
            requiredCaps: caps,
            writableOnly: writableOnly,
            leaseMinutes: leaseMinutes,
            reason: reason,
            holder: holder
        )

        let historyStore = HistoryStore(fileURL: config.expandedHistoryFileURL)
        switch result {
        case .selected(let sel):
            if sel.leaseAcquired {
                historyStore.append(HistoryEntry(
                    action: "pick.lease",
                    device: sel.device.id,
                    holder: holder,
                    detail: caps.isEmpty ? reason : "caps=\(caps.joined(separator: ",")) \(reason)",
                    exitCode: 0
                ))
            }
            if jsonOut {
                var obj: [String: Any] = [
                    "id": sel.device.id,
                    "name": sel.device.name,
                    "kind": sel.device.remote.kind.rawValue,
                    "read_only": sel.device.isReadOnly,
                    "lease_acquired": sel.leaseAcquired,
                ]
                if let host = sel.probe.reachableHost { obj["reachable_host"] = host }
                if let ms = sel.probe.latencyMs { obj["latency_ms"] = ms }
                if let dcaps = sel.device.capabilities { obj["capabilities"] = dcaps }
                if let c = sel.device.constraints { obj["constraints"] = c }
                if let l = sel.lease {
                    obj["lease"] = [
                        "holder": l.holder,
                        "reason": l.reason,
                        "expires_at": l.expiresAt,
                    ]
                }
                if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
                   let s = String(data: data, encoding: .utf8) {
                    print(s)
                }
            } else {
                print(sel.device.id)
            }
            return 0

        case .unavailable(let reason):
            if jsonOut {
                let obj: [String: Any] = ["error": reason.message]
                if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
                   let s = String(data: data, encoding: .utf8) {
                    print(s)
                }
            } else {
                fputs("lazo pick: \(reason.message)\n", stderr)
            }
            if case .allBusy = reason { return 3 }
            return 1
        }
    }

    private static func runConnect(args: [String]) -> Int32 {
        let dryRun = args.contains("--dry-run")
        let withMCP = args.contains("--with-mcp")
        let results = AgentConnector.connectAll(options: AgentConnector.Options(dryRun: dryRun, skillOnly: !withMCP))
        let detected = results.filter(\.detected)
        if detected.isEmpty {
            print("No supported AI coding agents detected (Claude Code, Codex, Antigravity, Cursor).")
            return 0
        }
        print(dryRun ? "Lazo connect (dry-run):" : "Lazo connect:")
        for r in detected {
            let skillNote = r.skillPath.map { "skill=\($0)" } ?? ""
            let mcpNote = r.mcpDetail.map { " | mcp: \($0)" } ?? ""
            print("  - \(r.agent): \(skillNote)\(mcpNote)")
        }
        if !withMCP {
            print("Tip: CLI + Skill has zero prompt overhead. Pass --with-mcp only if a client has no shell tool.")
        }
        return 0
    }

    private static func runHistory(args: [String]) throws -> Int32 {
        let jsonOut = args.contains("--json")
        let limit = intFlag("--limit", in: args) ?? 20
        let deviceFilter = stringFlag("--device", in: args)
        let config = LazoConfigLoader.loadOrEmpty().config
        let items = HistoryStore(fileURL: config.expandedHistoryFileURL).recent(limit: limit, device: deviceFilter)

        if jsonOut {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try enc.encode(items)
            if let s = String(data: data, encoding: .utf8) { print(s) }
            return 0
        }
        if items.isEmpty {
            print("No recorded fleet activity yet.")
            return 0
        }
        for item in items {
            let rc = item.exitCode.map { "exit=\($0)" } ?? "-"
            let dur = item.durationMs.map { "\($0)ms" } ?? ""
            let extra = [rc, dur, item.detail].filter { !$0.isEmpty }.joined(separator: "  ")
            print("\(item.timestamp)  \(pad(item.device, 10))  \(pad(item.action, 14))  \(extra)")
        }
        return 0
    }

    private static func runWake(args: [String]) async throws -> Int32 {
        let positional = positionalArgs(from: args, valueFlags: ["--timeout"])
        guard let devId = positional.first else {
            fputs("Usage: lazo wake <device_id> [--timeout 45]\n", stderr)
            return 2
        }
        let timeout = intFlag("--timeout", in: args) ?? 45
        let config = try LazoConfigLoader.load()
        guard let device = config.device(id: devId) else {
            fputs("lazo: unknown device '\(devId)'\n", stderr)
            return 2
        }

        print("Waking \(device.name) (timeout \(timeout)s)...")
        let result = await WakeController.wakeAndWait(device: device, timeoutSeconds: timeout)
        let historyStore = HistoryStore(fileURL: config.expandedHistoryFileURL)
        if result.awake {
            print("\(device.name) is awake (\(result.host ?? ""), \(result.elapsedSeconds)s)")
            historyStore.append(HistoryEntry(action: "wake", device: devId, detail: result.host ?? "", exitCode: 0, durationMs: result.elapsedSeconds * 1000))
            return 0
        } else {
            fputs("lazo: \(device.name) did not respond within \(timeout)s\n", stderr)
            historyStore.append(HistoryEntry(action: "wake", device: devId, detail: "timeout \(timeout)s", exitCode: 1, durationMs: result.elapsedSeconds * 1000))
            return 1
        }
    }

    private static func runTransfer(direction: FileTransfer.Direction, args: [String]) async throws -> Int32 {
        let force = args.contains("--force")
        let positional = positionalArgs(from: args, valueFlags: [])
        guard positional.count >= 3 else {
            let verb = (direction == .push) ? "push <id> <local_src...> <remote_dest>" : "pull <id> <remote_src...> <local_dest>"
            fputs("Usage: lazo \(verb) [--force]\n", stderr)
            return 2
        }
        let devId = positional[0]
        let sources = Array(positional[1..<(positional.count - 1)])
        let destination = positional[positional.count - 1]

        let config = try LazoConfigLoader.load()
        guard let device = config.device(id: devId) else {
            fputs("lazo: unknown device '\(devId)'\n", stderr)
            return 2
        }

        let start = Date()
        let probe = await TCPProber.probeDevice(device, timeout: Double(config.probeTimeoutMs) / 1000.0)
        let rc = try FileTransfer.execute(
            direction: direction,
            device: device,
            sources: sources,
            destination: destination,
            reachableHost: probe.reachableHost,
            forceReadOnly: force
        )
        let durationMs = max(1, Int(Date().timeIntervalSince(start) * 1000))
        let historyStore = HistoryStore(fileURL: config.expandedHistoryFileURL)
        historyStore.append(HistoryEntry(
            action: direction == .push ? "push" : "pull",
            device: devId,
            detail: "\(sources.joined(separator: ", ")) -> \(destination)",
            exitCode: rc,
            durationMs: durationMs
        ))
        return rc
    }

    // MARK: - phone & check-shot

    private static func runPhone(args: [String]) async throws -> Int32 {
        var explicitDevice: String?
        var noLease = false
        var localFallback = false
        var leaseMinutes = 15
        var remaining: [String] = []
        var idx = 0
        while idx < args.count {
            let a = args[idx]
            if a == "--on", idx + 1 < args.count {
                explicitDevice = args[idx + 1]
                idx += 2
            } else if a == "--no-lease" {
                noLease = true
                idx += 1
            } else if a == "--local-lease-fallback" {
                localFallback = true
                idx += 1
            } else if a == "--lease", idx + 1 < args.count {
                leaseMinutes = Int(args[idx + 1]) ?? 15
                idx += 2
            } else {
                remaining.append(a)
                idx += 1
            }
        }

        guard let sub = remaining.first else {
            fputs("Usage: lazo phone [--on <device_id>] [--local-lease-fallback] <ready|observe|tap-text|wait-text|shot|tap|swipe|key|type|launch|apps|devices|locked> [args...]\n", stderr)
            return 2
        }
        let subArgs = Array(remaining.dropFirst())

        let config = try LazoConfigLoader.load()
        let device = try PhoneController.resolvePhoneHost(in: config, explicitDeviceID: explicitDevice)
        let leaseStore = LeaseStore(config: config, allowLocalFallback: localFallback ? true : nil)
        let historyStore = HistoryStore(fileURL: config.expandedHistoryFileURL)
        let holder = LeaseStore.resolveHolder()
        var acquiredHere = false

        if !noLease {
            let outcome = try leaseStore.ensure(
                device: device.primaryLeaseKey,
                holder: holder,
                reason: "lazo phone \(sub)",
                minutes: leaseMinutes
            )
            switch outcome {
            case .acquired:
                acquiredHere = true
            case .alreadyHeldBySelf:
                break
            case .conflict(let existing):
                _ = try reportLeaseOutcome(.conflict(existing), device: device.id, json: false)
                return 3
            default:
                break
            }
        }
        defer {
            if acquiredHere {
                _ = try? leaseStore.release(device: device.primaryLeaseKey, holder: holder)
            }
        }

        let probe = await TCPProber.probeDevice(device, timeout: Double(config.probeTimeoutMs) / 1000.0)
        let start = Date()

        do {
            switch sub {
            case "ready":
                let bundle = subArgs.first
                let (state, dismissed, woke) = try PhoneController.ready(device: device, bundleID: bundle, reachableHost: probe.reachableHost)
                var line = "ready: \(state.appName.isEmpty ? "unknown" : state.appName) (\(state.bundleID.isEmpty ? "unknown" : state.bundleID)) on \(device.id)"
                if woke {
                    line += " [woke]"
                }
                if !dismissed.isEmpty {
                    line += " [dismissed: \(dismissed.joined(separator: ", "))]"
                }
                print(line)
                historyStore.append(HistoryEntry(
                    action: "phone.ready",
                    device: device.id,
                    holder: holder,
                    detail: bundle ?? state.bundleID,
                    exitCode: 0,
                    durationMs: max(1, Int(Date().timeIntervalSince(start) * 1000))
                ))
                return 0

            case "observe":
                let diff = subArgs.contains("--diff")
                let passArgs = subArgs.filter { $0 != "--diff" }
                let out = try PhoneController.observe(
                    device: device,
                    extraArgs: passArgs,
                    diff: diff,
                    reachableHost: probe.reachableHost
                )
                print(out, terminator: out.hasSuffix("\n") ? "" : "\n")
                return 0

            case "tap-text":
                let exact = subArgs.contains("--exact")
                let allowRisky = subArgs.contains("--allow-risky")
                let matchIndex = intFlag("--index", in: subArgs) ?? 0
                let area = stringFlag("--area", in: subArgs).flatMap(PhoneRect.parse)
                let pos = positionalArgs(from: subArgs, valueFlags: ["--index", "--area"])
                guard let query = pos.first, !query.isEmpty else {
                    fputs("Usage: lazo phone tap-text <query> [--index N] [--exact] [--area x,y,w,h] [--allow-risky]\n", stderr)
                    return 2
                }
                let el = try PhoneController.tapText(
                    device: device,
                    query: query,
                    index: matchIndex,
                    exact: exact,
                    area: area,
                    allowRisky: allowRisky,
                    reachableHost: probe.reachableHost
                )
                let c = el.center
                print("tapped: \(el.kind) \"\(el.label)\" at (\(c.x),\(c.y))")
                return 0

            case "wait-text":
                let exact = subArgs.contains("--exact")
                let gone = subArgs.contains("--gone")
                let timeout = doubleFlag("--timeout", in: subArgs) ?? 15.0
                let area = stringFlag("--area", in: subArgs).flatMap(PhoneRect.parse)
                let anyList = stringFlag("--any", in: subArgs)?
                    .split(separator: ",")
                    .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty } ?? []
                let pos = positionalArgs(from: subArgs, valueFlags: ["--timeout", "--area", "--any"])
                let queries = anyList.isEmpty ? pos : (pos + anyList)
                guard !queries.isEmpty else {
                    fputs("Usage: lazo phone wait-text [<query>] [--any \"A,B\"] [--gone] [--area x,y,w,h] [--timeout 15] [--exact]\n", stderr)
                    return 2
                }
                let (el, elapsed) = try PhoneController.waitText(
                    device: device,
                    queries: queries,
                    timeout: timeout,
                    exact: exact,
                    gone: gone,
                    area: area,
                    reachableHost: probe.reachableHost
                )
                if gone {
                    print(String(format: "gone: \"%@\" in %.1fs", queries.joined(separator: " | "), elapsed))
                } else if let el {
                    let c = el.center
                    print(String(format: "found: %@ \"%@\" at (%d,%d) in %.1fs", el.kind, el.label, c.x, c.y, elapsed))
                }
                return 0

            case "type":
                let allowRisky = subArgs.contains("--allow-risky")
                let passArgs = subArgs.filter { $0 != "--allow-risky" }
                let out = try PhoneController.safeType(
                    device: device,
                    typeArgs: passArgs,
                    allowRisky: allowRisky,
                    reachableHost: probe.reachableHost
                )
                if !out.isEmpty {
                    print(out, terminator: out.hasSuffix("\n") ? "" : "\n")
                }
                return 0

            case "shot":
                let allowBlank = subArgs.contains("--allow-blank")
                let outDirStr = stringFlag("--out", in: subArgs) ?? "~/Library/Caches/lazo/shots"
                let pos = positionalArgs(from: subArgs, valueFlags: ["--out"])
                let shotName = pos.first ?? "screen"
                let outDir = URL(fileURLWithPath: LazoPaths.expandTilde(outDirStr), isDirectory: true)
                let (localURL, info) = try PhoneController.captureScreenshot(
                    device: device,
                    name: shotName,
                    localDirectory: outDir,
                    validate: !allowBlank,
                    reachableHost: probe.reachableHost
                )
                print(localURL.path)
                if let info {
                    fputs("ok: \(info.width)x\(info.height) luma=\(info.minLuma)..\(info.maxLuma) buckets=\(info.uniqueBuckets)\n", stderr)
                }
                return 0

            case "tap", "swipe", "key", "launch", "apps", "devices", "locked", "screen", "wake":
                let out = try PhoneController.runRemoteIOSCtl(
                    device: device,
                    args: [sub] + subArgs,
                    reachableHost: probe.reachableHost
                )
                print(out, terminator: out.hasSuffix("\n") ? "" : "\n")
                return 0

            default:
                fputs("lazo phone: unknown subcommand '\(sub)'\n", stderr)
                return 2
            }
        } catch PhoneControlError.blockedByPolicy(let msg) {
            fputs("lazo phone: BLOCKED by phone safety guard: \(msg)\n", stderr)
            return 4
        } catch {
            fputs("lazo phone: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    private static func runCheckShot(args: [String]) -> Int32 {
        let quiet = args.contains("-q") || args.contains("--quiet")
        let files = args.filter { !$0.hasPrefix("-") }
        guard !files.isEmpty else {
            fputs("Usage: lazo check-shot [-q] <image.png|image.jpg> [...]\n", stderr)
            return 2
        }
        var failed = false
        for raw in files {
            let url = URL(fileURLWithPath: LazoPaths.expandTilde(raw))
            do {
                let info = try ScreenshotValidator.validate(fileAt: url)
                if !quiet {
                    print("ok: \(url.path) (\(info.width)x\(info.height), luma=\(info.minLuma)..\(info.maxLuma), buckets=\(info.uniqueBuckets))")
                }
            } catch {
                fputs("lazo check-shot: INVALID \(error.localizedDescription)\n", stderr)
                failed = true
            }
        }
        return failed ? 1 : 0
    }

    // MARK: - doctor

    private static func runDoctor() -> Int32 {
        let fm = FileManager.default
        let cfgURL = LazoPaths.defaultConfigURL
        let loaded = LazoConfigLoader.loadOrEmpty(from: cfgURL)
        var issues = 0

        print("Lazo \(lazoVersion) doctor")
        print("")

        if !loaded.exists {
            print("[!] Config:       missing (\(cfgURL.path)) -> run `lazo init`")
            issues += 1
        } else if let err = loaded.error {
            print("[x] Config:       invalid (\(err))")
            issues += 1
        } else {
            print("[ok] Config:      \(cfgURL.path) (\(loaded.config.devices.count) device(s))")
        }

        let term = TerminalLauncher.detectTerminal(preference: loaded.config.terminal)
        print("[ok] Terminal:    \(term.rawValue) (preference: \(loaded.config.terminal))")

        let ssOK = fm.fileExists(atPath: "/System/Applications/Utilities/Screen Sharing.app")
        print("[\(ssOK ? "ok" : "!")] ScreenShare: \(ssOK ? "Screen Sharing.app" : "not found")")

        if let rdpApp = RDPLauncher.installedAppPath() {
            print("[ok] RDP client:  \(rdpApp)")
        } else {
            print("[--] RDP client:  not installed (optional: brew install --cask windows-app)")
        }

        let tsPaths = ["/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale", "/Applications/Tailscale.app/Contents/MacOS/Tailscale"]
        if let ts = tsPaths.first(where: { fm.isExecutableFile(atPath: $0) }) {
            print("[ok] Tailscale:   \(ts)")
        } else {
            print("[--] Tailscale:   not installed (optional)")
        }

        let leasesDir = loaded.config.expandedLeasesDirURL.path
        let leasesOK = fm.fileExists(atPath: leasesDir)
        print("[ok] Leases dir:  \(leasesDir)\(leasesOK ? "" : " (will be created on first lease)")")

        if let inbox = loaded.config.inbox, inbox.enabled {
            print("[ok] Inbox hook:  enabled (\(inbox.effectiveStateFileURL.path))")
        } else {
            print("[--] Inbox hook:  disabled (optional)")
        }

        return issues == 0 ? 0 : 1
    }

    // MARK: - Helpers

    private static func stringFlag(_ flag: String, in args: [String]) -> String? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }

    private static func intFlag(_ flag: String, in args: [String]) -> Int? {
        stringFlag(flag, in: args).flatMap(Int.init)
    }

    private static func doubleFlag(_ flag: String, in args: [String]) -> Double? {
        stringFlag(flag, in: args).flatMap(Double.init)
    }

    private static func positionalArgs(from args: [String], valueFlags: Set<String>) -> [String] {
        var out: [String] = []
        var skipNext = false
        for arg in args {
            if skipNext {
                skipNext = false
                continue
            }
            if valueFlags.contains(arg) {
                skipNext = true
                continue
            }
            if arg.hasPrefix("-") { continue }
            out.append(arg)
        }
        return out
    }

    private static func pad(_ s: String, _ width: Int) -> String {
        if s.count >= width { return s }
        return s + String(repeating: " ", count: width - s.count)
    }

    private static func printUsage() {
        print("""
        lazo \(lazoVersion) - lightweight multi-machine & Coding Agent fleet CLI

        Usage:
          lazo init [--force] [--timeout 2.5]             Discover LAN/Tailscale/SSH hosts & create config.json
          lazo status [--json]                            Probe devices, capabilities, constraints, and leases
          lazo guide                                      Print agent-ready fleet roster, constraints, and rules
          lazo pick --cap <tag> [--lease 30] [--json]     Select best online free device by capability (+ optional lease)
          lazo connect [--dry-run] [--with-mcp]           Install Lazo Skill for Claude/Codex/Antigravity/Cursor (+ optional MCP)
          lazo mcp                                        Run on-demand stdio MCP server for coding agents
          lazo open <id> [--rfb|--high-perf]              Open native Screen Sharing, RDP, or SSH terminal
          lazo ssh <id> [-- <command...>]                 Open SSH in terminal or run a remote command
          lazo sh <id> [--lease N] [--] <cmd>             Run a fast remote shell command without repo upload
          lazo wake <id> [--timeout 45]                   Wake a sleeping machine via WOL / Bonjour and wait for SSH
          lazo push <id> <src...> <remote_dest>           Compressed resumable rsync push with automatic retry
          lazo pull <id> <remote_src...> <local_dest>     Compressed resumable rsync pull with automatic retry
          lazo lease <claim|ensure|check|release|show>    Coordinate exclusive device/group leases across agents
          lazo run <id> [--lease 30] [--no-sync] -- <cmd> Sync git snapshot and run command cleanly on remote
          lazo phone [--on <id>] <ready|observe|tap-text|wait-text|shot|...>
                                                          Drive USB iPhone headlessly via remote host (auto-lease + alert clear)
          lazo check-shot [-q] <image...>                 Validate PNG/JPEG screenshots against blank, black, white, or corrupt frames
          lazo history [--limit 20] [--device <id>]       Inspect recent fleet operations worklog
          lazo notify --title <text> [...]                Push an item to local inbox.json
          lazo inbox [--json]                             List current inbox items
          lazo doctor                                     Check config, terminal, Screen Sharing, RDP, and Tailscale
        """)
    }
}
