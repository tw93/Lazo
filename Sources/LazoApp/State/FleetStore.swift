import AppKit
import Foundation
import LazoCore
import ServiceManagement
import SwiftUI

@MainActor
final class FleetStore: ObservableObject {
    static let shared = FleetStore()

    @Published var config: LazoConfig = LazoConfig()
    @Published var configExists: Bool = false
    @Published var configError: String?

    @Published var states: [String: ProbeResult] = [:]
    @Published var activeRemoteHosts: Set<String> = []
    @Published var activeLeases: [String: LeaseRecord] = [:]
    @Published var inboxItems: [InboxItem] = []
    @Published var decideItems: [InboxItem] = []
    @Published var deviceStatuses: [String: DeviceRuntimeStatus] = [:]
    @Published var inboxUpdatedAt: Date? = nil
    @Published var pendingSyncCount: Int = 0

    @Published var isProbing: Bool = false
    @Published var isPullingInbox: Bool = false
    @Published var isDiscovering: Bool = false
    @Published var wakingDeviceIDs: Set<String> = []
    @Published var discoveredHosts: [DiscoveredHost] = []
    @Published var hasCompletedInitialScan: Bool = false
    @Published var toastMessage: String?
    @Published var toastIsSuccess: Bool = true
    @Published var launchAtLogin: Bool = false
    @Published var highPerformance: Bool = true

    private var lastProbeAt: Date = .distantPast
    private var lastPullAt: Date = .distantPast
    private var probeTask: Task<Void, Never>?
    private var toastClearTask: Task<Void, Never>?
    private var watchRenderTask: Task<Void, Never>?
    private var watchedSources: [DispatchSourceFileSystemObject] = []

    var devices: [DeviceConfig] { config.devices }

    var onLocalNetwork: Bool {
        states.values.contains { $0.isOnline && !$0.viaTunnel && $0.reachableLabel != "lazycat" }
    }

    var hasTunnelAccess: Bool {
        states.values.contains { $0.isOnline }
    }

    var urgentInboxCount: Int {
        inboxItems.filter { $0.tier == .act && $0.status == .open }.count
    }

    var unreadInboxCount: Int {
        inboxItems.filter { $0.status == .open }.count
    }

    var showInboxSection: Bool {
        config.isInboxEnabled && (!inboxItems.isEmpty || !decideItems.isEmpty || pendingSyncCount > 0)
    }

    var hasAgentHook: Bool {
        guard let cmd = config.inbox?.agentCommand else { return false }
        return !cmd.isEmpty
    }

    var fallbackAppPath: String? {
        guard let p = config.fallbackApp, !p.isEmpty else { return nil }
        return LazoPaths.expandTilde(p)
    }

    var fallbackAppLabel: String {
        config.fallbackLabel ?? "Fallback"
    }

    init() {
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
        reloadConfigAndState()
        startWatchingDirectories()
    }

    func reloadConfigAndState() {
        let loaded = LazoConfigLoader.loadOrEmpty()
        config = loaded.config
        configExists = loaded.exists
        configError = loaded.error
        L10n.reload(language: config.language)
        reloadLocalState()
    }

    func reloadLocalState() {
        let leaseStore = LeaseStore(directory: config.expandedLeasesDirURL)
        activeLeases = leaseStore.activeLeases(for: config.devices)

        guard let inboxCfg = config.inbox, inboxCfg.enabled else {
            inboxItems = []
            decideItems = []
            deviceStatuses = [:]
            inboxUpdatedAt = nil
            pendingSyncCount = 0
            return
        }

        let inboxStore = InboxStore(config: inboxCfg)
        let doc = inboxStore.load()
        deviceStatuses = doc.deviceStatuses ?? [:]
        inboxUpdatedAt = doc.updatedAt > 0 ? Date(timeIntervalSince1970: doc.updatedAt) : nil
        pendingSyncCount = inboxStore.pendingAckCount()

        let sorted = doc.items.sorted { a, b in
            if (a.status == .open) != (b.status == .open) { return a.status == .open }
            if a.tier != b.tier { return a.tier == .act }
            return a.createdAt > b.createdAt
        }
        decideItems = sorted.filter { $0.source == "decide_cli" }
        inboxItems = sorted.filter { $0.source != "decide_cli" }
    }

    func freshRuntimeStatus(for deviceID: String, maxAge: TimeInterval = 300, now: Date = Date()) -> DeviceRuntimeStatus? {
        guard states[deviceID]?.isOnline == true else { return nil }
        guard let updatedAt = inboxUpdatedAt else { return nil }
        let age = now.timeIntervalSince(updatedAt)
        guard age >= 0 && age <= maxAge else { return nil }
        return deviceStatuses[deviceID]
    }

    private func startWatchingDirectories() {
        for s in watchedSources { s.cancel() }
        watchedSources.removeAll()

        var dirs = Set<String>()
        var extraWatchDirs = Set<String>()
        dirs.insert(LazoPaths.defaultConfigURL.deletingLastPathComponent().path)
        dirs.insert(config.expandedLeasesDirURL.path)
        if let inboxCfg = config.inbox, inboxCfg.enabled {
            dirs.insert(inboxCfg.effectiveStateFileURL.deletingLastPathComponent().path)
            dirs.insert(inboxCfg.effectiveAcksQueueURL.deletingLastPathComponent().path)
            for rawPath in inboxCfg.watchPaths ?? [] {
                let expanded = LazoPaths.expandTilde(rawPath)
                let url = URL(fileURLWithPath: expanded)
                let dirPath = url.hasDirectoryPath ? url.path : url.deletingLastPathComponent().path
                if !dirs.contains(dirPath) {
                    extraWatchDirs.insert(dirPath)
                }
            }
        }

        for dir in dirs {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let fd = open(dir, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .rename, .extend, .attrib],
                queue: .main
            )
            source.setEventHandler { [weak self] in
                self?.reloadConfigAndState()
            }
            source.setCancelHandler { [fd] in
                close(fd)
            }
            source.resume()
            watchedSources.append(source)
        }

        for dir in extraWatchDirs {
            guard FileManager.default.fileExists(atPath: dir) else { continue }
            let fd = open(dir, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .rename, .extend, .attrib],
                queue: .main
            )
            source.setEventHandler { [weak self] in
                self?.scheduleLocalInboxRender()
            }
            source.setCancelHandler { [fd] in
                close(fd)
            }
            source.resume()
            watchedSources.append(source)
        }
    }

    private func scheduleLocalInboxRender() {
        guard let inboxCfg = config.inbox, inboxCfg.enabled else { return }
        watchRenderTask?.cancel()
        watchRenderTask = Task {
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }
            let store = InboxStore(config: inboxCfg)
            if inboxCfg.renderCommand?.isEmpty == false {
                await Task.detached(priority: .utility) {
                    _ = store.renderLocal()
                }.value
            }
            if !Task.isCancelled {
                self.reloadLocalState()
            }
        }
    }

    func refreshIfStale(force: Bool = false) {
        reloadConfigAndState()
        refreshActiveSessions()
        pullInboxIfStale(force: force)

        if !force, Date().timeIntervalSince(lastProbeAt) < 4 {
            return
        }
        probeTask?.cancel()
        guard !devices.isEmpty else {
            isProbing = false
            return
        }
        isProbing = true
        for d in devices {
            var cur = states[d.id] ?? ProbeResult()
            cur.checking = true
            states[d.id] = cur
        }
        let snapshot = devices
        let timeoutMs = config.probeTimeoutMs
        let cfgSnapshot = config
        if cfgSnapshot.leasesRemote?.isConfigured == true {
            Task.detached(priority: .userInitiated) {
                let merged = LeaseStore(config: cfgSnapshot).activeLeases(for: snapshot)
                await MainActor.run {
                    self.activeLeases = merged
                }
            }
        }
        probeTask = Task {
            let results = await TCPProber.probeAll(devices: snapshot, timeoutMs: timeoutMs)
            if Task.isCancelled { return }
            self.states = results
            self.lastProbeAt = Date()
            self.isProbing = false
        }
    }

    func refreshActiveSessions() {
        Task.detached(priority: .userInitiated) {
            let hosts = ActiveSessionDetector.activeRemoteHosts()
            await MainActor.run {
                self.activeRemoteHosts = hosts
            }
        }
    }

    func scanForDevices() {
        guard !isDiscovering else { return }
        isDiscovering = true
        Task.detached(priority: .userInitiated) {
            let discovered = await DeviceDiscovery.discoverAll(bonjourSeconds: 2.0)
            await MainActor.run {
                self.discoveredHosts = discovered
                self.hasCompletedInitialScan = true
                self.isDiscovering = false
            }
        }
    }

    func isAlreadyConfigured(_ host: DiscoveredHost) -> Bool {
        let incomingAddrs = Set(host.allAddresses.map { $0.lowercased() })
        return config.devices.contains { dev in
            if dev.id.lowercased() == host.id.lowercased() { return true }
            let existingAddrs = Set(dev.hosts.map { $0.address.lowercased() })
            return !existingAddrs.isDisjoint(with: incomingAddrs)
        }
    }

    func addDiscoveredHosts(_ hosts: [DiscoveredHost]) {
        guard !hosts.isEmpty else { return }
        var updated = config
        var usedIDs = Set(updated.devices.map(\.id))
        var added = 0

        for host in hosts {
            if isAlreadyConfigured(host) { continue }
            var devID = host.id
            var suffix = 2
            while !usedIDs.insert(devID).inserted {
                devID = "\(host.id)-\(suffix)"
                suffix += 1
            }
            updated.devices.append(DeviceDiscovery.makeDeviceConfig(from: host, id: devID))
            added += 1
        }
        guard added > 0 else { return }
        do {
            try LazoConfigLoader.save(updated)
            reloadConfigAndState()
            startWatchingDirectories()
            refreshIfStale(force: true)
            showToast(L10n.tr("toast.added_devices", added), success: true)
        } catch {
            showToast(L10n.tr("toast.save_failed", error.localizedDescription), success: false)
        }
    }

    func upsertDevice(_ device: DeviceConfig, replacingID: String? = nil) {
        var updated = config
        if let replacingID, let idx = updated.devices.firstIndex(where: { $0.id == replacingID }) {
            updated.devices[idx] = device
        } else {
            var unique = device
            let used = Set(updated.devices.map(\.id))
            if used.contains(unique.id) {
                var suffix = 2
                while used.contains("\(device.id)-\(suffix)") { suffix += 1 }
                unique.id = "\(device.id)-\(suffix)"
            }
            updated.devices.append(unique)
        }
        do {
            try LazoConfigLoader.save(updated)
            reloadConfigAndState()
            startWatchingDirectories()
            refreshIfStale(force: true)
            showToast(L10n.tr("toast.device_saved", device.name), success: true)
        } catch {
            showToast(L10n.tr("toast.save_failed", error.localizedDescription), success: false)
        }
    }

    func removeDevice(id: String) {
        var updated = config
        let name = updated.devices.first(where: { $0.id == id })?.name ?? id
        updated.devices.removeAll { $0.id == id }
        do {
            try LazoConfigLoader.save(updated)
            reloadConfigAndState()
            showToast(L10n.tr("toast.device_removed", name), success: true)
        } catch {
            showToast(L10n.tr("toast.save_failed", error.localizedDescription), success: false)
        }
    }

    func discoverAndCreateConfig() {
        scanForDevices()
    }

    func openConfigInEditor() {
        NSApp.keyWindow?.close()
        let url = LazoPaths.defaultConfigURL
        if !FileManager.default.fileExists(atPath: url.path) {
            try? LazoConfigLoader.save(LazoConfig(), to: url)
        }
        NSWorkspace.shared.open(url)
    }

    func isConnected(_ device: DeviceConfig) -> Bool {
        if let h = states[device.id]?.reachableHost, activeRemoteHosts.contains(h) {
            return true
        }
        return device.hosts.contains { activeRemoteHosts.contains($0.address) }
    }

    func activateOrConnect(_ device: DeviceConfig) {
        if isConnected(device) {
            NSApp.keyWindow?.close()
            switch device.remote.kind {
            case .macScreen:
                bringScreenSharingToFront()
            case .windowsRDP:
                bringWindowsAppToFront()
            case .sshOnly:
                openSSH(device)
            }
            return
        }
        connectDesktop(device)
    }

    func connectDesktop(_ device: DeviceConfig) {
        let probe = states[device.id]
        let host = probe?.reachableHost ?? device.hosts.first?.address ?? ""
        NSApp.keyWindow?.close()

        if device.remote.kind == .sshOnly {
            openSSH(device)
            return
        }

        // Direct Screen Sharing / RDP requires an open direct remote port.
        // Off-LAN (or tunnel-only): route straight to fallback desktop app (e.g. UU Remote) or SSH
        // instead of hanging Screen Sharing on an unreachable private LAN IP.
        if !isProbing && !states.isEmpty && probe?.remotePortOpen != true {
            if let fallback = fallbackAppPath {
                openApp(at: fallback)
                return
            }
            if probe?.sshPortOpen == true {
                openSSH(device)
                return
            }
            showToast(L10n.tr("toast.no_host", device.name), success: false)
            return
        }

        guard !host.isEmpty else {
            showToast(L10n.tr("toast.no_host", device.name), success: false)
            return
        }

        switch device.remote.kind {
        case .macScreen:
            openMacScreenSharing(
                host: host,
                port: device.remote.effectivePort,
                username: device.remote.username
            )
        case .windowsRDP:
            guard RDPLauncher.installedAppPath() != nil else {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("brew install --cask windows-app", forType: .string)
                showToast(L10n.tr("toast.windows_app_missing"), success: false)
                return
            }
            do {
                try RDPLauncher.open(
                    host: host,
                    port: device.remote.effectivePort,
                    username: device.remote.username,
                    scalePercent: device.remote.effectiveRDPScale
                )
            } catch {
                showToast(error.localizedDescription, success: false)
            }
        case .sshOnly:
            openSSH(device)
        }
    }

    func disconnectDevice(_ device: DeviceConfig) {
        NSApp.keyWindow?.close()
        switch device.remote.kind {
        case .macScreen:
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.ScreenSharing") {
                app.terminate()
            }
        case .windowsRDP:
            for bid in ["com.microsoft.rdc.macos", "com.microsoft.rdc.osx.beta"] {
                for app in NSRunningApplication.runningApplications(withBundleIdentifier: bid) {
                    app.terminate()
                }
            }
        case .sshOnly:
            break
        }
        for ep in device.hosts { activeRemoteHosts.remove(ep.address) }
        if let h = states[device.id]?.reachableHost { activeRemoteHosts.remove(h) }
    }

    func openSSH(_ device: DeviceConfig) {
        NSApp.keyWindow?.close()
        do {
            let argv = try SSHCommandBuilder.buildArgv(
                for: device,
                reachableHost: states[device.id]?.reachableHost
            )
            let cmd = SSHCommandBuilder.shellCommandString(from: argv)
            try TerminalLauncher.launch(command: cmd, preference: config.terminal)
            activateDetectedTerminal()
        } catch {
            showToast(L10n.tr("toast.ssh_failed", error.localizedDescription), success: false)
        }
    }

    func copySSHCommand(_ device: DeviceConfig) {
        do {
            let argv = try SSHCommandBuilder.buildArgv(
                for: device,
                reachableHost: states[device.id]?.reachableHost
            )
            let cmd = SSHCommandBuilder.shellCommandString(from: argv)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(cmd, forType: .string)
            showToast(L10n.tr("toast.ssh_copied", device.name), success: true)
        } catch {
            showToast(L10n.tr("toast.ssh_failed", error.localizedDescription), success: false)
        }
    }

    func wakeDevice(_ device: DeviceConfig) {
        guard !wakingDeviceIDs.contains(device.id) else { return }
        wakingDeviceIDs.insert(device.id)
        showToast(L10n.tr("toast.waking", device.name), success: true)
        Task.detached(priority: .userInitiated) {
            let outcome = await WakeController.wakeAndWait(device: device, timeoutSeconds: 30)
            await MainActor.run {
                self.wakingDeviceIDs.remove(device.id)
                if outcome.awake {
                    self.showToast(L10n.tr("toast.woke", device.name, outcome.elapsedSeconds), success: true)
                    self.refreshIfStale(force: true)
                } else {
                    self.showToast(L10n.tr("toast.wake_timeout", device.name), success: false)
                }
            }
        }
    }

    func releaseLease(for device: DeviceConfig) {
        activeLeases.removeValue(forKey: device.id)
        let cfgSnapshot = config
        let aliases = device.effectiveLeaseNames
        showToast(L10n.tr("toast.releasing_lease", device.name), success: true)
        Task.detached(priority: .userInitiated) {
            let leaseStore = LeaseStore(config: cfgSnapshot)
            for alias in aliases {
                _ = try? leaseStore.release(device: alias, force: true)
            }
            let merged = leaseStore.activeLeases(for: cfgSnapshot.devices)
            await MainActor.run {
                self.activeLeases = merged
                self.showToast(L10n.tr("toast.lease_released", device.name), success: true)
            }
        }
    }

    func openInboxLogs() {
        NSApp.keyWindow?.close()
        guard let cmd = config.inbox?.logCommand, !cmd.isEmpty else { return }
        let shellCmd = SSHCommandBuilder.shellCommandString(from: cmd.map { LazoPaths.expandTilde($0) })
        do {
            try TerminalLauncher.launch(command: shellCmd, preference: config.terminal)
            activateDetectedTerminal()
        } catch {
            showToast(L10n.tr("toast.logs_failed"), success: false)
        }
    }

    func openFallbackApp() {
        NSApp.keyWindow?.close()
        guard let path = fallbackAppPath else { return }
        openApp(at: path)
    }

    private func openApp(at path: String) {
        guard FileManager.default.fileExists(atPath: path) else {
            showToast(L10n.tr("toast.app_not_found", (path as NSString).lastPathComponent), success: false)
            return
        }
        NSWorkspace.shared.openApplication(
            at: URL(fileURLWithPath: path),
            configuration: NSWorkspace.OpenConfiguration()
        )
    }

    private func activateDetectedTerminal() {
        if TerminalLauncher.detectTerminal(preference: config.terminal) == .kaku {
            NSRunningApplication.runningApplications(withBundleIdentifier: "fun.tw93.kaku").first?.activate()
        }
    }

    private func openMacScreenSharing(host: String, port: UInt16, username: String?) {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.ScreenSharing")
        let activeHosts = ActiveSessionDetector.activeRemoteHosts()
        let shouldReset = !running.isEmpty && (
            activeHosts.isEmpty || (highPerformance && !activeHosts.contains(host))
        )
        let launch: @MainActor () -> Void = {
            do {
                try ScreenSharingLauncher.open(
                    host: host,
                    port: port,
                    username: username,
                    highPerformance: self.highPerformance
                )
            } catch {
                self.showToast(error.localizedDescription, success: false)
            }
        }
        if shouldReset {
            for app in running { app.terminate() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: launch)
        } else {
            launch()
        }
    }

    private func bringScreenSharingToFront() {
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.ScreenSharing") {
            app.unhide()
            app.activate(options: [.activateAllWindows])
        }
        let appURL = URL(fileURLWithPath: "/System/Applications/Utilities/Screen Sharing.app")
        if FileManager.default.fileExists(atPath: appURL.path) {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            NSWorkspace.shared.openApplication(at: appURL, configuration: cfg)
        }
    }

    private func bringWindowsAppToFront() {
        for bid in ["com.microsoft.rdc.macos", "com.microsoft.rdc.osx.beta"] {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bid) {
                app.unhide()
                app.activate(options: [.activateAllWindows])
            }
        }
        if let appPath = RDPLauncher.installedAppPath() {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: appPath), configuration: cfg)
        }
    }

    // MARK: - Inbox Hooks

    func pullInboxIfStale(force: Bool = false) {
        guard let inboxCfg = config.inbox, inboxCfg.enabled,
              let pullCmd = inboxCfg.pullCommand, !pullCmd.isEmpty else { return }
        if isPullingInbox { return }
        if !force, Date().timeIntervalSince(lastPullAt) < 15 { return }
        lastPullAt = Date()
        isPullingInbox = true
        let store = InboxStore(config: inboxCfg)
        Task.detached(priority: .utility) {
            _ = store.pull()
            await MainActor.run {
                self.isPullingInbox = false
                self.reloadLocalState()
            }
        }
    }

    func acknowledgeItem(_ item: InboxItem, status: InboxStatus, note: String) {
        guard let inboxCfg = config.inbox, inboxCfg.enabled else { return }
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)

        // Optimistic UI update
        if item.source == "decide_cli" {
            if status == .done || status == .decide || status == .drop {
                decideItems.removeAll { $0.id == item.id }
            }
        } else {
            switch status {
            case .done, .decide, .drop:
                inboxItems.removeAll { $0.id == item.id }
            case .inProgress:
                if let idx = inboxItems.firstIndex(where: { $0.id == item.id }) {
                    inboxItems[idx].status = .inProgress
                    if !trimmed.isEmpty { inboxItems[idx].note = trimmed }
                }
            case .open:
                return
            }
        }
        showToast(status == .inProgress ? L10n.tr("toast.marked_in_progress") : L10n.tr("toast.syncing"), success: true)

        let payload = InboxAckPayload(
            id: item.id,
            title: item.effectiveRawTitle,
            status: status,
            note: trimmed,
            rawKeys: item.effectiveRawKeys,
            source: item.source
        )
        let store = InboxStore(config: inboxCfg)
        Task.detached(priority: .userInitiated) {
            let res = store.ack(payload)
            await MainActor.run {
                if res.stdout.contains("QUEUED_OFFLINE") || res.exitCode != 0 {
                    self.showToast(L10n.tr("toast.saved_offline"), success: true)
                } else {
                    self.showToast(L10n.tr("toast.synced"), success: true)
                }
                self.reloadLocalState()
            }
        }
    }

    func dispatchItemToAgent(_ item: InboxItem, note: String) {
        guard let inboxCfg = config.inbox, inboxCfg.enabled,
              let cmd = inboxCfg.agentCommand, !cmd.isEmpty else { return }
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)

        // Optimistic feedback: remove from open queue immediately once handed to agent
        inboxItems.removeAll { $0.id == item.id }
        showToast(L10n.tr("toast.dispatching_agent"), success: true)

        let payload = InboxAgentPayload(
            id: item.id,
            tier: item.tier,
            title: item.effectiveRawTitle,
            summary: item.summary,
            detail: item.detail,
            url: item.url,
            deviceId: item.deviceId,
            note: trimmed,
            rawKeys: item.effectiveRawKeys,
            source: item.source
        )
        let store = InboxStore(config: inboxCfg)
        Task.detached(priority: .userInitiated) {
            let res = store.dispatchToAgent(payload)
            await MainActor.run {
                if let res, res.exitCode == 0 {
                    let msg = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.showToast(msg.isEmpty ? L10n.tr("toast.dispatched_agent") : String(msg.prefix(48)), success: true)
                } else {
                    self.showToast(L10n.tr("toast.agent_failed"), success: false)
                }
                self.reloadLocalState()
            }
        }
    }

    func flushPendingSync() {
        guard let inboxCfg = config.inbox, inboxCfg.enabled else { return }
        showToast(L10n.tr("toast.retrying_sync"), success: true)
        let store = InboxStore(config: inboxCfg)
        Task.detached(priority: .userInitiated) {
            _ = store.flushQueue()
            await MainActor.run {
                self.reloadLocalState()
                if self.pendingSyncCount == 0 {
                    self.showToast(L10n.tr("toast.all_synced"), success: true)
                } else {
                    self.showToast(L10n.tr("toast.still_queued", self.pendingSyncCount), success: false)
                }
            }
        }
    }

    func openItem(_ item: InboxItem) {
        NSApp.keyWindow?.close()
        if item.tier == .act, let devId = item.deviceId, let dev = config.device(id: devId) {
            activateOrConnect(dev)
        } else if let url = item.destinationURL {
            NSWorkspace.shared.open(url)
        } else if let more = config.inbox?.moreURL, let url = URL(string: more) {
            NSWorkspace.shared.open(url)
        }
    }

    func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
                launchAtLogin = false
            } else {
                try SMAppService.mainApp.register()
                launchAtLogin = true
            }
        } catch {
            showToast(L10n.tr("toast.login_failed", error.localizedDescription), success: false)
        }
    }

    func showToast(_ message: String, success: Bool) {
        toastClearTask?.cancel()
        toastIsSuccess = success
        toastMessage = message
        toastClearTask = Task {
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            if !Task.isCancelled {
                self.toastMessage = nil
            }
        }
    }
}
