import Foundation
import Network
import os

public struct DiscoveredHost: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var address: String
    public var source: String
    public var services: Set<String>
    public var osHint: String?

    public init(
        id: String,
        name: String,
        address: String,
        source: String,
        services: Set<String> = [],
        osHint: String? = nil
    ) {
        self.id = id
        self.name = name
        self.address = address
        self.source = source
        self.services = services
        self.osHint = osHint
    }
}

public enum DeviceDiscovery {
    public static func discoverAll(bonjourSeconds: TimeInterval = 2.5) async -> [DiscoveredHost] {
        async let bonjour = discoverBonjour(duration: bonjourSeconds)
        async let tailscale = discoverTailscale()

        let bList = await bonjour
        let tList = await tailscale
        return merge(bonjour: bList, tailscale: tList)
    }

    public static func discoverBonjour(duration: TimeInterval = 2.5) async -> [DiscoveredHost] {
        let types = ["_rfb._tcp", "_ssh._tcp", "_rdp._tcp"]
        return await withTaskGroup(of: [(name: String, service: String)].self) { group in
            for svc in types {
                group.addTask {
                    await browseService(type: svc, duration: duration)
                }
            }
            var byName: [String: Set<String>] = [:]
            for await entries in group {
                for e in entries {
                    byName[e.name, default: []].insert(e.service)
                }
            }
            let localName = Host.current().localizedName ?? ""
            return byName
                .filter { $0.key != localName }
                .sorted { $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }
                .map { name, services in
                    let slug = slugify(name)
                    let host = bonjourHost(for: name)
                    return DiscoveredHost(
                        id: slug,
                        name: name,
                        address: host,
                        source: "bonjour",
                        services: services,
                        osHint: services.contains("_rfb._tcp") ? "macOS" : (services.contains("_rdp._tcp") ? "windows" : nil)
                    )
                }
        }
    }

    private static func browseService(type: String, duration: TimeInterval) async -> [(name: String, service: String)] {
        let descriptor = NWBrowser.Descriptor.bonjour(type: type, domain: "local.")
        let params = NWParameters()
        params.includePeerToPeer = false
        let browser = NWBrowser(for: descriptor, using: params)

        return await withCheckedContinuation { continuation in
            struct State: Sendable {
                var names = Set<String>()
                var finished = false
            }
            let state = OSAllocatedUnfairLock(initialState: State())
            let queue = DispatchQueue(label: "fun.tw93.lazo.bonjour.\(type)")

            let finish: @Sendable () -> Void = {
                let snapshot: Set<String>? = state.withLock { s in
                    if s.finished { return nil }
                    s.finished = true
                    return s.names
                }
                guard let snapshot else { return }
                browser.stateUpdateHandler = nil
                browser.browseResultsChangedHandler = nil
                browser.cancel()
                continuation.resume(returning: snapshot.map { ($0, type) })
            }

            browser.browseResultsChangedHandler = { results, _ in
                state.withLock { s in
                    for r in results {
                        if case .service(let name, _, _, _) = r.endpoint {
                            s.names.insert(name)
                        }
                    }
                }
            }
            browser.stateUpdateHandler = { browserState in
                if case .failed = browserState {
                    finish()
                }
            }
            browser.start(queue: queue)
            queue.asyncAfter(deadline: .now() + duration) {
                finish()
            }
        }
    }

    public static func discoverTailscale() async -> [DiscoveredHost] {
        let candidates = [
            "/opt/homebrew/bin/tailscale",
            "/usr/local/bin/tailscale",
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
        ]
        guard let bin = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            return []
        }
        return await Task.detached(priority: .utility) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: bin)
            proc.arguments = ["status", "--json"]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                proc.waitUntilExit()
                guard proc.terminationStatus == 0 else { return [] }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                return parseTailscaleStatus(data)
            } catch {
                return []
            }
        }.value
    }

    public static func parseTailscaleStatus(_ data: Data) -> [DiscoveredHost] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let peers = obj["Peer"] as? [String: [String: Any]] else {
            return []
        }
        var hosts: [DiscoveredHost] = []
        for (_, peer) in peers {
            let hostName = (peer["HostName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let dnsName = (peer["DNSName"] as? String)?
                .trimmingCharacters(in: CharacterSet(charactersIn: ". ")) ?? ""
            let ips = peer["TailscaleIPs"] as? [String] ?? []
            let address = !dnsName.isEmpty ? dnsName : (ips.first ?? "")
            guard !address.isEmpty else { continue }
            let display = !hostName.isEmpty ? hostName : address
            let os = (peer["OS"] as? String)?.lowercased()
            hosts.append(DiscoveredHost(
                id: slugify(display),
                name: display,
                address: address,
                source: "tailscale",
                services: [],
                osHint: os
            ))
        }
        return hosts.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public static func merge(bonjour: [DiscoveredHost], tailscale: [DiscoveredHost]) -> [DiscoveredHost] {
        var out = bonjour
        for t in tailscale {
            if let idx = out.firstIndex(where: { $0.id == t.id }) {
                if out[idx].osHint == nil { out[idx].osHint = t.osHint }
            } else {
                out.append(t)
            }
        }
        return out
    }

    public static func buildStarterConfig(
        from discovered: [DiscoveredHost],
        username: String = NSUserName()
    ) -> LazoConfig {
        var devices: [DeviceConfig] = []
        var usedIDs = Set<String>()

        for host in discovered {
            var devID = host.id
            var suffix = 2
            while !usedIDs.insert(devID).inserted {
                devID = "\(host.id)-\(suffix)"
                suffix += 1
            }

            let kind: RemoteKind
            let icon: String
            let subtitle: String
            if host.services.contains("_rdp._tcp") || host.osHint == "windows" {
                kind = .windowsRDP
                icon = "pc"
                subtitle = "Windows · RDP"
            } else if host.services.contains("_rfb._tcp") || host.osHint == "macos" || host.osHint == "macOS" {
                kind = .macScreen
                icon = "macmini"
                subtitle = "macOS · \(host.source == "tailscale" ? "Tailscale" : "LAN")"
            } else {
                kind = .sshOnly
                icon = "server.rack"
                subtitle = "SSH · \(host.source == "tailscale" ? "Tailscale" : "LAN")"
            }

            let port: UInt16 = (kind == .windowsRDP) ? 3389 : 22
            devices.append(DeviceConfig(
                id: devID,
                name: host.name,
                subtitle: subtitle,
                icon: icon,
                hosts: [HostEndpoint(label: host.source == "tailscale" ? "tailscale" : "lan", address: host.address, port: port)],
                remote: RemoteConfig(
                    kind: kind,
                    username: username,
                    port: kind == .macScreen ? 5900 : (kind == .windowsRDP ? 3389 : 22),
                    screenSharingMode: kind == .macScreen ? .highPerf : nil,
                    rdpScalePercent: kind == .windowsRDP ? 200 : nil
                ),
                ssh: SSHConfig(user: username)
            ))
        }

        return LazoConfig(
            version: 1,
            terminal: "auto",
            leasesDir: LazoPaths.defaultLeasesDir,
            probeTimeoutMs: 1200,
            devices: devices,
            inbox: nil
        )
    }

    public static func slugify(_ name: String) -> String {
        let lower = name.lowercased()
        var out = ""
        var prevDash = false
        for scalar in lower.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                out.unicodeScalars.append(scalar)
                prevDash = false
            } else if !prevDash && !out.isEmpty {
                out.append("-")
                prevDash = true
            }
        }
        let trimmed = out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? "device" : trimmed
    }

    public static func bonjourHost(for serviceName: String) -> String {
        let cleaned = serviceName
            .replacingOccurrences(of: " ", with: "-")
            .replacingOccurrences(of: "'", with: "")
        return cleaned.hasSuffix(".local") ? cleaned : "\(cleaned).local"
    }
}
