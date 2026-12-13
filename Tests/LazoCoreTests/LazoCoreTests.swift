import Foundation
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
        XCTAssertTrue(script.contains("export FOO='bar baz'"))
        XCTAssertTrue(script.contains("swift test"))

        let invoker = RemoteRunner.buildRemoteInvoker(encodedScript: "ZWNobyBoaQ==")
        XCTAssertTrue(invoker.hasPrefix("/bin/bash -c "))
        XCTAssertFalse(invoker.contains("| /bin/bash -s"))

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
        ? (192.0.2.20) at aa:bb:cc:dd:ee:02 on en0 ifscope [ethernet]
        ? (192.0.2.255) at ff:ff:ff:ff:ff:ff on en0 ifscope [ethernet]
        ? (198.51.100.30) at (incomplete) on en0 ifscope [ethernet]
        ? (224.0.0.251) at 01:00:5e:00:00:fb on en0 ifscope [ethernet]
        """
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
    }
}
