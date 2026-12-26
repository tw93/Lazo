import AppKit
import LazoCore
import SwiftUI

struct DiscoverListView: View {
    @ObservedObject var store: FleetStore
    let showHeader: Bool
    let onSwitchToManual: () -> Void
    let onDone: () -> Void

    @State private var selectedIDs: Set<String> = []

    private var availableHosts: [DiscoveredHost] {
        store.discoveredHosts.filter { !store.isAlreadyConfigured($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Sumi.Spacing.s2) {
            if showHeader {
                HStack {
                    Text(L10n.tr("discover.title"))
                        .font(Sumi.TypeScale.footnote)
                        .foregroundStyle(Sumi.Colors.fgPrimary)
                    Spacer()
                    if store.isDiscovering {
                        Text(L10n.tr("empty.scanning"))
                            .font(Sumi.TypeScale.caption)
                            .foregroundStyle(Sumi.Colors.fgMuted)
                    } else {
                        Button {
                            store.scanForDevices()
                        } label: {
                            Text(L10n.tr("discover.rescan"))
                                .font(Sumi.TypeScale.captionMedium)
                                .foregroundStyle(Sumi.Colors.accent)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                    }
                }
            }

            if store.isDiscovering && availableHosts.isEmpty {
                HStack(spacing: Sumi.Spacing.s2) {
                    ProgressView()
                        .controlSize(.small)
                    Text(L10n.tr("discover.scanning_hint"))
                        .font(Sumi.TypeScale.caption)
                        .foregroundStyle(Sumi.Colors.fgMuted)
                }
                .padding(.vertical, 8)
            } else if availableHosts.isEmpty {
                Text(store.hasCompletedInitialScan ? L10n.tr("discover.none_found") : L10n.tr("empty.body"))
                    .font(Sumi.TypeScale.caption)
                    .foregroundStyle(Sumi.Colors.fgMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 4)
            } else {
                VStack(spacing: 3) {
                    ForEach(availableHosts.prefix(8)) { host in
                        DiscoverRow(
                            host: host,
                            selected: selectedIDs.contains(host.id)
                        ) {
                            if selectedIDs.contains(host.id) {
                                selectedIDs.remove(host.id)
                            } else {
                                selectedIDs.insert(host.id)
                            }
                        }
                    }
                }
            }

            HStack(spacing: Sumi.Spacing.inline) {
                SumiPillButton(title: L10n.tr("discover.add_manual"), role: .cardNeutral) {
                    onSwitchToManual()
                }
                Spacer(minLength: 0)
                if !availableHosts.isEmpty {
                    let chosen = availableHosts.filter { selectedIDs.contains($0.id) }
                    SumiPillButton(
                        title: L10n.tr("discover.add_selected", chosen.count),
                        role: .commit,
                        enabled: !chosen.isEmpty
                    ) {
                        store.addDiscoveredHosts(chosen)
                        selectedIDs.removeAll()
                        onDone()
                    }
                } else if !store.isDiscovering {
                    SumiPillButton(title: L10n.tr("empty.scan"), role: .commit) {
                        store.scanForDevices()
                    }
                }
            }
            .padding(.top, 2)
        }
        .onChange(of: store.discoveredHosts) { _, _ in
            for h in availableHosts {
                selectedIDs.insert(h.id)
            }
        }
        .onAppear {
            for h in availableHosts {
                selectedIDs.insert(h.id)
            }
            if !store.hasCompletedInitialScan && !store.isDiscovering {
                store.scanForDevices()
            }
        }
    }
}

private struct DiscoverRow: View {
    let host: DiscoveredHost
    let selected: Bool
    let onToggle: () -> Void
    @State private var hovered = false

    private var kindBadge: String {
        if host.services.contains("_rdp._tcp") || host.osHint == "windows" { return "RDP" }
        if host.services.contains("_rfb._tcp") || host.osHint == "macos" { return "Mac" }
        if host.source == "tailscale" { return "Tailscale" }
        return "SSH"
    }

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 8) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(selected ? Sumi.Colors.accent : Sumi.Colors.fgFaint)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(host.name)
                            .font(Sumi.TypeScale.footnote)
                            .foregroundStyle(Sumi.Colors.fgPrimary)
                            .lineLimit(1)
                        SumiInlineBadge(text: kindBadge, tone: .neutral)
                    }
                    Text(host.address)
                        .font(Sumi.TypeScale.caption.monospacedDigit())
                        .foregroundStyle(Sumi.Colors.fgMuted)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: Sumi.Radius.sm, style: .continuous)
                    .fill(hovered ? Sumi.Colors.surfaceControl : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .pointingHandCursor()
        .animation(Sumi.Motion.hover, value: hovered)
    }
}

struct DeviceFormView: View {
    let editing: DeviceConfig?
    let onCancel: () -> Void
    let onDelete: (() -> Void)?
    let onSave: (DeviceConfig) -> Void

    @State private var name: String
    @State private var address: String
    @State private var kind: RemoteKind
    @State private var username: String
    @State private var subtitle: String
    @State private var constraints: String
    @State private var confirmingDelete = false
    @FocusState private var nameFocused: Bool

    init(
        editing: DeviceConfig? = nil,
        onCancel: @escaping () -> Void,
        onDelete: (() -> Void)? = nil,
        onSave: @escaping (DeviceConfig) -> Void
    ) {
        self.editing = editing
        self.onCancel = onCancel
        self.onDelete = onDelete
        self.onSave = onSave
        _name = State(initialValue: editing?.name ?? "")
        _address = State(initialValue: editing?.hosts.first?.address ?? "")
        _kind = State(initialValue: editing?.remote.kind ?? .macScreen)
        _username = State(initialValue: editing?.remote.username ?? editing?.ssh?.user ?? NSUserName())
        _subtitle = State(initialValue: editing?.subtitle ?? "")
        _constraints = State(initialValue: editing?.constraints ?? "")
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(editing == nil ? L10n.tr("form.add_title") : L10n.tr("form.edit_title"))
                .font(Sumi.TypeScale.footnote)
                .foregroundStyle(Sumi.Colors.fgPrimary)

            HStack(spacing: 4) {
                kindPill(L10n.tr("form.kind.mac"), value: .macScreen)
                kindPill(L10n.tr("form.kind.rdp"), value: .windowsRDP)
                kindPill(L10n.tr("form.kind.ssh"), value: .sshOnly)
            }

            formField(L10n.tr("form.name"), text: $name, placeholder: "Mac mini")
                .focused($nameFocused)
            formField(L10n.tr("form.host"), text: $address, placeholder: "192.0.2.20 / mac-mini.local")
            formField(L10n.tr("form.user"), text: $username, placeholder: NSUserName())
            formField(L10n.tr("form.subtitle"), text: $subtitle, placeholder: L10n.tr("form.subtitle_placeholder"))
            formField(L10n.tr("form.constraints"), text: $constraints, placeholder: L10n.tr("form.constraints_placeholder"))

            HStack(spacing: Sumi.Spacing.inline) {
                if let onDelete {
                    if confirmingDelete {
                        SumiPillButton(title: L10n.tr("form.delete_confirm"), role: .danger) {
                            onDelete()
                        }
                    } else {
                        SumiPillButton(title: L10n.tr("form.delete"), role: .cardNeutral) {
                            confirmingDelete = true
                        }
                    }
                }
                Spacer(minLength: 0)
                SumiPillButton(title: L10n.tr("form.cancel"), role: .cardNeutral) {
                    confirmingDelete = false
                    onCancel()
                }
                SumiPillButton(title: L10n.tr("form.save"), role: .commit, enabled: canSave) {
                    onSave(buildDeviceConfig())
                }
            }
            .padding(.top, 2)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: Sumi.Radius.md, style: .continuous)
                .fill(Sumi.Colors.drawerGround)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Sumi.Radius.md, style: .continuous)
                .strokeBorder(Sumi.Colors.hairline, lineWidth: 0.5)
        )
        .background(
            Button("") {
                guard canSave else { return }
                onSave(buildDeviceConfig())
            }
            .keyboardShortcut(.return, modifiers: .command)
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityRepresentation { EmptyView() }
        )
        .onAppear {
            NSApp.activate(ignoringOtherApps: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                nameFocused = true
            }
        }
    }

    private func kindPill(_ title: String, value: RemoteKind) -> some View {
        let active = (kind == value)
        return Button {
            kind = value
        } label: {
            Text(title)
                .font(Sumi.TypeScale.captionMedium)
                .foregroundStyle(active ? Sumi.Colors.commitInk : Sumi.Colors.fgSecondary)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(Capsule().fill(active ? Sumi.Colors.commitFill : Sumi.Colors.cardButton))
                .overlay(Capsule().strokeBorder(active ? .clear : Sumi.Colors.hairline, lineWidth: 0.5))
                .contentShape(Capsule())
        }
        .buttonStyle(SumiPressableStyle())
        .pointingHandCursor()
    }

    private func formField(_ label: String, text: Binding<String>, placeholder: String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(Sumi.TypeScale.caption)
                .foregroundStyle(Sumi.Colors.fgMuted)
                .frame(width: 64, alignment: .leading)
                .lineLimit(1)
            TextField("", text: text, prompt: Text(placeholder).foregroundStyle(Sumi.Colors.fgMuted.opacity(0.65)))
                .textFieldStyle(.plain)
                .font(Sumi.TypeScale.footnoteRegular)
                .foregroundStyle(Sumi.Colors.fgPrimary)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: Sumi.Radius.s, style: .continuous)
                        .fill(Sumi.Colors.raised)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Sumi.Radius.s, style: .continuous)
                        .strokeBorder(Sumi.Colors.fieldBorder, lineWidth: 0.5)
                )
        }
    }

    private func buildDeviceConfig() -> DeviceConfig {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAddr = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSub = subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanConstraints = constraints.trimmingCharacters(in: .whitespacesAndNewlines)
        let defaultSub: String = {
            switch kind {
            case .macScreen: return "macOS · Screen Sharing"
            case .windowsRDP: return "Windows · RDP"
            case .sshOnly: return "SSH"
            }
        }()
        let port: UInt16 = (kind == .macScreen) ? 5900 : (kind == .windowsRDP ? 3389 : 22)

        var hosts = editing?.hosts ?? []
        if hosts.isEmpty {
            hosts = [HostEndpoint(label: "lan", address: cleanAddr, port: kind == .windowsRDP ? 3389 : 22)]
        } else {
            hosts[0].address = cleanAddr
        }

        var remote = editing?.remote ?? RemoteConfig(kind: kind)
        remote.kind = kind
        remote.username = cleanUser.isEmpty ? nil : cleanUser
        if editing?.remote.kind != kind {
            remote.port = port
            remote.screenSharingMode = (kind == .macScreen) ? .highPerf : nil
            remote.rdpScalePercent = (kind == .windowsRDP) ? 200 : nil
        }

        var ssh = editing?.ssh ?? SSHConfig()
        if !cleanUser.isEmpty { ssh.user = cleanUser }

        return DeviceConfig(
            id: editing?.id ?? DeviceDiscovery.slugify(cleanName),
            name: cleanName,
            subtitle: cleanSub.isEmpty ? defaultSub : cleanSub,
            icon: editing?.icon ?? DeviceDiscovery.inferIcon(name: cleanName, kind: kind),
            hosts: hosts,
            leaseNames: editing?.leaseNames,
            leaseGroup: editing?.leaseGroup,
            capabilities: editing?.capabilities ?? (kind == .macScreen ? ["macos", "screen-sharing"] : (kind == .windowsRDP ? ["windows", "rdp"] : ["ssh"])),
            constraints: cleanConstraints.isEmpty ? nil : cleanConstraints,
            macAddress: editing?.macAddress,
            remote: remote,
            ssh: ssh,
            verify: editing?.verify,
            phone: editing?.phone,
            probeCommand: editing?.probeCommand,
            readOnly: editing?.readOnly
        )
    }
}
