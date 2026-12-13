import Foundation

public enum MCPServer {
    public static let protocolVersion = "2024-11-05"

    public static func serveStdio(configURL: URL = LazoPaths.defaultConfigURL, version: String = "0.2.0") async {
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if let response = await handleLine(trimmed, configURL: configURL, version: version) {
                print(response)
                fflush(stdout)
            }
        }
    }

    public static func handleLine(
        _ line: String,
        configURL: URL = LazoPaths.defaultConfigURL,
        version: String = "0.2.0"
    ) async -> String? {
        guard let data = line.data(using: .utf8),
              let req = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let method = req["method"] as? String else {
            return encodeJSON([
                "jsonrpc": "2.0",
                "id": NSNull(),
                "error": ["code": -32700, "message": "Parse error"],
            ])
        }

        let id = req["id"]
        // Notifications have no id -> no response per JSON-RPC 2.0
        if id == nil || id is NSNull {
            return nil
        }

        let params = req["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            return encodeJSON([
                "jsonrpc": "2.0",
                "id": id!,
                "result": [
                    "protocolVersion": protocolVersion,
                    "capabilities": ["tools": [String: Any]()],
                    "serverInfo": ["name": "lazo", "version": version],
                ],
            ])

        case "ping":
            return encodeJSON(["jsonrpc": "2.0", "id": id!, "result": [String: Any]()])

        case "tools/list":
            return encodeJSON([
                "jsonrpc": "2.0",
                "id": id!,
                "result": ["tools": toolDefinitions()],
            ])

        case "tools/call":
            let toolName = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            let (text, isError) = await callTool(name: toolName, args: args, configURL: configURL)
            return encodeJSON([
                "jsonrpc": "2.0",
                "id": id!,
                "result": [
                    "content": [["type": "text", "text": text]],
                    "isError": isError,
                ],
            ])

        default:
            return encodeJSON([
                "jsonrpc": "2.0",
                "id": id!,
                "error": ["code": -32601, "message": "Method not found: \(method)"],
            ])
        }
    }

    private static func toolDefinitions() -> [[String: Any]] {
        [
            [
                "name": "lazo_status",
                "description": "Probe all configured Lazo machines and return online status, latency, capabilities, constraints, and active device leases.",
                "inputSchema": ["type": "object", "properties": [String: Any]()],
            ],
            [
                "name": "lazo_guide",
                "description": "Return the live Lazo fleet guide, operational rules, machine roster, constraints, and recent activity.",
                "inputSchema": ["type": "object", "properties": [String: Any]()],
            ],
            [
                "name": "lazo_lease_ensure",
                "description": "Acquire or confirm an exclusive lease on a remote machine (or its shared lease_group) before running builds or tests.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "device": ["type": "string", "description": "Device id from lazo_status"],
                        "reason": ["type": "string", "description": "Short reason for holding the machine"],
                        "minutes": ["type": "integer", "description": "Lease duration in minutes (default 30)"],
                        "holder": ["type": "string", "description": "Optional explicit holder identifier"],
                    ],
                    "required": ["device"],
                ],
            ],
            [
                "name": "lazo_lease_release",
                "description": "Release an active device lease early when work on that machine finishes.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "device": ["type": "string", "description": "Device id to release"],
                        "holder": ["type": "string", "description": "Optional explicit holder identifier"],
                    ],
                    "required": ["device"],
                ],
            ],
            [
                "name": "lazo_pick",
                "description": "Select the best online, unleased device matching required capabilities, optionally acquiring an exclusive lease in one step.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "capabilities": [
                            "type": "array",
                            "items": ["type": "string"],
                            "description": "Required capability tags (e.g. [\"linux-ci\"] or [\"macos\", \"ui-qa\"])",
                        ],
                        "writable": ["type": "boolean", "description": "Exclude read_only devices (default true when lease_minutes is set)"],
                        "lease_minutes": ["type": "integer", "description": "Optional lease duration in minutes to acquire atomically"],
                        "reason": ["type": "string", "description": "Short reason when acquiring a lease"],
                        "holder": ["type": "string", "description": "Optional explicit holder identifier"],
                    ],
                ],
            ],
            [
                "name": "lazo_history",
                "description": "Read recent fleet operations (leases, remote runs, transfers, wakes) from history.jsonl.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "limit": ["type": "integer", "description": "Number of recent entries (default 20)"],
                        "device": ["type": "string", "description": "Optional device id filter"],
                    ],
                ],
            ],
        ]
    }

    private static func callTool(name: String, args: [String: Any], configURL: URL) async -> (String, Bool) {
        let loaded = LazoConfigLoader.loadOrEmpty(from: configURL)
        let config = loaded.config
        let leaseStore = LeaseStore(config: config)
        let historyStore = HistoryStore(fileURL: config.expandedHistoryFileURL)

        switch name {
        case "lazo_status":
            let probes = await TCPProber.probeAll(devices: config.devices, timeoutMs: config.probeTimeoutMs)
            let leases = leaseStore.activeLeases(for: config.devices)
            let rows: [[String: Any]] = config.devices.map { d in
                let p = probes[d.id] ?? ProbeResult()
                var row: [String: Any] = [
                    "id": d.id,
                    "name": d.name,
                    "kind": d.remote.kind.rawValue,
                    "online": p.isOnline,
                    "read_only": d.isReadOnly,
                ]
                if let h = p.reachableHost { row["reachable_host"] = h }
                if let ms = p.latencyMs { row["latency_ms"] = ms }
                if let caps = d.capabilities { row["capabilities"] = caps }
                if let c = d.constraints { row["constraints"] = c }
                if let g = d.leaseGroup { row["lease_group"] = g }
                if let l = leases[d.id] {
                    row["lease"] = [
                        "holder": l.holder,
                        "reason": l.reason,
                        "remaining_minutes": max(1, l.remainingSeconds() / 60),
                    ]
                }
                return row
            }
            return (encodeJSON(["devices": rows]) ?? "{}", false)

        case "lazo_guide":
            let probes = await TCPProber.probeAll(devices: config.devices, timeoutMs: config.probeTimeoutMs)
            let leases = leaseStore.activeLeases(for: config.devices)
            let recent = historyStore.recent(limit: 5)
            return (FleetGuide.render(config: config, probes: probes, leases: leases, recentHistory: recent), false)

        case "lazo_lease_ensure":
            guard let devId = args["device"] as? String, !devId.isEmpty else {
                return ("Missing required argument: device", true)
            }
            let reason = args["reason"] as? String ?? "mcp"
            let minutes = args["minutes"] as? Int ?? 30
            let holder = LeaseStore.resolveHolder(explicit: args["holder"] as? String)
            let leaseKey = config.device(id: devId)?.primaryLeaseKey ?? devId
            do {
                let outcome = try leaseStore.ensure(device: leaseKey, holder: holder, reason: reason, minutes: minutes)
                switch outcome {
                case .acquired(let rec):
                    historyStore.append(HistoryEntry(action: "lease.ensure", device: devId, holder: holder, detail: reason, exitCode: 0))
                    return (encodeJSON(["status": "acquired", "device": devId, "lease_key": leaseKey, "holder": rec.holder, "expires_at": rec.expiresAt]) ?? "{}", false)
                case .alreadyHeldBySelf(let rec):
                    return (encodeJSON(["status": "held_by_self", "device": devId, "lease_key": leaseKey, "holder": rec.holder, "expires_at": rec.expiresAt]) ?? "{}", false)
                case .conflict(let rec):
                    historyStore.append(HistoryEntry(action: "lease.conflict", device: devId, holder: holder, detail: "held by \(rec.holder)", exitCode: 3))
                    return (encodeJSON(["status": "busy", "busy": true, "device": devId, "lease_key": leaseKey, "held_by": rec.holder, "reason": rec.reason, "remaining_minutes": max(1, rec.remainingSeconds() / 60)]) ?? "{}", true)
                default:
                    return ("Unexpected lease state", true)
                }
            } catch {
                return ("Lease error: \(error.localizedDescription)", true)
            }

        case "lazo_lease_release":
            guard let devId = args["device"] as? String, !devId.isEmpty else {
                return ("Missing required argument: device", true)
            }
            let holder = LeaseStore.resolveHolder(explicit: args["holder"] as? String)
            let leaseKey = config.device(id: devId)?.primaryLeaseKey ?? devId
            do {
                let outcome = try leaseStore.release(device: leaseKey, holder: holder)
                switch outcome {
                case .released(let wasHeld):
                    if wasHeld {
                        historyStore.append(HistoryEntry(action: "lease.release", device: devId, holder: holder, exitCode: 0))
                    }
                    return (encodeJSON(["status": "released", "was_held": wasHeld]) ?? "{}", false)
                case .conflict(let rec):
                    return (encodeJSON(["status": "conflict", "held_by": rec.holder]) ?? "{}", true)
                default:
                    return ("Unexpected release state", true)
                }
            } catch {
                return ("Release error: \(error.localizedDescription)", true)
            }

        case "lazo_pick":
            let caps = args["capabilities"] as? [String] ?? []
            let writable = args["writable"] as? Bool ?? false
            let leaseMinutes = args["lease_minutes"] as? Int
            let reason = args["reason"] as? String ?? "mcp pick"
            let holder = LeaseStore.resolveHolder(explicit: args["holder"] as? String)
            do {
                let res = try await DevicePicker.pick(
                    config: config,
                    requiredCaps: caps,
                    writableOnly: writable,
                    leaseMinutes: leaseMinutes,
                    reason: reason,
                    holder: holder
                )
                switch res {
                case .selected(let sel):
                    if sel.leaseAcquired {
                        historyStore.append(HistoryEntry(action: "pick.lease", device: sel.device.id, holder: holder, detail: reason, exitCode: 0))
                    }
                    var obj: [String: Any] = [
                        "id": sel.device.id,
                        "name": sel.device.name,
                        "kind": sel.device.remote.kind.rawValue,
                        "lease_acquired": sel.leaseAcquired,
                    ]
                    if let h = sel.probe.reachableHost { obj["reachable_host"] = h }
                    if let ms = sel.probe.latencyMs { obj["latency_ms"] = ms }
                    if let c = sel.device.constraints { obj["constraints"] = c }
                    if let l = sel.lease { obj["expires_at"] = l.expiresAt }
                    return (encodeJSON(obj) ?? "{}", false)
                case .unavailable(let why):
                    return (encodeJSON(["error": why.message]) ?? "{}", true)
                }
            } catch {
                return ("Pick error: \(error.localizedDescription)", true)
            }

        case "lazo_history":
            let limit = args["limit"] as? Int ?? 20
            let dev = args["device"] as? String
            let items = historyStore.recent(limit: limit, device: dev)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
            let json = (try? encoder.encode(items)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
            return (json, false)

        default:
            return ("Unknown tool: \(name)", true)
        }
    }

    private static func encodeJSON(_ obj: Any) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}
