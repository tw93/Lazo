import AppKit
import SwiftUI

enum Sumi {
    enum Colors {
        // Warm paper adaptive palette
        static let paper = pair(light: 0xFDFCF9, dark: 0x1E1D1B)
        static let drawerGround = pair(light: 0xF5F3ED, dark: 0x252421)
        static let raised = pair(light: 0xFFFFFF, dark: 0x1B1A18)
        static let cardButton = pair(light: 0xFFFFFF, dark: 0x353330)
        static let cardButtonHover = pair(light: 0xF0EEE8, dark: 0x3F3D39)

        // Warm ink ladder
        static let fgPrimary = pair(light: 0x363433, dark: 0xE9E6DF)
        static let fgSecondary = pair(light: 0x504E49, dark: 0xB5B1A7)
        static let fgMuted = pair(light: 0x6B6A64, dark: 0x8E8B83)
        static let fgFaint = pair(light: 0xBAB6AF, dark: 0xECEAE5, darkAlpha: 0.26)

        // Surfaces & 0.5pt structural hairlines
        static let surfaceControl = pair(light: 0x363433, lightAlpha: 0.05, dark: 0xECEAE5, darkAlpha: 0.06)
        static let surfaceRaised = pair(light: 0x363433, lightAlpha: 0.085, dark: 0xECEAE5, darkAlpha: 0.10)
        static let hairline = pair(light: 0x363433, lightAlpha: 0.095, dark: 0xECEAE5, darkAlpha: 0.10)
        static let fieldBorder = pair(light: 0x363433, lightAlpha: 0.14, dark: 0xECEAE5, darkAlpha: 0.14)

        // Semantic hues
        static let accent = pair(light: 0x2C6E77, dark: 0x8CC3C9)
        static let success = pair(light: 0x1C5D33, dark: 0x54C59F)
        static let successSoft = pair(light: 0x1C5D33, lightAlpha: 0.10, dark: 0x54C59F, darkAlpha: 0.14)
        static let warning = pair(light: 0xC47A1E, dark: 0xE6B15C)
        static let danger = pair(light: 0xA8322F, dark: 0xE59088)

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
        static let drawer = Animation.easeOut(duration: 0.20)
        static let standard = Animation.easeOut(duration: 0.22)
    }

    enum TypeScale {
        static let title = Font.system(size: 13.5, weight: .semibold)
        static let body = Font.system(size: 13, weight: .medium)
        static let footnote = Font.system(size: 12, weight: .medium)
        static let caption = Font.system(size: 11.5, weight: .regular)
        static let captionMedium = Font.system(size: 11.5, weight: .medium)
        static let micro = Font.system(size: 10.5, weight: .medium)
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

struct FooterToggle: View {
    let icon: String
    let label: String
    let active: Bool
    let helpText: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(active ? Sumi.Colors.success : Sumi.Colors.fgMuted)
            Text(label)
                .font(Sumi.TypeScale.caption)
                .foregroundStyle(active ? Sumi.Colors.fgPrimary : (hovered ? Sumi.Colors.fgSecondary : Sumi.Colors.fgMuted))
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .pointingHandCursor()
        .onTapGesture(perform: action)
        .animation(Sumi.Motion.hover, value: hovered)
        .help(helpText)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, action)
    }
}

struct FooterLink: View {
    let label: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Text(label)
            .font(Sumi.TypeScale.caption)
            .foregroundStyle(hovered ? Sumi.Colors.fgPrimary : Sumi.Colors.fgMuted)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .pointingHandCursor()
            .onTapGesture(perform: action)
            .animation(Sumi.Motion.hover, value: hovered)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, action)
    }
}

struct SumiPillButton: View {
    enum Role {
        case commit
        case neutral
        case cardNeutral
        case success
    }

    let title: String
    let role: Role
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Text(title)
            .font(Sumi.TypeScale.captionMedium)
            .foregroundStyle(foreground)
            .padding(.horizontal, 11)
            .frame(height: 26)
            .background(Capsule().fill(background))
            .overlay(
                Capsule()
                    .strokeBorder(borderColor, lineWidth: 0.5)
            )
            .contentShape(Capsule())
            .onHover { hovered = $0 }
            .pointingHandCursor()
            .onTapGesture(perform: action)
            .animation(Sumi.Motion.hover, value: hovered)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, action)
    }

    private var foreground: Color {
        switch role {
        case .commit: return Sumi.Colors.commitInk
        case .neutral, .cardNeutral: return hovered ? Sumi.Colors.fgPrimary : Sumi.Colors.fgSecondary
        case .success: return Sumi.Colors.success
        }
    }

    private var background: Color {
        switch role {
        case .commit: return hovered ? Sumi.Colors.commitFill.opacity(0.86) : Sumi.Colors.commitFill
        case .neutral: return hovered ? Sumi.Colors.surfaceRaised : Sumi.Colors.surfaceControl
        case .cardNeutral: return hovered ? Sumi.Colors.cardButtonHover : Sumi.Colors.cardButton
        case .success: return Sumi.Colors.successSoft.opacity(hovered ? 1.5 : 1.0)
        }
    }

    private var borderColor: Color {
        if case .cardNeutral = role { return Sumi.Colors.hairline }
        return .clear
    }
}
