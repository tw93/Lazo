import AppKit
import SwiftUI

enum Sumi {
    enum Colors {
        // Warm paper adaptive palette (elevated surfaces stay lighter than paper in dark mode)
        static let paper = pair(light: 0xFDFCF9, dark: 0x1E1D1B)
        static let drawerGround = pair(light: 0xF5F3ED, dark: 0x242320)
        static let raised = pair(light: 0xFFFFFF, dark: 0x2B2926)
        static let cardButton = pair(light: 0xFFFFFF, dark: 0x33312E)
        static let cardButtonHover = pair(light: 0xF0EEE8, dark: 0x3E3C38)

        // Warm ink ladder (fgPrimary / fgSecondary / fgMuted all clear 4.5:1 on every ground; fgFaint is decorative only)
        static let fgPrimary = pair(light: 0x363433, dark: 0xECEAE4)
        static let fgSecondary = pair(light: 0x504E49, dark: 0xBDB9AF)
        static let fgMuted = pair(light: 0x6E6B65, dark: 0x9A968D)
        static let fgFaint = pair(light: 0xBAB6AF, dark: 0xECEAE5, darkAlpha: 0.26)

        // Surfaces & 0.5pt structural hairlines
        static let surfaceControl = pair(light: 0x363433, lightAlpha: 0.05, dark: 0xECEAE5, darkAlpha: 0.065)
        static let surfaceRaised = pair(light: 0x363433, lightAlpha: 0.09, dark: 0xECEAE5, darkAlpha: 0.11)
        static let hairline = pair(light: 0x363433, lightAlpha: 0.09, dark: 0xECEAE5, darkAlpha: 0.10)
        static let fieldBorder = pair(light: 0x363433, lightAlpha: 0.14, dark: 0xECEAE5, darkAlpha: 0.16)

        // Semantic hues
        static let accent = pair(light: 0x2C6E77, dark: 0x8CC3C9)
        static let success = pair(light: 0x1C5D33, dark: 0x54C59F)
        static let successSoft = pair(light: 0x1C5D33, lightAlpha: 0.10, dark: 0x54C59F, darkAlpha: 0.14)
        static let warning = pair(light: 0xB06B14, dark: 0xE6B15C)
        static let warningSoft = pair(light: 0xC47A1E, lightAlpha: 0.11, dark: 0xE6B15C, darkAlpha: 0.15)
        static let danger = pair(light: 0xA8322F, dark: 0xE59088)
        static let dangerSoft = pair(light: 0xA8322F, lightAlpha: 0.10, dark: 0xE59088, darkAlpha: 0.14)

        static let commitFill = fgPrimary
        static let commitInk = paper

        private static func pair(
            light: UInt32,
            lightAlpha: CGFloat = 1.0,
            dark: UInt32,
            darkAlpha: CGFloat = 1.0
        ) -> Color {
            Color(nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let rgb = isDark ? dark : light
                let a = isDark ? darkAlpha : lightAlpha
                return NSColor(
                    srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255.0,
                    green: CGFloat((rgb >> 8) & 0xFF) / 255.0,
                    blue: CGFloat(rgb & 0xFF) / 255.0,
                    alpha: a
                )
            })
        }
    }

    enum Spacing {
        static let s1: CGFloat = 4
        static let inline: CGFloat = 6
        static let s2: CGFloat = 8
        static let s3: CGFloat = 12
        static let s4: CGFloat = 16
    }

    enum Radius {
        static let xs: CGFloat = 4
        static let s: CGFloat = 6
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
    }

    enum Motion {
        static let hover = Animation.easeOut(duration: 0.12)
        static let standard = Animation.easeOut(duration: 0.22)
    }

    // Four-rung type ladder (13.5 / 13 / 12 / 11); weight and color carry hierarchy.
    enum TypeScale {
        static let title = Font.system(size: 13.5, weight: .semibold)
        static let body = Font.system(size: 13, weight: .medium)
        static let footnote = Font.system(size: 12, weight: .medium)
        static let footnoteRegular = Font.system(size: 12, weight: .regular)
        static let caption = Font.system(size: 11, weight: .regular)
        static let captionMedium = Font.system(size: 11, weight: .medium)
    }
}

extension View {
    func pointingHandCursor(_ enabled: Bool = true) -> some View {
        pointerStyle(enabled ? .link : nil)
    }

    func defaultPointerRoot() -> some View {
        pointerStyle(.default)
    }
}

/// Checks whether the active AppKit text input client is currently composing CJK/IME text
/// so Escape never discards an overlay while the input method owns the key.
@MainActor
enum IMEGuard {
    static var isComposing: Bool {
        guard let responder = NSApp.keyWindow?.firstResponder as? NSTextInputClient else {
            return false
        }
        return responder.hasMarkedText()
    }
}

/// Restrained Sumi press feedback (`0.97` scale + `0.90` opacity in `0.12s` ease-out).
struct SumiPressableStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1.0)
            .opacity(configuration.isPressed ? (reduceMotion ? 0.72 : 0.90) : 1.0)
            .animation(Sumi.Motion.hover, value: configuration.isPressed)
    }
}

/// Enforces thin overlay scrollbars on the enclosing NSScrollView unless macOS is set to Always.
struct OverlayScrollerEnforcer: NSViewRepresentable {
    func makeNSView(context: Context) -> EnforcerView {
        EnforcerView()
    }

    func updateNSView(_ nsView: EnforcerView, context: Context) {
        nsView.applyIfNeeded()
    }

    final class EnforcerView: NSView {
        private var observer: NSObjectProtocol?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil, let observer {
                NotificationCenter.default.removeObserver(observer)
                self.observer = nil
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyIfNeeded()
            if window != nil && observer == nil {
                observer = NotificationCenter.default.addObserver(
                    forName: NSScroller.preferredScrollerStyleDidChangeNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        self?.applyIfNeeded()
                    }
                }
            }
        }

        @MainActor
        func applyIfNeeded() {
            guard let sv = enclosingScrollView else { return }
            let wantLegacy = NSScroller.preferredScrollerStyle == .legacy
            let style: NSScroller.Style = wantLegacy ? .legacy : .overlay
            if sv.scrollerStyle != style {
                sv.scrollerStyle = style
            }
            sv.autohidesScrollers = !wantLegacy
        }
    }
}

struct SumiIconButton: View {
    let systemName: String
    let active: Bool
    let spinning: Bool
    let helpText: String
    let action: () -> Void

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        systemName: String,
        active: Bool = false,
        spinning: Bool = false,
        helpText: String,
        action: @escaping () -> Void
    ) {
        self.systemName = systemName
        self.active = active
        self.spinning = spinning
        self.helpText = helpText
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(foreground)
                .rotationEffect(.degrees(spinning && !reduceMotion ? 360 : 0))
                .animation(
                    spinning && !reduceMotion
                        ? .linear(duration: 0.9).repeatForever(autoreverses: false)
                        : .default,
                    value: spinning
                )
                .frame(width: 24, height: 24)
                .background(
                    Circle()
                        .fill(hovered || active ? Sumi.Colors.surfaceControl : .clear)
                )
                .contentShape(Circle())
        }
        .buttonStyle(SumiPressableStyle())
        .onHover { hovered = $0 }
        .pointingHandCursor()
        .animation(Sumi.Motion.hover, value: hovered)
        .help(helpText)
    }

    private var foreground: Color {
        if spinning { return Sumi.Colors.accent }
        return (hovered || active) ? Sumi.Colors.fgPrimary : Sumi.Colors.fgMuted
    }
}

struct SumiInlineBadge: View {
    enum Tone {
        case neutral
        case success
        case warning
        case danger
    }

    let text: String
    let tone: Tone

    var body: some View {
        Text(text)
            .font(Sumi.TypeScale.captionMedium)
            .foregroundStyle(foreground)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(
                RoundedRectangle(cornerRadius: Sumi.Radius.xs, style: .continuous)
                    .fill(background)
            )
    }

    private var foreground: Color {
        switch tone {
        case .neutral: return Sumi.Colors.fgMuted
        case .success: return Sumi.Colors.success
        case .warning: return Sumi.Colors.warning
        case .danger: return Sumi.Colors.danger
        }
    }

    private var background: Color {
        switch tone {
        case .neutral: return Sumi.Colors.surfaceControl
        case .success: return Sumi.Colors.successSoft
        case .warning: return Sumi.Colors.warningSoft
        case .danger: return Sumi.Colors.dangerSoft
        }
    }
}

struct SumiPillButton: View {
    enum Role {
        case commit
        case neutral
        case cardNeutral
        case success
        case danger
    }

    let title: String
    let role: Role
    let enabled: Bool
    let action: () -> Void
    @State private var hovered = false

    init(title: String, role: Role, enabled: Bool = true, action: @escaping () -> Void) {
        self.title = title
        self.role = role
        self.enabled = enabled
        self.action = action
    }

    var body: some View {
        Button {
            guard enabled else { return }
            action()
        } label: {
            Text(title)
                .font(Sumi.TypeScale.footnote)
                .foregroundStyle(foreground)
                .padding(.horizontal, 12)
                .frame(height: 26)
                .background(Capsule().fill(background))
                .overlay(
                    Capsule()
                        .strokeBorder(borderColor, lineWidth: 0.5)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(SumiPressableStyle())
        .disabled(!enabled)
        .onHover { hovered = $0 }
        .pointingHandCursor(enabled)
        .animation(Sumi.Motion.hover, value: hovered)
    }

    private var foreground: Color {
        if !enabled { return Sumi.Colors.fgMuted }
        switch role {
        case .commit: return Sumi.Colors.commitInk
        case .neutral, .cardNeutral: return hovered ? Sumi.Colors.fgPrimary : Sumi.Colors.fgSecondary
        case .success: return Sumi.Colors.success
        case .danger: return Sumi.Colors.danger
        }
    }

    private var background: Color {
        if !enabled { return Sumi.Colors.surfaceControl }
        switch role {
        case .commit: return hovered ? Sumi.Colors.commitFill.opacity(0.86) : Sumi.Colors.commitFill
        case .neutral: return hovered ? Sumi.Colors.surfaceRaised : Sumi.Colors.surfaceControl
        case .cardNeutral: return hovered ? Sumi.Colors.cardButtonHover : Sumi.Colors.cardButton
        case .success: return Sumi.Colors.successSoft.opacity(hovered ? 1.45 : 1.0)
        case .danger: return Sumi.Colors.dangerSoft.opacity(hovered ? 1.45 : 1.0)
        }
    }

    private var borderColor: Color {
        if !enabled { return .clear }
        if case .cardNeutral = role { return Sumi.Colors.hairline }
        return .clear
    }
}

struct SumiMenuRow: View {
    let icon: String
    let title: String
    let checked: Bool?
    let destructive: Bool
    let action: () -> Void

    @State private var hovered = false

    init(
        icon: String,
        title: String,
        checked: Bool? = nil,
        destructive: Bool = false,
        action: @escaping () -> Void
    ) {
        self.icon = icon
        self.title = title
        self.checked = checked
        self.destructive = destructive
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: Sumi.Spacing.s2) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(destructive ? Sumi.Colors.danger : Sumi.Colors.fgMuted)
                    .frame(width: 14)
                Text(title)
                    .font(Sumi.TypeScale.footnote)
                    .foregroundStyle(destructive ? Sumi.Colors.danger : Sumi.Colors.fgPrimary)
                Spacer(minLength: Sumi.Spacing.s2)
                if let checked {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(checked ? Sumi.Colors.success : .clear)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: Sumi.Radius.s, style: .continuous)
                    .fill(hovered ? Sumi.Colors.surfaceRaised : .clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: Sumi.Radius.s, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .pointingHandCursor()
        .animation(Sumi.Motion.hover, value: hovered)
    }
}
