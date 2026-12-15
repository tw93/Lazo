import Foundation

public enum FileTransferError: Error, LocalizedError {
    case readOnlyDevice(String)
    case noHostConfigured(String)
    case missingArguments

    public var errorDescription: String? {
        switch self {
        case .readOnlyDevice(let id):
            return "Device '\(id)' is marked read_only. Pass --force to push files."
        case .noHostConfigured(let id):
            return "No reachable host or SSH target configured for '\(id)'."
        case .missingArguments:
            return "Source and destination paths are required."
        }
    }
}

public enum FileTransfer {
    public enum Direction: Sendable {
        case push
        case pull
    }

    private static let retryableRsyncExitCodes: Set<Int32> = [10, 12, 30, 35, 255]

    public static func buildRsyncArgv(
        direction: Direction,
        device: DeviceConfig,
        sources: [String],
        destination: String,
        reachableHost: String? = nil
    ) throws -> [String] {
        guard !sources.isEmpty, !destination.isEmpty else {
            throw FileTransferError.missingArguments
        }

        let rsh: String
        let targetHost: String

        if let override = device.ssh?.commandOverride, !override.isEmpty {
            // rsync invokes `<rsh> <host> rsync --server ...`; drop the dummy <host> arg via `shift`
            // so arbitrary ssh wrappers (jump scripts, custom key wrappers) work transparently.
            let expandedOverride = override.map { LazoPaths.expandTilde($0) }
            let execLine = "shift; exec \(SSHCommandBuilder.shellCommandString(from: expandedOverride)) \"$@\""
            rsh = SSHCommandBuilder.shellCommandString(from: ["/bin/sh", "-c", execLine, "_"])
            targetHost = device.id
        } else {
            var sshParts = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=15"]
            if let cfg = device.ssh?.configFile, !cfg.isEmpty {
                sshParts.append(contentsOf: ["-F", LazoPaths.expandTilde(cfg)])
            }
            if let port = device.ssh?.port, port != 22 {
                sshParts.append(contentsOf: ["-p", "\(port)"])
            }

            if let explicitTarget = device.ssh?.target, !explicitTarget.isEmpty {
                targetHost = explicitTarget
            } else if let host = reachableHost ?? device.hosts.first?.address {
                if let user = device.ssh?.user ?? device.remote.username, !user.isEmpty {
                    targetHost = "\(user)@\(host)"
                } else {
                    targetHost = host
                }
            } else {
                throw FileTransferError.noHostConfigured(device.id)
            }
            rsh = SSHCommandBuilder.shellCommandString(from: sshParts)
        }

        var argv = ["/usr/bin/rsync", "-az", "--partial", "--timeout=60", "-e", rsh]

        switch direction {
        case .push:
            argv.append(contentsOf: sources.map { LazoPaths.expandTilde($0) })
            argv.append("\(targetHost):\(destination)")
        case .pull:
            for src in sources {
                argv.append("\(targetHost):\(src)")
            }
            argv.append(LazoPaths.expandTilde(destination))
        }
        return argv
    }

    public static func execute(
        direction: Direction,
        device: DeviceConfig,
        sources: [String],
        destination: String,
        reachableHost: String? = nil,
        forceReadOnly: Bool = false,
        maxAttempts: Int = 4
    ) throws -> Int32 {
        if direction == .push && device.isReadOnly && !forceReadOnly {
            throw FileTransferError.readOnlyDevice(device.id)
        }

        let argv = try buildRsyncArgv(
            direction: direction,
            device: device,
            sources: sources,
            destination: destination,
            reachableHost: reachableHost
        )

        var attempt = 1
        while true {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: argv[0])
            proc.arguments = Array(argv.dropFirst())
            proc.standardInput = FileHandle.standardInput
            proc.standardOutput = FileHandle.standardOutput
            proc.standardError = FileHandle.standardError
            try proc.run()
            proc.waitUntilExit()
            let code = proc.terminationStatus
            if code == 0 || !retryableRsyncExitCodes.contains(code) || attempt >= max(1, maxAttempts) {
                return code
            }
            fputs("lazo: rsync interrupted (exit \(code)), retrying (\(attempt + 1)/\(maxAttempts))...\n", stderr)
            Thread.sleep(forTimeInterval: TimeInterval(attempt * 2))
            attempt += 1
        }
    }
}
