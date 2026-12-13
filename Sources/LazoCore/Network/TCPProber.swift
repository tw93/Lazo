import Foundation
import Network
import os

public struct ProbeResult: Codable, Sendable, Equatable {
    public var reachableHost: String?
    public var reachableLabel: String?
    public var remotePortOpen: Bool
    public var sshPortOpen: Bool
    public var latencyMs: Int?
    public var checking: Bool

    public init(
        reachableHost: String? = nil,
        reachableLabel: String? = nil,
        remotePortOpen: Bool = false,
        sshPortOpen: Bool = false,
        latencyMs: Int? = nil,
        checking: Bool = false
    ) {
        self.reachableHost = reachableHost
        self.reachableLabel = reachableLabel
        self.remotePortOpen = remotePortOpen
        self.sshPortOpen = sshPortOpen
        self.latencyMs = latencyMs
        self.checking = checking
    }

    public var isOnline: Bool {
        reachableHost != nil
    }
}

public enum TCPProber {
    public static func probeAll(
        devices: [DeviceConfig],
        timeoutMs: Int = 1200
    ) async -> [String: ProbeResult] {
        let timeoutSec = max(0.2, Double(timeoutMs) / 1000.0)
        return await withTaskGroup(of: (String, ProbeResult).self) { group in
            for device in devices {
                group.addTask {
                    let result = await probeDevice(device, timeout: timeoutSec)
                    return (device.id, result)
                }
            }
            var out: [String: ProbeResult] = [:]
            for await (id, result) in group {
                out[id] = result
            }
            return out
        }
    }

    public static func probeDevice(
        _ device: DeviceConfig,
        timeout: TimeInterval = 0.85
    ) async -> ProbeResult {
        var result = ProbeResult(checking: false)
        let remotePort = device.remote.effectivePort
        let sshPort = device.sshPort

        for endpoint in device.hosts {
            let host = endpoint.address
            async let remoteMs = tcpConnectMs(host: host, port: remotePort, timeout: timeout)
            async let sshMs: Int? = (sshPort == remotePort)
                ? nil
                : tcpConnectMs(host: host, port: sshPort, timeout: timeout)

            let r = await remoteMs
            let s = (sshPort == remotePort) ? r : await sshMs
            if r != nil || s != nil {
                result.reachableHost = host
                result.reachableLabel = endpoint.label
                result.remotePortOpen = (r != nil)
                result.sshPortOpen = (s != nil)
                result.latencyMs = r ?? s
                return result
            }
        }
        return result
    }

    public static func tcpConnectMs(
        host: String,
        port: UInt16,
        timeout: TimeInterval
    ) async -> Int? {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return nil }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: nwPort)
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let conn = NWConnection(to: endpoint, using: params)
        let start = CFAbsoluteTimeGetCurrent()

        return await withCheckedContinuation { continuation in
            let done = OSAllocatedUnfairLock(initialState: false)
            let finish: @Sendable (Int?) -> Void = { value in
                let shouldFinish = done.withLock { finished -> Bool in
                    if finished { return false }
                    finished = true
                    return true
                }
                guard shouldFinish else { return }
                conn.stateUpdateHandler = nil
                conn.cancel()
                continuation.resume(returning: value)
            }

            let queue = DispatchQueue(label: "fun.tw93.lazo.probe.\(host).\(port)")
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let ms = max(1, Int(((CFAbsoluteTimeGetCurrent() - start) * 1000).rounded()))
                    finish(ms)
                case .failed, .cancelled:
                    finish(nil)
                default:
                    break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                finish(nil)
            }
        }
    }
}

public enum ActiveSessionDetector {
    public static func activeRemoteHosts() -> Set<String> {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        proc.arguments = ["-nP", "-iTCP:5900", "-iTCP:3389", "-sTCP:ESTABLISHED"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let text = String(data: data, encoding: .utf8) ?? ""
            return parseLsofOutput(text)
        } catch {
            return []
        }
    }

    public static func parseLsofOutput(_ text: String) -> Set<String> {
        var hosts = Set<String>()
        for line in text.split(separator: "\n") where line.contains("ESTABLISHED") {
            guard let arrow = line.range(of: "->") else { continue }
            let rhs = line[arrow.upperBound...]
            for suffix in [":5900", ":3389"] {
                if let colon = rhs.range(of: suffix) {
                    let host = String(rhs[..<colon.lowerBound])
                        .trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
                    if !host.isEmpty {
                        hosts.insert(host)
                    }
                }
            }
        }
        return hosts
    }
}
