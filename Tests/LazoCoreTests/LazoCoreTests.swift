import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import LazoCore

final class LazoCoreTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lazo-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testConfigRoundTripAndValidation() throws {
        let cfg = LazoConfig(
            version: 1,
            terminal: "kaku",
            leasesDir: "~/leases",
            probeTimeoutMs: 900,
            devices: [
                DeviceConfig(
                    id: "mini",
                    name: "Mac mini",
                    subtitle: "M4 · CI",
                    icon: "macmini",
                    hosts: [HostEndpoint(label: "lan", address: "192.0.2.10", port: 22)],
                    leaseNames: ["mini", "mini-ui"],
                    remote: RemoteConfig(kind: .macScreen, username: "alice", port: 5900, screenSharingMode: .highPerf),
                    ssh: SSHConfig(commandOverride: ["/usr/local/bin/my-ssh", "mini"])
                ),
            ],
            inbox: nil
        )
        let file = tempDir.appendingPathComponent("config.json")
        try LazoConfigLoader.save(cfg, to: file)
        let loaded = try LazoConfigLoader.load(from: file)
        XCTAssertEqual(loaded, cfg)
        XCTAssertFalse(loaded.isInboxEnabled)
        XCTAssertEqual(loaded.device(id: "mini")?.effectiveLeaseNames, ["mini", "mini-ui"])

        // Duplicate device IDs must fail validation
        var bad = cfg
        bad.devices.append(cfg.devices[0])
        XCTAssertThrowsError(try LazoConfigLoader.validate(bad))
    }

    func testLeaseLifecycleConflictAndExpiry() throws {
        let store = LeaseStore(directory: tempDir.appendingPathComponent("leases"))
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // Initially free
        XCTAssertEqual(try store.check(device: "mini", holder: "agent-a", now: t0), .free)

        // Agent A claims for 10 min
        let claimed = try store.claim(device: "mini", holder: "agent-a", reason: "run build", minutes: 10, now: t0)
        guard case .acquired(let recA) = claimed else {
            return XCTFail("Expected .acquired, got \(claimed)")
        }
        XCTAssertEqual(recA.holder, "agent-a")
        XCTAssertEqual(recA.reason, "run build")

        // Agent B hits conflict
        let conflict = try store.ensure(device: "mini", holder: "agent-b", reason: "test", minutes: 10, now: t0.addingTimeInterval(60))
        guard case .conflict(let held) = conflict else {
            return XCTFail("Expected .conflict, got \(conflict)")
        }
        XCTAssertEqual(held.holder, "agent-a")

        // Agent B cannot release Agent A's lease without force
        let badRelease = try store.release(device: "mini", holder: "agent-b", force: false, now: t0.addingTimeInterval(60))
        guard case .conflict = badRelease else {
            return XCTFail("Expected release conflict")
        }

        // Agent A ensure succeeds
        let ensureA = try store.ensure(device: "mini", holder: "agent-a", reason: "still building", minutes: 10, now: t0.addingTimeInterval(120))
        guard case .alreadyHeldBySelf = ensureA else {
            return XCTFail("Expected .alreadyHeldBySelf")
        }

        // Expired after 11 minutes -> Agent B can now acquire
        let tExpired = t0.addingTimeInterval(11 * 60)
        let afterExpiry = try store.ensure(device: "mini", holder: "agent-b", reason: "fresh run", minutes: 15, now: tExpired)
        guard case .acquired(let recB) = afterExpiry else {
            return XCTFail("Expected .acquired after expiry, got \(afterExpiry)")
        }
        XCTAssertEqual(recB.holder, "agent-b")

        // Alias lookup works across configured lease_names
        let dev = DeviceConfig(
            id: "studio",
            name: "Mac Studio",
            hosts: [HostEndpoint(address: "192.0.2.20")],
            leaseNames: ["testmac", "vm"],
            remote: RemoteConfig(kind: .macScreen)
        )
        _ = try store.claim(device: "testmac", holder: "agent-c", reason: "e2e", minutes: 15, now: tExpired)
        let active = store.activeLeases(for: [dev], now: tExpired)
        XCTAssertEqual(active["studio"]?.holder, "agent-c")

        // Owner release clears lease
        let rel = try store.release(device: "mini", holder: "agent-b", now: tExpired)
        XCTAssertEqual(rel, .released(wasHeld: true))
        XCTAssertNil(store.show(device: "mini", now: tExpired))
    }

    func testScreenSharingAndRDPBuilders() {
        let hi = ScreenSharingLauncher.screenSharingURL(host: "192.0.2.10", port: 5900, username: "alice", highPerformance: true)
        XCTAssertEqual(hi?.absoluteString, "vnc://alice@192.0.2.10:5900?quality=high&numVirtualDisplays=1&scalingMode=dynamicResolution")

        let std = ScreenSharingLauncher.screenSharingURL(host: "192.0.2.20", port: 5900, username: nil, highPerformance: false)
        XCTAssertEqual(std?.absoluteString, "vnc://192.0.2.20:5900?quality=full&numVirtualDisplays=0&scalingMode=scaled")

        let rdp = RDPLauncher.generateRDPContent(host: "198.51.100.30", port: 3389, username: "bob", scalePercent: 200)
        XCTAssertTrue(rdp.contains("full address:s:198.51.100.30:3389"))
        XCTAssertTrue(rdp.contains("username:s:bob"))
        XCTAssertTrue(rdp.contains("desktopscalefactor:i:200"))
        XCTAssertTrue(rdp.contains("dynamic resolution:i:1"))
    }

    func testSSHCommandBuilderAndShellQuoting() throws {
        let devOverride = DeviceConfig(
            id: "mini",
            name: "Mac mini",
            hosts: [HostEndpoint(address: "192.0.2.10")],
            remote: RemoteConfig(kind: .macScreen),
            ssh: SSHConfig(commandOverride: ["/usr/local/bin/my-ssh", "mini"])
        )
        let argv1 = try SSHCommandBuilder.buildArgv(for: devOverride, remoteCommand: ["uname -a"])
        XCTAssertEqual(argv1, ["/usr/local/bin/my-ssh", "mini", "uname -a"])

        let devDirect = DeviceConfig(
            id: "box",
            name: "Linux Box",
            hosts: [HostEndpoint(address: "203.0.113.5")],
            remote: RemoteConfig(kind: .sshOnly),
            ssh: SSHConfig(user: "dev", port: 2222)
        )
        let argv2 = try SSHCommandBuilder.buildArgv(for: devDirect)
        XCTAssertEqual(argv2, ["/usr/bin/ssh", "-p", "2222", "dev@203.0.113.5"])

        XCTAssertEqual(SSHCommandBuilder.shellQuote("hello 'world'"), "'hello '\\''world'\\'''")
    }

    func testRemoteRunnerScriptAndReadOnlyGuard() {
        let script = RemoteRunner.buildRemoteScript(
            workdirRoot: "/tmp/lazo-runs",
            env: ["FOO": "bar baz"],
            command: ["swift", "test"]
        )
        XCTAssertTrue(script.contains("trap 'rm -rf \"$WORK\"' EXIT"))
        XCTAssertTrue(script.contains("payload.tar.gz"))
        XCTAssertTrue(script.contains("tar -xzf"))
        XCTAssertTrue(script.contains("export FOO='bar baz'"))
        XCTAssertTrue(script.contains("swift test"))

        let invoker = RemoteRunner.buildRemoteInvoker(encodedScript: "ZWNobyBoaQ==")
        XCTAssertTrue(invoker.hasPrefix("/bin/bash -c "))
        XCTAssertFalse(invoker.contains("| /bin/bash -s"))
        XCTAssertEqual(RemoteRunner.formatNoSyncCommand(["echo hi; hostname"]), "echo hi; hostname")
        XCTAssertEqual(RemoteRunner.formatNoSyncCommand(["ls", "-la", "/tmp/a b"]), "ls -la '/tmp/a b'")

        let readOnlyDev = DeviceConfig(
            id: "air",
            name: "Air",
            hosts: [HostEndpoint(address: "MacBook-Air.local")],
            remote: RemoteConfig(kind: .sshOnly),
            readOnly: true
        )
        XCTAssertThrowsError(try RemoteRunner.run(device: readOnlyDev, command: ["ls"]))
    }

    func testInboxOfflineQueueAndFlushReplay() throws {
        let stateFile = tempDir.appendingPathComponent("inbox.json").path
        let queueFile = tempDir.appendingPathComponent("acks.jsonl").path
        let markerFile = tempDir.appendingPathComponent("acked.log").path

        let failCfg = InboxConfig(
            enabled: true,
            stateFile: stateFile,
            acksQueueFile: queueFile,
            ackCommand: ["/usr/bin/false"]
        )
        let failStore = InboxStore(config: failCfg)
        try failStore.upsertItem(InboxItem(id: "gh:1", tier: .act, title: "Fix CI"))
        XCTAssertEqual(failStore.load().items.count, 1)

        // Failing hook queues offline while updating local UI state
        let payload = InboxAckPayload(id: "gh:1", title: "Fix CI", status: .done, note: "fixed")
        let res = failStore.ack(payload)
        XCTAssertNotEqual(res.exitCode, 0)
        XCTAssertEqual(failStore.load().items.count, 0)
        XCTAssertEqual(failStore.pendingAckCount(), 1)

        // Replay with succeeding hook drains queue
        let sinkScript = tempDir.appendingPathComponent("sink.sh")
        try "#!/bin/sh\ncat >> '\(markerFile)'\nexit 0\n".write(to: sinkScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sinkScript.path)

        let okCfg = InboxConfig(
            enabled: true,
            stateFile: stateFile,
            acksQueueFile: queueFile,
            ackCommand: [sinkScript.path]
        )
        let okStore = InboxStore(config: okCfg)
        let flushRes = okStore.flushQueue()
        XCTAssertEqual(flushRes?.exitCode, 0)
        XCTAssertEqual(okStore.pendingAckCount(), 0)
        let recorded = try String(contentsOfFile: markerFile, encoding: .utf8)
        XCTAssertTrue(recorded.contains("\"id\":\"gh:1\""))
    }

    func testLsofAndTailscaleParsers() {
        let lsof = """
        ScreenSha 1234 alice 15u IPv4 0x123 0t0 TCP 192.0.2.5:55120->192.0.2.10:5900 (ESTABLISHED)
        WindowsAp 5678 alice 20u IPv4 0x456 0t0 TCP 192.0.2.5:55121->198.51.100.30:3389 (ESTABLISHED)
        """
        XCTAssertEqual(ActiveSessionDetector.parseLsofOutput(lsof), ["192.0.2.10", "198.51.100.30"])

        let tsJSON = """
        {
          "Peer": {
            "node1": { "HostName": "mac-mini", "DNSName": "mac-mini.tail123.ts.net.", "OS": "macOS", "TailscaleIPs": ["100.64.0.2"] },
            "node2": { "HostName": "win-rig", "DNSName": "", "OS": "windows", "TailscaleIPs": ["100.64.0.3"] }
          }
        }
        """
        let hosts = DeviceDiscovery.parseTailscaleStatus(Data(tsJSON.utf8))
        XCTAssertEqual(hosts.count, 2)
        let cfg = DeviceDiscovery.buildStarterConfig(from: hosts, username: "alice")
        XCTAssertEqual(cfg.devices.count, 2)
        XCTAssertEqual(cfg.devices.first(where: { $0.id == "mac-mini" })?.remote.kind, .macScreen)
        XCTAssertEqual(cfg.devices.first(where: { $0.id == "win-rig" })?.remote.kind, .windowsRDP)
    }

    func testFourSourceDiscoveryParsersSlugAndIcons() {
        let arp = """
        ? (192.0.2.1) at aa:bb:cc:dd:ee:01 on en0 ifscope [ethernet]
        ? (192.0.2.20) at a:b:cc:0:ee:2 on en0 ifscope [ethernet]
        ? (192.0.2.255) at ff:ff:ff:ff:ff:ff on en0 ifscope [ethernet]
        ? (198.51.100.30) at (incomplete) on en0 ifscope [ethernet]
        ? (224.0.0.251) at 01:00:5e:00:00:fb on en0 ifscope [ethernet]
        """
        let arpEntries = DeviceDiscovery.parseARPEntries(arp)
        XCTAssertEqual(arpEntries, ["192.0.2.20": "0a:0b:cc:00:ee:02"])
        XCTAssertEqual(DeviceDiscovery.parseARPOutput(arp), ["192.0.2.20"])

        let sshCfg = """
        Host github.com
          HostName ssh.github.com
          User git

        Host *
          ServerAliveInterval 30

        Host prod-box
          HostName 203.0.113.40
          User deploy
          Port 2222
        """
        let sshHosts = DeviceDiscovery.parseSSHConfig(sshCfg)
        XCTAssertEqual(sshHosts.count, 1)
        XCTAssertEqual(sshHosts[0].id, "prod-box")
        XCTAssertEqual(sshHosts[0].address, "203.0.113.40")
        XCTAssertEqual(sshHosts[0].usernameHint, "deploy")
        XCTAssertEqual(sshHosts[0].sshPort, 2222)

        // Possessive CJK/English owner prefixes stripped to clean ASCII slugs
        XCTAssertEqual(DeviceDiscovery.slugify("Alice的Mac Mini"), "mac-mini")
        XCTAssertEqual(DeviceDiscovery.slugify("Bob's MacBook Pro"), "macbook-pro")

        XCTAssertEqual(DeviceDiscovery.inferIcon(name: "MacBook Pro", kind: .macScreen), "laptopcomputer")
        XCTAssertEqual(DeviceDiscovery.inferIcon(name: "Mac Studio", kind: .macScreen), "macstudio")
        XCTAssertEqual(DeviceDiscovery.inferIcon(name: "Windows PC", kind: .windowsRDP), "pc")

        // Merge deduplicates by IP and enriches SSH target
        let bonjour = [DiscoveredHost(id: "mac-mini", name: "Mac mini", address: "192.0.2.10", secondaryAddress: "mini.local", source: "bonjour", services: ["_rfb._tcp"], osHint: "macos")]
        let sshAlias = [DiscoveredHost(id: "mini-alias", name: "mini-alias", address: "192.0.2.10", source: "ssh_config", services: ["_ssh._tcp"], usernameHint: "alice", sshTarget: "mini-alias")]
        let merged = DeviceDiscovery.merge(bonjour: bonjour, sshConfig: sshAlias)
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].sshTarget, "mini-alias")
        XCTAssertEqual(merged[0].secondaryAddress, "mini.local")

        var withMac = merged[0]
        withMac.macAddress = "0a:0b:cc:00:ee:02"
        let devCfg = DeviceDiscovery.makeDeviceConfig(from: withMac, defaultUsername: "alice")
        XCTAssertEqual(devCfg.macAddress, "0a:0b:cc:00:ee:02")
        XCTAssertEqual(devCfg.capabilities, ["macos", "screen-sharing"])
    }

    func testLeaseGroupMutexCapabilitiesAndGuide() throws {
        let winDev = DeviceConfig(
            id: "thinkpad-win",
            name: "ThinkPad Windows",
            hosts: [HostEndpoint(address: "198.51.100.30")],
            leaseGroup: "thinkpad-8gb",
            capabilities: ["win-x64", "defender"],
            constraints: "8GB RAM: never run Windows build and Linux VM together",
            remote: RemoteConfig(kind: .windowsRDP)
        )
        let linuxVM = DeviceConfig(
            id: "thinkpad-linux",
            name: "ThinkPad Linux VM",
            hosts: [HostEndpoint(address: "198.51.100.31")],
            leaseGroup: "thinkpad-8gb",
            capabilities: ["linux-wayland"],
            remote: RemoteConfig(kind: .sshOnly)
        )

        XCTAssertEqual(winDev.primaryLeaseKey, "thinkpad-8gb")
        XCTAssertEqual(linuxVM.primaryLeaseKey, "thinkpad-8gb")

        let store = LeaseStore(directory: tempDir.appendingPathComponent("leases"))
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        _ = try store.ensure(device: winDev.primaryLeaseKey, holder: "agent-a", reason: "win build", minutes: 20, now: t0)

        // Second device in same lease_group must see conflict
        let conflict = try store.ensure(device: linuxVM.primaryLeaseKey, holder: "agent-b", reason: "wayland test", minutes: 20, now: t0.addingTimeInterval(30))
        guard case .conflict(let held) = conflict else {
            return XCTFail("Expected shared lease_group conflict, got \(conflict)")
        }
        XCTAssertEqual(held.holder, "agent-a")

        let cfg = LazoConfig(devices: [winDev, linuxVM])
        let active = store.activeLeases(for: cfg.devices, now: t0.addingTimeInterval(30))
        XCTAssertEqual(active["thinkpad-win"]?.holder, "agent-a")
        XCTAssertEqual(active["thinkpad-linux"]?.holder, "agent-a")

        let guide = FleetGuide.render(config: cfg, probes: [:], leases: active)
        XCTAssertTrue(guide.contains("mutex:thinkpad-8gb"))
        XCTAssertTrue(guide.contains("8GB RAM: never run Windows build and Linux VM together"))
    }

    func testHistoryStoreAppendFilterAndTrim() {
        let histFile = tempDir.appendingPathComponent("history.jsonl")
        let store = HistoryStore(fileURL: histFile, maxEntries: 100)
        store.append(HistoryEntry(action: "lease.ensure", device: "mini", holder: "agent-a", detail: "ci", exitCode: 0))
        store.append(HistoryEntry(action: "run", device: "studio", holder: "agent-b", detail: "swift test", exitCode: 0, durationMs: 1200))
        store.append(HistoryEntry(action: "push", device: "mini", holder: "agent-a", detail: "a -> b", exitCode: 0))

        let all = store.recent(limit: 10)
        XCTAssertEqual(all.count, 3)
        XCTAssertEqual(all[0].action, "push") // newest first
        XCTAssertEqual(store.recent(limit: 10, device: "mini").count, 2)
        XCTAssertEqual(store.recent(limit: 1, device: "mini")[0].action, "push")
    }

    func testWakeMagicPacketAndRsyncTransferArgv() throws {
        let packet = try WakeController.buildMagicPacket(macAddress: "AA:BB:CC:DD:EE:FF")
        XCTAssertEqual(packet.count, 102)
        XCTAssertEqual(Array(packet.prefix(6)), [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
        XCTAssertEqual(Array(packet[6..<12]), [0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF])
        XCTAssertEqual(Array(packet[96..<102]), [0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF])
        XCTAssertThrowsError(try WakeController.buildMagicPacket(macAddress: "not-a-mac"))

        let dev = DeviceConfig(
            id: "mini",
            name: "Mac mini",
            hosts: [HostEndpoint(address: "192.0.2.10")],
            remote: RemoteConfig(kind: .macScreen, username: "alice"),
            ssh: SSHConfig(user: "alice", port: 2222)
        )
        let pushArgv = try FileTransfer.buildRsyncArgv(
            direction: .push,
            device: dev,
            sources: ["/tmp/a.dmg"],
            destination: "/tmp/out/",
            reachableHost: "192.0.2.10"
        )
        XCTAssertEqual(pushArgv[0], "/usr/bin/rsync")
        XCTAssertTrue(pushArgv.contains("-az"))
        XCTAssertTrue(pushArgv.contains("--partial"))
        XCTAssertEqual(pushArgv.last, "alice@192.0.2.10:/tmp/out/")

        let overrideDev = DeviceConfig(
            id: "mini",
            name: "Mac mini",
            hosts: [HostEndpoint(address: "192.0.2.10")],
            remote: RemoteConfig(kind: .macScreen),
            ssh: SSHConfig(commandOverride: ["/usr/local/bin/my-ssh", "mini"])
        )
        let overrideArgv = try FileTransfer.buildRsyncArgv(
            direction: .push,
            device: overrideDev,
            sources: ["/tmp/a.dmg"],
            destination: "/tmp/out/"
        )
        XCTAssertTrue(overrideArgv.joined(separator: " ").contains("shift; exec /usr/local/bin/my-ssh mini"))
        XCTAssertEqual(overrideArgv.last, "mini:/tmp/out/")

        let roDev = DeviceConfig(id: "air", name: "Air", hosts: [HostEndpoint(address: "192.0.2.11")], remote: RemoteConfig(kind: .sshOnly), readOnly: true)
        XCTAssertThrowsError(try FileTransfer.execute(direction: .push, device: roDev, sources: ["/tmp/a"], destination: "/tmp/"))
    }

    func testAgentConnectorMergersAreIdempotent() throws {
        XCTAssertTrue(AgentConnector.Options().skillOnly)

        let initialJSON = Data("{\"mcpServers\":{\"other\":{\"command\":\"/bin/echo\"}}}\n".utf8)
        let (merged1, changed1) = try AgentConnector.mergeMCPJSON(existing: initialJSON, executable: "/usr/local/bin/lazo")
        XCTAssertTrue(changed1)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: merged1) as? [String: Any])
        let servers = try XCTUnwrap(obj["mcpServers"] as? [String: Any])
        XCTAssertNotNil(servers["other"])
        XCTAssertNotNil(servers["lazo"])

        // Running again with same executable is a no-op
        let (_, changed2) = try AgentConnector.mergeMCPJSON(existing: merged1, executable: "/usr/local/bin/lazo")
        XCTAssertFalse(changed2)

        let initialTOML = "model = \"o3\"\n"
        let (toml1, tChanged1) = AgentConnector.mergeCodexTOML(existing: initialTOML, executable: "/usr/local/bin/lazo")
        XCTAssertTrue(tChanged1)
        XCTAssertTrue(toml1.contains("[mcp_servers.lazo]"))
        let (_, tChanged2) = AgentConnector.mergeCodexTOML(existing: toml1, executable: "/usr/local/bin/lazo")
        XCTAssertFalse(tChanged2)
    }

    func testMCPServerJSONRPCLifecycle() async throws {
        let cfgURL = tempDir.appendingPathComponent("config.json")
        let leasesDir = tempDir.appendingPathComponent("leases").path
        let histFile = tempDir.appendingPathComponent("history.jsonl").path
        let cfg = LazoConfig(
            leasesDir: leasesDir,
            historyFile: histFile,
            devices: [
                DeviceConfig(
                    id: "mini",
                    name: "Mac mini",
                    hosts: [HostEndpoint(address: "192.0.2.10")],
                    capabilities: ["macos-ci"],
                    remote: RemoteConfig(kind: .macScreen)
                ),
            ]
        )
        try LazoConfigLoader.save(cfg, to: cfgURL)

        let initResp = await MCPServer.handleLine("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{}}", configURL: cfgURL, version: "0.2.0")
        XCTAssertTrue(initResp?.contains("\"name\":\"lazo\"") == true)

        let listResp = await MCPServer.handleLine("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}", configURL: cfgURL)
        XCTAssertTrue(listResp?.contains("lazo_lease_ensure") == true)
        XCTAssertTrue(listResp?.contains("lazo_history") == true)

        let ensureResp = await MCPServer.handleLine(
            "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"lazo_lease_ensure\",\"arguments\":{\"device\":\"mini\",\"holder\":\"agent-a\",\"reason\":\"mcp-test\",\"minutes\":5}}}",
            configURL: cfgURL
        )
        XCTAssertTrue(ensureResp?.contains("acquired") == true)

        let conflictResp = await MCPServer.handleLine(
            "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/call\",\"params\":{\"name\":\"lazo_lease_ensure\",\"arguments\":{\"device\":\"mini\",\"holder\":\"agent-b\",\"reason\":\"clash\",\"minutes\":5}}}",
            configURL: cfgURL
        )
        XCTAssertTrue(conflictResp?.contains("\"isError\":true") == true)

        let releaseResp = await MCPServer.handleLine(
            "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/call\",\"params\":{\"name\":\"lazo_lease_release\",\"arguments\":{\"device\":\"mini\",\"holder\":\"agent-a\"}}}",
            configURL: cfgURL
        )
        XCTAssertTrue(releaseResp?.contains("released") == true)

        let histResp = await MCPServer.handleLine(
            "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"tools/call\",\"params\":{\"name\":\"lazo_history\",\"arguments\":{\"limit\":5}}}",
            configURL: cfgURL
        )
        XCTAssertTrue(histResp?.contains("lease.ensure") == true)
    }

    func testDevicePickerRankingCapabilitiesAndReadOnlyGuard() {
        let now = Date()
        let mini = DeviceConfig(
            id: "mini",
            name: "Mac mini",
            hosts: [HostEndpoint(address: "192.0.2.10")],
            capabilities: ["macos-ci", "heavy-builds"],
            remote: RemoteConfig(kind: .macScreen)
        )
        let m2 = DeviceConfig(
            id: "m2pro",
            name: "M2 Pro",
            hosts: [HostEndpoint(address: "192.0.2.11")],
            capabilities: ["macos-ci", "ui-qa"],
            remote: RemoteConfig(kind: .macScreen)
        )
        let air = DeviceConfig(
            id: "air",
            name: "Air",
            hosts: [HostEndpoint(address: "192.0.2.12")],
            capabilities: ["macos-ci", "idle-baseline"],
            remote: RemoteConfig(kind: .sshOnly),
            readOnly: true
        )

        let writable = DevicePicker.matchingDevices(in: [mini, m2, air], requiredCaps: ["macos-ci"], writableOnly: true)
        XCTAssertEqual(writable.map(\.id), ["mini", "m2pro"])

        // Virtual capability tags work without explicit config
        let macs = DevicePicker.matchingDevices(in: [mini, m2, air], requiredCaps: ["macos"], writableOnly: false)
        XCTAssertEqual(macs.map(\.id), ["mini", "m2pro"])

        let probes: [String: ProbeResult] = [
            "mini": ProbeResult(reachableHost: "192.0.2.10", latencyMs: 25),
            "m2pro": ProbeResult(reachableHost: "192.0.2.11", latencyMs: 12),
        ]
        let busyM2 = LeaseRecord(
            device: "m2pro",
            holder: "other-agent",
            reason: "ui qa",
            acquiredAt: LeaseDateCoding.format(now),
            expiresAt: LeaseDateCoding.format(now.addingTimeInterval(600))
        )

        let ranked = DevicePicker.rankCandidates(devices: [mini, m2], probes: probes, leases: ["m2pro": busyM2], holder: "me")
        XCTAssertEqual(ranked.available.map(\.device.id), ["mini"])
        XCTAssertEqual(ranked.busy.map(\.deviceID), ["m2pro"])

        // When both free, lowest latency wins
        let rankedFree = DevicePicker.rankCandidates(devices: [mini, m2], probes: probes, leases: [:], holder: "me")
        XCTAssertEqual(rankedFree.available.map(\.device.id), ["m2pro", "mini"])
    }

    func testRemoteLeaseAtomicLockLifecycleViaLocalShell() throws {
        let localDir = tempDir.appendingPathComponent("local-leases")
        let remoteDir = tempDir.appendingPathComponent("remote-leases")
        let remoteCfg = RemoteLeaseConfig(sshCommand: ["/bin/sh", "-c"], dir: remoteDir.path)

        let storeA = LeaseStore(directory: localDir, remote: remoteCfg)
        let storeB = LeaseStore(directory: tempDir.appendingPathComponent("local-leases-b"), remote: remoteCfg)
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // 1. Agent A acquires on shared remote center + mirrors locally
        let o1 = try storeA.ensure(device: "m2pro", holder: "agent-a", reason: "ui test", minutes: 30, now: now)
        guard case .acquired(let r1) = o1 else { return XCTFail("Expected acquired, got \(o1)") }
        XCTAssertEqual(r1.holder, "agent-a")
        XCTAssertNotNil(LeaseStore(directory: localDir).show(device: "m2pro", now: now))

        // 2. Agent B on another machine (different local dir) sees conflict via shared remote lock
        let o2 = try storeB.ensure(device: "m2pro", holder: "agent-b", reason: "clash", minutes: 30, now: now)
        guard case .conflict(let conflict) = o2 else { return XCTFail("Expected conflict, got \(o2)") }
        XCTAssertEqual(conflict.holder, "agent-a")

        // 3. Agent B lists active leases across machines
        let dev = DeviceConfig(id: "m2pro", name: "M2", hosts: [HostEndpoint(address: "192.0.2.11")], remote: RemoteConfig(kind: .macScreen))
        let active = storeB.activeLeases(for: [dev], now: now)
        XCTAssertEqual(active["m2pro"]?.holder, "agent-a")

        // 4. Agent B cannot release Agent A's lock
        let wrongRel = try storeB.release(device: "m2pro", holder: "agent-b", now: now)
        guard case .conflict = wrongRel else { return XCTFail("Expected conflict on wrong holder release") }

        // 5. Agent A releases; both remote and local mirror clear
        let rel = try storeA.release(device: "m2pro", holder: "agent-a", now: now)
        XCTAssertEqual(rel, .released(wasHeld: true))
        XCTAssertNil(LeaseStore(directory: localDir).show(device: "m2pro", now: now))

        // 6. Expired remote lease is automatically reaped for Agent B
        _ = try storeA.ensure(device: "m2pro", holder: "agent-a", reason: "short", minutes: 1, now: now)
        let later = now.addingTimeInterval(120)
        let o3 = try storeB.ensure(device: "m2pro", holder: "agent-b", reason: "after expiry", minutes: 15, now: later)
        guard case .acquired(let r3) = o3 else { return XCTFail("Expected takeover after expiry, got \(o3)") }
        XCTAssertEqual(r3.holder, "agent-b")

        // 7. Tilde remote dir expands cleanly to $HOME/... without creating a literal "~" folder
        let fakeHome = tempDir.appendingPathComponent("fake-home")
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        let tildeRemote = RemoteLeaseConfig(
            sshCommand: ["/usr/bin/env", "HOME=\(fakeHome.path)", "/bin/sh", "-c"],
            dir: "~/.local/state/lazo/leases"
        )
        let storeTilde = LeaseStore(directory: tempDir.appendingPathComponent("local-tilde"), remote: tildeRemote)
        let o4 = try storeTilde.ensure(device: "mini", holder: "agent-c", reason: "tilde-test", minutes: 10, now: now)
        guard case .acquired = o4 else { return XCTFail("Expected acquired with tilde remote dir") }
        XCTAssertTrue(FileManager.default.fileExists(atPath: fakeHome.appendingPathComponent(".local/state/lazo/leases/mini.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fakeHome.appendingPathComponent("~").path))
    }

    func testProbeCommandTunnelFallbackAndTimeout() async {
        // 1. Custom route label returned via stdout
        let labeled = await TCPProber.runProbeCommand(["/bin/sh", "-c", "echo lazycat"], timeout: 2.0)
        XCTAssertEqual(labeled?.label, "lazycat")

        // 2. Empty stdout + exit 0 defaults to "tunnel"
        let silent = await TCPProber.runProbeCommand(["/bin/sh", "-c", "exit 0"], timeout: 2.0)
        XCTAssertEqual(silent?.label, "tunnel")

        // 3. "none" / non-zero exit treated as offline
        let noneOut = await TCPProber.runProbeCommand(["/bin/sh", "-c", "echo none"], timeout: 2.0)
        XCTAssertNil(noneOut)
        let failed = await TCPProber.runProbeCommand(["/bin/sh", "-c", "exit 1"], timeout: 2.0)
        XCTAssertNil(failed)

        // 4. Hung probe command is terminated cleanly on timeout
        let timedOut = await TCPProber.runProbeCommand(["/bin/sleep", "5"], timeout: 0.25)
        XCTAssertNil(timedOut)

        // 5. Device with no direct hosts falls back to probe_command
        let dev = DeviceConfig(
            id: "offlan-box",
            name: "Off-LAN Box",
            hosts: [],
            remote: RemoteConfig(kind: .macScreen),
            probeCommand: ["/bin/sh", "-c", "echo tunnel-jump"]
        )
        let res = await TCPProber.probeDevice(dev, timeout: 0.3)
        XCTAssertTrue(res.isOnline)
        XCTAssertEqual(res.reachableLabel, "tunnel-jump")
        XCTAssertTrue(res.sshPortOpen)
        XCTAssertTrue(res.viaTunnel)
        XCTAssertFalse(res.remotePortOpen)
    }

    func testLazoCoreModuleBoundaryStaysHeadlessAndZeroThirdParty() throws {
        // Guardrail: LazoCore must remain strictly headless (no SwiftUI/AppKit),
        // zero third-party imports, and strictly one-way (never referencing LazoApp/LazoCLI).
        let testFile = URL(fileURLWithPath: #filePath)
        let repoRoot = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let coreDir = repoRoot.appendingPathComponent("Sources/LazoCore", isDirectory: true)
        let allowedImports: Set<String> = ["Foundation", "Darwin", "Network", "dnssd", "os", "CoreGraphics", "ImageIO"]

        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: coreDir, includingPropertiesForKeys: nil))
        var checkedFiles = 0
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
            checkedFiles += 1
            let content = try String(contentsOf: fileURL, encoding: .utf8)
            for rawLine in content.split(separator: "\n") {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("import ") {
                    let mod = line.dropFirst("import ".count)
                        .split(separator: " ", maxSplits: 1).first
                        .map(String.init) ?? ""
                    XCTAssertTrue(
                        allowedImports.contains(mod),
                        "\(fileURL.lastPathComponent) imported disallowed module '\(mod)' (allowed: \(allowedImports.sorted()))"
                    )
                }
            }
        }
        XCTAssertGreaterThanOrEqual(checkedFiles, 10)
    }

    func testPhoneControllerObserveParserSafeDismissAndTapMatch() throws {
        let lockObs = """
        Home Screen (com.apple.springboard), 750x1334, keyboard false, locked false, 2 elements in 1.1s
          button  "按下主屏幕按钮来打开" {206 1230 338 42} [] tree
          other   "第1页（共2页）" {346 1302 60 30} [] tree
        """
        let lockState = PhoneController.parseObserve(lockObs)
        XCTAssertTrue(PhoneController.isLockScreen(lockState))
        XCTAssertNil(PhoneController.findSafeDismissButton(in: lockState))

        let profileObs = """
        Home Screen (com.apple.springboard), 750x1334, keyboard false, locked false, 4 elements in 0.9s
          text    "已下载描述文件" {114 558 522 42} [] tree
          button  "关闭" {86 730 578 98} [] tree
        """
        let profileState = PhoneController.parseObserve(profileObs)
        let closeBtn = PhoneController.findSafeDismissButton(in: profileState)
        XCTAssertEqual(closeBtn?.label, "关闭")
        XCTAssertEqual(closeBtn?.center.x, 375)
        XCTAssertEqual(closeBtn?.center.y, 779)

        let otaObs = """
        Home Screen (com.apple.springboard), 750x1334, keyboard false, locked false, 3 elements in 0.3s
          text    "软件更新" {100 500 500 40} [] tree
          button  "立即安装" {86 640 578 80} [] tree
          button  "稍后提醒" {86 740 578 80} [] tree
        """
        let otaBtn = PhoneController.findSafeDismissButton(in: PhoneController.parseObserve(otaObs))
        XCTAssertEqual(otaBtn?.label, "稍后提醒")

        let appObs = """
        Demo (com.example.Demo), 750x1334, keyboard false, locked false, 3 elements in 0.3s
          text    "Files info" {20 100 200 30} [] ocr
          button  "Files" {200 700 100 80} [] tree
        """
        let matches = PhoneController.findMatchingElements(in: PhoneController.parseObserve(appObs), query: "files")
        XCTAssertEqual(matches.first?.kind, "button")
        XCTAssertEqual(matches.first?.label, "Files")

        let cfg = LazoConfig(devices: [
            DeviceConfig(id: "mini", name: "Mini", hosts: [HostEndpoint(address: "192.0.2.10")], capabilities: ["macos-ci"], remote: RemoteConfig(kind: .macScreen)),
            DeviceConfig(id: "qa", name: "QA Mac", hosts: [HostEndpoint(address: "192.0.2.11")], capabilities: ["ui-qa", "ios-usb"], remote: RemoteConfig(kind: .macScreen)),
        ])
        XCTAssertEqual(try PhoneController.resolvePhoneHost(in: cfg).id, "qa")
    }

    func testScreenshotValidatorDetectsBlankAndValidFrames() throws {
        func makePNG(width: Int, height: Int, pixel: (Int, Int) -> (UInt8, UInt8, UInt8)) throws -> Data {
            var buf = [UInt8](repeating: 255, count: width * height * 4)
            for y in 0..<height {
                for x in 0..<width {
                    let (r, g, b) = pixel(x, y)
                    let i = (y * width + x) * 4
                    buf[i] = r; buf[i + 1] = g; buf[i + 2] = b; buf[i + 3] = 255
                }
            }
            let cs = CGColorSpaceCreateDeviceRGB()
            let ctx = try XCTUnwrap(CGContext(data: &buf, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let img = try XCTUnwrap(ctx.makeImage())
            let out = NSMutableData()
            let dest = try XCTUnwrap(CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(dest, img, nil)
            XCTAssertTrue(CGImageDestinationFinalize(dest))
            return out as Data
        }

        let valid = try makePNG(width: 64, height: 64) { x, y in
            y < 20 ? (245, 245, 240) : (x < 24 ? (28, 32, 38) : (180, 120, 60))
        }
        let info = try ScreenshotValidator.validate(data: valid, name: "valid.png")
        XCTAssertEqual(info.width, 64)
        XCTAssertGreaterThanOrEqual(info.uniqueBuckets, 3)

        let black = try makePNG(width: 64, height: 64) { _, _ in (0, 0, 0) }
        XCTAssertThrowsError(try ScreenshotValidator.validate(data: black, name: "black.png"))

        let white = try makePNG(width: 64, height: 64) { _, _ in (255, 255, 255) }
        XCTAssertThrowsError(try ScreenshotValidator.validate(data: white, name: "white.png"))

        let truncated = valid.prefix(valid.count - 12)
        XCTAssertThrowsError(try ScreenshotValidator.validate(data: Data(truncated), name: "trunc.png"))
    }

    func testPhoneSafetyGuardSmartWakeAreaFilterOTPMaskAndDiff() throws {
        // Smart wake: dark/empty screen or locked header needs wake; normal awake app does not.
        let asleep = PhoneController.parseObserve("Home Screen (com.apple.springboard), 750x1334, keyboard false, locked false, 0 elements in 0.2s\n")
        XCTAssertTrue(PhoneController.needsWake(asleep))

        let lockedHdr = PhoneController.parseObserve("Demo (com.example.Demo), 750x1334, keyboard false, locked true, 5 elements in 0.2s\n  button \"A\" {10 10 80 40} [] tree\n  button \"B\" {10 60 80 40} [] tree\n")
        XCTAssertTrue(lockedHdr.locked)
        XCTAssertTrue(PhoneController.needsWake(lockedHdr))

        let awakeApp = PhoneController.parseObserve("""
        Demo (com.example.Demo), 750x1334, keyboard false, locked false, 4 elements in 0.2s
          button  "Files" {100 100 120 50} [] tree
          button  "Files" {100 1200 120 50} [] tree
          button  "确认支付" {200 800 200 60} [] tree
          button  "支付方式" {200 900 200 60} [] tree
        """)
        XCTAssertFalse(PhoneController.needsWake(awakeApp))

        // Area filtering skips top header and hits bottom tab bar
        let bottomArea = try XCTUnwrap(PhoneRect.parse("0,1000,750,334"))
        let bottomMatches = PhoneController.findMatchingElements(in: awakeApp, query: "Files", area: bottomArea)
        XCTAssertEqual(bottomMatches.count, 1)
        XCTAssertEqual(bottomMatches.first?.y, 1200)

        // Risky tap guard blocks payment button but allows safe noun "支付方式"
        let payBtn = try XCTUnwrap(awakeApp.elements.first { $0.label == "确认支付" })
        let safeBtn = try XCTUnwrap(awakeApp.elements.first { $0.label == "支付方式" })
        if case .riskyAction(let cat, _) = PhoneSafetyGuard.evaluateTap(element: payBtn, in: awakeApp) {
            XCTAssertEqual(cat, "payment")
        } else {
            XCTFail("Expected payment block")
        }
        XCTAssertEqual(PhoneSafetyGuard.evaluateTap(element: safeBtn, in: awakeApp), .safe)

        // Blocked finance/password apps + lock screen typing block
        XCTAssertTrue(PhoneSafetyGuard.isBlockedApp(bundleID: "com.apple.Passwords", appName: "Passwords"))
        XCTAssertTrue(PhoneSafetyGuard.isBlockedApp(bundleID: "com.cmbchina.PB", appName: "招商银行"))
        XCTAssertFalse(PhoneSafetyGuard.isBlockedApp(bundleID: "com.example.Demo", appName: "Demo"))

        let passcodeScreen = PhoneController.parseObserve("""
        Settings (com.apple.Preferences), 750x1334, keyboard true, locked false, 2 elements in 0.2s
          text    "Enter iPhone Passcode" {100 300 400 40} [] tree
          input   "Passcode" {100 400 400 40} [] tree
        """)
        if case .lockOrCredentialScreen = PhoneSafetyGuard.evaluateType(in: passcodeScreen) {
            // expected
        } else {
            XCTFail("Expected credential typing block")
        }

        // OTP masking preserves coordinates & prices while redacting OTP codes
        let rawObs = """
        Messages (com.apple.MobileSMS), 750x1334, keyboard false, locked false, 2 elements in 0.2s
          text    "Your verification code is 482910" {20 200 600 40} [] tree
          text    "Total price 12800" {20 300 600 40} [] tree
        """
        let masked = PhoneSafetyGuard.maskOTPCodes(in: rawObs)
        XCTAssertTrue(masked.contains("[REDACTED-OTP]"))
        XCTAssertFalse(masked.contains("482910"))
        XCTAssertTrue(masked.contains("{20 200 600 40}"))
        XCTAssertTrue(masked.contains("12800"))

        // Compact screen diffing
        let nextApp = PhoneController.parseObserve("""
        Demo (com.example.Demo), 750x1334, keyboard false, locked false, 3 elements in 0.2s
          button  "Files" {100 100 120 50} [] tree
          button  "Files" {100 1200 120 50} [] tree
          text    "Connected" {200 400 200 40} [] tree
        """)
        let diff = PhoneSafetyGuard.formatDiff(previous: awakeApp, current: nextApp)
        XCTAssertTrue(diff.contains("[diff: +1 -2 ~0]"))
        XCTAssertTrue(diff.contains("+ text \"Connected\""))
        XCTAssertTrue(diff.contains("- button \"确认支付\""))
    }

    func testInboxAgentDispatchHookAndLanguageConfig() throws {
        let outFile = tempDir.appendingPathComponent("agent-payload.json")
        let hookScript = tempDir.appendingPathComponent("agent-hook.sh")
        try "#!/bin/sh\ncat > \"\(outFile.path)\"\necho \"AGENT_OK\"\n".write(to: hookScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hookScript.path)

        let cfg = LazoConfig(
            language: "zh-Hans",
            inbox: InboxConfig(
                enabled: true,
                stateFile: tempDir.appendingPathComponent("inbox.json").path,
                agentCommand: [hookScript.path]
            )
        )
        let cfgURL = tempDir.appendingPathComponent("config.json")
        try LazoConfigLoader.save(cfg, to: cfgURL)
        let loaded = try LazoConfigLoader.load(from: cfgURL)
        XCTAssertEqual(loaded.language, "zh-Hans")
        XCTAssertEqual(loaded.inbox?.agentCommand, [hookScript.path])

        let store = InboxStore(config: try XCTUnwrap(loaded.inbox))
        let res = try XCTUnwrap(store.dispatchToAgent(InboxAgentPayload(
            id: "act:sync",
            tier: .act,
            title: "Sync failed",
            summary: "EOF",
            detail: "log",
            note: "retry once"
        )))
        XCTAssertEqual(res.exitCode, 0)
        XCTAssertTrue(res.stdout.contains("AGENT_OK"))
        let captured = try String(contentsOf: outFile, encoding: .utf8)
        XCTAssertTrue(captured.contains("\"id\":\"act:sync\""))
        XCTAssertTrue(captured.contains("\"note\":\"retry once\""))
    }

    func testPhoneControllerSingleSSHReadyScriptEndToEnd() throws {
        // Fake iosctl that transitions: lock screen -> profile alert -> Home -> target app
        let stateFile = tempDir.appendingPathComponent("mock-iosctl-step.txt")
        try "0".write(to: stateFile, atomically: true, encoding: .utf8)
        let logFile = tempDir.appendingPathComponent("mock-iosctl-calls.log")
        let mockTool = tempDir.appendingPathComponent("mock-iosctl")
        let mockScript = """
        #!/usr/bin/env python3
        import pathlib, sys
        sf = pathlib.Path(\(String(reflecting: stateFile.path)))
        lf = pathlib.Path(\(String(reflecting: logFile.path)))
        step = int(sf.read_text().strip())
        args = sys.argv[1:]
        with lf.open("a") as f:
            f.write(" ".join(args) + "\\n")
        if args == ["observe"]:
            if step == 0:
                print('Lock Screen (com.apple.springboard), 750x1334, keyboard false, locked true, 1 elements in 0.1s')
                print('  text    "按下主屏幕按钮来打开" {100 1200 500 40} [] tree')
            elif step == 1:
                print('SpringBoard (com.apple.springboard), 750x1334, keyboard false, locked false, 3 elements in 0.1s')
                print('  text    "已下载描述文件" {100 400 550 60} [] tree')
                print('  button  "关闭" {200 700 350 88} [] tree')
                print('  button  "安装" {200 800 350 88} [] tree')
            elif step == 2:
                print('Home Screen (com.apple.springboard), 750x1334, keyboard false, locked false, 10 elements in 0.1s')
                for i in range(10):
                    print(f'  other   "Icon{i}" {{10 {i*50} 60 60}} [] tree')
            else:
                print('Demo (com.example.Demo), 750x1334, keyboard false, locked false, 2 elements in 0.1s')
                print('  text    "Ready" {100 200 200 40} [] tree')
                print('  button  "Go" {100 400 200 60} [] tree')
        elif args[:2] == ["key", "home"]:
            sf.write_text("1")
        elif args[:1] == ["tap"]:
            sf.write_text("2")
        elif args[:2] == ["launch", "com.example.Demo"]:
            sf.write_text("3")
        """
        try mockScript.write(to: mockTool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockTool.path)

        let remoteCmd = PhoneController.buildRemoteReadyScript(
            toolExpr: SSHCommandBuilder.shellQuote(mockTool.path),
            udid: nil,
            bundleID: "com.example.Demo",
            maxRounds: 4
        )
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", remoteCmd]
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()

        XCTAssertEqual(proc.terminationStatus, 0, "stderr: \(String(data: errData, encoding: .utf8) ?? "")")
        let payload = try PhoneController.parseRemoteReadyOutput(String(data: outData, encoding: .utf8) ?? "")
        XCTAssertTrue(payload.woke)
        XCTAssertEqual(payload.dismissed, ["关闭"])
        let state = PhoneController.parseObserve(payload.raw)
        XCTAssertEqual(state.bundleID, "com.example.Demo")
        XCTAssertEqual(state.elements.count, 2)
    }

    func testRemoteLeaseFallbackToLocalWhenUnreachable() throws {
        let leasesDir = tempDir.appendingPathComponent("leases-fallback")
        let deadRemote = RemoteLeaseConfig(
            sshCommand: ["/usr/bin/false"],
            dir: "~/.local/state/lazo/leases",
            timeoutSeconds: 2,
            fallbackToLocal: false
        )

        // Fail-closed by default when remote lease center is unreachable
        let strictStore = LeaseStore(directory: leasesDir, remote: deadRemote, allowLocalFallback: false)
        XCTAssertThrowsError(try strictStore.ensure(device: "m2pro", holder: "agent-a", reason: "qa", minutes: 10)) { err in
            guard case RemoteLeaseError.unreachable = err else {
                return XCTFail("Expected RemoteLeaseError.unreachable, got \(err)")
            }
            XCTAssertTrue(err.localizedDescription.contains("--local-lease-fallback"))
        }

        // Config JSON round-trip preserves fallback_to_local
        let fallbackRemote = RemoteLeaseConfig(
            sshCommand: ["/usr/bin/false"],
            dir: "~/.local/state/lazo/leases",
            timeoutSeconds: 2,
            fallbackToLocal: true
        )
        let cfg = LazoConfig(leasesDir: leasesDir.path, leasesRemote: fallbackRemote)
        let cfgURL = tempDir.appendingPathComponent("fallback-config.json")
        try LazoConfigLoader.save(cfg, to: cfgURL)
        let loaded = try LazoConfigLoader.load(from: cfgURL)
        XCTAssertEqual(loaded.leasesRemote?.fallbackToLocal, true)

        // With fallback enabled, unreachable remote degrades cleanly to local POSIX flock store
        let fallbackStore = LeaseStore(config: loaded)
        XCTAssertTrue(fallbackStore.allowLocalFallback)

        let acquired = try fallbackStore.ensure(device: "m2pro", holder: "agent-a", reason: "off-lan otp", minutes: 10)
        guard case .acquired(let rec) = acquired else {
            return XCTFail("Expected local fallback .acquired, got \(acquired)")
        }
        XCTAssertEqual(rec.holder, "agent-a")

        let sameHolder = try fallbackStore.ensure(device: "m2pro", holder: "agent-a", reason: "off-lan otp", minutes: 10)
        guard case .alreadyHeldBySelf = sameHolder else {
            return XCTFail("Expected .alreadyHeldBySelf, got \(sameHolder)")
        }

        let conflict = try fallbackStore.check(device: "m2pro", holder: "agent-b")
        guard case .conflict(let held) = conflict else {
            return XCTFail("Expected .conflict for second holder, got \(conflict)")
        }
        XCTAssertEqual(held.holder, "agent-a")

        let released = try fallbackStore.release(device: "m2pro", holder: "agent-a")
        XCTAssertEqual(released, .released(wasHeld: true))
        XCTAssertEqual(try fallbackStore.check(device: "m2pro", holder: "agent-b"), .free)
    }

    func testInboxConfigWatchPathsAndRenderCommandRoundTrip() throws {
        let cfg = LazoConfig(
            devices: [],
            inbox: InboxConfig(
                enabled: true,
                stateFile: "~/.local/state/lazo/inbox.json",
                renderCommand: ["/usr/bin/python3", "~/.config/lazo/adapter.py", "render"],
                watchPaths: ["~/.local/state/example/decisions.json", "~/.local/state/example/notify.json"]
            )
        )
        let cfgURL = tempDir.appendingPathComponent("inbox-watch-config.json")
        try LazoConfigLoader.save(cfg, to: cfgURL)
        let loaded = try LazoConfigLoader.load(from: cfgURL)
        XCTAssertEqual(loaded.inbox?.renderCommand, ["/usr/bin/python3", "~/.config/lazo/adapter.py", "render"])
        XCTAssertEqual(loaded.inbox?.watchPaths, ["~/.local/state/example/decisions.json", "~/.local/state/example/notify.json"])
    }
}
