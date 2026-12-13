import Foundation

public struct PickCandidate: Sendable, Equatable {
    public var device: DeviceConfig
    public var probe: ProbeResult
    public var lease: LeaseRecord?

    public init(device: DeviceConfig, probe: ProbeResult, lease: LeaseRecord? = nil) {
        self.device = device
        self.probe = probe
        self.lease = lease
    }
}

public struct PickSelection: Sendable, Equatable {
    public var device: DeviceConfig
    public var probe: ProbeResult
    public var lease: LeaseRecord?
    public var leaseAcquired: Bool

    public init(device: DeviceConfig, probe: ProbeResult, lease: LeaseRecord? = nil, leaseAcquired: Bool = false) {
        self.device = device
        self.probe = probe
        self.lease = lease
        self.leaseAcquired = leaseAcquired
    }
}

public struct PickBusyDevice: Sendable, Equatable {
    public var deviceID: String
    public var holder: String
    public var remainingMinutes: Int

    public init(deviceID: String, holder: String, remainingMinutes: Int) {
        self.deviceID = deviceID
        self.holder = holder
        self.remainingMinutes = remainingMinutes
    }
}

public enum PickFailureReason: Sendable, Equatable {
    case noMatchingCapabilities([String])
    case allOffline([String])
    case allBusy([PickBusyDevice])

    public var message: String {
        switch self {
        case .noMatchingCapabilities(let caps):
            let list = caps.isEmpty ? "(any)" : caps.joined(separator: ", ")
            return "No configured device matches capabilities: \(list)"
        case .allOffline(let ids):
            return "All matching devices are offline: \(ids.joined(separator: ", "))"
        case .allBusy(let busy):
            let desc = busy.map { "\($0.deviceID) (held by \($0.holder), ~\($0.remainingMinutes)m left)" }.joined(separator: "; ")
            return "All matching online devices are busy: \(desc)"
        }
    }
}

public enum PickResult: Sendable, Equatable {
    case selected(PickSelection)
    case unavailable(PickFailureReason)
}

public enum DevicePicker {
    /// Virtual + explicit capability tags supported by a device (all lowercased).
    public static func effectiveCapabilities(for device: DeviceConfig) -> Set<String> {
        var tags = Set((device.capabilities ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        tags.remove("")
        tags.insert(device.remote.kind.rawValue.lowercased())
        switch device.remote.kind {
        case .macScreen:
            tags.insert("macos")
            tags.insert("screen-sharing")
        case .windowsRDP:
            tags.insert("windows")
            tags.insert("rdp")
        case .sshOnly:
            tags.insert("ssh")
        }
        if device.ssh != nil {
            tags.insert("ssh")
        }
        return tags
    }

    public static func matchingDevices(
        in devices: [DeviceConfig],
        requiredCaps: [String],
        writableOnly: Bool
    ) -> [DeviceConfig] {
        let needed = requiredCaps
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        return devices.filter { dev in
            if writableOnly && dev.isReadOnly { return false }
            if needed.isEmpty { return true }
            let caps = effectiveCapabilities(for: dev)
            return needed.allSatisfy { caps.contains($0) }
        }
    }

    /// Pure deterministic ranking: online + unleased (or held by self) first, sorted by lowest probe latency.
    public static func rankCandidates(
        devices: [DeviceConfig],
        probes: [String: ProbeResult],
        leases: [String: LeaseRecord],
        holder: String
    ) -> (available: [PickCandidate], busy: [PickBusyDevice], offline: [String]) {
        var available: [PickCandidate] = []
        var busy: [PickBusyDevice] = []
        var offline: [String] = []

        for dev in devices {
            let probe = probes[dev.id] ?? ProbeResult()
            guard probe.isOnline else {
                offline.append(dev.id)
                continue
            }
            if let lease = leases[dev.id], lease.holder != holder {
                busy.append(PickBusyDevice(deviceID: dev.id, holder: lease.holder, remainingMinutes: max(1, lease.remainingSeconds() / 60)))
                continue
            }
            available.append(PickCandidate(device: dev, probe: probe, lease: leases[dev.id]))
        }

        // Prefer already held by self, then lowest latency, then stable device id
        available.sort { a, b in
            let aSelf = (a.lease?.holder == holder)
            let bSelf = (b.lease?.holder == holder)
            if aSelf != bSelf { return aSelf }
            let aMs = a.probe.latencyMs ?? Int.max
            let bMs = b.probe.latencyMs ?? Int.max
            if aMs != bMs { return aMs < bMs }
            return a.device.id < b.device.id
        }
        return (available, busy, offline)
    }

    public static func pick(
        config: LazoConfig,
        requiredCaps: [String],
        writableOnly: Bool = false,
        leaseMinutes: Int? = nil,
        reason: String = "lazo pick",
        holder: String = LeaseStore.resolveHolder()
    ) async throws -> PickResult {
        let mustWrite = writableOnly || (leaseMinutes != nil)
        let matched = matchingDevices(in: config.devices, requiredCaps: requiredCaps, writableOnly: mustWrite)
        guard !matched.isEmpty else {
            return .unavailable(.noMatchingCapabilities(requiredCaps))
        }

        let leaseStore = LeaseStore(config: config)
        let probes = await TCPProber.probeAll(devices: matched, timeoutMs: config.probeTimeoutMs)
        let leases = leaseStore.activeLeases(for: matched)

        let ranked = rankCandidates(devices: matched, probes: probes, leases: leases, holder: holder)
        if ranked.available.isEmpty {
            if !ranked.busy.isEmpty {
                return .unavailable(.allBusy(ranked.busy))
            }
            return .unavailable(.allOffline(ranked.offline))
        }

        guard let minutes = leaseMinutes else {
            let top = ranked.available[0]
            return .selected(PickSelection(device: top.device, probe: top.probe, lease: top.lease, leaseAcquired: false))
        }

        var busyList = ranked.busy
        for candidate in ranked.available {
            let key = candidate.device.primaryLeaseKey
            let outcome = try leaseStore.ensure(device: key, holder: holder, reason: reason, minutes: minutes)
            switch outcome {
            case .acquired(let rec):
                return .selected(PickSelection(device: candidate.device, probe: candidate.probe, lease: rec, leaseAcquired: true))
            case .alreadyHeldBySelf(let rec):
                return .selected(PickSelection(device: candidate.device, probe: candidate.probe, lease: rec, leaseAcquired: false))
            case .conflict(let rec):
                busyList.append(PickBusyDevice(deviceID: candidate.device.id, holder: rec.holder, remainingMinutes: max(1, rec.remainingSeconds() / 60)))
            default:
                break
            }
        }
        return .unavailable(.allBusy(busyList))
    }
}
