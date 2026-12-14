import Foundation

public struct PhoneUIElement: Codable, Sendable, Equatable {
    public var kind: String
    public var label: String
    public var x: Int
    public var y: Int
    public var w: Int
    public var h: Int

    public init(kind: String, label: String, x: Int, y: Int, w: Int, h: Int) {
        self.kind = kind
        self.label = label
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }

    public var center: (x: Int, y: Int) {
        (x + w / 2, y + h / 2)
    }
}

public struct PhoneScreenState: Codable, Sendable, Equatable {
    public var appName: String
    public var bundleID: String
    public var width: Int
    public var height: Int
    public var keyboard: Bool
    public var locked: Bool
    public var elements: [PhoneUIElement]

    public init(
        appName: String = "",
        bundleID: String = "",
        width: Int = 0,
        height: Int = 0,
        keyboard: Bool = false,
        locked: Bool = false,
        elements: [PhoneUIElement] = []
    ) {
        self.appName = appName
        self.bundleID = bundleID
        self.width = width
        self.height = height
        self.keyboard = keyboard
        self.locked = locked
        self.elements = elements
    }
}

public enum PhoneControlError: Error, LocalizedError, Sendable {
    case noPhoneHostConfigured
    case remoteCommandFailed(String)
    case elementNotFound(String)
    case timedOut(String)
    case blockedByPolicy(String)

    public var errorDescription: String? {
        switch self {
        case .noPhoneHostConfigured:
            return "No phone host found in config.json (pass --on <device_id> or tag a device with an ios/phone capability)"
        case .remoteCommandFailed(let msg):
            return msg
        case .elementNotFound(let msg):
            return msg
        case .timedOut(let msg):
            return msg
        case .blockedByPolicy(let msg):
            return "BLOCKED by phone safety guard: \(msg)"
        }
    }
}

/// Headless USB iPhone controller built on top of a remote host's `iosctl` (WDA) over SSH.
/// Never touches the host Mac's screen or mouse; works identically on LAN and off-LAN tunnels.
public enum PhoneController {
    private static let safeDismissLabels: [String] = [
        "关闭", "稍后提醒", "以后", "暂不", "以后再说", "跳过", "取消", "好",
        "Close", "Dismiss", "Remind Me Later", "Not Now", "Later", "Cancel", "OK",
    ]

    private static let systemAlertHints: [String] = [
        "已下载描述文件", "描述文件", "软件更新", "Apple账户", "Apple ID", "iCloud",
        "无线局域网", "信任此电脑", "Profile Downloaded", "Software Update", "Sign in to", "Apple Account",
    ]

    private static let lockScreenHints: [String] = [
        "按下主屏幕按钮来打开", "向上轻扫以打开", "Press home to open", "Swipe up to open",
    ]

    private static let forbiddenLabels: Set<String> = [
        "安装", "立即安装", "下载并安装", "更新", "现在更新", "抹掉", "删除",
        "Install", "Install Now", "Download and Install", "Update", "Update Now", "Erase", "Delete",
    ]

    // MARK: - Device resolution

    public static func resolvePhoneHost(in config: LazoConfig, explicitDeviceID: String? = nil) throws -> DeviceConfig {
        if let explicitDeviceID, !explicitDeviceID.isEmpty {
            guard let dev = config.device(id: explicitDeviceID) else {
                throw PhoneControlError.remoteCommandFailed("Unknown device id: \(explicitDeviceID)")
            }
            return dev
        }
        if let configured = config.devices.first(where: { $0.phone != nil }) {
            return configured
        }
        if let capMatch = config.devices.first(where: { dev in
            let caps = (dev.capabilities ?? []).map { $0.lowercased() }
            return caps.contains { $0.contains("ios") || $0.contains("phone") || $0.contains("iphone") }
        }) {
            return capMatch
        }
        throw PhoneControlError.noPhoneHostConfigured
    }

    // MARK: - Pure testable observe parser & safe-dismiss matcher

    public static func parseObserve(_ output: String) -> PhoneScreenState {
        var appName = ""
        var bundleID = ""
        var width = 0
        var height = 0
        var keyboard = false
        var locked = false
        var elements: [PhoneUIElement] = []

        let headerRegex = try? NSRegularExpression(pattern: #"^(.+?)\s+\(([^)]+)\),\s+(\d+)x(\d+),"#)
        let elemRegex = try? NSRegularExpression(pattern: #"^\s+(\S+)\s+"([^"]*)"\s+\{(-?\d+)\s+(-?\d+)\s+(\d+)\s+(\d+)\}"#)

        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let nsTrim = trimmed as NSString
            if let hr = headerRegex,
               let m = hr.firstMatch(in: trimmed, range: NSRange(location: 0, length: nsTrim.length)),
               m.numberOfRanges == 5 {
                appName = nsTrim.substring(with: m.range(at: 1))
                bundleID = nsTrim.substring(with: m.range(at: 2))
                width = Int(nsTrim.substring(with: m.range(at: 3))) ?? 0
                height = Int(nsTrim.substring(with: m.range(at: 4))) ?? 0
                keyboard = trimmed.contains("keyboard true")
                locked = trimmed.contains("locked true")
                continue
            }
            let nsLine = line as NSString
            if let er = elemRegex,
               let m = er.firstMatch(in: line, range: NSRange(location: 0, length: nsLine.length)),
               m.numberOfRanges == 7 {
                elements.append(
                    PhoneUIElement(
                        kind: nsLine.substring(with: m.range(at: 1)),
                        label: nsLine.substring(with: m.range(at: 2)),
                        x: Int(nsLine.substring(with: m.range(at: 3))) ?? 0,
                        y: Int(nsLine.substring(with: m.range(at: 4))) ?? 0,
                        w: Int(nsLine.substring(with: m.range(at: 5))) ?? 0,
                        h: Int(nsLine.substring(with: m.range(at: 6))) ?? 0
                    )
                )
            }
        }
        return PhoneScreenState(
            appName: appName,
            bundleID: bundleID,
            width: width,
            height: height,
            keyboard: keyboard,
            locked: locked,
            elements: elements
        )
    }

    public static func isLockScreen(_ state: PhoneScreenState) -> Bool {
        if state.locked { return true }
        guard state.bundleID == "com.apple.springboard" else { return false }
        return state.elements.contains { el in
            lockScreenHints.contains { el.label.contains($0) }
        }
    }

    /// True when the phone appears asleep or locked (dark screen / locked flag / lock-screen text / <=1 element).
    public static func needsWake(_ state: PhoneScreenState) -> Bool {
        if state.locked || isLockScreen(state) { return true }
        if state.elements.count <= 1 { return true }
        return false
    }

    public static func findSafeDismissButton(in state: PhoneScreenState) -> PhoneUIElement? {
        let buttons = state.elements.filter { $0.kind == "button" && !forbiddenLabels.contains($0.label) }
        guard !buttons.isEmpty else { return nil }

        let joined = state.elements.map(\.label).joined(separator: "\n")
        let hasAlertHint = systemAlertHints.contains { joined.contains($0) }
        let isSpringBoardModal = state.bundleID == "com.apple.springboard" && (hasAlertHint || state.elements.count <= 8)
        guard isSpringBoardModal || hasAlertHint else { return nil }

        var byLabel: [String: PhoneUIElement] = [:]
        for b in buttons where byLabel[b.label] == nil {
            byLabel[b.label] = b
        }
        for candidate in safeDismissLabels {
            if let hit = byLabel[candidate] { return hit }
        }
        return nil
    }

    public static func findMatchingElements(
        in state: PhoneScreenState,
        query: String,
        exact: Bool = false,
        area: PhoneRect? = nil
    ) -> [PhoneUIElement] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        let kindRank: [String: Int] = ["button": 0, "tab": 1, "switch": 2, "input": 3, "other": 4, "text": 5]

        var hits: [(exactRank: Int, kindRank: Int, el: PhoneUIElement)] = []
        for el in state.elements {
            if let area {
                let c = el.center
                if !area.contains(x: c.x, y: c.y) { continue }
            }
            let lbl = el.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if lbl.isEmpty { continue }
            let isExact = (lbl == q)
            let isSub = lbl.contains(q)
            if (exact && !isExact) || (!exact && !isSub) { continue }
            hits.append((isExact ? 0 : 1, kindRank[el.kind] ?? 6, el))
        }
        hits.sort { a, b in
            if a.exactRank != b.exactRank { return a.exactRank < b.exactRank }
            if a.kindRank != b.kindRank { return a.kindRank < b.kindRank }
            if a.el.y != b.el.y { return a.el.y < b.el.y }
            return a.el.x < b.el.x
        }
        return hits.map(\.el)
    }

    // MARK: - Last-screen persistence (for compact `--diff`, zero daemon)

    public static func lastScreenURL(for deviceID: String, stateDir: URL = LazoPaths.defaultStateDir) -> URL {
        let safe = String(deviceID.unicodeScalars.map { CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_")).contains($0) ? Character($0) : "-" })
        return stateDir.appendingPathComponent("phone-last-\(safe).json")
    }

    public static func loadLastScreen(for deviceID: String, stateDir: URL = LazoPaths.defaultStateDir) -> PhoneScreenState? {
        let url = lastScreenURL(for: deviceID, stateDir: stateDir)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(PhoneScreenState.self, from: data)
    }

    public static func saveLastScreen(_ state: PhoneScreenState, for deviceID: String, stateDir: URL = LazoPaths.defaultStateDir) {
        try? FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        let url = lastScreenURL(for: deviceID, stateDir: stateDir)
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: url, options: .atomic)
        }
    }

    // MARK: - Remote iosctl execution over SSH

    public static func runRemoteIOSCtl(
        device: DeviceConfig,
        args: [String],
        reachableHost: String? = nil
    ) throws -> String {
        let toolExpr: String
        if let rawTool = device.phone?.toolPath, !rawTool.isEmpty {
            if rawTool.hasPrefix("~/") {
                let tail = String(rawTool.dropFirst(2))
                toolExpr = "\"$HOME/\"\(SSHCommandBuilder.shellQuote(tail))"
            } else {
                toolExpr = SSHCommandBuilder.shellQuote(rawTool)
            }
        } else {
            toolExpr = "\"$(command -v iosctl 2>/dev/null || echo \"$HOME/testmac/bin/iosctl\")\""
        }

        var fullArgs: [String] = []
        if let udid = device.phone?.udid, !udid.isEmpty {
            fullArgs += ["-udid", udid]
        }
        fullArgs += args
        let quotedArgs = fullArgs.map(SSHCommandBuilder.shellQuote).joined(separator: " ")
        let remoteCmd = "TOOL=\(toolExpr); [ -x \"$TOOL\" ] || { echo \"iosctl not found at $TOOL\" >&2; exit 127; }; \"$TOOL\" \(quotedArgs)"

        let argv = try SSHCommandBuilder.buildArgv(
            for: device,
            reachableHost: reachableHost,
            remoteCommand: [remoteCmd]
        )
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: argv[0])
        proc.arguments = Array(argv.dropFirst())
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()

        let out = String(data: outData, encoding: .utf8) ?? ""
        let err = String(data: errData, encoding: .utf8) ?? ""
        guard proc.terminationStatus == 0 else {
            let detail = err.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = out.trimmingCharacters(in: .whitespacesAndNewlines)
            throw PhoneControlError.remoteCommandFailed(detail.isEmpty ? (fallback.isEmpty ? "iosctl exit \(proc.terminationStatus)" : fallback) : detail)
        }
        return out
    }

    public static func ready(
        device: DeviceConfig,
        bundleID: String? = nil,
        reachableHost: String? = nil,
        maxRounds: Int = 4
    ) throws -> (state: PhoneScreenState, dismissed: [String], woke: Bool) {
        // Observe first so an already-awake foreground app is never kicked back to Home unnecessarily.
        var state = parseObserve(try runRemoteIOSCtl(device: device, args: ["observe"], reachableHost: reachableHost))
        var woke = false

        if needsWake(state) {
            _ = try runRemoteIOSCtl(device: device, args: ["key", "home"], reachableHost: reachableHost)
            woke = true
            Thread.sleep(forTimeInterval: 0.7)
            state = parseObserve(try runRemoteIOSCtl(device: device, args: ["observe"], reachableHost: reachableHost))
        }

        var dismissed: [String] = []
        for _ in 0..<maxRounds {
            if isLockScreen(state) {
                _ = try runRemoteIOSCtl(device: device, args: ["key", "home"], reachableHost: reachableHost)
                woke = true
                Thread.sleep(forTimeInterval: 0.7)
                state = parseObserve(try runRemoteIOSCtl(device: device, args: ["observe"], reachableHost: reachableHost))
                continue
            }
            guard let btn = findSafeDismissButton(in: state) else { break }
            let c = btn.center
            _ = try runRemoteIOSCtl(device: device, args: ["tap", "\(c.x)", "\(c.y)"], reachableHost: reachableHost)
            dismissed.append(btn.label)
            Thread.sleep(forTimeInterval: 0.8)
            state = parseObserve(try runRemoteIOSCtl(device: device, args: ["observe"], reachableHost: reachableHost))
        }

        if let bundleID, !bundleID.isEmpty, state.bundleID != bundleID {
            _ = try runRemoteIOSCtl(device: device, args: ["launch", bundleID], reachableHost: reachableHost)
            Thread.sleep(forTimeInterval: 1.0)
            state = parseObserve(try runRemoteIOSCtl(device: device, args: ["observe"], reachableHost: reachableHost))
            if let btn = findSafeDismissButton(in: state) {
                let c = btn.center
                _ = try runRemoteIOSCtl(device: device, args: ["tap", "\(c.x)", "\(c.y)"], reachableHost: reachableHost)
                dismissed.append(btn.label)
                Thread.sleep(forTimeInterval: 0.8)
                state = parseObserve(try runRemoteIOSCtl(device: device, args: ["observe"], reachableHost: reachableHost))
            }
        }
        saveLastScreen(state, for: device.id)
        return (state, dismissed, woke)
    }

    public static func observe(
        device: DeviceConfig,
        extraArgs: [String] = [],
        diff: Bool = false,
        reachableHost: String? = nil,
        stateDir: URL = LazoPaths.defaultStateDir
    ) throws -> String {
        let raw = try runRemoteIOSCtl(device: device, args: ["observe"] + extraArgs, reachableHost: reachableHost)
        let state = parseObserve(raw)
        let privacyGuard = device.phone?.privacyGuard ?? false
        let blockedApps = device.phone?.blockedApps ?? []

        if privacyGuard && PhoneSafetyGuard.isBlockedApp(bundleID: state.bundleID, appName: state.appName, extraBlocked: blockedApps) {
            return "Blocked app (hidden by privacy_guard), \(state.width)x\(state.height), locked \(state.locked), 0 elements"
        }

        let previous = diff ? loadLastScreen(for: device.id, stateDir: stateDir) : nil
        saveLastScreen(state, for: device.id, stateDir: stateDir)

        var rendered = diff ? PhoneSafetyGuard.formatDiff(previous: previous, current: state) : raw
        if privacyGuard {
            rendered = PhoneSafetyGuard.maskOTPCodes(in: rendered)
        }
        return rendered
    }

    public static func tapText(
        device: DeviceConfig,
        query: String,
        index: Int = 0,
        exact: Bool = false,
        area: PhoneRect? = nil,
        allowRisky: Bool = false,
        reachableHost: String? = nil
    ) throws -> PhoneUIElement {
        let state = parseObserve(try runRemoteIOSCtl(device: device, args: ["observe", "-ocr"], reachableHost: reachableHost))
        let privacyGuard = device.phone?.privacyGuard ?? false
        let blockedApps = device.phone?.blockedApps ?? []

        if privacyGuard && PhoneSafetyGuard.isBlockedApp(bundleID: state.bundleID, appName: state.appName, extraBlocked: blockedApps) {
            throw PhoneControlError.blockedByPolicy("app \(state.bundleID) is blocked by privacy_guard")
        }

        let matches = findMatchingElements(in: state, query: query, exact: exact, area: area)
        guard index >= 0, index < matches.count else {
            let visible = state.elements.map(\.label).filter { !$0.isEmpty }.prefix(15).joined(separator: ", ")
            throw PhoneControlError.elementNotFound(
                "No match for \"\(query)\" (index=\(index), found=\(matches.count)) on \(state.appName) (\(state.bundleID)); visible: [\(visible)]"
            )
        }
        let target = matches[index]
        if !allowRisky {
            switch PhoneSafetyGuard.evaluateTap(element: target, in: state, privacyGuard: privacyGuard, extraBlocked: blockedApps) {
            case .safe:
                break
            case .blockedApp(let app):
                throw PhoneControlError.blockedByPolicy("app \(app) is blocked")
            case .lockOrCredentialScreen(let reason):
                throw PhoneControlError.blockedByPolicy(reason)
            case .riskyAction(let category, let matched):
                throw PhoneControlError.blockedByPolicy("refusing \(category) tap on \"\(matched)\" (pass --allow-risky to confirm)")
            }
        }
        let c = target.center
        _ = try runRemoteIOSCtl(device: device, args: ["tap", "\(c.x)", "\(c.y)"], reachableHost: reachableHost)
        saveLastScreen(state, for: device.id)
        return target
    }

    public static func safeType(
        device: DeviceConfig,
        typeArgs: [String],
        allowRisky: Bool = false,
        reachableHost: String? = nil
    ) throws -> String {
        if !allowRisky {
            let state = parseObserve(try runRemoteIOSCtl(device: device, args: ["observe"], reachableHost: reachableHost))
            let privacyGuard = device.phone?.privacyGuard ?? false
            let blockedApps = device.phone?.blockedApps ?? []
            switch PhoneSafetyGuard.evaluateType(in: state, privacyGuard: privacyGuard, extraBlocked: blockedApps) {
            case .safe:
                break
            case .blockedApp(let app):
                throw PhoneControlError.blockedByPolicy("refusing to type in blocked app \(app)")
            case .lockOrCredentialScreen(let reason):
                throw PhoneControlError.blockedByPolicy("\(reason) (pass --allow-risky to override)")
            case .riskyAction(_, let matched):
                throw PhoneControlError.blockedByPolicy("refusing risky input on \(matched)")
            }
        }
        return try runRemoteIOSCtl(device: device, args: ["type"] + typeArgs, reachableHost: reachableHost)
    }

    public static func waitText(
        device: DeviceConfig,
        queries: [String],
        timeout: TimeInterval = 15.0,
        exact: Bool = false,
        gone: Bool = false,
        area: PhoneRect? = nil,
        reachableHost: String? = nil
    ) throws -> (element: PhoneUIElement?, elapsedSeconds: Double) {
        let cleanQueries = queries.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleanQueries.isEmpty else {
            throw PhoneControlError.elementNotFound("Empty query for wait-text")
        }
        let start = Date()
        let deadline = start.addingTimeInterval(max(0.5, timeout))
        var lastState = PhoneScreenState()

        while true {
            let state = parseObserve(try runRemoteIOSCtl(device: device, args: ["observe", "-ocr"], reachableHost: reachableHost))
            lastState = state
            var firstHit: PhoneUIElement?
            for q in cleanQueries {
                if let hit = findMatchingElements(in: state, query: q, exact: exact, area: area).first {
                    firstHit = hit
                    break
                }
            }
            if gone {
                if firstHit == nil {
                    saveLastScreen(state, for: device.id)
                    return (nil, Date().timeIntervalSince(start))
                }
            } else if let hit = firstHit {
                saveLastScreen(state, for: device.id)
                return (hit, Date().timeIntervalSince(start))
            }
            if Date() >= deadline {
                let visible = lastState.elements.map(\.label).filter { !$0.isEmpty }.prefix(15).joined(separator: ", ")
                let desc = cleanQueries.joined(separator: " | ")
                let mode = gone ? "to disappear" : "to appear"
                throw PhoneControlError.timedOut(
                    "Timed out after \(String(format: "%.1f", timeout))s waiting for \"\(desc)\" \(mode); visible: [\(visible)]"
                )
            }
            Thread.sleep(forTimeInterval: 0.8)
        }
    }

    public static func captureScreenshot(
        device: DeviceConfig,
        name: String,
        localDirectory: URL,
        validate: Bool = true,
        reachableHost: String? = nil
    ) throws -> (localURL: URL, validation: ScreenshotValidationInfo?) {
        let privacyGuard = device.phone?.privacyGuard ?? false
        let blockedApps = device.phone?.blockedApps ?? []
        if privacyGuard {
            let before = parseObserve(try runRemoteIOSCtl(device: device, args: ["observe"], reachableHost: reachableHost))
            if PhoneSafetyGuard.isBlockedApp(bundleID: before.bundleID, appName: before.appName, extraBlocked: blockedApps) {
                throw PhoneControlError.blockedByPolicy("screenshot refused on blocked app \(before.bundleID)")
            }
        }

        let safe = String(name.unicodeScalars.map { CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_")).contains($0) ? Character($0) : "-" })
        let baseName = safe.isEmpty ? "shot" : safe
        let remoteDir = device.phone?.remoteShotsDir ?? "/tmp/lazo-shots"
        let remotePath = "\(remoteDir)/phone-\(baseName).png"

        // Capture on remote host via iosctl
        let mkdirCmd = "mkdir -p \(SSHCommandBuilder.shellQuote(remoteDir))"
        let mkdirArgv = try SSHCommandBuilder.buildArgv(for: device, reachableHost: reachableHost, remoteCommand: [mkdirCmd])
        let p = Process()
        p.executableURL = URL(fileURLWithPath: mkdirArgv[0])
        p.arguments = Array(mkdirArgv.dropFirst())
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()

        _ = try runRemoteIOSCtl(device: device, args: ["screenshot", "-out", remotePath], reachableHost: reachableHost)

        if privacyGuard {
            let after = parseObserve(try runRemoteIOSCtl(device: device, args: ["observe"], reachableHost: reachableHost))
            if PhoneSafetyGuard.isBlockedApp(bundleID: after.bundleID, appName: after.appName, extraBlocked: blockedApps) {
                throw PhoneControlError.blockedByPolicy("screenshot discarded: blocked app \(after.bundleID) appeared during capture")
            }
        }

        try FileManager.default.createDirectory(at: localDirectory, withIntermediateDirectories: true)
        let localURL = localDirectory.appendingPathComponent("phone-\(baseName).png")
        let rc = try FileTransfer.execute(
            direction: .pull,
            device: device,
            sources: [remotePath],
            destination: localURL.path,
            reachableHost: reachableHost
        )
        guard rc == 0 else {
            throw PhoneControlError.remoteCommandFailed("Failed pulling screenshot from \(device.id) (rsync exit \(rc))")
        }

        let info = validate ? try ScreenshotValidator.validate(fileAt: localURL) : nil
        return (localURL, info)
    }
}
