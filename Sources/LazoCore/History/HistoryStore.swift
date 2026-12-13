import Darwin
import Foundation

public struct HistoryEntry: Codable, Sendable, Equatable {
    public var timestamp: String
    public var action: String
    public var device: String
    public var holder: String
    public var detail: String
    public var exitCode: Int32?
    public var durationMs: Int?
    public var cwd: String?

    enum CodingKeys: String, CodingKey {
        case timestamp
        case action
        case device
        case holder
        case detail
        case exitCode = "exit_code"
        case durationMs = "duration_ms"
        case cwd
    }

    public init(
        timestamp: String = LeaseDateCoding.format(Date()),
        action: String,
        device: String,
        holder: String = LeaseStore.resolveHolder(),
        detail: String = "",
        exitCode: Int32? = nil,
        durationMs: Int? = nil,
        cwd: String? = FileManager.default.currentDirectoryPath
    ) {
        self.timestamp = timestamp
        self.action = action
        self.device = device
        self.holder = holder
        self.detail = detail
        self.exitCode = exitCode
        self.durationMs = durationMs
        self.cwd = cwd
    }
}

public struct HistoryStore: Sendable {
    public let fileURL: URL
    public let maxEntries: Int

    public init(fileURL: URL, maxEntries: Int = 2000) {
        self.fileURL = fileURL
        self.maxEntries = max(100, maxEntries)
    }

    private var lockURL: URL {
        fileURL.deletingLastPathComponent().appendingPathComponent(".\(fileURL.lastPathComponent).lock")
    }

    private func withLock<T>(_ body: () throws -> T) throws -> T {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fd = open(lockURL.path, O_CREAT | O_RDWR, 0o644)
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

    public func append(_ entry: HistoryEntry) {
        _ = try? withLock {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
            var line = try encoder.encode(entry)
            line.append(0x0A)

            if FileManager.default.fileExists(atPath: fileURL.path) {
                let fh = try FileHandle(forWritingTo: fileURL)
                defer { try? fh.close() }
                try fh.seekToEnd()
                try fh.write(contentsOf: line)
            } else {
                try line.write(to: fileURL, options: .atomic)
            }

            // Trim if file grows past maxEntries + 20% headroom
            if let text = try? String(contentsOf: fileURL, encoding: .utf8) {
                let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
                if lines.count > maxEntries + (maxEntries / 5) {
                    let kept = lines.suffix(maxEntries).joined(separator: "\n") + "\n"
                    let tmp = fileURL.deletingLastPathComponent()
                        .appendingPathComponent(".\(fileURL.lastPathComponent).tmp.\(UUID().uuidString)")
                    try Data(kept.utf8).write(to: tmp, options: .atomic)
                    _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: tmp)
                }
            }
        }
    }

    public func recent(limit: Int = 20, device: String? = nil) -> [HistoryEntry] {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else {
            return []
        }
        let decoder = JSONDecoder()
        let parsed: [HistoryEntry] = text
            .split(separator: "\n", omittingEmptySubsequences: true)
            .compactMap { line in
                try? decoder.decode(HistoryEntry.self, from: Data(line.utf8))
            }
        let filtered: [HistoryEntry]
        if let device, !device.isEmpty {
            filtered = parsed.filter { $0.device == device }
        } else {
            filtered = parsed
        }
        return Array(filtered.suffix(max(1, limit)).reversed())
    }
}
