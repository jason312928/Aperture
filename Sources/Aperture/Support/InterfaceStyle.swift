import AppKit
import SwiftUI

enum InterfaceFont: String, CaseIterable {
    case system, rounded, serif, monospaced

    func title(in language: AppLanguage) -> String {
        switch self {
        case .system: language.text("系统", "System", "システム")
        case .rounded: language.text("圆体", "Rounded", "丸ゴシック")
        case .serif: language.text("衬线", "Serif", "セリフ")
        case .monospaced: language.text("等宽", "Monospaced", "等幅")
        }
    }

    var design: Font.Design {
        switch self {
        case .system: .default
        case .rounded: .rounded
        case .serif: .serif
        case .monospaced: .monospaced
        }
    }

    func nativeFont(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        switch self {
        case .system: return font
        case .monospaced: return .monospacedSystemFont(ofSize: size, weight: weight)
        case .rounded, .serif:
            let descriptor = font.fontDescriptor.withDesign(self == .rounded ? .rounded : .serif)
            return descriptor.flatMap { NSFont(descriptor: $0, size: size) } ?? font
        }
    }
}

enum InterfaceTextSize: String, CaseIterable {
    case small, standard, large, extraLarge

    var scale: CGFloat {
        switch self {
        case .small: 0.90
        case .standard: 1
        case .large: 1.12
        case .extraLarge: 1.24
        }
    }

    func title(in language: AppLanguage) -> String {
        switch self {
        case .small: language.text("小", "Small", "小")
        case .standard: language.text("标准", "Standard", "標準")
        case .large: language.text("大", "Large", "大")
        case .extraLarge: language.text("特大", "Extra large", "特大")
        }
    }
}

enum InterfaceAccent: String, CaseIterable {
    case aperture, blue, green, orange, pink, purple

    func title(in language: AppLanguage) -> String {
        switch self {
        case .aperture: language.text("默认", "Default", "デフォルト")
        case .blue: language.text("蓝色", "Blue", "ブルー")
        case .green: language.text("绿色", "Green", "グリーン")
        case .orange: language.text("橙色", "Orange", "オレンジ")
        case .pink: language.text("粉色", "Pink", "ピンク")
        case .purple: language.text("紫色", "Purple", "パープル")
        }
    }

    func hex(dark: Bool) -> UInt32 {
        switch self {
        case .aperture: dark ? 0xe4dbe7 : 0x26272b
        case .blue: dark ? 0x98baff : 0x305cb1
        case .green: dark ? 0x8dd7b2 : 0x28704f
        case .orange: dark ? 0xffb38e : 0xa74824
        case .pink: dark ? 0xf0a9c7 : 0xa23d6a
        case .purple: dark ? 0xcfb1f2 : 0x7550a1
        }
    }
}

struct InterfaceStyle: Equatable {
    var font: InterfaceFont = .system
    var textSize: InterfaceTextSize = .standard
    var accent: InterfaceAccent = .aperture
    var background: [String: Int] = [:]
    var foreground: [String: Int] = [:]
    var sidebar: [String: Int] = [:]

    static func mode(dark: Bool) -> String { dark ? "dark" : "light" }

    func typography(_ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: size * textSize.scale, weight: weight, design: design == .default ? font.design : design)
    }

    func backgroundHex(dark: Bool) -> UInt32 {
        background[Self.mode(dark: dark)].map(UInt32.init(clamping:)) ?? Appearance.canvasValue(dark: dark)
    }

    func foregroundHex(dark: Bool) -> UInt32 {
        foreground[Self.mode(dark: dark)].map(UInt32.init(clamping:)) ?? Appearance.inkValue(dark: dark)
    }

    func nativeInk(dark: Bool) -> NSColor { Self.nativeColor(foregroundHex(dark: dark)) }

    func sidebarHex(dark: Bool) -> UInt32 {
        sidebar[Self.mode(dark: dark)].map(UInt32.init(clamping:)) ?? 0x39393c
    }

    func sidebarColors(dark: Bool, privateSpace: Bool) -> [Color] {
        if privateSpace { return [Color(hex: 0x223632), Color(hex: 0x2b423d), Color(hex: 0x3a504a)] }
        guard sidebar[Self.mode(dark: dark)] != nil else {
            return [Appearance.graphite, Color(hex: 0x414145), Color(hex: 0x4b4b50)]
        }
        let color = Self.nativeColor(sidebarHex(dark: dark))
        return [0.58, 0.52, 0.45].map { fraction in
            Color(nsColor: color.blended(withFraction: fraction, of: Self.nativeColor(0x202124)) ?? color)
        }
    }

    static func nativeColor(_ value: UInt32) -> NSColor {
        NSColor(srgbRed: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255,
                blue: Double(value & 255) / 255, alpha: 1)
    }
}

extension EnvironmentValues {
    @Entry var apertureStyle = InterfaceStyle()
}

struct InterfacePalette {
    let style: InterfaceStyle
    let dark: Bool

    var canvas: Color { Color(hex: style.backgroundHex(dark: dark)) }
    var ink: Color { Appearance.ink }
    var replyInk: Color { Color(hex: style.foregroundHex(dark: dark)) }
    var muted: Color { Appearance.muted }
    var accent: Color { Color(hex: style.accent.hex(dark: dark)) }
    var tint: Color { style.accent == .aperture ? ink : accent }
    var selected: Color { style.accent == .aperture ? Appearance.connectionSelected : accent.opacity(0.15) }
    var bubble: Color {
        if style.accent != .aperture { return accent.opacity(dark ? 0.19 : 0.12) }
        let mode = InterfaceStyle.mode(dark: dark)
        if style.background[mode] != nil { return ink.opacity(0.07) }
        return Appearance.messageBubble
    }
    var primary: Color { style.accent == .aperture ? Appearance.primary : accent }

    var textSelection: NSColor {
        InterfaceStyle.nativeColor(style.accent.hex(dark: dark))
            .withAlphaComponent(dark ? 0.28 : 0.23)
    }

    var primaryHover: Color {
        guard style.accent != .aperture else { return Appearance.primaryHover }
        let base = InterfaceStyle.nativeColor(style.accent.hex(dark: dark))
        return Color(nsColor: base.blended(withFraction: 0.09, of: dark ? .white : .black) ?? base)
    }
}

@propertyWrapper
struct AperturePalette: DynamicProperty {
    @Environment(\.apertureStyle) private var style
    @Environment(\.colorScheme) private var scheme
    var wrappedValue: InterfacePalette { InterfacePalette(style: style, dark: scheme == .dark) }
}

extension View {
    func apertureFont(_ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> some View {
        modifier(InterfaceFontModifier(size: size, weight: weight, design: design))
    }
}

private struct InterfaceFontModifier: ViewModifier {
    @Environment(\.apertureStyle) private var style
    let size: CGFloat
    let weight: Font.Weight
    let design: Font.Design

    func body(content: Content) -> some View {
        content.font(style.typography(size, weight: weight, design: design))
    }
}
