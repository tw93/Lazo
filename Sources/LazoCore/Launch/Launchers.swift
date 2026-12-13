import Foundation

public enum LaunchError: Error, LocalizedError {
    case noHostConfigured(String)
    case invalidURL(String)
    case missingWindowsApp
    case processFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noHostConfigured(let id):
            return "No host address configured for device '\(id)'."
        case .invalidURL(let raw):
            return "Could not construct valid URL: \(raw)"
        case .missingWindowsApp:
            return "Windows App is not installed. Run `brew install --cask windows-app`."
        case .processFailed(let msg):
            return msg
        }
    }
}

public enum ScreenSharingLauncher {
    public static func screenSharingURL(
        host: String,
        port: UInt16 = 5900,
        username: String? = nil,
        highPerformance: Bool = true
    ) -> URL? {
        let query = highPerformance
            ? "quality=high&numVirtualDisplays=1&scalingMode=dynamicResolution"
            : "quality=full&numVirtualDisplays=0&scalingMode=scaled"
        let userPrefix: String
        if let username, !username.isEmpty {
            let encoded = username.addingPercentEncoding(withAllowedCharacters: .urlUserAllowed) ?? username
            userPrefix = "\(encoded)@"
        } else {
            userPrefix = ""
        }
        return URL(string: "vnc://\(userPrefix)\(host):\(port)?\(query)")
    }

    public static func open(
        host: String,
        port: UInt16 = 5900,
        username: String? = nil,
        highPerformance: Bool = true
    ) throws {
        guard let url = screenSharingURL(host: host, port: port, username: username, highPerformance: highPerformance) else {
            throw LaunchError.invalidURL("vnc://\(host):\(port)")
        }
        let appPath = "/System/Applications/Utilities/Screen Sharing.app"
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        if FileManager.default.fileExists(atPath: appPath) {
            proc.arguments = ["-a", appPath, url.absoluteString]
        } else {
            proc.arguments = [url.absoluteString]
        }
        try proc.run()
    }
}

public enum RDPLauncher {
    public static let windowsAppCandidates = [
        "/Applications/Windows App.app",
        "/Applications/Microsoft Remote Desktop.app",
    ]

    public static func installedAppPath() -> String? {
        windowsAppCandidates.first { FileManager.default.fileExists(atPath: $0) }
    }

    public static func generateRDPContent(
        host: String,
        port: UInt16 = 3389,
        username: String? = nil,
        scalePercent: Int = 200
    ) -> String {
        var lines = [
            "full address:s:\(host):\(port)",
        ]
        if let username, !username.isEmpty {
            lines.append("username:s:\(username)")
        }
        lines.append(contentsOf: [
            "prompt for credentials on client:i:1",
            "screen mode id:i:2",
            "use multimon:i:0",
            "smart sizing:i:1",
            "dynamic resolution:i:1",
            "desktopscalefactor:i:\(scalePercent)",
            "redirectclipboard:i:1",
        ])
        return lines.joined(separator: "\n") + "\n"
    }

    public static func writeRDPFile(
        host: String,
        port: UInt16 = 3389,
        username: String? = nil,
        scalePercent: Int = 200
    ) throws -> URL {
        let cacheDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/Lazo", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let safeHost = host.replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "/", with: "-")
        let file = cacheDir.appendingPathComponent("Lazo-\(safeHost).rdp")
        let content = generateRDPContent(host: host, port: port, username: username, scalePercent: scalePercent)
        try content.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    public static func open(
        host: String,
        port: UInt16 = 3389,
        username: String? = nil,
        scalePercent: Int = 200
    ) throws {
        guard let appPath = installedAppPath() else {
            throw LaunchError.missingWindowsApp
        }
        let file = try writeRDPFile(host: host, port: port, username: username, scalePercent: scalePercent)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = ["-a", appPath, file.path]
        try proc.run()
    }
}

public enum SSHCommandBuilder {
    public static func buildArgv(
        for device: DeviceConfig,
        reachableHost: String? = nil,
        remoteCommand: [String]? = nil
    ) throws -> [String] {
        if let override = device.ssh?.commandOverride, !override.isEmpty {
            var argv = override.map { LazoPaths.expandTilde($0) }
            if let remoteCommand, !remoteCommand.isEmpty {
                argv.append(contentsOf: remoteCommand)
            }
            return argv
        }

        var argv = ["/usr/bin/ssh"]
        if let cfg = device.ssh?.configFile, !cfg.isEmpty {
            argv.append(contentsOf: ["-F", LazoPaths.expandTilde(cfg)])
        }
        if let port = device.ssh?.port, port != 22 {
            argv.append(contentsOf: ["-p", "\(port)"])
        }

        let target: String
        if let explicitTarget = device.ssh?.target, !explicitTarget.isEmpty {
            target = explicitTarget
        } else if let host = reachableHost ?? device.hosts.first?.address {
            if let user = device.ssh?.user ?? device.remote.username, !user.isEmpty {
                target = "\(user)@\(host)"
            } else {
                target = host
            }
        } else {
            throw LaunchError.noHostConfigured(device.id)
        }

        argv.append(target)
        if let remoteCommand, !remoteCommand.isEmpty {
            argv.append(contentsOf: remoteCommand)
        }
        return argv
    }

    public static func shellQuote(_ arg: String) -> String {
        if arg.isEmpty { return "''" }
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_./:@=%+"))
        if arg.unicodeScalars.allSatisfy({ safe.contains($0) }) {
            return arg
        }
        return "'" + arg.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func shellCommandString(from argv: [String]) -> String {
        argv.map(shellQuote).joined(separator: " ")
    }
}

public enum TerminalKind: String, Sendable, CaseIterable {
    case kaku
    case ghostty
    case wezterm
    case iterm
    case terminal
}

public enum TerminalLauncher {
    public static func detectTerminal(preference: String = "auto") -> TerminalKind {
        let low = preference.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let explicit = TerminalKind(rawValue: low) {
            return explicit
        }
        let fm = FileManager.default
        if fm.isExecutableFile(atPath: "/Applications/Kaku.app/Contents/MacOS/kaku") {
            return .kaku
        }
        if fm.fileExists(atPath: "/Applications/Ghostty.app") {
            return .ghostty
        }
        if fm.isExecutableFile(atPath: "/Applications/WezTerm.app/Contents/MacOS/wezterm") {
            return .wezterm
        }
        if fm.fileExists(atPath: "/Applications/iTerm.app") {
            return .iterm
        }
        return .terminal
    }

    public static func launch(command: String, preference: String = "auto") throws {
        let kind = detectTerminal(preference: preference)
        switch kind {
        case .kaku:
            let path = "/Applications/Kaku.app/Contents/MacOS/kaku"
            if FileManager.default.isExecutableFile(atPath: path) {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: path)
                proc.arguments = ["start", "--new-tab", "--", "/bin/zsh", "-lc", command]
                try proc.run()
                return
            }
            try launchAppleTerminal(command: command)

        case .wezterm:
            let path = "/Applications/WezTerm.app/Contents/MacOS/wezterm"
            if FileManager.default.isExecutableFile(atPath: path) {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: path)
                proc.arguments = ["start", "--", "/bin/zsh", "-lc", command]
                try proc.run()
                return
            }
            try launchAppleTerminal(command: command)

        case .ghostty:
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            proc.arguments = ["-na", "Ghostty", "--args", "-e", "/bin/zsh", "-lc", command]
            try proc.run()

        case .iterm:
            let escaped = command.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            let script = """
            tell application "iTerm"
                activate
                if (count of windows) = 0 then
                    create window with default profile command "\(escaped)"
                else
                    tell current window
                        create tab with default profile command "\(escaped)"
                    end tell
                end if
            end tell
            """
            try runAppleScript(script)

        case .terminal:
            try launchAppleTerminal(command: command)
        }
    }

    private static func launchAppleTerminal(command: String) throws {
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = """
        tell application "Terminal"
            do script "\(escaped)"
            activate
        end tell
        """
        try runAppleScript(script)
    }

    private static func runAppleScript(_ script: String) throws {
        let osa = Process()
        osa.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        osa.arguments = ["-e", script]
        try osa.run()
    }
}
