import Darwin
import Foundation

public struct LeaseContact: Codable, Sendable, Equatable {
    public var socket: String?
    public var cwd: String?

    public init(socket: String? = nil, cwd: String? = nil) {
        self.socket = socket
        self.cwd = cwd
    }
}

public struct LeaseRecord: Codable, Sendable, Equatable {
    public var device: String
    public var holder: String
    public var reason: String
    public var acquiredAt: String
    public var expiresAt: String
    public var pid: Int32?
    public var ppid: Int32?
    public var cwd: String?
    public var contact: LeaseContact?
    public var minutes: Int?

    enum CodingKeys: String, CodingKey {
        case device
        case holder
        case reason
        case acquiredAt = "acquired_at"
        case expiresAt = "expires_at"
        case pid
        case ppid
        case cwd
        case contact
        case minutes
    }

    public init(
        device: String,
        holder: String,
        reason: String,
        acquiredAt: String,
        expiresAt: String,
        pid: Int32? = nil,
        ppid: Int32? = nil,
        cwd: String? = nil,
        contact: LeaseContact? = nil,
        minutes: Int? = nil
    ) {
        self.device = device
        self.holder = holder
        self.reason = reason
        self.acquiredAt = acquiredAt
        self.expiresAt = expiresAt
        self.pid = pid
        self.ppid = ppid
        self.cwd = cwd
        self.contact = contact
        self.minutes = minutes
    }

    public func isExpired(at now: Date = Date()) -> Bool {
        guard let exp = LeaseDateCoding.parse(expiresAt) else { return true }
        return exp <= now
    }

    public func remainingSeconds(at now: Date = Date()) -> Int {
        guard let exp = LeaseDateCoding.parse(expiresAt) else { return 0 }
        return max(0, Int(exp.timeIntervalSince(now).rounded()))
    }
}

public enum LeaseOutcome: Sendable, Equatable {
    case acquired(LeaseRecord)
    case alreadyHeldBySelf(LeaseRecord)
    case free
    case conflict(LeaseRecord)
    case released(wasHeld: Bool)
}

public enum LeaseDateCoding {
    public static func format(_ date: Date) -> String {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime]
        return fmt.string(from: date)
    }

    public static func parse(_ string: String) -> Date? {
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFrac.date(from: string) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: string)
    }
}

public enum RemoteLeaseError: Error, LocalizedError, Sendable {
    case unreachable(String)
    case lockBusy(String)

    public var errorDescription: String? {
        switch self {
        case .unreachable(let msg):
            return "Remote lease center unreachable: \(msg) (pass --local-lease-fallback or set LAZO_LOCAL_LEASE_FALLBACK=1 / leases_remote.fallback_to_local when off-LAN)"
        case .lockBusy(let msg):
            return "Remote lease lock busy: \(msg)"
        }
    }
}

public struct LeaseStore: Sendable {
    public let directory: URL
    public let remote: RemoteLeaseConfig?
    public let allowLocalFallback: Bool

    public init(directory: URL, remote: RemoteLeaseConfig? = nil, allowLocalFallback: Bool? = nil) {
        self.directory = directory
        self.remote = (remote?.isConfigured == true) ? remote : nil
        if let allowLocalFallback {
            self.allowLocalFallback = allowLocalFallback
        } else {
            let envRaw = ProcessInfo.processInfo.environment["LAZO_LOCAL_LEASE_FALLBACK"]?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let envEnabled = (envRaw == "1" || envRaw == "true" || envRaw == "yes")
            self.allowLocalFallback = (remote?.allowsLocalFallback == true) || envEnabled
        }
    }

    public init(config: LazoConfig, allowLocalFallback: Bool? = nil) {
        self.init(directory: config.expandedLeasesDirURL, remote: config.leasesRemote, allowLocalFallback: allowLocalFallback)
    }

    private func warnFallback(_ reason: String) {
        fputs("lazo: warning: remote lease center unreachable (\(reason)); falling back to local lease store\n", stderr)
    }

    public static func resolveHolder(explicit: String? = nil) -> String {
        if let explicit, !explicit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return explicit.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let env = ProcessInfo.processInfo.environment
        for key in ["LAZO_LEASE_HOLDER", "DEVICE_LEASE_HOLDER", "CLAUDE_CODE_SESSION_ID", "CODEX_THREAD_ID"] {
            if let val = env[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !val.isEmpty {
                return val
            }
        }
        if let ancestor = findAgentAncestorIdentity() {
            return ancestor
        }
        let ppid = getppid()
        return "pid:\(ppid)"
    }

    public static func currentContact() -> LeaseContact {
        let env = ProcessInfo.processInfo.environment
        let socket = env["CLAM_SOCKET"] ?? env["WEZTERM_UNIX_SOCKET"]
        let cwd = FileManager.default.currentDirectoryPath
        return LeaseContact(socket: socket, cwd: cwd)
    }

    private static func findAgentAncestorIdentity() -> String? {
        var pid = getppid()
        for _ in 0..<12 {
            if pid <= 1 { break }
            let out = runPS(pid: pid)
            guard let info = out else { break }
            let low = info.command.lowercased()
            if low.contains("claude") || low.contains("codex") || low.contains("antigravity") || low.contains("agy") {
                return "\(pid)@\(info.lstart)"
            }
            if info.ppid == pid || info.ppid <= 1 { break }
            pid = info.ppid
        }
        return nil
    }

    private static func runPS(pid: Int32) -> (ppid: Int32, lstart: String, command: String)? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-o", "ppid=,lstart=,comm=", "-p", "\(pid)"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            let raw = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let parts = raw.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 7, let ppid = Int32(parts[0]) else { return nil }
            let lstart = parts[1...5].joined(separator: " ")
            let cmd = parts[6...].joined(separator: " ")
            return (ppid, lstart, cmd)
        } catch {
            return nil
        }
    }

    private func leaseFile(for name: String) -> URL {
        directory.appendingPathComponent("\(sanitize(name)).json")
    }

    private func lockFile(for name: String) -> URL {
        directory.appendingPathComponent("\(sanitize(name)).lock")
    }

    private func sanitize(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        return String(name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
    }

    private func withFileLock<T>(for name: String, _ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let lockPath = lockFile(for: name).path
        let fd = open(lockPath, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer {
            flock(fd, LOCK_UN)
            close(fd)
        }
        guard flock(fd, LOCK_EX) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return try body()
    }

    private func readActiveUnlocked(name: String, now: Date) -> LeaseRecord? {
        let url = leaseFile(for: name)
        guard let data = try? Data(contentsOf: url),
              let rec = try? JSONDecoder().decode(LeaseRecord.self, from: data) else {
            return nil
        }
        if rec.isExpired(at: now) {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return rec
    }

    private func writeUnlocked(_ record: LeaseRecord, for name: String) throws {
        let url = leaseFile(for: name)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(record)
        let tmp = directory.appendingPathComponent(".\(sanitize(name)).tmp.\(UUID().uuidString)")
        try data.write(to: tmp, options: .atomic)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }

    public func check(device: String, holder: String? = nil, now: Date = Date()) throws -> LeaseOutcome {
        let localOutcome: LeaseOutcome = try withFileLock(for: device) {
            guard let existing = readActiveUnlocked(name: device, now: now) else {
                return .free
            }
            if let holder, existing.holder == holder {
                return .alreadyHeldBySelf(existing)
            }
            return .conflict(existing)
        }
        if case .conflict = localOutcome {
            return localOutcome
        }
        if let remote {
            do {
                let remoteRecords = try fetchRemoteLeases(remote: remote, now: now)
                if let existing = remoteRecords[sanitize(device)] {
                    if let holder, existing.holder == holder {
                        return .alreadyHeldBySelf(existing)
                    }
                    return .conflict(existing)
                }
            } catch RemoteLeaseError.unreachable(let msg) where allowLocalFallback {
                warnFallback(msg)
            }
        }
        return localOutcome
    }

    public func claim(
        device: String,
        holder: String,
        reason: String,
        minutes: Int = 30,
        force: Bool = false,
        now: Date = Date()
    ) throws -> LeaseOutcome {
        let clampedMinutes = max(1, min(minutes, 24 * 60))
        if let remote {
            if !force {
                let localConflict: LeaseRecord? = try withFileLock(for: device) {
                    guard let existing = readActiveUnlocked(name: device, now: now), existing.holder != holder else {
                        return nil
                    }
                    return existing
                }
                if let localConflict {
                    return .conflict(localConflict)
                }
            }
            let rec = makeRecord(device: device, holder: holder, reason: reason, minutes: clampedMinutes, now: now)
            do {
                let remoteOutcome = try runRemoteMutate(
                    remote: remote,
                    action: "claim",
                    name: sanitize(device),
                    holder: holder,
                    force: force,
                    record: rec,
                    now: now
                )
                if case .acquired(let granted) = remoteOutcome {
                    try? withFileLock(for: device) { try writeUnlocked(granted, for: device) }
                }
                return remoteOutcome
            } catch RemoteLeaseError.unreachable(let msg) where allowLocalFallback {
                warnFallback(msg)
            }
        }

        return try withFileLock(for: device) {
            if let existing = readActiveUnlocked(name: device, now: now) {
                if existing.holder != holder && !force {
                    return .conflict(existing)
                }
            }
            let rec = makeRecord(device: device, holder: holder, reason: reason, minutes: clampedMinutes, now: now)
            try writeUnlocked(rec, for: device)
            return .acquired(rec)
        }
    }

    public func ensure(
        device: String,
        holder: String,
        reason: String,
        minutes: Int = 30,
        now: Date = Date()
    ) throws -> LeaseOutcome {
        let clampedMinutes = max(1, min(minutes, 24 * 60))
        if let remote {
            let localConflict: LeaseRecord? = try withFileLock(for: device) {
                guard let existing = readActiveUnlocked(name: device, now: now), existing.holder != holder else {
                    return nil
                }
                return existing
            }
            if let localConflict {
                return .conflict(localConflict)
            }
            let rec = makeRecord(device: device, holder: holder, reason: reason, minutes: clampedMinutes, now: now)
            do {
                let remoteOutcome = try runRemoteMutate(
                    remote: remote,
                    action: "ensure",
                    name: sanitize(device),
                    holder: holder,
                    force: false,
                    record: rec,
                    now: now
                )
                switch remoteOutcome {
                case .acquired(let granted), .alreadyHeldBySelf(let granted):
                    try? withFileLock(for: device) { try writeUnlocked(granted, for: device) }
                default:
                    break
                }
                return remoteOutcome
            } catch RemoteLeaseError.unreachable(let msg) where allowLocalFallback {
                warnFallback(msg)
            }
        }

        return try withFileLock(for: device) {
            if let existing = readActiveUnlocked(name: device, now: now) {
                if existing.holder == holder {
                    // Refresh TTL if under half remaining
                    let remaining = existing.remainingSeconds(at: now)
                    if remaining < clampedMinutes * 30 {
                        let expires = now.addingTimeInterval(TimeInterval(clampedMinutes * 60))
                        let refreshed = LeaseRecord(
                            device: device,
                            holder: holder,
                            reason: reason.isEmpty ? existing.reason : reason,
                            acquiredAt: existing.acquiredAt,
                            expiresAt: LeaseDateCoding.format(expires),
                            pid: getpid(),
                            ppid: getppid(),
                            cwd: FileManager.default.currentDirectoryPath,
                            contact: Self.currentContact(),
                            minutes: clampedMinutes
                        )
                        try writeUnlocked(refreshed, for: device)
                        return .alreadyHeldBySelf(refreshed)
                    }
                    return .alreadyHeldBySelf(existing)
                }
                return .conflict(existing)
            }
            let rec = makeRecord(device: device, holder: holder, reason: reason, minutes: clampedMinutes, now: now)
            try writeUnlocked(rec, for: device)
            return .acquired(rec)
        }
    }

    public func release(
        device: String,
        holder: String? = nil,
        force: Bool = false,
        now: Date = Date()
    ) throws -> LeaseOutcome {
        var remoteWasHeld = false
        if let remote {
            do {
                let remoteOutcome = try runRemoteMutate(
                    remote: remote,
                    action: "release",
                    name: sanitize(device),
                    holder: holder ?? "",
                    force: force,
                    record: nil,
                    now: now
                )
                switch remoteOutcome {
                case .conflict(let existing):
                    return .conflict(existing)
                case .released(let held):
                    remoteWasHeld = held
                default:
                    break
                }
            } catch RemoteLeaseError.unreachable(let msg) where allowLocalFallback {
                warnFallback(msg)
            }
        }

        let localOutcome: LeaseOutcome = try withFileLock(for: device) {
            guard let existing = readActiveUnlocked(name: device, now: now) else {
                return .released(wasHeld: false)
            }
            if !force, let holder, existing.holder != holder {
                return .conflict(existing)
            }
            try? FileManager.default.removeItem(at: leaseFile(for: device))
            return .released(wasHeld: true)
        }
        if case .released(let localHeld) = localOutcome {
            return .released(wasHeld: remoteWasHeld || localHeld)
        }
        return localOutcome
    }

    public func show(device: String, now: Date = Date()) -> LeaseRecord? {
        if let remote, let map = try? fetchRemoteLeases(remote: remote, now: now), let rec = map[sanitize(device)] {
            return rec
        }
        return showLocal(device: device, now: now)
    }

    private func showLocal(device: String, now: Date = Date()) -> LeaseRecord? {
        let url = leaseFile(for: device)
        guard let data = try? Data(contentsOf: url),
              let rec = try? JSONDecoder().decode(LeaseRecord.self, from: data),
              !rec.isExpired(at: now) else {
            return nil
        }
        return rec
    }

    public func activeLeases(for devices: [DeviceConfig], now: Date = Date()) -> [String: LeaseRecord] {
        let remoteMap: [String: LeaseRecord] = remote.flatMap { try? fetchRemoteLeases(remote: $0, now: now) } ?? [:]
        var result: [String: LeaseRecord] = [:]
        for device in devices {
            for alias in device.effectiveLeaseNames {
                if let rec = remoteMap[sanitize(alias)] {
                    result[device.id] = rec
                    break
                }
                if let rec = showLocal(device: alias, now: now) {
                    result[device.id] = rec
                    break
                }
            }
        }
        return result
    }

    private func makeRecord(
        device: String,
        holder: String,
        reason: String,
        minutes: Int,
        now: Date
    ) -> LeaseRecord {
        let expires = now.addingTimeInterval(TimeInterval(minutes * 60))
        return LeaseRecord(
            device: device,
            holder: holder,
            reason: reason,
            acquiredAt: LeaseDateCoding.format(now),
            expiresAt: LeaseDateCoding.format(expires),
            pid: getpid(),
            ppid: getppid(),
            cwd: FileManager.default.currentDirectoryPath,
            contact: Self.currentContact(),
            minutes: minutes
        )
    }

    // MARK: - Remote SSH atomic lease center (zero daemon)

    public static func buildRemoteTransportArgv(remote: RemoteLeaseConfig, remoteScript: String) -> [String] {
        // Wrap in base64 -> /bin/sh -c so remote login shells (zsh, fish, tcsh) never break POSIX syntax or globs
        let b64 = Data(remoteScript.utf8).base64EncodedString()
        let wrapped = "/bin/sh -c \"$(printf '%s' '\(b64)' | (base64 -d 2>/dev/null || base64 -D))\""
        if let override = remote.sshCommand, !override.isEmpty {
            var argv = override
            argv[0] = LazoPaths.expandTilde(argv[0])
            argv.append(wrapped)
            return argv
        }
        var argv = [
            "/usr/bin/ssh",
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=\(remote.effectiveTimeoutSeconds)",
        ]
        if let cfg = remote.sshConfigFile, !cfg.isEmpty {
            argv += ["-F", LazoPaths.expandTilde(cfg)]
        }
        argv.append(remote.sshTarget ?? "")
        argv.append(wrapped)
        return argv
    }

    private func runRemoteCommand(remote: RemoteLeaseConfig, script: String) throws -> (exitCode: Int32, stdout: String, stderr: String) {
        let argv = Self.buildRemoteTransportArgv(remote: remote, remoteScript: script)
        guard !argv.isEmpty else {
            throw RemoteLeaseError.unreachable("empty ssh command")
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: argv[0])
        proc.arguments = Array(argv.dropFirst())
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        do {
            try proc.run()
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return (
                proc.terminationStatus,
                String(data: outData, encoding: .utf8) ?? "",
                String(data: errData, encoding: .utf8) ?? ""
            )
        } catch {
            throw RemoteLeaseError.unreachable(error.localizedDescription)
        }
    }

    private func fetchRemoteLeases(remote: RemoteLeaseConfig, now: Date) throws -> [String: LeaseRecord] {
        let dirArg = SSHCommandBuilder.shellQuote(remote.effectiveDir)
        let script = """
        RAW_DIR=\(dirArg)
        case "$RAW_DIR" in
          '~/'*) DIR="$HOME/${RAW_DIR#\\~/}" ;;
          '~') DIR="$HOME" ;;
          *) DIR="$RAW_DIR" ;;
        esac
        [ -d "$DIR" ] || exit 0
        for f in "$DIR"/*.json; do
          [ -f "$f" ] || continue
          b="$(basename "$f" .json)"
          printf '===LAZO_LEASE:%s===\\n' "$b"
          cat "$f"
          printf '\\n'
        done
        """
        let res = try runRemoteCommand(remote: remote, script: script)
        guard res.exitCode == 0 else {
            throw RemoteLeaseError.unreachable(res.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return Self.parseRemoteLeaseDump(res.stdout, now: now)
    }

    public static func parseRemoteLeaseDump(_ text: String, now: Date = Date()) -> [String: LeaseRecord] {
        var result: [String: LeaseRecord] = [:]
        var currentKey: String?
        var buffer: [String] = []
        let decoder = JSONDecoder()

        func flush() {
            guard let key = currentKey else { return }
            let joined = buffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if let data = joined.data(using: .utf8),
               let rec = try? decoder.decode(LeaseRecord.self, from: data),
               !rec.isExpired(at: now) {
                result[key] = rec
            }
        }

        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let s = String(line)
            if s.hasPrefix("===LAZO_LEASE:") && s.hasSuffix("===") {
                flush()
                let start = s.index(s.startIndex, offsetBy: "===LAZO_LEASE:".count)
                let end = s.index(s.endIndex, offsetBy: -3)
                currentKey = String(s[start..<end])
                buffer = []
            } else if currentKey != nil {
                buffer.append(s)
            }
        }
        flush()
        return result
    }

    private func runRemoteMutate(
        remote: RemoteLeaseConfig,
        action: String,
        name: String,
        holder: String,
        force: Bool,
        record: LeaseRecord?,
        now: Date
    ) throws -> LeaseOutcome {
        let dirArg = SSHCommandBuilder.shellQuote(remote.effectiveDir)
        let safeName = name.isEmpty ? "device" : name
        let holderArg = SSHCommandBuilder.shellQuote(holder)
        let nowArg = SSHCommandBuilder.shellQuote(LeaseDateCoding.format(now))
        let forceVal = force ? "1" : "0"

        var b64 = ""
        if let record {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(record)
            b64 = data.base64EncodedString()
        }

        let script = """
        set -eu
        RAW_DIR=\(dirArg)
        case "$RAW_DIR" in
          '~/'*) DIR="$HOME/${RAW_DIR#\\~/}" ;;
          '~') DIR="$HOME" ;;
          *) DIR="$RAW_DIR" ;;
        esac
        mkdir -p "$DIR"
        LOCK="$DIR/.lazo.lock"
        i=0
        while ! mkdir "$LOCK" 2>/dev/null; do
          i=$((i+1))
          if [ "$i" -gt 40 ]; then
            if [ -n "$(find "$LOCK" -maxdepth 0 -mmin +1 2>/dev/null || true)" ]; then
              rmdir "$LOCK" 2>/dev/null || true
            else
              exit 4
            fi
          fi
          sleep 0.1
        done
        trap 'rmdir "$LOCK" 2>/dev/null || true' EXIT

        FILE="$DIR/\(safeName).json"
        ACTION=\(SSHCommandBuilder.shellQuote(action))
        HOLDER=\(holderArg)
        NOW=\(nowArg)
        FORCE=\(forceVal)
        B64='\(b64)'

        is_active() {
          [ -f "$FILE" ] || return 1
          EXP="$(sed -n 's/.*"expires_at"[[:space:]]*:[[:space:]]*"\\([^"]*\\)".*/\\1/p' "$FILE" | head -n 1)"
          [ -n "$EXP" ] || return 1
          awk -v a="$EXP" -v b="$NOW" 'BEGIN{exit !(a > b)}'
        }

        cur_holder() {
          sed -n 's/.*"holder"[[:space:]]*:[[:space:]]*"\\([^"]*\\)".*/\\1/p' "$FILE" | head -n 1
        }

        write_rec() {
          TMP="$DIR/.\(safeName).tmp.$$"
          printf '%s' "$B64" | (base64 -d 2>/dev/null || base64 -D) > "$TMP"
          mv -f "$TMP" "$FILE"
        }

        if [ "$ACTION" = "release" ]; then
          if ! is_active; then
            rm -f "$FILE"
            printf 'RELEASED_NONE\\n'
            exit 0
          fi
          CUR="$(cur_holder)"
          if [ "$FORCE" = "1" ] || [ -z "$HOLDER" ] || [ "$CUR" = "$HOLDER" ]; then
            rm -f "$FILE"
            printf 'RELEASED_OK\\n'
            exit 0
          fi
          cat "$FILE"
          exit 3
        fi

        if is_active; then
          CUR="$(cur_holder)"
          if [ "$CUR" = "$HOLDER" ]; then
            if [ "$ACTION" = "claim" ]; then
              write_rec
              printf 'ACQUIRED\\n'
            else
              write_rec
              printf 'SELF\\n'
            fi
            cat "$FILE"
            exit 0
          fi
          if [ "$ACTION" = "claim" ] && [ "$FORCE" = "1" ]; then
            write_rec
            printf 'ACQUIRED\\n'
            cat "$FILE"
            exit 0
          fi
          cat "$FILE"
          exit 3
        fi

        rm -f "$FILE"
        write_rec
        printf 'ACQUIRED\\n'
        cat "$FILE"
        """

        let res = try runRemoteCommand(remote: remote, script: script)
        if res.exitCode == 4 {
            throw RemoteLeaseError.lockBusy("timed out waiting for .lazo.lock")
        }
        if res.exitCode == 3 {
            if let data = res.stdout.data(using: .utf8),
               let conflictRec = try? JSONDecoder().decode(LeaseRecord.self, from: data) {
                return .conflict(conflictRec)
            }
            throw RemoteLeaseError.unreachable("conflict response unreadable")
        }
        guard res.exitCode == 0 else {
            let msg = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw RemoteLeaseError.unreachable(msg.isEmpty ? "exit \(res.exitCode)" : msg)
        }

        let lines = res.stdout.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        let tag = lines.first.map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        let body = lines.count > 1 ? String(lines[1]) : ""
        let decoded = body.data(using: .utf8).flatMap { try? JSONDecoder().decode(LeaseRecord.self, from: $0) }

        switch tag {
        case "RELEASED_NONE":
            return .released(wasHeld: false)
        case "RELEASED_OK":
            return .released(wasHeld: true)
        case "SELF":
            if let rec = decoded ?? record {
                return .alreadyHeldBySelf(rec)
            }
            throw RemoteLeaseError.unreachable("missing lease record in SELF response")
        case "ACQUIRED":
            if let rec = decoded ?? record {
                return .acquired(rec)
            }
            throw RemoteLeaseError.unreachable("missing lease record in ACQUIRED response")
        default:
            throw RemoteLeaseError.unreachable("unexpected response: \(tag)")
        }
    }
}
