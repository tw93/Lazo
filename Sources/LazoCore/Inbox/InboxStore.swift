import Foundation

public enum InboxTier: String, Codable, Sendable, Equatable {
    case act
    case decide
}

public enum InboxStatus: String, Codable, Sendable, Equatable {
    case open
    case inProgress = "in_progress"
    case done
    case decide
    case drop
}

public struct DeviceRuntimeStatus: Codable, Sendable, Equatable {
    public var busyLabel: String?
    public var load: Double?
    public var cores: Int?

    enum CodingKeys: String, CodingKey {
        case busyLabel = "busy_label"
        case load
        case cores
    }

    public init(busyLabel: String? = nil, load: Double? = nil, cores: Int? = nil) {
        self.busyLabel = busyLabel
        self.load = load
        self.cores = cores
    }
}

public struct InboxItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var tier: InboxTier
    public var status: InboxStatus
    public var title: String
    public var rawTitle: String?
    public var summary: String
    public var detail: String
    public var source: String
    public var url: String?
    public var deviceId: String?
    public var note: String
    public var createdAt: TimeInterval
    public var rawKeys: [String]?

    enum CodingKeys: String, CodingKey {
        case id
        case tier
        case status
        case title
        case rawTitle = "raw_title"
        case summary
        case detail
        case source
        case url
        case deviceId = "device_id"
        case note
        case createdAt = "created_at"
        case rawKeys = "raw_keys"
    }

    public init(
        id: String,
        tier: InboxTier = .act,
        status: InboxStatus = .open,
        title: String,
        rawTitle: String? = nil,
        summary: String = "",
        detail: String = "",
        source: String = "triage",
        url: String? = nil,
        deviceId: String? = nil,
        note: String = "",
        createdAt: TimeInterval = Date().timeIntervalSince1970,
        rawKeys: [String]? = nil
    ) {
        self.id = id
        self.tier = tier
        self.status = status
        self.title = title
        self.rawTitle = rawTitle
        self.summary = summary
        self.detail = detail
        self.source = source
        self.url = url
        self.deviceId = deviceId
        self.note = note
        self.createdAt = createdAt
        self.rawKeys = rawKeys
    }

    public var destinationURL: URL? {
        url.flatMap(URL.init(string:))
    }

    public var effectiveRawTitle: String {
        rawTitle ?? title
    }

    public var effectiveRawKeys: [String] {
        rawKeys ?? [id]
    }
}

public struct InboxDocument: Codable, Sendable, Equatable {
    public var updatedAt: TimeInterval
    public var items: [InboxItem]
    public var deviceStatuses: [String: DeviceRuntimeStatus]?

    enum CodingKeys: String, CodingKey {
        case updatedAt = "updated_at"
        case items
        case deviceStatuses = "device_statuses"
    }

    public init(
        updatedAt: TimeInterval = Date().timeIntervalSince1970,
        items: [InboxItem] = [],
        deviceStatuses: [String: DeviceRuntimeStatus]? = nil
    ) {
        self.updatedAt = updatedAt
        self.items = items
        self.deviceStatuses = deviceStatuses
    }
}

public struct InboxAckPayload: Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var status: InboxStatus
    public var note: String
    public var rawKeys: [String]
    public var source: String
    public var ackedAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case status
        case note
        case rawKeys = "raw_keys"
        case source
        case ackedAt = "acked_at"
    }

    public init(
        id: String,
        title: String,
        status: InboxStatus,
        note: String,
        rawKeys: [String] = [],
        source: String = "triage",
        ackedAt: String = LeaseDateCoding.format(Date())
    ) {
        self.id = id
        self.title = title
        self.status = status
        self.note = note
        self.rawKeys = rawKeys
        self.source = source
        self.ackedAt = ackedAt
    }
}

public struct InboxAgentPayload: Codable, Sendable, Equatable {
    public var id: String
    public var tier: InboxTier
    public var title: String
    public var summary: String
    public var detail: String
    public var url: String?
    public var deviceId: String?
    public var note: String
    public var rawKeys: [String]
    public var source: String
    public var dispatchedAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case tier
        case title
        case summary
        case detail
        case url
        case deviceId = "device_id"
        case note
        case rawKeys = "raw_keys"
        case source
        case dispatchedAt = "dispatched_at"
    }

    public init(
        id: String,
        tier: InboxTier,
        title: String,
        summary: String,
        detail: String,
        url: String? = nil,
        deviceId: String? = nil,
        note: String = "",
        rawKeys: [String] = [],
        source: String = "triage",
        dispatchedAt: String = LeaseDateCoding.format(Date())
    ) {
        self.id = id
        self.tier = tier
        self.title = title
        self.summary = summary
        self.detail = detail
        self.url = url
        self.deviceId = deviceId
        self.note = note
        self.rawKeys = rawKeys
        self.source = source
        self.dispatchedAt = dispatchedAt
    }
}

public struct HookRunResult: Sendable, Equatable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String

    public init(exitCode: Int32, stdout: String = "", stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public struct InboxStore: Sendable {
    public let config: InboxConfig

    public init(config: InboxConfig) {
        self.config = config
    }

    public func load() -> InboxDocument {
        let url = config.effectiveStateFileURL
        guard let data = try? Data(contentsOf: url),
              let doc = try? JSONDecoder().decode(InboxDocument.self, from: data) else {
            return InboxDocument()
        }
        return doc
    }

    public func save(_ document: InboxDocument) throws {
        let url = config.effectiveStateFileURL
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(document)
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).tmp.\(UUID().uuidString)")
        try data.write(to: tmp, options: .atomic)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }

    public func upsertItem(_ item: InboxItem) throws {
        var doc = load()
        doc.items.removeAll { $0.id == item.id }
        doc.items.insert(item, at: 0)
        doc.updatedAt = Date().timeIntervalSince1970
        try save(doc)
    }

    public func applyLocalAck(_ payload: InboxAckPayload) throws {
        var doc = load()
        switch payload.status {
        case .done, .decide, .drop:
            doc.items.removeAll { $0.id == payload.id }
        case .inProgress:
            if let idx = doc.items.firstIndex(where: { $0.id == payload.id }) {
                doc.items[idx].status = .inProgress
                if !payload.note.isEmpty {
                    doc.items[idx].note = payload.note
                }
            }
        case .open:
            break
        }
        doc.updatedAt = Date().timeIntervalSince1970
        try save(doc)
    }

    public func pendingAckCount() -> Int {
        guard let text = try? String(contentsOf: config.effectiveAcksQueueURL, encoding: .utf8) else {
            return 0
        }
        return text.split(separator: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .count
    }

    public func enqueueAck(_ payload: InboxAckPayload) throws {
        let url = config.effectiveAcksQueueURL
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        var line = try encoder.encode(payload)
        line.append(0x0A)
        if FileManager.default.fileExists(atPath: url.path) {
            let fh = try FileHandle(forWritingTo: url)
            defer { try? fh.close() }
            try fh.seekToEnd()
            try fh.write(contentsOf: line)
        } else {
            try line.write(to: url, options: .atomic)
        }
    }

    public func pull() -> HookRunResult? {
        guard let cmd = config.pullCommand, !cmd.isEmpty else { return nil }
        return Self.runHook(argv: cmd, stdinData: nil)
    }

    public func renderLocal() -> HookRunResult? {
        guard let cmd = config.renderCommand, !cmd.isEmpty else { return nil }
        return Self.runHook(argv: cmd, stdinData: nil)
    }

    public func ack(_ payload: InboxAckPayload) -> HookRunResult {
        try? applyLocalAck(payload)
        guard let cmd = config.ackCommand, !cmd.isEmpty else {
            return HookRunResult(exitCode: 0, stdout: "LOCAL_ONLY")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let data = (try? encoder.encode(payload)) ?? Data()
        let result = Self.runHook(argv: cmd, stdinData: data)
        if result.exitCode != 0 && !result.stdout.contains("QUEUED_OFFLINE") {
            try? enqueueAck(payload)
        }
        return result
    }

    public func dispatchToAgent(_ payload: InboxAgentPayload) -> HookRunResult? {
        guard let cmd = config.agentCommand, !cmd.isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let data = (try? encoder.encode(payload)) ?? Data()
        return Self.runHook(argv: cmd, stdinData: data)
    }

    public func flushQueue() -> HookRunResult? {
        if let cmd = config.flushCommand, !cmd.isEmpty {
            return Self.runHook(argv: cmd, stdinData: nil)
        }
        // Built-in replay if ack_command exists without a custom flush_command
        guard let ackCmd = config.ackCommand, !ackCmd.isEmpty else { return nil }
        let url = config.effectiveAcksQueueURL
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return HookRunResult(exitCode: 0) }
        let lines = text.split(separator: "\n").map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !lines.isEmpty else { return HookRunResult(exitCode: 0) }

        var remaining: [String] = []
        for line in lines {
            let res = Self.runHook(argv: ackCmd, stdinData: Data(line.utf8))
            if res.exitCode != 0 {
                remaining.append(line)
            }
        }
        if remaining.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return HookRunResult(exitCode: 0, stdout: "FLUSHED")
        } else {
            let body = remaining.joined(separator: "\n") + "\n"
            try? body.write(to: url, atomically: true, encoding: .utf8)
            return HookRunResult(exitCode: 1, stdout: "PARTIAL:\(remaining.count)")
        }
    }

    public static func runHook(argv: [String], stdinData: Data?) -> HookRunResult {
        guard !argv.isEmpty else { return HookRunResult(exitCode: 127) }
        let executable = LazoPaths.expandTilde(argv[0])
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = Array(argv.dropFirst()).map { LazoPaths.expandTilde($0) }
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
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
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return HookRunResult(
                exitCode: proc.terminationStatus,
                stdout: String(data: outData, encoding: .utf8) ?? "",
                stderr: String(data: errData, encoding: .utf8) ?? ""
            )
        } catch {
            return HookRunResult(exitCode: 127, stderr: error.localizedDescription)
        }
    }
}
