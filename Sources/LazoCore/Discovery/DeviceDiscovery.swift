import Darwin
import dnssd
import Foundation
import Network
import os

public struct DiscoveredHost: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var address: String
    public var secondaryAddress: String?
    public var source: String
    public var services: Set<String>
    public var osHint: String?
    public var usernameHint: String?
    public var sshTarget: String?
    public var sshPort: UInt16?
    public var macAddress: String?

    public init(
        id: String,
        name: String,
        address: String,
        secondaryAddress: String? = nil,
        source: String,
        services: Set<String> = [],
        osHint: String? = nil,
        usernameHint: String? = nil,
        sshTarget: String? = nil,
        sshPort: UInt16? = nil,
        macAddress: String? = nil
    ) {
        self.id = id
        self.name = name
        self.address = address
        self.secondaryAddress = secondaryAddress
        self.source = source
        self.services = services
        self.osHint = osHint
        self.usernameHint = usernameHint
        self.sshTarget = sshTarget
        self.sshPort = sshPort
        self.macAddress = macAddress
    }

    public var allAddresses: [String] {
        var out = [address]
        if let sec = secondaryAddress, !sec.isEmpty, sec != address {
            out.append(sec)
        }
        return out
    }
}

public enum DeviceDiscovery {
    public static func discoverAll(bonjourSeconds: TimeInterval = 2.0) async -> [DiscoveredHost] {
        async let bonjour = discoverBonjour(duration: bonjourSeconds)
        async let tailscale = discoverTailscale()
        async let sshHosts = discoverSSHConfig()

        let bList = await bonjour
        let tList = await tailscale
        let sList = await sshHosts

        let knownIPs = Set(bList.flatMap(\.allAddresses) + tList.flatMap(\.allAddresses))
        let arpTable = await readARPTable()
        let arpList = await discoverARPNeighbors(from: arpTable, excludingIPs: knownIPs)

        let enrichedBonjour = bList.map { h -> DiscoveredHost in
            var copy = h
            if copy.macAddress == nil, let mac = arpTable[h.address] {
                copy.macAddress = mac
            }
            return copy
        }

        return merge(bonjour: enrichedBonjour, arp: arpList, tailscale: tList, sshConfig: sList)
    }

    // MARK: - 1. Bonjour with real mDNS host + IPv4 resolution

    public static func discoverBonjour(duration: TimeInterval = 2.0) async -> [DiscoveredHost] {
        let types = ["_rfb._tcp", "_ssh._tcp", "_rdp._tcp"]
        let rawEntries = await withTaskGroup(of: [(name: String, service: String, domain: String)].self) { group in
            for svc in types {
                group.addTask {
                    await browseService(type: svc, duration: duration)
                }
            }
            var byName: [String: (services: Set<String>, domain: String)] = [:]
            for await entries in group {
                for e in entries {
                    var cur = byName[e.name] ?? ([], e.domain)
                    cur.services.insert(e.service)
                    byName[e.name] = cur
                }
            }
            return byName
        }

        let localNames = localMachineNames()

        return await withTaskGroup(of: DiscoveredHost?.self) { group in
            for (name, meta) in rawEntries {
                if localNames.contains(name.lowercased()) { continue }
                group.addTask {
                    let primarySvc = meta.services.contains("_rfb._tcp")
                        ? "_rfb._tcp"
                        : (meta.services.contains("_rdp._tcp") ? "_rdp._tcp" : (meta.services.first ?? "_ssh._tcp"))
                    let resolvedHost = resolveBonjourHostTarget(name: name, type: primarySvc, domain: meta.domain)
                    let mdnsHost = resolvedHost ?? bonjourHostFallback(for: name)
                    let ipv4 = resolveIPv4(hostname: mdnsHost)

                    if let ipv4, localIPv4Addresses().contains(ipv4) {
                        return nil
                    }

                    let primaryAddr = ipv4 ?? mdnsHost
                    let secondaryAddr: String? = (ipv4 != nil && mdnsHost != ipv4) ? mdnsHost : nil
                    let osHint: String? = meta.services.contains("_rfb._tcp")
                        ? "macos"
                        : (meta.services.contains("_rdp._tcp") ? "windows" : nil)

                    return DiscoveredHost(
                        id: slugify(name),
                        name: name,
                        address: primaryAddr,
                        secondaryAddress: secondaryAddr,
                        source: "bonjour",
                        services: meta.services,
                        osHint: osHint
                    )
                }
            }
            var hosts: [DiscoveredHost] = []
            for await item in group {
                if let item { hosts.append(item) }
            }
            return hosts.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    private static func browseService(type: String, duration: TimeInterval) async -> [(name: String, service: String, domain: String)] {
        let descriptor = NWBrowser.Descriptor.bonjour(type: type, domain: "local.")
        let params = NWParameters()
        params.includePeerToPeer = false
        let browser = NWBrowser(for: descriptor, using: params)

        return await withCheckedContinuation { continuation in
            struct State: Sendable {
                var items: [String: String] = [:]
                var finished = false
            }
            let state = OSAllocatedUnfairLock(initialState: State())
            let queue = DispatchQueue(label: "fun.tw93.lazo.bonjour.\(type)")

            let finish: @Sendable () -> Void = {
                let snapshot: [String: String]? = state.withLock { s in
                    if s.finished { return nil }
                    s.finished = true
                    return s.items
                }
                guard let snapshot else { return }
                browser.stateUpdateHandler = nil
                browser.browseResultsChangedHandler = nil
                browser.cancel()
                continuation.resume(returning: snapshot.map { ($0.key, type, $0.value) })
            }

            browser.browseResultsChangedHandler = { results, _ in
                state.withLock { s in
                    for r in results {
                        if case .service(let name, _, let domain, _) = r.endpoint {
                            s.items[name] = domain
                        }
                    }
                }
            }
            browser.stateUpdateHandler = { browserState in
                if case .failed = browserState { finish() }
            }
            browser.start(queue: queue)
            queue.asyncAfter(deadline: .now() + duration) { finish() }
        }
    }

    private final class ResolveBox {
        var hostTarget: String?
        var done = false
    }

    private static func resolveBonjourHostTarget(name: String, type: String, domain: String) -> String? {
        let box = ResolveBox()
        let context = Unmanaged.passUnretained(box).toOpaque()
        var sdRef: DNSServiceRef?

        let callback: DNSServiceResolveReply = { _, _, _, errorCode, _, hosttarget, _, _, _, ctx in
            guard let ctx else { return }
            let holder = Unmanaged<ResolveBox>.fromOpaque(ctx).takeUnretainedValue()
            if errorCode == kDNSServiceErr_NoError, let hosttarget {
                let raw = String(cString: hosttarget).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
                if !raw.isEmpty {
                    holder.hostTarget = raw
                }
            }
            holder.done = true
        }

        let err = DNSServiceResolve(&sdRef, 0, 0, name, type, domain, callback, context)
        guard err == kDNSServiceErr_NoError, let ref = sdRef else { return nil }
        defer { DNSServiceRefDeallocate(ref) }

        let fd = DNSServiceRefSockFD(ref)
        let deadline = Date().addingTimeInterval(0.8)
        while !box.done && Date() < deadline {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let remainingMs = max(10, Int32(deadline.timeIntervalSinceNow * 1000))
            let rc = poll(&pfd, 1, min(remainingMs, 150))
            if rc > 0 && (pfd.revents & Int16(POLLIN)) != 0 {
                if DNSServiceProcessResult(ref) != kDNSServiceErr_NoError { break }
            }
        }
        return box.hostTarget
    }

    private static func resolveIPv4(hostname: String) -> String? {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(hostname, nil, &hints, &res) == 0, let first = res else { return nil }
        defer { freeaddrinfo(first) }

        var ptr: UnsafeMutablePointer<addrinfo>? = first
        while let cur = ptr {
            if let sa = cur.pointee.ai_addr, cur.pointee.ai_family == AF_INET {
                var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(sa, cur.pointee.ai_addrlen, &hostBuf, socklen_t(hostBuf.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(decoding: hostBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    if !ip.isEmpty && !ip.hasPrefix("127.") {
                        return ip
                    }
                }
            }
            ptr = cur.pointee.ai_next
        }
        return nil
    }

    // MARK: - 2. ARP LAN neighbor fast probe (catches Windows RDP & Linux SSH + MAC addresses for WOL)

    private static func readARPTable() async -> [String: String] {
        let rawText: String = await Task.detached(priority: .utility) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/sbin/arp")
            proc.arguments = ["-an"]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                return String(data: data, encoding: .utf8) ?? ""
            } catch {
                return ""
            }
        }.value
        return parseARPEntries(rawText)
    }

    public static func discoverARPNeighbors(
        from arpTable: [String: String]? = nil,
        excludingIPs: Set<String>
    ) async -> [DiscoveredHost] {
        let localIPs = localIPv4Addresses()
        let table: [String: String]
        if let arpTable {
            table = arpTable
        } else {
            table = await readARPTable()
        }

        let candidates = table.keys.sorted().filter { ip in
            !excludingIPs.contains(ip) && !localIPs.contains(ip)
        }
        guard !candidates.isEmpty else { return [] }

        return await withTaskGroup(of: DiscoveredHost?.self) { group in
            for ip in candidates.prefix(40) {
                let mac = table[ip]
                group.addTask {
                    async let rdp = TCPProber.tcpConnectMs(host: ip, port: 3389, timeout: 0.35)
                    async let vnc = TCPProber.tcpConnectMs(host: ip, port: 5900, timeout: 0.35)
                    async let ssh = TCPProber.tcpConnectMs(host: ip, port: 22, timeout: 0.35)

                    let r = await rdp
                    let v = await vnc
                    let s = await ssh

                    var services = Set<String>()
                    if r != nil { services.insert("_rdp._tcp") }
                    if v != nil { services.insert("_rfb._tcp") }
                    if s != nil { services.insert("_ssh._tcp") }
                    guard !services.isEmpty else { return nil }

                    let reverseName = reverseDNS(ip: ip)
                    let defaultName: String
                    if services.contains("_rdp._tcp") {
                        defaultName = reverseName ?? "Windows (\(ip))"
                    } else if services.contains("_rfb._tcp") {
                        defaultName = reverseName ?? "Mac (\(ip))"
                    } else {
                        defaultName = reverseName ?? "Host (\(ip))"
                    }
                    let osHint: String? = services.contains("_rdp._tcp")
                        ? "windows"
                        : (services.contains("_rfb._tcp") ? "macos" : nil)

                    return DiscoveredHost(
                        id: slugify(reverseName ?? "host-\(ip.replacingOccurrences(of: ".", with: "-"))"),
                        name: defaultName,
                        address: ip,
                        source: "lan",
                        services: services,
                        osHint: osHint,
                        macAddress: mac
                    )
                }
            }
            var found: [DiscoveredHost] = []
            for await item in group {
                if let item { found.append(item) }
            }
            return found.sorted { $0.address < $1.address }
        }
    }

    public static func parseARPOutput(_ text: String) -> [String] {
        parseARPEntries(text).keys.sorted()
    }

    /// Parses `arp -an` lines into `[ipv4: normalizedMAC]` (e.g. `00:1a:2b:3c:4d:5e`).
    public static func parseARPEntries(_ text: String) -> [String: String] {
        var entries: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let s = String(line)
            if s.contains("(incomplete)") || s.contains("ff:ff:ff:ff:ff:ff") { continue }
            guard let open = s.firstIndex(of: "("),
                  let close = s.firstIndex(of: ")"),
                  open < close else { continue }
            let ip = String(s[s.index(after: open)..<close])
            let parts = ip.split(separator: ".").compactMap { Int($0) }
            guard parts.count == 4 else { continue }
            // Skip multicast (224-239), broadcast (.255), link-local (169.254), loopback (127), router (.1)
            if parts[0] >= 224 || parts[0] == 127 || (parts[0] == 169 && parts[1] == 254) { continue }
            if parts[3] == 255 || parts[3] == 0 || parts[3] == 1 { continue }

            var mac = ""
            if let atRange = s.range(of: " at ") {
                let afterAt = s[atRange.upperBound...]
                let token = afterAt.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
                let octets = token.split(separator: ":")
                if octets.count == 6 {
                    let bytes = octets.compactMap { UInt8($0, radix: 16) }
                    if bytes.count == 6 {
                        mac = bytes.map { String(format: "%02x", $0) }.joined(separator: ":")
                    }
                }
            }
            if entries[ip] == nil || !mac.isEmpty {
                entries[ip] = mac
            }
        }
        return entries
    }

    private static func reverseDNS(ip: String) -> String? {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else { return nil }
        var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                getnameinfo(sa, socklen_t(MemoryLayout<sockaddr_in>.size), &hostBuf, socklen_t(hostBuf.count), nil, 0, NI_NAMEREQD)
            }
        }
        guard rc == 0 else { return nil }
        let name = String(decoding: hostBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        if name.isEmpty || name == ip { return nil }
        return name.replacingOccurrences(of: ".local", with: "")
    }

    // MARK: - 3. Tailscale peers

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
                secondaryAddress: (!dnsName.isEmpty && !ips.isEmpty) ? ips.first : nil,
                source: "tailscale",
                services: [],
                osHint: os
            ))
        }
        return hosts.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: - 4. ~/.ssh/config parser

    public static func discoverSSHConfig(at path: String = "~/.ssh/config") async -> [DiscoveredHost] {
        let expanded = LazoPaths.expandTilde(path)
        guard let text = try? String(contentsOfFile: expanded, encoding: .utf8) else {
            return []
        }
        return parseSSHConfig(text)
    }

    public static func parseSSHConfig(_ text: String) -> [DiscoveredHost] {
        let ignoredHosts: Set<String> = [
            "github.com", "ssh.github.com", "gist.github.com",
            "gitlab.com", "bitbucket.org", "gitee.com",
            "huggingface.co", "localhost", "127.0.0.1",
        ]

        struct Entry {
            var alias: String
            var hostName: String?
            var user: String?
            var port: UInt16?
        }

        var entries: [Entry] = []
        var current: Entry?

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first
                .map(String.init)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if line.isEmpty { continue }

            let tokens = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" })
                .map(String.init)
            guard tokens.count >= 2 else { continue }
            let key = tokens[0].lowercased()
            let val = tokens[1]

            if key == "host" {
                if let c = current { entries.append(c) }
                // Only simple single non-wildcard aliases
                if tokens.count == 2 && !val.contains("*") && !val.contains("?") && !val.hasPrefix("!") {
                    current = Entry(alias: val)
                } else {
                    current = nil
                }
            } else if current != nil {
                switch key {
                case "hostname": current?.hostName = val
                case "user": current?.user = val
                case "port": current?.port = UInt16(val)
                default: break
                }
            }
        }
        if let c = current { entries.append(c) }

        return entries.compactMap { e in
            let addr = (e.hostName ?? e.alias).trimmingCharacters(in: .whitespacesAndNewlines)
            let lowAlias = e.alias.lowercased()
            let lowAddr = addr.lowercased()
            if ignoredHosts.contains(lowAlias) || ignoredHosts.contains(lowAddr) { return nil }
            if lowAddr.contains("github.com") || lowAddr.contains("gitlab.com") || lowAddr.contains("bitbucket.org") {
                return nil
            }
            return DiscoveredHost(
                id: slugify(e.alias),
                name: e.alias,
                address: addr,
                source: "ssh_config",
                services: ["_ssh._tcp"],
                usernameHint: e.user,
                sshTarget: e.alias,
                sshPort: e.port
            )
        }
    }

    // MARK: - Merge & Starter Config Builder

    public static func merge(
        bonjour: [DiscoveredHost],
        arp: [DiscoveredHost] = [],
        tailscale: [DiscoveredHost] = [],
        sshConfig: [DiscoveredHost] = []
    ) -> [DiscoveredHost] {
        var out = bonjour

        func mergeOne(_ incoming: DiscoveredHost) {
            if let idx = out.firstIndex(where: { existing in
                existing.id == incoming.id ||
                    !Set(existing.allAddresses.map { $0.lowercased() })
                        .isDisjoint(with: Set(incoming.allAddresses.map { $0.lowercased() }))
            }) {
                out[idx].services.formUnion(incoming.services)
                if out[idx].osHint == nil { out[idx].osHint = incoming.osHint }
                if out[idx].usernameHint == nil { out[idx].usernameHint = incoming.usernameHint }
                if out[idx].sshTarget == nil { out[idx].sshTarget = incoming.sshTarget }
                if out[idx].sshPort == nil { out[idx].sshPort = incoming.sshPort }
                if out[idx].macAddress == nil, let mac = incoming.macAddress, !mac.isEmpty {
                    out[idx].macAddress = mac
                }
                if out[idx].secondaryAddress == nil, incoming.address != out[idx].address {
                    out[idx].secondaryAddress = incoming.address
                }
            } else {
                out.append(incoming)
            }
        }

        for h in arp { mergeOne(h) }
        for h in tailscale { mergeOne(h) }
        for h in sshConfig { mergeOne(h) }
        return out
    }

    public static func makeDeviceConfig(
        from host: DiscoveredHost,
        id: String? = nil,
        defaultUsername: String = NSUserName()
    ) -> DeviceConfig {
        let kind: RemoteKind
        let subtitle: String
        let sourceTag: String = {
            switch host.source {
            case "tailscale": return "Tailscale"
            case "ssh_config": return "SSH Config"
            default: return "LAN"
            }
        }()

        if host.services.contains("_rdp._tcp") || host.osHint == "windows" {
            kind = .windowsRDP
            subtitle = "Windows · RDP"
        } else if host.services.contains("_rfb._tcp") || host.osHint == "macos" || host.osHint == "macOS" {
            kind = .macScreen
            subtitle = "macOS · \(sourceTag)"
        } else {
            kind = .sshOnly
            subtitle = "SSH · \(sourceTag)"
        }

        let icon = inferIcon(name: host.name, kind: kind)
        let primaryPort: UInt16 = (kind == .windowsRDP) ? 3389 : (host.sshPort ?? 22)
        var endpoints = [HostEndpoint(label: host.source == "tailscale" ? "tailscale" : "lan", address: host.address, port: primaryPort)]
        if let sec = host.secondaryAddress, !sec.isEmpty, sec != host.address {
            let secLabel = sec.hasSuffix(".local") ? "mdns" : (sec.contains(".ts.net") ? "tailscale" : "alt")
            endpoints.append(HostEndpoint(label: secLabel, address: sec, port: primaryPort))
        }

        let user = host.usernameHint ?? defaultUsername
        var defaultCaps: [String] = {
            switch kind {
            case .macScreen: return ["macos", "screen-sharing"]
            case .windowsRDP: return ["windows", "rdp"]
            case .sshOnly: return ["ssh"]
            }
        }()
        if host.source == "tailscale" && !defaultCaps.contains("tailscale") {
            defaultCaps.append("tailscale")
        }
        let mac: String? = (host.macAddress?.isEmpty == false) ? host.macAddress : nil

        return DeviceConfig(
            id: id ?? host.id,
            name: host.name,
            subtitle: subtitle,
            icon: icon,
            hosts: endpoints,
            capabilities: defaultCaps,
            macAddress: mac,
            remote: RemoteConfig(
                kind: kind,
                username: user,
                port: kind == .macScreen ? 5900 : (kind == .windowsRDP ? 3389 : (host.sshPort ?? 22)),
                screenSharingMode: kind == .macScreen ? .highPerf : nil,
                rdpScalePercent: kind == .windowsRDP ? 200 : nil
            ),
            ssh: SSHConfig(user: user, port: host.sshPort, target: host.sshTarget)
        )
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
            devices.append(makeDeviceConfig(from: host, id: devID, defaultUsername: username))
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

    public static func inferIcon(name: String, kind: RemoteKind) -> String {
        let low = name.lowercased()
        if low.contains("macbook") || low.contains("laptop") { return "laptopcomputer" }
        if low.contains("mini") { return "macmini" }
        if low.contains("studio") { return "macstudio" }
        if low.contains("imac") { return "desktopcomputer" }
        if low.contains("mac pro") { return "macpro.gen3" }
        switch kind {
        case .macScreen: return "macmini"
        case .windowsRDP: return "pc"
        case .sshOnly: return "server.rack"
        }
    }

    public static func slugify(_ name: String) -> String {
        // Strip possessive owner prefixes like "Tw93的" or "Alice's " for cleaner CLI ids
        var cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = cleaned.range(of: #"^[^ ]{1,24}(?:的|'s\s+|’s\s+)"#, options: .regularExpression) {
            let remainder = String(cleaned[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !remainder.isEmpty {
                cleaned = remainder
            }
        }

        // Transliterate any remaining non-ASCII scripts to Latin ASCII
        let mutable = NSMutableString(string: cleaned)
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
        let ascii = (mutable as String).lowercased()

        var out = ""
        var prevDash = false
        for scalar in ascii.unicodeScalars {
            if (scalar.value >= 97 && scalar.value <= 122) || (scalar.value >= 48 && scalar.value <= 57) {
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

    public static func bonjourHostFallback(for serviceName: String) -> String {
        let cleaned = serviceName
            .replacingOccurrences(of: " ", with: "-")
            .replacingOccurrences(of: "'", with: "")
        return cleaned.hasSuffix(".local") ? cleaned : "\(cleaned).local"
    }

    private static func localMachineNames() -> Set<String> {
        var names = Set<String>()
        if let loc = Host.current().localizedName { names.insert(loc.lowercased()) }
        if let h = Host.current().name {
            names.insert(h.lowercased())
            names.insert(h.replacingOccurrences(of: ".local", with: "").lowercased())
        }
        return names
    }

    private static func localIPv4Addresses() -> Set<String> {
        var ips = Set<String>()
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return ips }
        defer { freeifaddrs(first) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            if let sa = cur.pointee.ai_addr_compat, sa.pointee.sa_family == UInt8(AF_INET) {
                var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &hostBuf, socklen_t(hostBuf.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(decoding: hostBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    if !ip.isEmpty { ips.insert(ip) }
                }
            }
            ptr = cur.pointee.ifa_next
        }
        return ips
    }
}

private extension ifaddrs {
    var ai_addr_compat: UnsafeMutablePointer<sockaddr>? { ifa_addr }
}
