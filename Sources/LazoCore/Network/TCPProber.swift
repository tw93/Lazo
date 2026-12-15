import Foundation
import Network
import os

public struct ProbeResult: Codable, Sendable, Equatable {
    public var reachableHost: String?
    public var reachableLabel: String?
    public var remotePortOpen: Bool
    public var sshPortOpen: Bool
    public var viaTunnel: Bool
    public var latencyMs: Int?
    public var checking: Bool

    public init(
        reachableHost: String? = nil,
        reachableLabel: String? = nil,
        remotePortOpen: Bool = false,
        sshPortOpen: Bool = false,
        viaTunnel: Bool = false,
        latencyMs: Int? = nil,
        checking: Bool = false
    ) {
        self.reachableHost = reachableHost
        self.reachableLabel = reachableLabel
        self.remotePortOpen = remotePortOpen
        self.sshPortOpen = sshPortOpen
        self.viaTunnel = viaTunnel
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

        if !device.hosts.isEmpty {
            let directResults = await withTaskGroup(of: (Int, ProbeResult).self) { group in
                for (index, endpoint) in device.hosts.enumerated() {
                    let host = endpoint.address
                    let label = endpoint.label
                    let endpointPort = endpoint.port
                    group.addTask {
                        async let remoteMs = tcpConnectMs(host: host, port: remotePort, timeout: timeout)
                        async let sshMs: Int? = (sshPort == remotePort)
                            ? nil
                            : tcpConnectMs(host: host, port: sshPort, timeout: timeout)
                        async let endpointMs: Int? = (endpointPort == remotePort || endpointPort == sshPort)
                            ? nil
                            : tcpConnectMs(host: host, port: endpointPort, timeout: timeout)

                        let r = await remoteMs
                        let s = (sshPort == remotePort) ? r : await sshMs
                        let e = await endpointMs
                        if r != nil || s != nil || e != nil {
                            return (
                                index,
                                ProbeResult(
                                    reachableHost: host,
                                    reachableLabel: label,
                                    remotePortOpen: r != nil,
                                    sshPortOpen: s != nil,
                                    latencyMs: r ?? s ?? e,
                                    checking: false
                                )
                            )
                        }
                        return (index, ProbeResult(checking: false))
                    }
                }
                var byIndex: [Int: ProbeResult] = [:]
                for await (idx, res) in group {
                    byIndex[idx] = res
                }
                return byIndex
            }
            for idx in device.hosts.indices {
                if let res = directResults[idx], res.isOnline {
                    return res
                }
            }
        }

        // Direct endpoints unreachable (e.g. off-LAN): fall back to optional tunnel probe_command.
        // Tunnel probes confirm SSH reachability only; direct VNC/RDP ports on LAN IPs stay closed.
        if let probeCmd = device.probeCommand, !probeCmd.isEmpty {
            let cmdTimeout = max(timeout, 5.0)
            if let (label, ms) = await runProbeCommand(probeCmd, timeout: cmdTimeout) {
                result.reachableHost = device.hosts.first?.address ?? device.id
                result.reachableLabel = label
                result.sshPortOpen = true
                result.remotePortOpen = false
                result.viaTunnel = true
                result.latencyMs = ms
                return result
            }
        }
        return result
    }

    public static func runProbeCommand(
        _ command: [String],
        timeout: TimeInterval = 5.0
    ) async -> (label: String, latencyMs: Int)? {
        guard let rawExe = command.first, !rawExe.isEmpty else { return nil }
        let exe = LazoPaths.expandTilde(rawExe)
        let args = Array(command.dropFirst()).map { LazoPaths.expandTilde($0) }
        let start = CFAbsoluteTimeGetCurrent()

        return await Task.detached(priority: .utility) { () -> (String, Int)? in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: exe)
            proc.arguments = args
            let outPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = FileHandle.nullDevice

            let timedOut = OSAllocatedUnfairLock(initialState: false)
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            timer.schedule(deadline: .now() + max(0.2, timeout))
            timer.setEventHandler {
                timedOut.withLock { $0 = true }
                if proc.isRunning {
                    proc.terminate()
                }
            }

            do {
                try proc.run()
            } catch {
                return nil
            }
            timer.resume()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            timer.cancel()

            let didTimeout = timedOut.withLock { $0 }
            guard !didTimeout, proc.terminationStatus == 0 else { return nil }

            let rawOut = (String(data: data, encoding: .utf8) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let low = rawOut.lowercased()
            if low == "none" || low == "offline" || low == "false" {
                return nil
            }
            let label: String
            if !low.isEmpty && low.count <= 20 && low.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") }) {
                label = low
            } else {
                label = "tunnel"
            }
            let ms = max(1, Int(((CFAbsoluteTimeGetCurrent() - start) * 1000).rounded()))
            return (label, ms)
        }.value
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
