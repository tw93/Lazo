import AppKit
import LazoCore
import SwiftUI

struct LazoPopoverView: View {
    enum InboxTab { case inbox, decide }
    enum ManagerPanel: Equatable {
        case none
        case discover
        case manualAdd
        case edit(DeviceConfig)
    }

    @ObservedObject var store: FleetStore
    @State private var selectedInboxItemID: String?
    @State private var inboxTab: InboxTab = .inbox
    @State private var panel: ManagerPanel = .none
    @State private var addHovered = false
    @State private var refreshHovered = false
    @State private var configHovered = false
    @State private var logHovered = false
    @State private var retryHovered = false
    @State private var contentHeight: CGFloat = 0

    private var activeTab: InboxTab {
        if inboxTab == .inbox && store.inboxItems.isEmpty && !store.decideItems.isEmpty {
            return .decide
        }
        return inboxTab
    }

    private var visibleItems: [InboxItem] {
        activeTab == .inbox ? store.inboxItems : store.decideItems
    }

    private var selectedInboxItem: InboxItem? {
        guard let id = selectedInboxItemID else { return nil }
        return store.inboxItems.first(where: { $0.id == id })
            ?? store.decideItems.first(where: { $0.id == id })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
            sectionHairline

            mainBody
                .opacity(selectedInboxItem == nil ? 1 : 0)
                .allowsHitTesting(selectedInboxItem == nil)
                .overlay {
                    if let item = selectedInboxItem {
                        InboxDetailView(
                            item: item,
                            hasAgentHook: store.hasAgentHook,
                            onBack: {
                                withAnimation(.easeOut(duration: 0.14)) {
                                    selectedInboxItemID = nil
                                }
                            },
                            onOpen: { store.openItem(item) },
                            onAck: { status, note in
                                withAnimation(.easeOut(duration: 0.14)) {
                                    selectedInboxItemID = nil
                                }
                                store.acknowledgeItem(item, status: status, note: note)
                            },
                            onDispatchAgent: { note in
                                withAnimation(.easeOut(duration: 0.14)) {
                                    selectedInboxItemID = nil
                                }
                                store.dispatchItemToAgent(item, note: note)
                            }
                        )
                        .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.14), value: selectedInboxItemID)

            if store.pendingSyncCount > 0 {
                HStack(spacing: Sumi.Spacing.inline) {
                    Circle()
                        .fill(Sumi.Colors.warning)
                        .frame(width: 5, height: 5)
                    Text(L10n.tr("sync.pending", store.pendingSyncCount))
                        .font(Sumi.TypeScale.caption)
                        .foregroundStyle(Sumi.Colors.fgSecondary)
                    Spacer(minLength: 0)
                    Text(L10n.tr("sync.retry"))
                        .font(Sumi.TypeScale.captionMedium)
                        .foregroundStyle(retryHovered ? Sumi.Colors.fgPrimary : Sumi.Colors.accent)
                }
                .padding(.horizontal, Sumi.Spacing.s4)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
                .onHover { retryHovered = $0 }
                .pointingHandCursor()
                .onTapGesture { store.flushPendingSync() }
            }

            if let toast = store.toastMessage {
                HStack(spacing: Sumi.Spacing.inline) {
                    Circle()
                        .fill(store.toastIsSuccess ? Sumi.Colors.success : Sumi.Colors.warning)
                        .frame(width: 5, height: 5)
                    Text(toast)
                        .font(Sumi.TypeScale.caption)
                        .foregroundStyle(Sumi.Colors.fgSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Sumi.Spacing.s4)
                .padding(.vertical, Sumi.Spacing.inline)
                .transition(.opacity)
            }

            sectionHairline
            footerBar
        }
        .frame(width: 388)
        .fixedSize(horizontal: false, vertical: true)
        .background(Sumi.Colors.paper)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height.rounded(.up)
        } action: { newHeight in
            if newHeight > 0 && abs(contentHeight - newHeight) > 0.5 {
                contentHeight = newHeight
            }
        }
        .background(PopoverWindowSizeSync(targetSize: CGSize(width: 388, height: contentHeight)))
        .defaultPointerRoot()
        .focusEffectDisabled()
        .animation(Sumi.Motion.hover, value: store.toastMessage)
        .onAppear {
            store.refreshIfStale(force: false)
        }
    }

    @ViewBuilder
    private var mainBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let err = store.configError {
                configErrorBanner(err)
            } else if case .manualAdd = panel {
                DeviceFormView(
                    editing: nil,
                    onCancel: { panel = .none },
                    onSave: { dev in
                        store.upsertDevice(dev)
                        panel = .none
                    }
                )
                .padding(Sumi.Spacing.s2)
            } else if case .edit(let target) = panel {
                DeviceFormView(
                    editing: target,
                    onCancel: { panel = .none },
                    onDelete: {
                        store.removeDevice(id: target.id)
                        panel = .none
                    },
                    onSave: { dev in
                        store.upsertDevice(dev, replacingID: target.id)
                        panel = .none
                    }
                )
                .padding(Sumi.Spacing.s2)
            } else if store.devices.isEmpty {
                emptyOnboardingSection
            } else {
                VStack(spacing: 2) {
                    ForEach(store.devices) { device in
                        DeviceRowView(
                            device: device,
                            state: store.states[device.id] ?? ProbeResult(),
                            lease: store.activeLeases[device.id],
                            runtimeStatus: store.freshRuntimeStatus(for: device.id),
                            store: store,
                            onEdit: { panel = .edit(device) }
                        )
                    }
                }
                .padding(.horizontal, Sumi.Spacing.s2)
                .padding(.vertical, Sumi.Spacing.inline)

                if case .discover = panel {
                    sectionHairline
                    DiscoverListView(
                        store: store,
                        showHeader: true,
                        onSwitchToManual: { panel = .manualAdd },
                        onDone: { panel = .none }
                    )
                    .padding(Sumi.Spacing.s3)
                    .background(Sumi.Colors.drawerGround)
                }
            }

            if store.showInboxSection {
                sectionHairline
                inboxSection
            }
        }
    }

    private var sectionHairline: some View {
        Rectangle()
            .fill(Sumi.Colors.hairline)
            .frame(height: 0.5)
    }

    private var headerBar: some View {
        HStack(spacing: Sumi.Spacing.s2) {
            Text("Lazo")
                .font(Sumi.TypeScale.title)
                .foregroundStyle(Sumi.Colors.fgPrimary)

            if !store.devices.isEmpty {
                HStack(spacing: 5) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 5.5, height: 5.5)
                    Text(statusText)
                        .font(Sumi.TypeScale.caption)
                        .foregroundStyle(Sumi.Colors.fgMuted)
                }
            }

            Spacer(minLength: Sumi.Spacing.s2)

            Button {
                if panel == .none {
                    panel = .discover
                    store.scanForDevices()
                } else {
                    panel = .none
                }
            } label: {
                Image(systemName: panel == .none ? "plus" : "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(addHovered || panel != .none ? Sumi.Colors.fgPrimary : Sumi.Colors.fgMuted)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(addHovered || panel != .none ? Sumi.Colors.surfaceControl : .clear))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { addHovered = $0 }
            .pointingHandCursor()
            .animation(Sumi.Motion.hover, value: addHovered)
            .help(L10n.tr("header.add.help"))

            Button {
                store.openConfigInEditor()
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(configHovered ? Sumi.Colors.fgPrimary : Sumi.Colors.fgMuted)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(configHovered ? Sumi.Colors.surfaceControl : .clear))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { configHovered = $0 }
            .pointingHandCursor()
            .animation(Sumi.Motion.hover, value: configHovered)
            .help(L10n.tr("header.config.help"))

            Button {
                store.refreshIfStale(force: true)
            } label: {
                let refreshing = store.isProbing || store.isPullingInbox
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(refreshing ? Sumi.Colors.accent : (refreshHovered ? Sumi.Colors.fgPrimary : Sumi.Colors.fgMuted))
                    .opacity(refreshing ? 0.65 : 1.0)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(refreshHovered ? Sumi.Colors.surfaceControl : .clear))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { refreshHovered = $0 }
            .pointingHandCursor()
            .animation(Sumi.Motion.hover, value: refreshHovered)
            .help(L10n.tr("header.refresh.help"))
        }
        .padding(.horizontal, Sumi.Spacing.s4)
        .padding(.vertical, 10)
    }

    private func configErrorBanner(_ error: String) -> some View {
        VStack(alignment: .leading, spacing: Sumi.Spacing.s2) {
            Text(L10n.tr("error.config_title"))
                .font(Sumi.TypeScale.footnote)
                .foregroundStyle(Sumi.Colors.danger)
            Text(error)
                .font(Sumi.TypeScale.caption)
                .foregroundStyle(Sumi.Colors.fgSecondary)
                .fixedSize(horizontal: false, vertical: true)
            SumiPillButton(title: L10n.tr("error.open_config"), role: .cardNeutral) {
                store.openConfigInEditor()
            }
        }
        .padding(Sumi.Spacing.s4)
    }

    private var emptyOnboardingSection: some View {
        VStack(alignment: .leading, spacing: Sumi.Spacing.s2) {
            Text(L10n.tr("empty.title"))
                .font(Sumi.TypeScale.body)
                .foregroundStyle(Sumi.Colors.fgPrimary)
            DiscoverListView(
                store: store,
                showHeader: false,
                onSwitchToManual: { panel = .manualAdd },
                onDone: { panel = .none }
            )
        }
        .padding(Sumi.Spacing.s4)
    }

    private var inboxSection: some View {
        VStack(alignment: .leading, spacing: Sumi.Spacing.s1) {
            HStack(spacing: Sumi.Spacing.s3) {
                tabLabel(
                    title: L10n.tr("inbox.tab.inbox"),
                    count: store.unreadInboxCount,
                    urgent: store.urgentInboxCount > 0,
                    selected: activeTab == .inbox
                ) {
                    selectedInboxItemID = nil
                    inboxTab = .inbox
                }
                if !store.decideItems.isEmpty {
                    tabLabel(
                        title: L10n.tr("inbox.tab.decisions"),
                        count: store.decideItems.count,
                        urgent: false,
                        selected: activeTab == .decide
                    ) {
                        selectedInboxItemID = nil
                        inboxTab = .decide
                    }
                }
                Spacer()
                if let logCmd = store.config.inbox?.logCommand, !logCmd.isEmpty {
                    Text(L10n.tr("inbox.logs"))
                        .font(Sumi.TypeScale.caption)
                        .foregroundStyle(logHovered ? Sumi.Colors.fgPrimary : Sumi.Colors.fgMuted)
                        .contentShape(Rectangle())
                        .onHover { logHovered = $0 }
                        .pointingHandCursor()
                        .onTapGesture { store.openInboxLogs() }
                        .animation(Sumi.Motion.hover, value: logHovered)
                }
            }
            .padding(.horizontal, Sumi.Spacing.s2)
            .padding(.top, 2)

            if visibleItems.isEmpty {
                Text(L10n.tr("inbox.empty"))
                    .font(Sumi.TypeScale.caption)
                    .foregroundStyle(Sumi.Colors.fgMuted)
                    .padding(.horizontal, Sumi.Spacing.s2)
                    .padding(.vertical, 6)
            } else {
                let shown = Array(visibleItems.prefix(24))
                let listContent = VStack(spacing: 2) {
                    ForEach(shown) { item in
                        InboxRowView(
                            item: item,
                            onOpen: { store.openItem(item) },
                            onSelect: {
                                withAnimation(.easeOut(duration: 0.14)) {
                                    selectedInboxItemID = item.id
                                }
                            },
                            onQuickDismiss: {
                                store.acknowledgeItem(item, status: .drop, note: L10n.tr("inbox.action.dismiss"))
                            }
                        )
                    }
                    if visibleItems.count > shown.count,
                       let more = store.config.inbox?.moreURL,
                       let url = URL(string: more) {
                        Text(L10n.tr("inbox.more", visibleItems.count - shown.count))
                            .font(Sumi.TypeScale.caption)
                            .foregroundStyle(Sumi.Colors.fgMuted)
                            .padding(.horizontal, Sumi.Spacing.s2)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .pointingHandCursor()
                            .onTapGesture { NSWorkspace.shared.open(url) }
                    }
                }

                if shown.count <= 3 {
                    listContent
                } else {
                    ScrollView(.vertical, showsIndicators: true) {
                        listContent
                            .padding(.bottom, 10)
                    }
                    .frame(height: 340)
                    .mask(
                        VStack(spacing: 0) {
                            Color.black
                            LinearGradient(
                                colors: [.black, .clear],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .frame(height: 14)
                        }
                    )
                }
            }
        }
        .padding(.horizontal, Sumi.Spacing.s2)
        .padding(.vertical, Sumi.Spacing.s2)
    }

    private func tabLabel(title: String, count: Int, urgent: Bool, selected: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(Sumi.TypeScale.captionMedium)
                .foregroundStyle(selected ? Sumi.Colors.fgPrimary : Sumi.Colors.fgMuted)
            if count > 0 {
                Text("\(count)")
                    .font(Sumi.TypeScale.micro.monospacedDigit())
                    .foregroundStyle(urgent ? Sumi.Colors.danger : (selected ? Sumi.Colors.fgPrimary : Sumi.Colors.fgMuted))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(
                        RoundedRectangle(cornerRadius: Sumi.Radius.xs, style: .continuous)
                            .fill(selected ? Sumi.Colors.surfaceRaised : Sumi.Colors.surfaceControl)
                    )
            }
        }
        .contentShape(Rectangle())
        .pointingHandCursor()
        .onTapGesture(perform: action)
    }

    private var footerBar: some View {
        HStack(spacing: Sumi.Spacing.s3) {
            FooterToggle(
                icon: store.highPerformance ? "bolt.fill" : "bolt.slash",
                label: store.highPerformance ? L10n.tr("footer.high_perf") : L10n.tr("footer.standard"),
                active: store.highPerformance,
                helpText: L10n.tr("footer.high_perf.help")
            ) {
                store.highPerformance.toggle()
            }

            FooterToggle(
                icon: store.launchAtLogin ? "checkmark.circle.fill" : "circle",
                label: L10n.tr("footer.autostart"),
                active: store.launchAtLogin,
                helpText: L10n.tr("footer.autostart.help")
            ) {
                store.toggleLaunchAtLogin()
            }

            Spacer()

            if store.fallbackAppPath != nil {
                FooterLink(label: store.fallbackAppLabel) {
                    store.openFallbackApp()
                }
            }

            FooterLink(label: L10n.tr("footer.quit")) {
                NSApp.terminate(nil)
            }
        }
        .padding(.horizontal, Sumi.Spacing.s4)
        .padding(.vertical, 9)
    }

    private var statusColor: Color {
        if store.isProbing { return Sumi.Colors.fgFaint }
        if store.onLocalNetwork || store.hasTunnelAccess { return Sumi.Colors.success }
        return Sumi.Colors.warning
    }

    private var statusText: String {
        if store.isProbing { return L10n.tr("status.probing") }
        if store.onLocalNetwork { return L10n.tr("status.online") }
        if store.hasTunnelAccess { return L10n.tr("status.tunnel") }
        return L10n.tr("status.offline")
    }
}

private struct DeviceRowView: View {
    let device: DeviceConfig
    let state: ProbeResult
    let lease: LeaseRecord?
    let runtimeStatus: DeviceRuntimeStatus?
    @ObservedObject var store: FleetStore
    let onEdit: () -> Void

    @State private var hovered = false
    @State private var sshHovered = false
    @State private var disconnectHovered = false

    var body: some View {
        HStack(spacing: Sumi.Spacing.s2) {
            HStack(spacing: 10) {
                ZStack(alignment: .bottomTrailing) {
                    Image(systemName: device.effectiveIcon)
                        .font(.system(size: 14.5, weight: .regular))
                        .foregroundStyle(Sumi.Colors.fgSecondary)
                        .frame(width: 24, height: 24)
                    Circle()
                        .fill(dotColor)
                        .frame(width: 6, height: 6)
                        .overlay(Circle().stroke(Sumi.Colors.paper, lineWidth: 1.5))
                }

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: Sumi.Spacing.inline) {
                        Text(device.name)
                            .font(Sumi.TypeScale.body)
                            .foregroundStyle(Sumi.Colors.fgPrimary)

                        if store.isConnected(device) {
                            Text(L10n.tr("status.connected"))
                                .font(Sumi.TypeScale.captionMedium)
                                .foregroundStyle(Sumi.Colors.success)
                        } else if let ms = state.latencyMs {
                            let routePrefix = state.viaTunnel ? "\(state.reachableLabel ?? "tunnel") · " : ""
                            Text("\(routePrefix)\(ms) ms")
                                .font(Sumi.TypeScale.caption.monospacedDigit())
                                .foregroundStyle(Sumi.Colors.fgMuted)
                        } else if !state.checking {
                            Text(store.onLocalNetwork ? L10n.tr("status.offline") : L10n.tr("status.remote"))
                                .font(Sumi.TypeScale.caption)
                                .foregroundStyle(Sumi.Colors.fgFaint)
                        }

                        if let lease {
                            Text(L10n.tr("status.agent_busy"))
                                .font(Sumi.TypeScale.micro)
                                .foregroundStyle(Sumi.Colors.warning)
                                .help(leaseTooltip(lease))
                        } else if let busy = runtimeStatus?.busyLabel, !busy.isEmpty {
                            Text(busy)
                                .font(Sumi.TypeScale.micro)
                                .foregroundStyle(Sumi.Colors.warning)
                        }
                    }

                    Text(device.subtitle)
                        .font(Sumi.TypeScale.caption)
                        .foregroundStyle(Sumi.Colors.fgMuted)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)
            }
            .contentShape(Rectangle())
            .pointingHandCursor()
            .onTapGesture { store.activateOrConnect(device) }
            .help(rowHelpText)

            HStack(spacing: 4) {
                if store.isConnected(device) {
                    Text(L10n.tr("device.disconnect"))
                        .font(Sumi.TypeScale.captionMedium)
                        .foregroundStyle(Sumi.Colors.danger)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(
                            Capsule()
                                .fill(disconnectHovered ? Sumi.Colors.surfaceRaised : Sumi.Colors.surfaceControl)
                        )
                        .contentShape(Capsule())
                        .onHover { disconnectHovered = $0 }
                        .pointingHandCursor()
                        .onTapGesture { store.disconnectDevice(device) }
                        .animation(Sumi.Motion.hover, value: disconnectHovered)
                        .help(L10n.tr("device.disconnect.help"))
                }

                if device.remote.kind != .sshOnly {
                    Button {
                        store.openSSH(device)
                    } label: {
                        Image(systemName: "terminal")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(sshHovered ? Sumi.Colors.fgPrimary : Sumi.Colors.fgMuted)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(sshHovered ? Sumi.Colors.surfaceRaised : .clear))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .onHover { sshHovered = $0 }
                    .pointingHandCursor()
                    .animation(Sumi.Motion.hover, value: sshHovered)
                    .help(L10n.tr("device.ssh.help", device.name))
                }
            }
        }
        .padding(.horizontal, Sumi.Spacing.s2)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: Sumi.Radius.sm, style: .continuous)
                .fill(hovered ? Sumi.Colors.surfaceControl : .clear)
        )
        .onHover { hovered = $0 }
        .animation(Sumi.Motion.hover, value: hovered)
        .contextMenu {
            Button(L10n.tr("menu.connect")) { store.activateOrConnect(device) }
            if device.remote.kind != .sshOnly {
                Button(L10n.tr("menu.ssh")) { store.openSSH(device) }
            }
            Divider()
            Button(L10n.tr("menu.edit")) { onEdit() }
            Button(L10n.tr("menu.remove"), role: .destructive) { store.removeDevice(id: device.id) }
        }
    }

    private var dotColor: Color {
        if state.checking { return Sumi.Colors.fgFaint }
        return state.isOnline ? Sumi.Colors.success : Sumi.Colors.fgFaint
    }

    private func leaseTooltip(_ lease: LeaseRecord) -> String {
        let mins = max(1, lease.remainingSeconds() / 60)
        return L10n.tr("device.lease.help", lease.holder, mins, lease.reason)
    }

    private var rowHelpText: String {
        let host = state.reachableHost.map { " (\($0))" } ?? ""
        if store.isConnected(device) { return L10n.tr("device.focus.help", device.name, host) }
        if device.remote.kind != .sshOnly && state.viaTunnel {
            if store.fallbackAppPath != nil {
                return L10n.tr("device.fallback.help", store.fallbackAppLabel, device.name)
            }
            return L10n.tr("device.ssh.help", device.name)
        }
        switch device.remote.kind {
        case .macScreen: return L10n.tr("device.screen.help", device.name, host)
        case .windowsRDP:
            let hint = device.remote.rdpHint.map { " · \($0)" } ?? ""
            return L10n.tr("device.rdp.help", device.name, host, hint)
        case .sshOnly: return L10n.tr("device.ssh.help", device.name)
        }
    }
}

private struct InboxRowView: View {
    let item: InboxItem
    let onOpen: () -> Void
    let onSelect: () -> Void
    let onQuickDismiss: () -> Void

    @State private var hovered = false
    @State private var trailingHovered = false

    var body: some View {
        HStack(alignment: .center, spacing: Sumi.Spacing.s2) {
            HStack(alignment: .top, spacing: Sumi.Spacing.s2) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 5.5, height: 5.5)
                    .padding(.top, 5.5)

                VStack(alignment: .leading, spacing: 2.5) {
                    Text(item.title)
                        .font(Sumi.TypeScale.footnote)
                        .foregroundStyle(item.status == .inProgress ? Sumi.Colors.fgSecondary : Sumi.Colors.fgPrimary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)

                    if !metaLine.isEmpty || item.status == .inProgress {
                        HStack(spacing: 4) {
                            if item.status == .inProgress {
                                Text(L10n.tr("inbox.in_progress"))
                                    .font(Sumi.TypeScale.micro)
                                    .foregroundStyle(Sumi.Colors.success)
                                if !metaLine.isEmpty {
                                    Text("·")
                                        .font(Sumi.TypeScale.caption)
                                        .foregroundStyle(Sumi.Colors.fgFaint)
                                }
                            }
                            if !metaLine.isEmpty {
                                Text(metaLine)
                                    .font(Sumi.TypeScale.caption)
                                    .foregroundStyle(Sumi.Colors.fgMuted)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
                Spacer(minLength: 4)
            }
            .contentShape(Rectangle())
            .pointingHandCursor()
            .onTapGesture(perform: onSelect)
            .help(L10n.tr("inbox.expand.help"))

            if item.source == "decide_cli" {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(trailingHovered ? Sumi.Colors.success : Sumi.Colors.fgMuted)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(trailingHovered ? Sumi.Colors.successSoft : Sumi.Colors.surfaceControl))
                    .contentShape(Circle())
                    .onHover { trailingHovered = $0 }
                    .pointingHandCursor()
                    .onTapGesture(perform: onQuickDismiss)
                    .help(L10n.tr("inbox.quick_dismiss.help"))
            } else if item.destinationURL != nil {
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(trailingHovered ? Sumi.Colors.fgPrimary : Sumi.Colors.fgMuted)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(trailingHovered ? Sumi.Colors.surfaceRaised : .clear))
                    .contentShape(Circle())
                    .onHover { trailingHovered = $0 }
                    .pointingHandCursor()
                    .onTapGesture(perform: onOpen)
                    .help(item.url ?? L10n.tr("inbox.open_link.help"))
            } else {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(hovered ? Sumi.Colors.fgSecondary : Sumi.Colors.fgFaint)
                    .frame(width: 24, height: 24)
            }
        }
        .padding(.horizontal, Sumi.Spacing.s2)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: Sumi.Radius.sm, style: .continuous)
                .fill(hovered ? Sumi.Colors.surfaceControl : .clear)
        )
        .onHover { hovered = $0 }
        .animation(Sumi.Motion.hover, value: hovered)
    }

    private var dotColor: Color {
        if item.status == .inProgress { return Sumi.Colors.success }
        return item.tier == .act ? Sumi.Colors.danger : Sumi.Colors.warning
    }

    private var metaLine: String {
        if !item.note.isEmpty && !item.detail.isEmpty {
            return "\(item.note) · \(item.detail)"
        }
        return item.note.isEmpty ? item.detail : item.note
    }
}

/// In-place detail panel rendered inside the popover's existing frame so clicking an Inbox item
/// never resizes or shifts the MenuBarExtra NSWindow.
private struct InboxDetailView: View {
    let item: InboxItem
    let hasAgentHook: Bool
    let onBack: () -> Void
    let onOpen: () -> Void
    let onAck: (InboxStatus, String) -> Void
    let onDispatchAgent: (String) -> Void

    @State private var backHovered = false
    @State private var openHovered = false
    @State private var noteText = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Sumi.Spacing.s2) {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text(L10n.tr("inbox.back"))
                        .font(Sumi.TypeScale.captionMedium)
                }
                .foregroundStyle(backHovered ? Sumi.Colors.fgPrimary : Sumi.Colors.fgMuted)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
                .onHover { backHovered = $0 }
                .pointingHandCursor()
                .onTapGesture(perform: onBack)

                Spacer(minLength: 0)

                if item.destinationURL != nil {
                    Text(L10n.tr("inbox.action.open"))
                        .font(Sumi.TypeScale.captionMedium)
                        .foregroundStyle(openHovered ? Sumi.Colors.fgPrimary : Sumi.Colors.fgMuted)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                        .onHover { openHovered = $0 }
                        .pointingHandCursor()
                        .onTapGesture(perform: onOpen)
                }
            }
            .padding(.horizontal, Sumi.Spacing.s4)
            .padding(.vertical, 8)

            Rectangle()
                .fill(Sumi.Colors.hairline)
                .frame(height: 0.5)

            VStack(alignment: .leading, spacing: Sumi.Spacing.s3) {
                HStack(alignment: .top, spacing: Sumi.Spacing.s2) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 6, height: 6)
                        .padding(.top, 5.5)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title)
                            .font(Sumi.TypeScale.body)
                            .foregroundStyle(Sumi.Colors.fgPrimary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        if !item.detail.isEmpty {
                            Text(item.detail)
                                .font(Sumi.TypeScale.caption)
                                .foregroundStyle(Sumi.Colors.fgMuted)
                                .lineLimit(1)
                        }
                    }
                }

                if !item.summary.isEmpty && item.summary != item.detail {
                    let summaryText = Text(item.summary)
                        .font(Sumi.TypeScale.caption)
                        .foregroundStyle(Sumi.Colors.fgSecondary)
                        .lineSpacing(3.5)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    ViewThatFits(in: .vertical) {
                        summaryText
                        ScrollView(.vertical, showsIndicators: false) {
                            summaryText
                        }
                        .frame(height: 86)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: Sumi.Radius.sm, style: .continuous)
                            .fill(Sumi.Colors.drawerGround)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: Sumi.Radius.sm, style: .continuous))
                }

                ScrollView(.vertical, showsIndicators: false) {
                    TextField(
                        "",
                        text: $noteText,
                        prompt: Text(L10n.tr("inbox.note.placeholder"))
                            .foregroundStyle(Sumi.Colors.fgMuted.opacity(0.65)),
                        axis: .vertical
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Sumi.Colors.fgPrimary)
                    .lineSpacing(3)
                    .focused($fieldFocused)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                }
                .frame(minHeight: 72, maxHeight: .infinity, alignment: .topLeading)
                .background(
                    RoundedRectangle(cornerRadius: Sumi.Radius.sm, style: .continuous)
                        .fill(Sumi.Colors.raised)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Sumi.Radius.sm, style: .continuous)
                        .strokeBorder(Sumi.Colors.fieldBorder, lineWidth: 0.5)
                )
                .contentShape(Rectangle())
                .onTapGesture {
                    fieldFocused = true
                }

                HStack(spacing: Sumi.Spacing.inline) {
                    if item.source == "decide_cli" {
                        SumiPillButton(title: L10n.tr("inbox.action.dismiss"), role: .cardNeutral) {
                            onAck(.drop, noteText.isEmpty ? L10n.tr("inbox.action.dismiss") : noteText)
                        }
                        Spacer(minLength: 0)
                        SumiPillButton(title: L10n.tr("inbox.action.approve"), role: .success) {
                            onAck(.done, noteText.isEmpty ? L10n.tr("inbox.action.approve") : noteText)
                        }
                        if !noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            SumiPillButton(title: L10n.tr("inbox.action.decide"), role: .commit) {
                                onAck(.decide, noteText)
                            }
                        }
                    } else {
                        Spacer(minLength: 0)
                        if hasAgentHook {
                            SumiPillButton(
                                title: item.tier == .act ? L10n.tr("inbox.action.agent") : L10n.tr("inbox.action.agent_decide"),
                                role: .commit
                            ) {
                                onDispatchAgent(noteText)
                            }
                        } else if !noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            SumiPillButton(title: L10n.tr("inbox.action.send"), role: .commit) {
                                onAck(.decide, noteText)
                            }
                        }
                        SumiPillButton(title: L10n.tr("inbox.action.done"), role: .success) {
                            onAck(.done, noteText)
                        }
                    }
                }
            }
            .padding(.horizontal, Sumi.Spacing.s4)
            .padding(.vertical, Sumi.Spacing.s3)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Sumi.Colors.paper)
        .onChange(of: fieldFocused) { _, focused in
            if focused {
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    private var dotColor: Color {
        if item.status == .inProgress { return Sumi.Colors.success }
        return item.tier == .act ? Sumi.Colors.danger : Sumi.Colors.warning
    }
}

/// Keeps SwiftUI's `MenuBarExtra(.window)` hosting NSWindow tightly sized to the content height
/// whenever sections expand or collapse (e.g. Inbox emptying or Discover opening/closing),
/// anchored to the top edge below the menu bar so no blank white margins appear above or below.
private struct PopoverWindowSizeSync: NSViewRepresentable {
    let targetSize: CGSize

    func makeNSView(context: Context) -> SizeSyncView {
        let v = SizeSyncView()
        v.targetSize = targetSize
        return v
    }

    func updateNSView(_ nsView: SizeSyncView, context: Context) {
        nsView.targetSize = targetSize
        nsView.syncWindowIfNeeded()
    }

    final class SizeSyncView: NSView {
        var targetSize: CGSize = .zero

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            syncWindowIfNeeded()
        }

        func syncWindowIfNeeded() {
            guard targetSize.width > 0, targetSize.height > 0, let window else { return }
            let desired = targetSize
            let currentContent = window.contentRect(forFrameRect: window.frame).size
            guard abs(currentContent.height - desired.height) > 0.5 || abs(currentContent.width - desired.width) > 0.5 else {
                return
            }
            let oldFrame = window.frame
            let targetFrameSize = window.frameRect(forContentRect: NSRect(origin: .zero, size: desired)).size
            let newOrigin = NSPoint(
                x: oldFrame.origin.x,
                y: oldFrame.maxY - targetFrameSize.height
            )
            let newFrame = NSRect(origin: newOrigin, size: targetFrameSize)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            window.setFrame(newFrame, display: true, animate: false)
            CATransaction.commit()
        }
    }
}
