import Foundation

public enum RemoteRunnerError: Error, LocalizedError {
    case readOnlyDevice(String)
    case emptyCommand
    case notAGitRepository(String)
    case bundleFailed(String)

    public var errorDescription: String? {
        switch self {
        case .readOnlyDevice(let id):
            return "Device '\(id)' is marked read_only. Pass --force to override."
        case .emptyCommand:
            return "No remote command specified. Usage: lazo run <device> -- <command...>"
        case .notAGitRepository(let path):
            return "Not inside a git repository: \(path) (use --no-sync to run without repo sync)."
        case .bundleFailed(let detail):
            return "Failed to pack repository: \(detail)"
        }
    }
}

public enum RemoteRunner {
    public struct Options: Sendable {
        public var syncRepo: Bool
        public var forceReadOnly: Bool
        public var repoPath: String

        public init(
            syncRepo: Bool = true,
            forceReadOnly: Bool = false,
            repoPath: String = FileManager.default.currentDirectoryPath
        ) {
            self.syncRepo = syncRepo
            self.forceReadOnly = forceReadOnly
            self.repoPath = repoPath
        }
    }

    public static func run(
        device: DeviceConfig,
        command: [String],
        reachableHost: String? = nil,
        options: Options = Options()
    ) throws -> Int32 {
        guard !command.isEmpty else { throw RemoteRunnerError.emptyCommand }
        if device.isReadOnly && !options.forceReadOnly {
            throw RemoteRunnerError.readOnlyDevice(device.id)
        }

        if !options.syncRepo {
            let remoteCmdStr = Self.formatNoSyncCommand(command)
            let sshArgv = try SSHCommandBuilder.buildArgv(
                for: device,
                reachableHost: reachableHost,
                remoteCommand: [remoteCmdStr]
            )
            return try runStreaming(argv: sshArgv, stdinData: nil)
        }

        let repoRoot = try resolveGitRoot(at: options.repoPath)
        let payload = try packRepositoryArchive(repoRoot: repoRoot)
        let script = buildRemoteScript(
            workdirRoot: device.verify?.effectiveWorkdirRoot ?? "/tmp/lazo-runs",
            env: device.verify?.env ?? [:],
            command: command
        )
        let encodedScript = Data(script.utf8).base64EncodedString()
        let remoteInvoker = Self.buildRemoteInvoker(encodedScript: encodedScript)

        let sshArgv = try SSHCommandBuilder.buildArgv(
            for: device,
            reachableHost: reachableHost,
            remoteCommand: [remoteInvoker]
        )
        return try runStreaming(argv: sshArgv, stdinData: payload)
    }

    public static func formatNoSyncCommand(_ command: [String]) -> String {
        if command.count == 1 {
            return command[0]
        }
        return SSHCommandBuilder.shellCommandString(from: command)
    }

    public static func buildRemoteInvoker(encodedScript: String) -> String {
        // Use bash -c with command substitution so SSH stdin remains intact for payload.tar.
        "/bin/bash -c \"$(printf '%s' '\(encodedScript)' | (base64 -d 2>/dev/null || base64 -D))\""
    }

    public static func buildRemoteScript(
        workdirRoot: String,
        env: [String: String],
        command: [String]
    ) -> String {
        let quotedRoot = SSHCommandBuilder.shellQuote(workdirRoot)
        var lines: [String] = [
            "set -euo pipefail",
            "ROOT=\(quotedRoot)",
            "mkdir -p \"$ROOT\"",
            "WORK=$(mktemp -d \"$ROOT/lazo-XXXXXX\")",
            "trap 'rm -rf \"$WORK\"' EXIT",
            "cat > \"$WORK/payload.tar.gz\"",
            "tar -xzf \"$WORK/payload.tar.gz\" -C \"$WORK\"",
            "git clone -q -c advice.detachedHead=false \"$WORK/repo.bundle\" \"$WORK/src\"",
            "cd \"$WORK/src\"",
            "if [ -s \"$WORK/dirty.patch\" ]; then git apply --allow-empty \"$WORK/dirty.patch\"; fi",
            "if [ -s \"$WORK/untracked.tar\" ]; then tar -xf \"$WORK/untracked.tar\" -C \"$WORK/src\"; fi",
        ]
        for (k, v) in env.sorted(by: { $0.key < $1.key }) {
            let safeKey = k.filter { $0.isLetter || $0.isNumber || $0 == "_" }
            if !safeKey.isEmpty {
                lines.append("export \(safeKey)=\(SSHCommandBuilder.shellQuote(v))")
            }
        }
        lines.append(SSHCommandBuilder.shellCommandString(from: command))
        return lines.joined(separator: "\n") + "\n"
    }

    private static func resolveGitRoot(at path: String) throws -> String {
        let (code, stdout, _) = try runCapture(
            executable: "/usr/bin/git",
            args: ["-C", path, "rev-parse", "--show-toplevel"]
        )
        let root = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code == 0, !root.isEmpty else {
            throw RemoteRunnerError.notAGitRepository(path)
        }
        return root
    }

    private static func packRepositoryArchive(repoRoot: String) throws -> Data {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lazo-pack-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let bundleURL = tmpDir.appendingPathComponent("repo.bundle")
        let (bCode, _, bErr) = try runCapture(
            executable: "/usr/bin/git",
            args: ["-C", repoRoot, "bundle", "create", bundleURL.path, "HEAD"]
        )
        guard bCode == 0 else {
            throw RemoteRunnerError.bundleFailed(bErr.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        // Dirty tracked changes (staged + unstaged relative to HEAD)
        let (_, diffOut, _) = try runCapture(
            executable: "/usr/bin/git",
            args: ["-C", repoRoot, "diff", "--binary", "HEAD"]
        )
        let patchURL = tmpDir.appendingPathComponent("dirty.patch")
        try Data(diffOut.utf8).write(to: patchURL)

        // Untracked non-ignored files
        let (_, untrackedOut, _) = try runCapture(
            executable: "/usr/bin/git",
            args: ["-C", repoRoot, "ls-files", "--others", "--exclude-standard", "-z"]
        )
        let untrackedFiles = untrackedOut.split(separator: "\0").map(String.init).filter { !$0.isEmpty }
        let untrackedTarURL = tmpDir.appendingPathComponent("untracked.tar")
        if !untrackedFiles.isEmpty {
            let listFile = tmpDir.appendingPathComponent("untracked.list")
            try Data(untrackedOut.utf8).write(to: listFile)
            _ = try runCapture(
                executable: "/usr/bin/tar",
                args: ["-C", repoRoot, "--null", "-T", listFile.path, "-cf", untrackedTarURL.path]
            )
            try? FileManager.default.removeItem(at: listFile)
        } else {
            try Data().write(to: untrackedTarURL)
        }

        let payloadTarURL = tmpDir.appendingPathComponent("payload.tar.gz")
        let (tCode, _, tErr) = try runCapture(
            executable: "/usr/bin/tar",
            args: ["-C", tmpDir.path, "-czf", payloadTarURL.path, "repo.bundle", "dirty.patch", "untracked.tar"]
        )
        guard tCode == 0 else {
            throw RemoteRunnerError.bundleFailed(tErr)
        }
        return try Data(contentsOf: payloadTarURL)
    }

    private static func runCapture(executable: String, args: [String]) throws -> (Int32, String, String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = args
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return (
            proc.terminationStatus,
            String(data: outData, encoding: .utf8) ?? "",
            String(data: errData, encoding: .utf8) ?? ""
        )
    }

    private static func runStreaming(argv: [String], stdinData: Data?) throws -> Int32 {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: argv[0])
        proc.arguments = Array(argv.dropFirst())
        proc.standardOutput = FileHandle.standardOutput
        proc.standardError = FileHandle.standardError

        if let stdinData {
            let inPipe = Pipe()
            proc.standardInput = inPipe
            try proc.run()
            inPipe.fileHandleForWriting.write(stdinData)
            try? inPipe.fileHandleForWriting.close()
        } else {
            proc.standardInput = FileHandle.nullDevice
            try proc.run()
        }
        proc.waitUntilExit()
        return proc.terminationStatus
    }
}
