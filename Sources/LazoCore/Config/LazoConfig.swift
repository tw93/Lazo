import Foundation

public enum LazoPaths {
    public static func expandTilde(_ path: String) -> String {
        if path == "~" {
            return FileManager.default.homeDirectoryForCurrentUser.path
        }
        if path.hasPrefix("~/") {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            return home + String(path.dropFirst(1))
        }
        return path
    }

    public static var defaultConfigURL: URL {
        if let env = ProcessInfo.processInfo.environment["LAZO_CONFIG"], !env.isEmpty {
            return URL(fileURLWithPath: expandTilde(env))
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/lazo/config.json")
    }

    public static var defaultStateDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/state/lazo", isDirectory: true)
    }

    public static var defaultLeasesDir: String {
        "~/.local/state/lazo/leases"
    }

    public static var defaultInboxStateFile: String {
        "~/.local/state/lazo/inbox.json"
    }

    public static var defaultAcksQueueFile: String {
        "~/.local/state/lazo/acks.jsonl"
    }

    public static var defaultHistoryFile: String {
        "~/.local/state/lazo/history.jsonl"
    }
}

public enum RemoteKind: String, Codable, Sendable, Equatable {
    case macScreen = "mac_screen"
    case windowsRDP = "windows_rdp"
    case sshOnly = "ssh_only"
}

public enum ScreenSharingMode: String, Codable, Sendable, Equatable {
    case highPerf = "high_perf"
    case standardRFB = "standard_rfb"
}

public struct HostEndpoint: Codable, Sendable, Equatable {
    public var label: String
    public var address: String
    public var port: UInt16

    public init(label: String = "lan", address: String, port: UInt16 = 22) {
        self.label = label
        self.address = address
        self.port = port
    }
}

public struct RemoteConfig: Codable, Sendable, Equatable {
    public var kind: RemoteKind
    public var username: String?
    public var port: UInt16?
    public var screenSharingMode: ScreenSharingMode?
    public var rdpScalePercent: Int?
    public var rdpHint: String?

    enum CodingKeys: String, CodingKey {
        case kind
        case username
        case port
        case screenSharingMode = "screen_sharing_mode"
        case rdpScalePercent = "rdp_scale_percent"
        case rdpHint = "rdp_hint"
    }

    public init(
        kind: RemoteKind,
        username: String? = nil,
        port: UInt16? = nil,
        screenSharingMode: ScreenSharingMode? = nil,
        rdpScalePercent: Int? = nil,
        rdpHint: String? = nil
    ) {
        self.kind = kind
        self.username = username
        self.port = port
        self.screenSharingMode = screenSharingMode
        self.rdpScalePercent = rdpScalePercent
        self.rdpHint = rdpHint
    }

    public var effectivePort: UInt16 {
        if let port { return port }
        switch kind {
        case .macScreen: return 5900
        case .windowsRDP: return 3389
        case .sshOnly: return 22
        }
    }

    public var effectiveRDPScale: Int {
        rdpScalePercent ?? 200
    }
}

public struct SSHConfig: Codable, Sendable, Equatable {
    public var user: String?
    public var port: UInt16?
    public var configFile: String?
    public var target: String?
    public var commandOverride: [String]?

    enum CodingKeys: String, CodingKey {
        case user
        case port
        case configFile = "config_file"
        case target
        case commandOverride = "command_override"
    }

    public init(
        user: String? = nil,
        port: UInt16? = nil,
        configFile: String? = nil,
        target: String? = nil,
        commandOverride: [String]? = nil
    ) {
        self.user = user
        self.port = port
        self.configFile = configFile
        self.target = target
        self.commandOverride = commandOverride
    }

    public var effectivePort: UInt16 {
        port ?? 22
    }
}

public struct VerifyConfig: Codable, Sendable, Equatable {
    public var workdirRoot: String?
    public var env: [String: String]?

    enum CodingKeys: String, CodingKey {
        case workdirRoot = "workdir_root"
        case env
    }

    public init(workdirRoot: String? = nil, env: [String: String]? = nil) {
        self.workdirRoot = workdirRoot
        self.env = env
    }

    public var effectiveWorkdirRoot: String {
        workdirRoot ?? "/tmp/lazo-runs"
    }
}

public struct PhoneControlConfig: Codable, Sendable, Equatable {
    public var toolPath: String?
    public var udid: String?
    public var remoteShotsDir: String?
    public var privacyGuard: Bool?
    public var blockedApps: [String]?

    enum CodingKeys: String, CodingKey {
        case toolPath = "tool_path"
        case udid
        case remoteShotsDir = "remote_shots_dir"
        case privacyGuard = "privacy_guard"
        case blockedApps = "blocked_apps"
    }

    public init(
        toolPath: String? = nil,
        udid: String? = nil,
        remoteShotsDir: String? = nil,
        privacyGuard: Bool? = nil,
        blockedApps: [String]? = nil
    ) {
        self.toolPath = toolPath
        self.udid = udid
        self.remoteShotsDir = remoteShotsDir
        self.privacyGuard = privacyGuard
        self.blockedApps = blockedApps
    }
}

public struct DeviceConfig: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var subtitle: String
    public var icon: String?
    public var hosts: [HostEndpoint]
    public var leaseNames: [String]?
    public var leaseGroup: String?
    public var capabilities: [String]?
    public var constraints: String?
    public var macAddress: String?
    public var remote: RemoteConfig
    public var ssh: SSHConfig?
    public var verify: VerifyConfig?
    public var phone: PhoneControlConfig?
    public var probeCommand: [String]?
    public var readOnly: Bool?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case subtitle
        case icon
        case hosts
        case leaseNames = "lease_names"
        case leaseGroup = "lease_group"
        case capabilities
        case constraints
        case macAddress = "mac_address"
        case remote
        case ssh
        case verify
        case phone
        case probeCommand = "probe_command"
        case readOnly = "read_only"
    }

    public init(
        id: String,
        name: String,
        subtitle: String = "",
        icon: String? = nil,
        hosts: [HostEndpoint],
        leaseNames: [String]? = nil,
        leaseGroup: String? = nil,
        capabilities: [String]? = nil,
        constraints: String? = nil,
        macAddress: String? = nil,
        remote: RemoteConfig,
        ssh: SSHConfig? = nil,
        verify: VerifyConfig? = nil,
        phone: PhoneControlConfig? = nil,
        probeCommand: [String]? = nil,
        readOnly: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.icon = icon
        self.hosts = hosts
        self.leaseNames = leaseNames
        self.leaseGroup = leaseGroup
        self.capabilities = capabilities
        self.constraints = constraints
        self.macAddress = macAddress
        self.remote = remote
        self.ssh = ssh
        self.verify = verify
        self.phone = phone
        self.probeCommand = probeCommand
        self.readOnly = readOnly
    }

    public var effectiveIcon: String {
        if let icon, !icon.isEmpty { return icon }
        switch remote.kind {
        case .macScreen: return "macmini"
        case .windowsRDP: return "pc"
        case .sshOnly: return "server.rack"
        }
    }

    public var effectiveLeaseNames: [String] {
        var names: [String] = []
        if let leaseGroup, !leaseGroup.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            names.append(leaseGroup.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let leaseNames, !leaseNames.isEmpty {
            for n in leaseNames where !names.contains(n) {
                names.append(n)
            }
        }
        if names.isEmpty {
            names.append(id)
        }
        return names
    }

    public var primaryLeaseKey: String {
        effectiveLeaseNames[0]
    }

    public var isReadOnly: Bool {
        readOnly ?? false
    }

    public var sshPort: UInt16 {
        ssh?.effectivePort ?? 22
    }
}

public struct InboxConfig: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var stateFile: String?
    public var acksQueueFile: String?
    public var pullCommand: [String]?
    public var renderCommand: [String]?
    public var watchPaths: [String]?
    public var ackCommand: [String]?
    public var flushCommand: [String]?
    public var agentCommand: [String]?
    public var runtimeStatusCommand: [String]?
    public var logCommand: [String]?
    public var moreURL: String?

    enum CodingKeys: String, CodingKey {
        case enabled
        case stateFile = "state_file"
        case acksQueueFile = "acks_queue_file"
        case pullCommand = "pull_command"
        case renderCommand = "render_command"
        case watchPaths = "watch_paths"
        case ackCommand = "ack_command"
        case flushCommand = "flush_command"
        case agentCommand = "agent_command"
        case runtimeStatusCommand = "runtime_status_command"
        case logCommand = "log_command"
        case moreURL = "more_url"
    }

    public init(
        enabled: Bool = false,
        stateFile: String? = nil,
        acksQueueFile: String? = nil,
        pullCommand: [String]? = nil,
        renderCommand: [String]? = nil,
        watchPaths: [String]? = nil,
        ackCommand: [String]? = nil,
        flushCommand: [String]? = nil,
        agentCommand: [String]? = nil,
        runtimeStatusCommand: [String]? = nil,
        logCommand: [String]? = nil,
        moreURL: String? = nil
    ) {
        self.enabled = enabled
        self.stateFile = stateFile
        self.acksQueueFile = acksQueueFile
        self.pullCommand = pullCommand
        self.renderCommand = renderCommand
        self.watchPaths = watchPaths
        self.ackCommand = ackCommand
        self.flushCommand = flushCommand
        self.agentCommand = agentCommand
        self.runtimeStatusCommand = runtimeStatusCommand
        self.logCommand = logCommand
        self.moreURL = moreURL
    }

    public var effectiveStateFileURL: URL {
        URL(fileURLWithPath: LazoPaths.expandTilde(stateFile ?? LazoPaths.defaultInboxStateFile))
    }

    public var effectiveAcksQueueURL: URL {
        URL(fileURLWithPath: LazoPaths.expandTilde(acksQueueFile ?? LazoPaths.defaultAcksQueueFile))
    }
}

public struct RemoteLeaseConfig: Codable, Sendable, Equatable {
    public var sshTarget: String?
    public var sshConfigFile: String?
    public var sshCommand: [String]?
    public var dir: String?
    public var timeoutSeconds: Int?
    public var fallbackToLocal: Bool?

    enum CodingKeys: String, CodingKey {
        case sshTarget = "ssh_target"
        case sshConfigFile = "ssh_config_file"
        case sshCommand = "ssh_command"
        case dir
        case timeoutSeconds = "timeout_seconds"
        case fallbackToLocal = "fallback_to_local"
    }

    public init(
        sshTarget: String? = nil,
        sshConfigFile: String? = nil,
        sshCommand: [String]? = nil,
        dir: String? = nil,
        timeoutSeconds: Int? = nil,
        fallbackToLocal: Bool? = nil
    ) {
        self.sshTarget = sshTarget
        self.sshConfigFile = sshConfigFile
        self.sshCommand = sshCommand
        self.dir = dir
        self.timeoutSeconds = timeoutSeconds
        self.fallbackToLocal = fallbackToLocal
    }

    public var allowsLocalFallback: Bool {
        fallbackToLocal ?? false
    }

    public var effectiveDir: String {
        let trimmed = dir?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "~/.local/state/lazo/leases" : trimmed
    }

    public var effectiveTimeoutSeconds: Int {
        max(2, min(timeoutSeconds ?? 8, 30))
    }

    public var isConfigured: Bool {
        if let cmd = sshCommand, !cmd.isEmpty { return true }
        if let target = sshTarget, !target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return false
    }
}

public struct LazoConfig: Codable, Sendable, Equatable {
    public var version: Int
    public var language: String?
    public var terminal: String
    public var leasesDir: String
    public var leasesRemote: RemoteLeaseConfig?
    public var historyFile: String?
    public var probeTimeoutMs: Int
    public var fallbackApp: String?
    public var fallbackLabel: String?
    public var devices: [DeviceConfig]
    public var inbox: InboxConfig?

    enum CodingKeys: String, CodingKey {
        case version
        case language
        case terminal
        case leasesDir = "leases_dir"
        case leasesRemote = "leases_remote"
        case historyFile = "history_file"
        case probeTimeoutMs = "probe_timeout_ms"
        case fallbackApp = "fallback_app"
        case fallbackLabel = "fallback_label"
        case devices
        case inbox
    }

    public init(
        version: Int = 1,
        language: String? = nil,
        terminal: String = "auto",
        leasesDir: String = LazoPaths.defaultLeasesDir,
        leasesRemote: RemoteLeaseConfig? = nil,
        historyFile: String? = nil,
        probeTimeoutMs: Int = 1200,
        fallbackApp: String? = nil,
        fallbackLabel: String? = nil,
        devices: [DeviceConfig] = [],
        inbox: InboxConfig? = nil
    ) {
        self.version = version
        self.language = language
        self.terminal = terminal
        self.leasesDir = leasesDir
        self.leasesRemote = leasesRemote
        self.historyFile = historyFile
        self.probeTimeoutMs = probeTimeoutMs
        self.fallbackApp = fallbackApp
        self.fallbackLabel = fallbackLabel
        self.devices = devices
        self.inbox = inbox
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        self.language = try c.decodeIfPresent(String.self, forKey: .language)
        self.terminal = try c.decodeIfPresent(String.self, forKey: .terminal) ?? "auto"
        self.leasesDir = try c.decodeIfPresent(String.self, forKey: .leasesDir) ?? LazoPaths.defaultLeasesDir
        self.leasesRemote = try c.decodeIfPresent(RemoteLeaseConfig.self, forKey: .leasesRemote)
        self.historyFile = try c.decodeIfPresent(String.self, forKey: .historyFile)
        self.probeTimeoutMs = try c.decodeIfPresent(Int.self, forKey: .probeTimeoutMs) ?? 1200
        self.fallbackApp = try c.decodeIfPresent(String.self, forKey: .fallbackApp)
        self.fallbackLabel = try c.decodeIfPresent(String.self, forKey: .fallbackLabel)
        self.devices = try c.decodeIfPresent([DeviceConfig].self, forKey: .devices) ?? []
        self.inbox = try c.decodeIfPresent(InboxConfig.self, forKey: .inbox)
    }

    public var expandedLeasesDirURL: URL {
        URL(fileURLWithPath: LazoPaths.expandTilde(leasesDir), isDirectory: true)
    }

    public var expandedHistoryFileURL: URL {
        URL(fileURLWithPath: LazoPaths.expandTilde(historyFile ?? LazoPaths.defaultHistoryFile))
    }

    public var isInboxEnabled: Bool {
        inbox?.enabled == true
    }

    public func device(id: String) -> DeviceConfig? {
        devices.first { $0.id == id }
    }
}

public enum LazoConfigError: Error, LocalizedError {
    case notFound(URL)
    case duplicateDeviceID(String)
    case invalidVersion(Int)

    public var errorDescription: String? {
        switch self {
        case .notFound(let url):
            return "Config not found at \(url.path). Run `lazo init` to create one."
        case .duplicateDeviceID(let id):
            return "Duplicate device id in config: \(id)"
        case .invalidVersion(let v):
            return "Unsupported config version: \(v)"
        }
    }
}

public enum LazoConfigLoader {
    public static func load(from url: URL = LazoPaths.defaultConfigURL) throws -> LazoConfig {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw LazoConfigError.notFound(url)
        }
        let data = try Data(contentsOf: url)
        let config = try JSONDecoder().decode(LazoConfig.self, from: data)
        try validate(config)
        return config
    }

    public static func loadOrEmpty(from url: URL = LazoPaths.defaultConfigURL) -> (config: LazoConfig, exists: Bool, error: String?) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return (LazoConfig(), false, nil)
        }
        do {
            return (try load(from: url), true, nil)
        } catch {
            return (LazoConfig(), true, error.localizedDescription)
        }
    }

    public static func validate(_ config: LazoConfig) throws {
        guard config.version == 1 else {
            throw LazoConfigError.invalidVersion(config.version)
        }
        var seen = Set<String>()
        for device in config.devices {
            if !seen.insert(device.id).inserted {
                throw LazoConfigError.duplicateDeviceID(device.id)
            }
        }
    }

    public static func save(_ config: LazoConfig, to url: URL = LazoPaths.defaultConfigURL) throws {
        try validate(config)
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(config)
        data.append(0x0A)
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).tmp.\(UUID().uuidString)")
        try data.write(to: tmp, options: .atomic)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }
}
