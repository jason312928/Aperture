import AppKit
import SwiftUI

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255,
                  blue: Double(hex & 255) / 255, opacity: alpha)
    }
}

enum Appearance {
    private static func adaptiveColor(_ light: UInt32, _ dark: UInt32, alpha: Double = 1) -> NSColor {
        NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return solidColor(value, alpha: alpha)
        }
    }

    private static func solidColor(_ value: UInt32, alpha: Double = 1) -> NSColor {
        NSColor(srgbRed: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255,
                blue: Double(value & 255) / 255, alpha: alpha)
    }

    static func inkValue(dark: Bool) -> UInt32 { dark ? 0xeeeaf0 : 0x171719 }
    private static func mutedValue(dark: Bool) -> UInt32 { dark ? 0xaaa6ae : 0x52565e }

    static func canvasValue(dark: Bool) -> UInt32 { dark ? 0x202023 : 0xffffff }
    static func nativeMuted(dark: Bool) -> NSColor { solidColor(mutedValue(dark: dark)) }

    private static func adaptive(_ light: UInt32, _ dark: UInt32, alpha: Double = 1) -> Color {
        Color(nsColor: adaptiveColor(light, dark, alpha: alpha))
    }

    static let canvasColor = adaptiveColor(canvasValue(dark: false), canvasValue(dark: true))
    static let canvas = Color(nsColor: canvasColor)
    static let ink = adaptive(inkValue(dark: false), inkValue(dark: true))
    static let muted = adaptive(mutedValue(dark: false), mutedValue(dark: true))
    static let line = adaptive(0x252933, 0xe8dfed, alpha: 0.14)
    static let edge = adaptive(0x383e49, 0xe6ddea, alpha: 0.10)
    static let surface = adaptive(0xfcfdff, 0x37363b, alpha: 0.40)
    static let raised = adaptive(0xf4f6fa, 0x2b292e)
    static let selected = adaptive(0xffffff, 0x55505a, alpha: 0.61)
    static let field = adaptive(0xf7f9fd, 0x353239, alpha: 0.54)
    static let panel = adaptive(0xedf0f3, 0x312e34, alpha: 0.88)
    static let backdrop = adaptive(0x18212e, 0x000000, alpha: 0.16)
    static let danger = adaptive(0x9b3544, 0xffbac0)
    static let pulse = adaptive(0xa73991, 0xd58bc2)
    static let modal = adaptive(0xfbfbfc, 0x29272c)
    static let modalFooter = adaptive(0xf6f7f8, 0x242226)
    static let connectionBackground = adaptive(0xf2f3f5, 0x242226)
    static let connectionSelected = adaptive(0xe0e2e6, 0x3d3942)
    static let messageBubble = adaptive(0xf3f3f4, 0x323035)
    static let errorFill = adaptive(0xf9eef0, 0x402d35)
    static let noticeFill = adaptive(0xeff2f4, 0x353138)
    static let hover = adaptive(0x242a33, 0xf7edf5, alpha: 0.064)
    static let primary = adaptive(0x26272b, 0xe1d6df)
    static let primaryHover = adaptive(0x303136, 0xf0e7ef)
    static let primaryLabel = adaptive(0xfbfbfc, 0x29252b)
    static let chart = adaptive(0x7f637e, 0xc6a4c2)
    static let chartTrack = adaptive(0xece9ed, 0x36323a)
    static let profileOverview = adaptive(0xf5f2f6, 0x302c33)
    static let profileCalendar = adaptive(0xf7f6f8, 0x252328)
    static let profilePeriodSelected = adaptive(0xffffff, 0x514852)
    static let composerDrop = adaptive(0xf9fafb, 0x2b292e)
    static let composerOutline = adaptive(0x27272a, 0xe6ddea, alpha: 0.14)
    static let composerFocusedOutline = adaptive(0x27272a, 0xe6ddea, alpha: 0.23)
    static let composerHalo = adaptive(0x27272a, 0xe6ddea, alpha: 0.063)
    static let attachmentRemove = adaptive(0xf9f9fb, 0x29272c)
    static let attachmentRemoveOutline = adaptive(0xe4e6ec, 0x514955)
    static let attachmentTextBackground = adaptive(0xffffff, 0x202023, alpha: 0.47)
    static let opaquePanel = adaptive(0xeceef2, 0x312e34)

    static func glass(hover: Bool) -> Color {
        adaptive(0xf9fafb, 0x302e33, alpha: hover ? 0.91 : 0.55)
    }

    static func attachmentGlass(hover: Bool) -> Color {
        adaptive(hover ? 0xfcfdff : 0xf8f9fb, 0x302e33, alpha: hover ? 0.89 : 0.58)
    }

    static let graphite = Color(hex: 0x39393c)
    static let sidebarInk = Color(hex: 0xf4f1f1)
    static let sidebarMuted = Color(hex: 0xc7c1c6)
    static let sidebarLine = Color(hex: 0xf7edf5, alpha: 0.14)
    static let sidebarHover = Color(hex: 0xf7edf5, alpha: 0.08)
    static let sidebarSelected = Color(hex: 0xf7edf5, alpha: 0.17)
    static let sidebarField = Color(hex: 0x1c191d, alpha: 0.35)

    static let enter = Animation.timingCurve(0.22, 1, 0.36, 1, duration: 0.26)
    static let slide = Animation.timingCurve(0.42, 0, 0.22, 1, duration: 0.32)
    static let fade = Animation.timingCurve(0.22, 1, 0.36, 1, duration: 0.24)
    static let composer = Animation.smooth(duration: 0.20)
    static let quick = Animation.easeOut(duration: 0.15)
    static let spring = Animation.interpolatingSpring(mass: 0.85, stiffness: 430, damping: 36)

    static func transition(x: CGFloat = 0, y: CGFloat = 0, scale: CGFloat = 1, anchor: UnitPoint = .center)
        -> AnyTransition {
        .asymmetric(
            insertion: .offset(x: x, y: y).combined(with: .scale(scale: scale, anchor: anchor)).combined(with: .opacity),
            removal: .offset(x: x, y: y).combined(with: .scale(scale: scale, anchor: anchor))
                .combined(with: .opacity).animation(quick)
        )
    }
}

struct ApertureMark: View {
    var size: CGFloat = 21

    var body: some View {
        Path { mark in
            let diameter = size * 0.49
            for center in [CGPoint(x: 0.50, y: 0.30), CGPoint(x: 0.29, y: 0.70), CGPoint(x: 0.71, y: 0.70)] {
                mark.addEllipse(in: CGRect(x: center.x * size - diameter / 2, y: center.y * size - diameter / 2,
                                           width: diameter, height: diameter))
            }
        }
        .stroke(lineWidth: size * 0.08)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct ApertureButtonStyle: ButtonStyle {
    enum Tone { case plain, glass, outline, muted, primary, danger }
    var tone: Tone = .plain
    var dark = false
    var radius: CGFloat = 9
    var enabledOpacity = 0.48

    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(style: self, configuration: configuration)
    }

    private struct StyledLabel: View {
        let style: ApertureButtonStyle
        let configuration: Configuration
        @AperturePalette private var palette
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hover = false

        private var fill: Color {
            switch style.tone {
            case .plain: hover && enabled ? (style.dark ? Appearance.sidebarHover : Appearance.hover) : .clear
            case .glass: Appearance.glass(hover: hover && enabled)
            case .outline: hover && enabled ? Appearance.selected : .clear
            case .muted: style.dark ? Appearance.sidebarSelected : Appearance.raised
            case .primary:
                style.dark && palette.style.accent == .aperture ? Color(hex: 0xe1d6df)
                    : (hover && enabled ? palette.primaryHover : palette.primary)
            case .danger: Color(hex: 0xbd3545, alpha: hover && enabled ? 0.18 : 0.10)
            }
        }

        private var border: Color {
            switch style.tone {
            case .glass: Appearance.edge
            case .outline: style.dark ? Appearance.sidebarLine : Appearance.line
            case .primary: Color.black.opacity(0.25)
            default: .clear
            }
        }

        private var foreground: Color {
            switch style.tone {
            case .primary: style.dark ? Color(hex: 0x29252b) : Appearance.primaryLabel
            case .danger: style.dark ? Color(hex: 0xffbac0) : Appearance.danger
            default: style.dark ? Appearance.sidebarInk : Appearance.ink
            }
        }

        var body: some View {
            configuration.label
                .foregroundStyle(foreground)
                .background(fill, in: RoundedRectangle(cornerRadius: style.radius))
                .overlay { RoundedRectangle(cornerRadius: style.radius).strokeBorder(border).allowsHitTesting(false) }
                .contentShape(RoundedRectangle(cornerRadius: style.radius))
                .onHover { hover = $0 }
                .opacity(enabled ? 1 : style.enabledOpacity)
                .scaleEffect(configuration.isPressed && enabled && !reduceMotion ? 0.955 : 1)
                .animation(reduceMotion ? nil : Appearance.quick, value: hover)
                .animation(reduceMotion ? nil : Appearance.quick, value: configuration.isPressed)
        }
    }
}

struct IconButton: View {
    let icon: Glyph
    let label: String
    var size: CGFloat = 17
    var width: CGFloat = 34
    var height: CGFloat = 34
    var tone: ApertureButtonStyle.Tone = .plain
    var dark = false
    var radius: CGFloat = 8
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Icon(icon, size: size)
                .foregroundStyle(dark ? Appearance.sidebarInk : Appearance.muted)
                .frame(width: width, height: height)
        }
        .buttonStyle(ApertureButtonStyle(tone: tone, dark: dark, radius: radius))
        .accessibilityLabel(label)
        .help(label)
    }
}

struct PanelBackdrop: View {
    var color = Appearance.backdrop
    let close: () -> Void

    var body: some View {
        color.contentShape(Rectangle())
            .onTapGesture(perform: close)
            .accessibilityHidden(true)
    }
}

struct PanelMaterial: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var radius: CGFloat = 23
    var color = Appearance.panel

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        shape.fill(reduceTransparency ? Appearance.opaquePanel : color)
            .background {
                if !reduceTransparency { shape.fill(.ultraThinMaterial) }
            }
            .overlay { shape.strokeBorder(Appearance.edge).allowsHitTesting(false) }
            .shadow(color: Color(hex: 0x20262f, alpha: 0.13), radius: 25, y: 15)
    }
}
