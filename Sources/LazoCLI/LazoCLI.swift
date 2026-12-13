import Darwin
import Foundation
import LazoCore

private let lazoVersion = "0.1.0"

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
        case "lease":
            return try runLease(args: args)
        case "run":
            return try await runRemote(args: args)
        case "notify":
            return try runNotify(args: args)
        case "inbox":
            return try runInbox(args: args)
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
        let leases = LeaseStore(directory: config.expandedLeasesDirURL).activeLeases(for: config.devices)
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
            fputs("Usage: lazo lease <claim|ensure|check|release|show> [device_id] [--minutes N] [--reason TEXT] [--holder ID] [--force] [--json]\n", stderr)
            return 2
        }
        let rest = Array(args.dropFirst())
        let config = LazoConfigLoader.loadOrEmpty().config
        let store = LeaseStore(directory: config.expandedLeasesDirURL)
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

        let leaseKey = config.device(id: target)?.effectiveLeaseNames.first ?? target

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
            return try reportLeaseOutcome(outcome, device: target, json: jsonOut)

        case "claim":
            let outcome = try store.claim(device: leaseKey, holder: holder, reason: reason, minutes: minutes, force: force)
            return try reportLeaseOutcome(outcome, device: target, json: jsonOut)

        case "ensure":
            let outcome = try store.ensure(device: leaseKey, holder: holder, reason: reason, minutes: minutes)
            return try reportLeaseOutcome(outcome, device: target, json: jsonOut)

        case "release":
            let outcome = try store.release(device: leaseKey, holder: holder, force: force)
            return try reportLeaseOutcome(outcome, device: target, json: jsonOut)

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
        let leaseMinutes = intFlag("--lease", in: head) ?? 30
        let reason = stringFlag("--reason", in: head) ?? "lazo run: \(command.joined(separator: " "))"

        let leaseStore = LeaseStore(directory: config.expandedLeasesDirURL)
        let leaseKey = device.effectiveLeaseNames.first ?? device.id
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

        let probe = await TCPProber.probeDevice(device, timeout: Double(config.probeTimeoutMs) / 1000.0)
        return try RemoteRunner.run(
            device: device,
            command: command,
            reachableHost: probe.reachableHost,
            options: RemoteRunner.Options(syncRepo: !noSync, forceReadOnly: force)
        )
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
          lazo init [--force] [--timeout 2.5]             Discover LAN/Tailscale hosts & create config.json
          lazo status [--json]                            Probe devices, leases, and active sessions
          lazo open <id> [--rfb|--high-perf]              Open native Screen Sharing, RDP, or SSH terminal
          lazo ssh <id> [-- <command...>]                 Open SSH in terminal or run a remote command
          lazo lease <claim|ensure|check|release|show>    Coordinate exclusive device leases across agents
          lazo run <id> [--lease 30] [--no-sync] -- <cmd> Sync git snapshot and run command cleanly on remote
          lazo notify --title <text> [...]                Push an item to local inbox.json
          lazo inbox [--json]                             List current inbox items
          lazo doctor                                     Check config, terminal, Screen Sharing, RDP, and Tailscale
        """)
    }
}
