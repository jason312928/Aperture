import AppKit
import SwiftUI

enum SettingsPage: CaseIterable {
    case general, appearance, connections, webSearch

    func title(in language: AppLanguage) -> String {
        switch self {
        case .general: language.text("常规", "General", "一般")
        case .appearance: language.text("外观", "Appearance", "外観")
        case .connections: language.text("API 连接", "API Connections", "API 接続")
        case .webSearch: language.text("联网搜索", "Web Search", "ウェブ検索")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "circle.lefthalf.filled"
        case .connections: "powerplug"
        case .webSearch: "globe"
        }
    }
}

struct PreferencePages: View {
    @Bindable var preferences: AppPreferences
    let page: SettingsPage
    let chat: ChatStore
    let compact: Bool

    @Environment(\.apertureLanguage) private var language
    @AperturePalette private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            switch page {
            case .general: general
            case .appearance: appearance
            case .connections: EmptyView()
            case .webSearch: WebSearchSettings(chat: chat)
            }
        }
        .padding(.horizontal, compact ? 19 : 29)
        .padding(.top, 6)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var general: some View {
        VStack(spacing: 0) {
            let title = language.text("界面语言", "Interface language", "表示言語")
            preferenceRow(title, subtitle: language.text("选择应用显示的语言。", "Choose the language used by Aperture.", "Aperture の表示言語を選択します。")) {
                selectionMenu(title, options: AppLanguage.allCases, value: $preferences.languageOption) {
                    $0.title(in: language)
                }
            }
            Divider()
            let sidebar = language.text("启动时显示侧栏", "Show sidebar on launch", "起動時にサイドバーを表示")
            preferenceRow(sidebar) { preferenceToggle(sidebar, value: $preferences.showSidebarOnLaunch) }
            Divider()
            let context = language.text("显示上下文使用情况", "Show context usage", "コンテキスト使用量を表示")
            preferenceRow(context, subtitle: language.text("在「新对话」旁显示用量圆环。", "Show a usage ring beside New chat.",
                                                         "新規チャットの横に使用量を表示します。")) {
                preferenceToggle(context, value: $preferences.showContextUsage)
            }
            Divider()
            let send = language.text("发送按键", "Send shortcut", "送信キー")
            preferenceRow(send) {
                selectionMenu(send, options: SendKey.allCases, value: $preferences.sendKey) { $0.title }
            }
            Divider()
            let background = language.text("退出时在后台完成回复", "Finish replies after quitting", "終了時にバックグラウンドで回答を完了")
            preferenceRow(background) { preferenceToggle(background, value: $preferences.finishInBackground) }
            Divider()
            let notification = language.text("后台回复完成通知", "Background reply notifications", "バックグラウンド回答の通知")
            preferenceRow(notification) {
                preferenceToggle(notification, value: Binding(get: { preferences.completionNotifications }, set: { enabled in
                    preferences.completionNotifications = enabled
                    if enabled { Task { await ChatNotifications.authorize() } }
                }))
            }
            Divider()
            DisclosureGroup {
                KeyboardPreferences(preferences: preferences)
            } label: {
                Text(language.text("键盘快捷键", "Keyboard shortcuts", "キーボードショートカット"))
                    .apertureFont(13, weight: .medium)
            }
            .padding(.vertical, 9)

        }
    }

    private var appearance: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text(language.text("颜色模式", "Color mode", "カラーモード"))
                    .apertureFont(13, weight: .semibold)
                HStack(alignment: .top, spacing: compact ? 7 : 12) {
                    ForEach([AppTheme.system, .light, .dark], id: \.self) { theme in themeOption(theme) }
                }
            }
            VStack(spacing: 0) {
                let accent = language.text("强调色", "Accent color", "アクセントカラー")
                preferenceRow(accent) {
                    selectionMenu(accent, options: InterfaceAccent.allCases, value: $preferences.style.accent,
                                  swatch: palette.accent) { $0.title(in: language) }
                }
                Divider()
                colorRow(language.text("背景", "Background", "背景"), values: $preferences.style.background,
                         fallback: Appearance.canvasValue(dark: palette.dark))
                Divider()
                colorRow(language.text("前景", "Foreground", "前景"),
                         subtitle: language.text("回复正文和输入文字", "Reply text and typed messages", "回答本文と入力文字"),
                         values: $preferences.style.foreground, fallback: Appearance.inkValue(dark: palette.dark))
                Divider()
                colorRow(language.text("侧栏渐变", "Sidebar gradient", "サイドバーのグラデーション"),
                         values: $preferences.style.sidebar, fallback: 0x39393c)
                Divider()
                let font = language.text("字体", "Font", "フォント")
                preferenceRow(font) {
                    selectionMenu(font, options: InterfaceFont.allCases, value: $preferences.style.font) { $0.title(in: language) }
                }
                Divider()
                let size = language.text("字号", "Text size", "文字サイズ")
                preferenceRow(size) {
                    selectionMenu(size, options: InterfaceTextSize.allCases, value: $preferences.style.textSize) { $0.title(in: language) }
                }
            }
        }
    }

    private func preferenceToggle(_ title: String, value: Binding<Bool>) -> some View {
        Toggle(title, isOn: value).labelsHidden().toggleStyle(.switch).controlSize(.small)
    }

    private func selectionMenu<Value: Hashable>(
        _ title: String, options: [Value], value: Binding<Value>, swatch: Color? = nil, label: @escaping (Value) -> String
    ) -> some View {
        PreferenceMenu(title: title, options: options, value: value, swatch: swatch, label: label)
    }

    private func colorRow(_ title: String, subtitle: String? = nil,
                          values: Binding<[String: Int]>, fallback: UInt32) -> some View {
        let mode = InterfaceStyle.mode(dark: palette.dark)
        let current = values.wrappedValue[mode].map(UInt32.init(clamping:)) ?? fallback
        let color = Binding {
            Color(hex: values.wrappedValue[mode].map(UInt32.init(clamping:)) ?? fallback)
        } set: { newColor in
            guard let rgb = NSColor(newColor).usingColorSpace(.sRGB) else { return }
            let components = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
            values.wrappedValue[mode] = components.reduce(0) { value, channel in
                (value << 8) | Int((min(1, max(0, channel)) * 255).rounded())
            }
        }
        return preferenceRow(title, subtitle: subtitle) {
            if values.wrappedValue[mode] != nil {
                let reset = language.text("恢复默认", "Reset to default", "デフォルトに戻す")
                Button { values.wrappedValue[mode] = nil } label: {
                    Image(systemName: "arrow.counterclockwise").font(.system(size: 10))
                        .frame(width: 20, height: 24)
                }
                .buttonStyle(ApertureButtonStyle(radius: 6))
                .help(reset)
                .accessibilityLabel(title + " · " + reset)
            }
            HStack(spacing: 6) {
                Text(String(format: "#%06X", current))
                    .apertureFont(11, design: .monospaced)
                    .foregroundStyle(Appearance.muted)
                    .accessibilityHidden(true)
                ColorPicker(title, selection: color, supportsOpacity: false)
                    .labelsHidden().controlSize(.mini)
            }
            .padding(.horizontal, 7)
            .frame(height: 27)
            .background(Appearance.field, in: Capsule())
            .overlay { Capsule().strokeBorder(Appearance.edge).allowsHitTesting(false) }
        }
    }

    private func preferenceRow<Control: View>(_ title: String, subtitle: String? = nil,
                                               @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 9) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).apertureFont(13, weight: .medium)
                if let subtitle {
                    Text(subtitle).apertureFont(11).foregroundStyle(Appearance.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            control()
        }
        .padding(.vertical, 8)
        .frame(minHeight: 41)
    }

    private func themeOption(_ theme: AppTheme) -> some View {
        let selected = preferences.theme == theme
        let shape = RoundedRectangle(cornerRadius: 10)
        return Button { preferences.theme = theme } label: {
            VStack(alignment: .leading, spacing: 6) {
                ThemePreview(theme: theme, accent: preferences.style.accent)
                    .frame(height: compact ? 58 : 76)
                    .padding(4)
                    .background(Appearance.raised, in: shape)
                    .overlay { shape.strokeBorder(selected ? palette.accent : Appearance.edge, lineWidth: selected ? 1.5 : 1) }
                HStack(spacing: 4) {
                    Text(theme.title(in: language)).apertureFont(11, weight: selected ? .semibold : .medium)
                    Spacer(minLength: 0)
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11)).foregroundStyle(palette.accent)
                    }
                }
                .padding(.horizontal, 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct PreferenceMenu<Value: Hashable>: View {
    let title: String
    let options: [Value]
    @Binding var value: Value
    let swatch: Color?
    let label: (Value) -> String

    @AperturePalette private var palette
    @State private var opened = false

    var body: some View {
        Button { opened.toggle() } label: {
            HStack(spacing: 7) {
                if let swatch { Circle().fill(swatch).frame(width: 9, height: 9) }
                Text(label(value)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Appearance.muted)
            }
            .apertureFont(12, weight: .medium)
            .padding(.horizontal, 10)
            .frame(height: 27)
            .background(Appearance.field, in: Capsule())
            .overlay { Capsule().strokeBorder(opened ? palette.accent : Appearance.edge).allowsHitTesting(false) }
            .contentShape(Capsule())
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(label(value))
        .popover(isPresented: $opened, arrowEdge: .top) {
            VStack(spacing: 2) {
                ForEach(options, id: \.self) { option in
                    Button {
                        value = option
                        opened = false
                    } label: {
                        HStack(spacing: 8) {
                            Text(label(option))
                            Spacer(minLength: 10)
                            if value == option {
                                Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(palette.accent)
                            }
                        }
                        .padding(.horizontal, 8)
                        .frame(minHeight: 25)
                        .background(value == option ? palette.selected : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(ApertureButtonStyle(radius: 6))
                    .accessibilityAddTraits(value == option ? .isSelected : [])
                }
            }
            .apertureFont(12)
            .frame(minWidth: 136)
            .fixedSize()
            .padding(6)
        }
    }
}

private struct ThemePreview: View {
    let theme: AppTheme
    let accent: InterfaceAccent

    var body: some View {
        GeometryReader { geometry in
            if theme == .system {
                HStack(spacing: 0) {
                    miniature(dark: false)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .frame(width: geometry.size.width / 2, alignment: .leading)
                        .clipped()
                    miniature(dark: true)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .frame(width: geometry.size.width / 2, alignment: .trailing)
                        .clipped()
                }
            } else {
                miniature(dark: theme == .dark)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .accessibilityHidden(true)
    }

    private func miniature(dark: Bool) -> some View {
        let text = Color(hex: dark ? 0xd8d0db : 0x5c5960)
        let signal = Color(hex: accent.hex(dark: dark))
        return HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 2.5) {
                    ForEach(0..<3) { _ in Circle().fill(Color.white.opacity(0.64)).frame(width: 2.6, height: 2.6) }
                }
                Capsule().fill(Color.white.opacity(0.32)).frame(width: 13, height: 2)
                Capsule().fill(Color.white.opacity(0.21)).frame(width: 9, height: 2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 5).padding(.top, 7)
            .frame(maxHeight: .infinity)
            .background(LinearGradient(colors: [Color(hex: 0x39393c), Color(hex: dark ? 0x313035 : 0x79757c)],
                                       startPoint: .leading, endPoint: .trailing))
            VStack(alignment: .leading, spacing: 4) {
                Capsule().fill(signal.opacity(0.23)).frame(width: 23, height: 5).frame(maxWidth: .infinity, alignment: .trailing)
                Capsule().fill(text.opacity(0.43)).frame(height: 2)
                Capsule().fill(text.opacity(0.21)).frame(width: 18, height: 2)
                Spacer(minLength: 2)
                Capsule().strokeBorder(text.opacity(0.25)).frame(height: 8)
                    .overlay(alignment: .trailing) { Circle().fill(signal).frame(width: 4, height: 4).padding(.trailing, 3) }
            }
            .padding(6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(hex: dark ? 0x222226 : 0xffffff))
    }
}

struct AperturePanelStyle: ViewModifier {
    let compact: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: compact ? 17 : 20)
        content
            .background(Appearance.modal)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Appearance.edge).allowsHitTesting(false) }
            .shadow(color: Color(hex: 0x20262f, alpha: 0.16), radius: 27, y: 13)
    }
}

struct ProfileAvatar: View {
    let name: String
    var size: CGFloat
    var sidebar = false

    var body: some View {
        let initial = name.trimmed.first.map { String($0).uppercased() }
        ZStack {
            Circle().fill(sidebar ? Appearance.sidebarSelected : Appearance.chartTrack)
            if let initial {
                Text(initial)
                    .font(.system(size: size * 0.44, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(3)
            } else {
                Image(systemName: "person")
                    .font(.system(size: size * 0.44, weight: .medium))
            }
        }
        .foregroundStyle(sidebar ? Appearance.sidebarInk : Appearance.chart)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
