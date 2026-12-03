import SwiftUI

enum SettingsPage: CaseIterable {
    case general, appearance, connections

    func title(in language: AppLanguage) -> String {
        switch self {
        case .general: language.text("常规", "General", "一般")
        case .appearance: language.text("外观", "Appearance", "外観")
        case .connections: language.text("API 连接", "API Connections", "API 接続")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "circle.lefthalf.filled"
        case .connections: "powerplug"
        }
    }
}

struct PreferencePages: View {
    @Bindable var preferences: AppPreferences
    let page: SettingsPage
    let compact: Bool

    @Environment(\.apertureLanguage) private var language

    var body: some View {
        VStack(alignment: .leading, spacing: 19) {
            switch page {
            case .general:
                preferenceRow(language.text("界面语言", "Interface language", "表示言語")) {
                    Picker(language.text("界面语言", "Interface language", "表示言語"), selection: $preferences.language) {
                        ForEach(AppLanguage.allCases, id: \.self) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 138)
                }
                Divider()
                preferenceRow(language.text("启动时显示侧栏", "Show sidebar on launch", "起動時にサイドバーを表示")) {
                    Toggle(language.text("启动时显示侧栏", "Show sidebar on launch", "起動時にサイドバーを表示"),
                           isOn: $preferences.showSidebarOnLaunch)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                }
            case .appearance:
                Text(language.text("颜色主题", "Color theme", "カラーテーマ"))
                    .font(.system(size: 13, weight: .semibold))
                HStack(spacing: 9) {
                    ForEach(AppTheme.allCases, id: \.self) { theme in
                        themeOption(theme)
                    }
                }
            case .connections:
                EmptyView()
            }
        }
        .padding(.horizontal, compact ? 18 : 24)
        .padding(.vertical, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func preferenceRow<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .accessibilityHidden(true)
            Spacer()
            control()
        }
        .frame(minHeight: 28)
    }

    private func themeOption(_ theme: AppTheme) -> some View {
        let selected = preferences.theme == theme
        let shape = RoundedRectangle(cornerRadius: 9)
        return Button { preferences.theme = theme } label: {
            VStack(spacing: 9) {
                Image(systemName: theme.symbol)
                    .font(.system(size: 18, weight: .medium))
                Text(theme.title(in: language))
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
            }
            .frame(maxWidth: .infinity, minHeight: 73)
            .background(selected ? Appearance.chartTrack : Appearance.canvas, in: shape)
            .overlay { shape.strokeBorder(selected ? Appearance.chart : Appearance.line) }
        }
        .buttonStyle(ApertureButtonStyle(radius: 9))
        .accessibilityAddTraits(selected ? .isSelected : [])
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
