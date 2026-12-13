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

public struct LeaseStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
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
        try withFileLock(for: device) {
            guard let existing = readActiveUnlocked(name: device, now: now) else {
                return .free
            }
            if let holder, existing.holder == holder {
                return .alreadyHeldBySelf(existing)
            }
            return .conflict(existing)
        }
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
        return try withFileLock(for: device) {
            if let existing = readActiveUnlocked(name: device, now: now) {
                if existing.holder != holder && !force {
                    return .conflict(existing)
                }
            }
            let expires = now.addingTimeInterval(TimeInterval(clampedMinutes * 60))
            let rec = LeaseRecord(
                device: device,
                holder: holder,
                reason: reason,
                acquiredAt: LeaseDateCoding.format(now),
                expiresAt: LeaseDateCoding.format(expires),
                pid: getpid(),
                ppid: getppid(),
                cwd: FileManager.default.currentDirectoryPath,
                contact: Self.currentContact(),
                minutes: clampedMinutes
            )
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
            let expires = now.addingTimeInterval(TimeInterval(clampedMinutes * 60))
            let rec = LeaseRecord(
                device: device,
                holder: holder,
                reason: reason,
                acquiredAt: LeaseDateCoding.format(now),
                expiresAt: LeaseDateCoding.format(expires),
                pid: getpid(),
                ppid: getppid(),
                cwd: FileManager.default.currentDirectoryPath,
                contact: Self.currentContact(),
                minutes: clampedMinutes
            )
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
        try withFileLock(for: device) {
            guard let existing = readActiveUnlocked(name: device, now: now) else {
                return .released(wasHeld: false)
            }
            if !force, let holder, existing.holder != holder {
                return .conflict(existing)
            }
            try? FileManager.default.removeItem(at: leaseFile(for: device))
            return .released(wasHeld: true)
        }
    }

    public func show(device: String, now: Date = Date()) -> LeaseRecord? {
        let url = leaseFile(for: device)
        guard let data = try? Data(contentsOf: url),
              let rec = try? JSONDecoder().decode(LeaseRecord.self, from: data),
              !rec.isExpired(at: now) else {
            return nil
        }
        return rec
    }

    public func activeLeases(for devices: [DeviceConfig], now: Date = Date()) -> [String: LeaseRecord] {
        var result: [String: LeaseRecord] = [:]
        for device in devices {
            for alias in device.effectiveLeaseNames {
                if let rec = show(device: alias, now: now) {
                    result[device.id] = rec
                    break
                }
            }
        }
        return result
    }
}
