import Foundation

public struct AgentTargetResult: Sendable, Equatable {
    public var agent: String
    public var detected: Bool
    public var skillPath: String?
    public var mcpDetail: String?
    public var changed: Bool

    public init(
        agent: String,
        detected: Bool,
        skillPath: String? = nil,
        mcpDetail: String? = nil,
        changed: Bool = false
    ) {
        self.agent = agent
        self.detected = detected
        self.skillPath = skillPath
        self.mcpDetail = mcpDetail
        self.changed = changed
    }
}

public enum AgentConnector {
    public struct Options: Sendable {
        public var dryRun: Bool
        public var skillOnly: Bool
        public var lazoExecutable: String
        public var homeDir: URL

        public init(
            dryRun: Bool = false,
            skillOnly: Bool = false,
            lazoExecutable: String = AgentConnector.defaultExecutablePath(),
            homeDir: URL = FileManager.default.homeDirectoryForCurrentUser
        ) {
            self.dryRun = dryRun
            self.skillOnly = skillOnly
            self.lazoExecutable = lazoExecutable
            self.homeDir = homeDir
        }
    }

    public static func defaultExecutablePath() -> String {
        let localBin = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin/lazo").path
        if FileManager.default.isExecutableFile(atPath: localBin) {
            return localBin
        }
        return CommandLine.arguments.first ?? "lazo"
    }

    public static func connectAll(options: Options = Options()) -> [AgentTargetResult] {
        [
            connectClaudeCode(options: options),
            connectCodex(options: options),
            connectAntigravity(options: options),
            connectCursor(options: options),
        ]
    }

    private static func connectClaudeCode(options: Options) -> AgentTargetResult {
        let fm = FileManager.default
        let claudeDir = options.homeDir.appendingPathComponent(".claude", isDirectory: true)
        let detected = fm.fileExists(atPath: claudeDir.path) || hasExecutable("claude")
        guard detected else { return AgentTargetResult(agent: "Claude Code", detected: false) }

        let skillURL = claudeDir.appendingPathComponent("skills/lazo/SKILL.md")
        var changed = false
        var mcpDetail: String?

        if !options.dryRun {
            changed = writeSkillIfChanged(to: skillURL) || changed
        }

        if !options.skillOnly {
            if options.dryRun {
                mcpDetail = "would register via `claude mcp add --scope user lazo -- \(options.lazoExecutable) mcp`"
            } else if let claudeBin = findExecutable("claude") {
                _ = runQuiet(claudeBin, args: ["mcp", "remove", "--scope", "user", "lazo"])
                let rc = runQuiet(claudeBin, args: ["mcp", "add", "--scope", "user", "lazo", "--", options.lazoExecutable, "mcp"])
                if rc == 0 {
                    mcpDetail = "registered MCP via `claude mcp add`"
                    changed = true
                } else {
                    mcpDetail = "skill installed; run `claude mcp add --scope user lazo -- \(options.lazoExecutable) mcp` manually"
                }
            } else {
                mcpDetail = "claude CLI not on PATH (skill installed)"
            }
        }

        return AgentTargetResult(
            agent: "Claude Code",
            detected: true,
            skillPath: skillURL.path,
            mcpDetail: mcpDetail,
            changed: changed
        )
    }

    private static func connectCodex(options: Options) -> AgentTargetResult {
        let fm = FileManager.default
        let codexDir = options.homeDir.appendingPathComponent(".codex", isDirectory: true)
        let detected = fm.fileExists(atPath: codexDir.path) || hasExecutable("codex")
        guard detected else { return AgentTargetResult(agent: "Codex", detected: false) }

        let skillURL = options.homeDir.appendingPathComponent(".agents/skills/lazo/SKILL.md")
        let tomlURL = codexDir.appendingPathComponent("config.toml")
        var changed = false
        var mcpDetail: String?

        if !options.dryRun {
            changed = writeSkillIfChanged(to: skillURL) || changed
        }

        if !options.skillOnly {
            let existing = (try? String(contentsOf: tomlURL, encoding: .utf8)) ?? ""
            let (merged, didChange) = mergeCodexTOML(existing: existing, executable: options.lazoExecutable)
            if options.dryRun {
                mcpDetail = didChange ? "would add [mcp_servers.lazo] to \(tomlURL.path)" : "already in \(tomlURL.path)"
            } else if didChange {
                do {
                    try atomicWriteString(merged, to: tomlURL, permissions: 0o600)
                    mcpDetail = "added [mcp_servers.lazo] in \(tomlURL.path)"
                    changed = true
                } catch {
                    mcpDetail = "failed updating \(tomlURL.path): \(error.localizedDescription)"
                }
            } else {
                mcpDetail = "already in \(tomlURL.path)"
            }
        }

        return AgentTargetResult(
            agent: "Codex",
            detected: true,
            skillPath: skillURL.path,
            mcpDetail: mcpDetail,
            changed: changed
        )
    }

    private static func connectAntigravity(options: Options) -> AgentTargetResult {
        let fm = FileManager.default
        let geminiDir = options.homeDir.appendingPathComponent(".gemini", isDirectory: true)
        let detected = fm.fileExists(atPath: geminiDir.appendingPathComponent("antigravity-cli").path) ||
            fm.fileExists(atPath: geminiDir.appendingPathComponent("config").path) ||
            hasExecutable("agy")
        guard detected else { return AgentTargetResult(agent: "Antigravity", detected: false) }

        let skillURL = geminiDir.appendingPathComponent("config/skills/lazo/SKILL.md")
        let mcpURL = geminiDir.appendingPathComponent("config/mcp_config.json")
        var changed = false
        var mcpDetail: String?

        if !options.dryRun {
            changed = writeSkillIfChanged(to: skillURL) || changed
        }

        if !options.skillOnly {
            let existing = try? Data(contentsOf: mcpURL)
            if let (merged, didChange) = try? mergeMCPJSON(existing: existing, executable: options.lazoExecutable) {
                if options.dryRun {
                    mcpDetail = didChange ? "would add mcpServers.lazo to \(mcpURL.path)" : "already in \(mcpURL.path)"
                } else if didChange {
                    do {
                        try atomicWriteData(merged, to: mcpURL)
                        mcpDetail = "registered in \(mcpURL.path)"
                        changed = true
                    } catch {
                        mcpDetail = "failed updating \(mcpURL.path): \(error.localizedDescription)"
                    }
                } else {
                    mcpDetail = "already in \(mcpURL.path)"
                }
            }
        }

        return AgentTargetResult(
            agent: "Antigravity",
            detected: true,
            skillPath: skillURL.path,
            mcpDetail: mcpDetail,
            changed: changed
        )
    }

    private static func connectCursor(options: Options) -> AgentTargetResult {
        let fm = FileManager.default
        let cursorDir = options.homeDir.appendingPathComponent(".cursor", isDirectory: true)
        let detected = fm.fileExists(atPath: cursorDir.path) || fm.fileExists(atPath: "/Applications/Cursor.app")
        guard detected else { return AgentTargetResult(agent: "Cursor", detected: false) }

        let skillURL = cursorDir.appendingPathComponent("skills/lazo/SKILL.md")
        let mcpURL = cursorDir.appendingPathComponent("mcp.json")
        var changed = false
        var mcpDetail: String?

        if !options.dryRun {
            changed = writeSkillIfChanged(to: skillURL) || changed
        }

        if !options.skillOnly {
            let existing = try? Data(contentsOf: mcpURL)
            if let (merged, didChange) = try? mergeMCPJSON(existing: existing, executable: options.lazoExecutable) {
                if options.dryRun {
                    mcpDetail = didChange ? "would add mcpServers.lazo to \(mcpURL.path)" : "already in \(mcpURL.path)"
                } else if didChange {
                    do {
                        try atomicWriteData(merged, to: mcpURL)
                        mcpDetail = "registered in \(mcpURL.path)"
                        changed = true
                    } catch {
                        mcpDetail = "failed updating \(mcpURL.path): \(error.localizedDescription)"
                    }
                } else {
                    mcpDetail = "already in \(mcpURL.path)"
                }
            }
        }

        return AgentTargetResult(
            agent: "Cursor",
            detected: true,
            skillPath: skillURL.path,
            mcpDetail: mcpDetail,
            changed: changed
        )
    }

    // MARK: - Pure testable config mergers

    public static func mergeMCPJSON(existing: Data?, executable: String) throws -> (Data, Bool) {
        var root: [String: Any]
        if let existing, !existing.isEmpty,
           let parsed = try JSONSerialization.jsonObject(with: existing) as? [String: Any] {
            root = parsed
        } else {
            root = [:]
        }

        var servers = root["mcpServers"] as? [String: Any] ?? [:]
        let desired: [String: Any] = [
            "command": executable,
            "args": ["mcp"],
        ]

        if let cur = servers["lazo"] as? [String: Any],
           (cur["command"] as? String) == executable,
           (cur["args"] as? [String]) == ["mcp"] {
            return (existing ?? Data(), false)
        }

        servers["lazo"] = desired
        root["mcpServers"] = servers
        var data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        data.append(0x0A)
        return (data, true)
    }

    public static func mergeCodexTOML(existing: String, executable: String) -> (String, Bool) {
        let lines = existing.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let hasSection = lines.contains { line in
            let stripped = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first
                .map(String.init)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return stripped == "[mcp_servers.lazo]"
        }
        if hasSection {
            return (existing, false)
        }
        let escapedExe = executable.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let block = """
        [mcp_servers.lazo]
        command = "\(escapedExe)"
        args = ["mcp"]
        """
        let prefix = existing.isEmpty ? "" : (existing.hasSuffix("\n\n") ? existing : (existing.hasSuffix("\n") ? existing + "\n" : existing + "\n\n"))
        return (prefix + block + "\n", true)
    }

    private static func writeSkillIfChanged(to url: URL) -> Bool {
        let content = FleetGuide.embeddedSkillMarkdown + "\n"
        if let cur = try? String(contentsOf: url, encoding: .utf8), cur == content {
            return false
        }
        do {
            try atomicWriteString(content, to: url)
            return true
        } catch {
            return false
        }
    }

    private static func atomicWriteString(_ s: String, to url: URL, permissions: Int? = nil) throws {
        try atomicWriteData(Data(s.utf8), to: url, permissions: permissions)
    }

    private static func atomicWriteData(_ data: Data, to url: URL, permissions: Int? = nil) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).tmp.\(UUID().uuidString)")
        try data.write(to: tmp, options: .atomic)
        if let permissions {
            try? FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: tmp.path)
        }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }

    private static func hasExecutable(_ name: String) -> Bool {
        findExecutable(name) != nil
    }

    private static func findExecutable(_ name: String) -> String? {
        let envPath = ProcessInfo.processInfo.environment["PATH"] ?? "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        let homeLocal = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path
        let dirs = envPath.split(separator: ":").map(String.init) + [homeLocal, "/opt/homebrew/bin", "/usr/local/bin"]
        for dir in dirs {
            let candidate = (dir as NSString).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    private static func runQuiet(_ executable: String, args: [String]) -> Int32 {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = args
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus
        } catch {
            return 127
        }
    }
}
