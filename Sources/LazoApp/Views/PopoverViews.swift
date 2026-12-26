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
    @State private var showSettingsMenu = false
    @State private var logHovered = false
    @State private var retryHovered = false
    @State private var contentHeight: CGFloat = 0
    @State private var mainBodyHeight: CGFloat = 0
    @State private var inboxListMinHeight: CGFloat = 0
    @State private var subpageSettled = true

    private var lockedBodyHeight: CGFloat {
        max(mainBodyHeight, 240)
    }

    private var isShowingSubpage: Bool {
        selectedInboxItem != nil || panel != .none
    }

    private var subpageKey: String {
        if let id = selectedInboxItemID { return "inbox:\(id)" }
        switch panel {
        case .none: return "home"
        case .discover: return "discover"
        case .manualAdd: return "manualAdd"
        case .edit(let dev): return "edit:\(dev.id)"
        }
    }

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

            if isShowingSubpage {
                subpageBody
                    .frame(height: lockedBodyHeight, alignment: .top)
                    .opacity(subpageSettled ? 1.0 : 0.88)
                    .onAppear { settleSubpage() }
                    .onChange(of: subpageKey) { _, _ in settleSubpage() }
            } else {
                homeBody
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height.rounded(.up)
                    } action: { newHeight in
                        if newHeight > 0 {
                            mainBodyHeight = max(mainBodyHeight, newHeight)
                        }
                    }
            }
        }
        .accessibilityHidden(showSettingsMenu)
        .allowsHitTesting(!showSettingsMenu)
        .frame(width: 348)
        .fixedSize(horizontal: false, vertical: true)
        .background(Sumi.Colors.paper)
        .overlay(alignment: .bottom) {
            floatingBottomOverlays
        }
        .overlay(alignment: .topTrailing) {
            if showSettingsMenu {
                ZStack(alignment: .topTrailing) {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { showSettingsMenu = false }

                    settingsMenuCard
                        .padding(.top, 38)
                        .padding(.trailing, 10)
                        .transition(.opacity)
                        .accessibilityAddTraits(.isModal)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height.rounded(.up)
        } action: { newHeight in
            if newHeight > 0 && abs(contentHeight - newHeight) > 0.5 {
                contentHeight = newHeight
            }
        }
        .background(PopoverWindowSizeSync(targetSize: CGSize(width: 348, height: contentHeight)))
        .defaultPointerRoot()
        .focusEffectDisabled()
        .onExitCommand {
            guard !IMEGuard.isComposing else { return }
            if showSettingsMenu {
                showSettingsMenu = false
            } else if selectedInboxItemID != nil {
                selectedInboxItemID = nil
            } else if panel != .none {
                panel = .none
            }
        }
        .onAppear {
            store.refreshIfStale(force: false)
        }
        .onDisappear {
            showSettingsMenu = false
            selectedInboxItemID = nil
            panel = .none
            mainBodyHeight = 0
            inboxListMinHeight = 0
        }
    }

    private func settleSubpage() {
        subpageSettled = false
        withAnimation(Sumi.Motion.hover) {
            subpageSettled = true
        }
    }

    @ViewBuilder
    private var subpageBody: some View {
        if let item = selectedInboxItem {
            InboxDetailView(
                item: item,
                hasAgentHook: store.hasAgentHook,
                onBack: {
                    selectedInboxItemID = nil
                },
                onOpen: { store.openItem(item) },
                onAck: { status, note in
                    selectedInboxItemID = nil
                    store.acknowledgeItem(item, status: status, note: note)
                },
                onDispatchAgent: { note in
                    selectedInboxItemID = nil
                    store.dispatchItemToAgent(item, note: note)
                }
            )
        } else if case .discover = panel {
            DiscoverListView(
                store: store,
                showHeader: true,
                embedded: false,
                onBack: { panel = .none },
                onSwitchToManual: { panel = .manualAdd },
                onDone: { panel = .none }
            )
        } else if case .manualAdd = panel {
            DeviceFormView(
                editing: nil,
                onCancel: { panel = .none },
                onSave: { dev in
                    store.upsertDevice(dev)
                    panel = .none
                }
            )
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
        }
    }

    @ViewBuilder
    private var floatingBottomOverlays: some View {
        VStack(spacing: 6) {
            if let toast = store.toastMessage {
                toastBanner(toast)
                    .allowsHitTesting(false)
            }
            if store.pendingSyncCount > 0 && !isShowingSubpage {
                pendingSyncBanner
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
        .animation(Sumi.Motion.hover, value: store.toastMessage)
    }

    @ViewBuilder
    private var homeBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let err = store.configError {
                configErrorBanner(err)
            } else if store.devices.isEmpty {
                emptyOnboardingSection
            } else {
                VStack(spacing: 1) {
                    ForEach(store.devices) { device in
                        DeviceRowView(
                            device: device,
                            state: store.states[device.id] ?? ProbeResult(),
                            lease: store.activeLeases[device.id],
                            runtimeStatus: store.freshRuntimeStatus(for: device.id),
                            isWaking: store.wakingDeviceIDs.contains(device.id),
                            store: store,
                            onEdit: { panel = .edit(device) }
                        )
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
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
        HStack(alignment: .center, spacing: Sumi.Spacing.s2) {
            HStack(alignment: .firstTextBaseline, spacing: Sumi.Spacing.s2) {
                Text("Lazo")
                    .font(Sumi.TypeScale.title)
                    .foregroundStyle(Sumi.Colors.fgPrimary)

                if !store.devices.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 5, height: 5)
                            .alignmentGuide(.firstTextBaseline) { d in
                                d[VerticalAlignment.center] + 3.6
                            }
                        Text(statusText)
                            .font(Sumi.TypeScale.caption)
                            .foregroundStyle(Sumi.Colors.fgMuted)
                    }
                }
            }

            Spacer(minLength: Sumi.Spacing.s2)

            HStack(spacing: Sumi.Spacing.s1) {
                SumiIconButton(
                    systemName: panel == .none ? "plus" : "xmark",
                    active: panel != .none,
                    helpText: L10n.tr("header.add.help")
                ) {
                    showSettingsMenu = false
                    selectedInboxItemID = nil
                    if panel == .none {
                        panel = .discover
                        store.scanForDevices()
                    } else {
                        panel = .none
                    }
                }

                SumiIconButton(
                    systemName: "arrow.clockwise",
                    spinning: store.isProbing || store.isPullingInbox,
                    helpText: L10n.tr("header.refresh.help")
                ) {
                    showSettingsMenu = false
                    store.refreshIfStale(force: true)
                }

                SumiIconButton(
                    systemName: "ellipsis",
                    active: showSettingsMenu,
                    helpText: L10n.tr("header.menu.help")
                ) {
                    showSettingsMenu.toggle()
                }
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 8)
    }

    private var settingsMenuCard: some View {
        VStack(alignment: .leading, spacing: 2) {
            SumiMenuRow(
                icon: store.highPerformance ? "bolt.fill" : "bolt.slash",
                title: L10n.tr("menu.high_perf"),
                checked: store.highPerformance
            ) {
                store.highPerformance.toggle()
                showSettingsMenu = false
            }

            SumiMenuRow(
                icon: "power",
                title: L10n.tr("footer.autostart"),
                checked: store.launchAtLogin
            ) {
                store.toggleLaunchAtLogin()
                showSettingsMenu = false
            }

            if store.fallbackAppPath != nil {
                SumiMenuRow(
                    icon: "macwindow",
                    title: store.fallbackAppLabel
                ) {
                    showSettingsMenu = false
                    store.openFallbackApp()
                }
            }

            Rectangle()
                .fill(Sumi.Colors.hairline)
                .frame(height: 0.5)
                .padding(.vertical, 4)
                .padding(.horizontal, 6)

            SumiMenuRow(
                icon: "doc.text",
                title: L10n.tr("menu.edit_config")
            ) {
                showSettingsMenu = false
                store.openConfigInEditor()
            }

            SumiMenuRow(
                icon: "rectangle.portrait.and.arrow.right",
                title: L10n.tr("menu.quit")
            ) {
                showSettingsMenu = false
                NSApp.terminate(nil)
            }
        }
        .padding(6)
        .frame(width: 196)
        .background(
            RoundedRectangle(cornerRadius: Sumi.Radius.md, style: .continuous)
                .fill(Sumi.Colors.raised)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Sumi.Radius.md, style: .continuous)
                .strokeBorder(Sumi.Colors.hairline, lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.18), radius: 16, y: 8)
    }

    private var pendingSyncBanner: some View {
        Button {
            store.flushPendingSync()
        } label: {
            HStack(spacing: Sumi.Spacing.inline) {
                Circle()
                    .fill(Sumi.Colors.warning)
                    .frame(width: 5.5, height: 5.5)
                Text(L10n.tr("sync.pending", store.pendingSyncCount))
                    .font(Sumi.TypeScale.caption)
                    .foregroundStyle(Sumi.Colors.fgSecondary)
                Spacer(minLength: 0)
                Text(L10n.tr("sync.retry"))
                    .font(Sumi.TypeScale.captionMedium)
                    .foregroundStyle(retryHovered ? Sumi.Colors.fgPrimary : Sumi.Colors.accent)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: Sumi.Radius.sm, style: .continuous)
                    .fill(Sumi.Colors.raised)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Sumi.Radius.sm, style: .continuous)
                    .strokeBorder(Sumi.Colors.hairline, lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
            .contentShape(RoundedRectangle(cornerRadius: Sumi.Radius.sm, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { retryHovered = $0 }
        .pointingHandCursor()
    }

    private func toastBanner(_ toast: String) -> some View {
        HStack(spacing: Sumi.Spacing.inline) {
            Circle()
                .fill(store.toastIsSuccess ? Sumi.Colors.success : Sumi.Colors.warning)
                .frame(width: 5.5, height: 5.5)
            Text(toast)
                .font(Sumi.TypeScale.caption)
                .foregroundStyle(Sumi.Colors.fgPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            Capsule()
                .fill(Sumi.Colors.raised)
        )
        .overlay(
            Capsule()
                .strokeBorder(Sumi.Colors.hairline, lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.16), radius: 12, y: 5)
        .transition(.opacity)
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
                embedded: true,
                onSwitchToManual: { panel = .manualAdd },
                onDone: { panel = .none }
            )
        }
        .padding(Sumi.Spacing.s4)
    }

    private var inboxSection: some View {
        VStack(alignment: .leading, spacing: Sumi.Spacing.inline) {
            HStack(spacing: Sumi.Spacing.s3) {
                if !store.inboxItems.isEmpty || store.decideItems.isEmpty {
                    tabLabel(
                        title: L10n.tr("inbox.tab.inbox"),
                        count: store.unreadInboxCount,
                        urgent: store.urgentInboxCount > 0,
                        selected: activeTab == .inbox
                    ) {
                        selectedInboxItemID = nil
                        inboxTab = .inbox
                    }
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
                    Button {
                        store.openInboxLogs()
                    } label: {
                        Text(L10n.tr("inbox.logs"))
                            .font(Sumi.TypeScale.caption)
                            .foregroundStyle(logHovered ? Sumi.Colors.fgPrimary : Sumi.Colors.fgMuted)
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { logHovered = $0 }
                    .pointingHandCursor()
                    .animation(Sumi.Motion.hover, value: logHovered)
                }
            }
            .padding(.horizontal, Sumi.Spacing.s2)
            .padding(.top, 2)

            Group {
                if visibleItems.isEmpty {
                    Text(L10n.tr("inbox.empty"))
                        .font(Sumi.TypeScale.caption)
                        .foregroundStyle(Sumi.Colors.fgMuted)
                        .padding(.horizontal, Sumi.Spacing.s2)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    let shown = Array(visibleItems.prefix(24))
                    let listContent = VStack(spacing: 1) {
                        ForEach(shown) { item in
                            InboxRowView(
                                item: item,
                                onOpen: { store.openItem(item) },
                                onSelect: {
                                    selectedInboxItemID = item.id
                                },
                                onQuickApprove: {
                                    store.acknowledgeItem(item, status: .done, note: L10n.tr("inbox.action.approve"))
                                }
                            )
                        }
                        if visibleItems.count > shown.count,
                           let more = store.config.inbox?.moreURL,
                           let url = URL(string: more) {
                            Button {
                                NSWorkspace.shared.open(url)
                            } label: {
                                Text(L10n.tr("inbox.more", visibleItems.count - shown.count))
                                    .font(Sumi.TypeScale.caption)
                                    .foregroundStyle(Sumi.Colors.fgMuted)
                                    .padding(.horizontal, Sumi.Spacing.s2)
                                    .padding(.vertical, 6)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .pointingHandCursor()
                        }
                    }

                    if shown.count <= 4 {
                        listContent
                    } else {
                        ScrollView(.vertical, showsIndicators: true) {
                            listContent
                                .background(OverlayScrollerEnforcer())
                        }
                        .frame(height: 268)
                    }
                }
            }
            .frame(minHeight: inboxListMinHeight > 0 ? inboxListMinHeight : nil, alignment: .top)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height.rounded(.up)
            } action: { newHeight in
                if newHeight > inboxListMinHeight {
                    inboxListMinHeight = newHeight
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, 7)
        .padding(.bottom, 8)
    }

    private func tabLabel(title: String, count: Int, urgent: Bool, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .font(Sumi.TypeScale.footnote)
                    .foregroundStyle(selected ? Sumi.Colors.fgPrimary : Sumi.Colors.fgMuted)
                if count > 0 {
                    Text("\(count)")
                        .font(Sumi.TypeScale.captionMedium.monospacedDigit())
                        .foregroundStyle(urgent ? Sumi.Colors.danger : (selected ? Sumi.Colors.fgPrimary : Sumi.Colors.fgMuted))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            RoundedRectangle(cornerRadius: Sumi.Radius.xs, style: .continuous)
                                .fill(urgent ? Sumi.Colors.dangerSoft : (selected ? Sumi.Colors.surfaceRaised : Sumi.Colors.surfaceControl))
                        )
                }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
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
    let isWaking: Bool
    @ObservedObject var store: FleetStore
    let onEdit: () -> Void

    @State private var hovered = false
    @State private var sshHovered = false
    @State private var disconnectHovered = false

    var body: some View {
        HStack(spacing: Sumi.Spacing.inline) {
            Button {
                store.activateOrConnect(device)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: device.effectiveIcon)
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(state.isOnline ? Sumi.Colors.fgSecondary : Sumi.Colors.fgMuted)
                        .frame(width: 20, height: 20)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: Sumi.Spacing.s2) {
                            Text(device.name)
                                .font(Sumi.TypeScale.body)
                                .foregroundStyle(Sumi.Colors.fgPrimary)
                                .lineLimit(1)

                            if store.isConnected(device) {
                                SumiInlineBadge(text: L10n.tr("status.connected"), tone: .success)
                            } else if let ms = state.latencyMs {
                                let routePrefix = state.viaTunnel ? "\(state.reachableLabel ?? "tunnel") · " : ""
                                HStack(alignment: .firstTextBaseline, spacing: 4) {
                                    Circle()
                                        .fill(dotColor)
                                        .frame(width: 5, height: 5)
                                        .alignmentGuide(.firstTextBaseline) { d in
                                            d[VerticalAlignment.center] + 3.6
                                        }
                                    Text("\(routePrefix)\(ms) ms")
                                        .font(Sumi.TypeScale.caption.monospacedDigit())
                                        .foregroundStyle(Sumi.Colors.fgMuted)
                                        .lineLimit(1)
                                }
                            } else if !state.checking {
                                HStack(alignment: .firstTextBaseline, spacing: 4) {
                                    Circle()
                                        .fill(dotColor)
                                        .frame(width: 5, height: 5)
                                        .alignmentGuide(.firstTextBaseline) { d in
                                            d[VerticalAlignment.center] + 3.6
                                        }
                                    Text(store.onLocalNetwork ? L10n.tr("status.offline") : L10n.tr("status.remote"))
                                        .font(Sumi.TypeScale.caption)
                                        .foregroundStyle(Sumi.Colors.fgMuted)
                                        .lineLimit(1)
                                }
                            } else {
                                Circle()
                                    .fill(dotColor)
                                    .frame(width: 5, height: 5)
                                    .alignmentGuide(.firstTextBaseline) { d in
                                        d[VerticalAlignment.center] + 3.6
                                    }
                            }

                            if isWaking {
                                SumiInlineBadge(text: L10n.tr("status.waking"), tone: .warning)
                            } else if let lease {
                                let mins = max(1, lease.remainingSeconds() / 60)
                                SumiInlineBadge(text: L10n.tr("status.lease_short", mins), tone: .warning)
                                    .help(leaseTooltip(lease))
                            } else if let busy = runtimeStatus?.busyLabel, !busy.isEmpty {
                                SumiInlineBadge(text: busy, tone: .warning)
                            }

                            Spacer(minLength: 4)
                        }

                        Text(subtitleLine)
                            .font(Sumi.TypeScale.caption)
                            .foregroundStyle(Sumi.Colors.fgMuted)
                            .lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .help(rowHelpText)

            HStack(spacing: 4) {
                if store.isConnected(device) {
                    Button {
                        store.disconnectDevice(device)
                    } label: {
                        Text(L10n.tr("device.disconnect"))
                            .font(Sumi.TypeScale.captionMedium)
                            .foregroundStyle(Sumi.Colors.danger)
                            .padding(.horizontal, 8)
                            .frame(height: 22)
                            .background(
                                Capsule()
                                    .fill(disconnectHovered ? Sumi.Colors.dangerSoft : Sumi.Colors.surfaceControl)
                            )
                            .contentShape(Capsule())
                    }
                    .buttonStyle(SumiPressableStyle())
                    .onHover { disconnectHovered = $0 }
                    .pointingHandCursor()
                    .animation(Sumi.Motion.hover, value: disconnectHovered)
                    .help(L10n.tr("device.disconnect.help"))
                }

                if device.remote.kind != .sshOnly {
                    Button {
                        store.openSSH(device)
                    } label: {
                        Image(systemName: "terminal")
                            .font(.system(size: 11, weight: .regular))
                            .foregroundStyle(sshHovered ? Sumi.Colors.fgPrimary : Sumi.Colors.fgMuted)
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(sshHovered ? Sumi.Colors.surfaceRaised : .clear))
                            .contentShape(Circle())
                    }
                    .buttonStyle(SumiPressableStyle())
                    .onHover { sshHovered = $0 }
                    .pointingHandCursor()
                    .animation(Sumi.Motion.hover, value: sshHovered)
                    .help(L10n.tr("device.ssh.help", device.name))
                }
            }
        }
        .padding(.leading, Sumi.Spacing.s2)
        .padding(.trailing, 6)
        .padding(.vertical, 5)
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
            Button(L10n.tr("menu.copy_ssh")) { store.copySSHCommand(device) }
            if !state.isOnline, let mac = device.macAddress, !mac.isEmpty {
                Button(L10n.tr("menu.wake")) { store.wakeDevice(device) }
            }
            if lease != nil {
                Button(L10n.tr("menu.release_lease")) { store.releaseLease(for: device) }
            }
            Divider()
            Button(L10n.tr("menu.edit")) { onEdit() }
            Button(L10n.tr("menu.remove"), role: .destructive) { store.removeDevice(id: device.id) }
        }
    }

    private var subtitleLine: String {
        var parts: [String] = []
        if !device.subtitle.isEmpty {
            parts.append(device.subtitle)
        }
        if let lease {
            let shortHolder = compactHolder(lease.holder)
            if !shortHolder.isEmpty {
                parts.append(L10n.tr("device.lease_holder", shortHolder))
            }
        } else if let rt = runtimeStatus, let load = rt.load, let cores = rt.cores, cores > 0, load >= 1.5 {
            parts.append(L10n.tr("device.load", String(format: "%.1f", load), cores))
        }
        return parts.joined(separator: " · ")
    }

    private func compactHolder(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= 14 { return trimmed }
        return String(trimmed.prefix(12)) + "…"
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
    let onQuickApprove: () -> Void

    @State private var hovered = false
    @State private var trailingHovered = false

    var body: some View {
        HStack(alignment: .center, spacing: Sumi.Spacing.s2) {
            Button(action: onSelect) {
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
                                        .font(Sumi.TypeScale.captionMedium)
                                        .foregroundStyle(Sumi.Colors.success)
                                    if !metaLine.isEmpty {
                                        Text("·")
                                            .font(Sumi.TypeScale.caption)
                                            .foregroundStyle(Sumi.Colors.fgFaint)
                                            .accessibilityHidden(true)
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
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .help(L10n.tr("inbox.expand.help"))

            if item.source == "decide_cli" {
                Button(action: onQuickApprove) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(trailingHovered ? Sumi.Colors.success : Sumi.Colors.fgMuted)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(trailingHovered ? Sumi.Colors.successSoft : Sumi.Colors.surfaceControl))
                        .contentShape(Circle())
                }
                .buttonStyle(SumiPressableStyle())
                .onHover { trailingHovered = $0 }
                .pointingHandCursor()
                .help(L10n.tr("inbox.quick_approve.help"))
            } else if item.destinationURL != nil {
                Button(action: onOpen) {
                    Image(systemName: "link")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(trailingHovered ? Sumi.Colors.fgPrimary : Sumi.Colors.fgMuted)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(trailingHovered ? Sumi.Colors.surfaceRaised : .clear))
                        .contentShape(Circle())
                }
                .buttonStyle(SumiPressableStyle())
                .onHover { trailingHovered = $0 }
                .pointingHandCursor()
                .help(item.url ?? L10n.tr("inbox.open_link.help"))
            } else {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(hovered ? Sumi.Colors.fgSecondary : Sumi.Colors.fgFaint)
                    .frame(width: 22, height: 22)
            }
        }
        .padding(.horizontal, Sumi.Spacing.s2)
        .padding(.vertical, 6)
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

/// Self-sized detail panel inside the popover with balanced summary/note proportions,
/// Escape back navigation, and Cmd-Return quick submit.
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
                Button(action: onBack) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(L10n.tr("inbox.back"))
                            .font(Sumi.TypeScale.footnote)
                    }
                    .foregroundStyle(backHovered ? Sumi.Colors.fgPrimary : Sumi.Colors.fgMuted)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { backHovered = $0 }
                .pointingHandCursor()

                Spacer(minLength: 0)

                if item.destinationURL != nil {
                    Button(action: onOpen) {
                        Text(L10n.tr("inbox.action.open"))
                            .font(Sumi.TypeScale.footnote)
                            .foregroundStyle(Sumi.Colors.accent.opacity(openHovered ? 0.78 : 1.0))
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { openHovered = $0 }
                    .pointingHandCursor()
                }
            }
            .padding(.horizontal, 14)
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
                            .lineLimit(3)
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
                        .font(Sumi.TypeScale.footnoteRegular)
                        .foregroundStyle(Sumi.Colors.fgSecondary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    ViewThatFits(in: .vertical) {
                        summaryText
                        ScrollView(.vertical, showsIndicators: true) {
                            summaryText
                                .background(OverlayScrollerEnforcer())
                        }
                        .frame(height: 120)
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
                            .foregroundStyle(Sumi.Colors.fgMuted.opacity(0.7)),
                        axis: .vertical
                    )
                    .textFieldStyle(.plain)
                    .font(Sumi.TypeScale.footnoteRegular)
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
                        .strokeBorder(fieldFocused ? Sumi.Colors.accent.opacity(0.55) : Sumi.Colors.fieldBorder, lineWidth: 0.5)
                )
                .contentShape(Rectangle())
                .onTapGesture {
                    fieldFocused = true
                }

                actionBar
            }
            .padding(.horizontal, 14)
            .padding(.vertical, Sumi.Spacing.s3)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Sumi.Colors.paper)
        .background(
            Button("", action: submitPrimary)
                .keyboardShortcut(.return, modifiers: .command)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityRepresentation { EmptyView() }
        )
        .onChange(of: fieldFocused) { _, focused in
            if focused {
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    @ViewBuilder
    private var actionBar: some View {
        let trimmed = noteText.trimmingCharacters(in: .whitespacesAndNewlines)
        HStack(spacing: Sumi.Spacing.inline) {
            if item.source == "decide_cli" {
                SumiPillButton(title: L10n.tr("inbox.action.dismiss"), role: .cardNeutral) {
                    onAck(.drop, trimmed.isEmpty ? L10n.tr("inbox.action.dismiss") : trimmed)
                }
                Spacer(minLength: 0)
                SumiPillButton(title: L10n.tr("inbox.action.approve"), role: .success) {
                    onAck(.done, trimmed.isEmpty ? L10n.tr("inbox.action.approve") : trimmed)
                }
                if !trimmed.isEmpty {
                    SumiPillButton(title: L10n.tr("inbox.action.decide"), role: .commit) {
                        onAck(.decide, trimmed)
                    }
                }
            } else {
                Spacer(minLength: 0)
                if hasAgentHook {
                    SumiPillButton(
                        title: item.tier == .act ? L10n.tr("inbox.action.agent") : L10n.tr("inbox.action.agent_decide"),
                        role: .commit
                    ) {
                        onDispatchAgent(trimmed)
                    }
                } else if !trimmed.isEmpty {
                    SumiPillButton(title: L10n.tr("inbox.action.send"), role: .commit) {
                        onAck(.decide, trimmed)
                    }
                }
                SumiPillButton(title: L10n.tr("inbox.action.done"), role: .success) {
                    onAck(.done, trimmed)
                }
            }
        }
    }

    private func submitPrimary() {
        let trimmed = noteText.trimmingCharacters(in: .whitespacesAndNewlines)
        if item.source == "decide_cli" {
            if !trimmed.isEmpty {
                onAck(.decide, trimmed)
            } else {
                onAck(.done, L10n.tr("inbox.action.approve"))
            }
        } else if hasAgentHook {
            onDispatchAgent(trimmed)
        } else if !trimmed.isEmpty {
            onAck(.decide, trimmed)
        } else {
            onAck(.done, "")
        }
    }

    private var dotColor: Color {
        if item.status == .inProgress { return Sumi.Colors.success }
        return item.tier == .act ? Sumi.Colors.danger : Sumi.Colors.warning
    }
}

/// Keeps SwiftUI's `MenuBarExtra(.window)` hosting NSWindow tightly sized to the content height
/// whenever sections expand or collapse, anchored to the top edge below the menu bar.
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
