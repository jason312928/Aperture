import SwiftUI

struct ProfileView: View {
    let chat: ChatStore
    let preferences: AppPreferences
    let width: CGFloat
    let height: CGFloat
    let close: () -> Void

    @Environment(\.apertureLanguage) private var language
    @State private var period = UsagePeriod.month
    @State private var editingName = false
    @State private var draftName = ""
    @FocusState private var nameFocused: Bool

    private var wide: Bool { width >= 650 }
    private var compact: Bool { width <= 480 }
    private var padding: CGFloat { compact ? 17 : 26 }
    private var activityWeeks: Int { wide ? 52 : width >= 500 ? 26 : 13 }

    var body: some View {
        VStack(spacing: 0) {
            profileHeader
            Rectangle().fill(Appearance.edge).frame(height: 1)
            ScrollView {
                TimelineView(.everyMinute) { _ in
                    let report = UsageReport(records: chat.usage, days: period.rawValue,
                                             activityWeeks: activityWeeks)
                    VStack(alignment: .leading, spacing: compact ? 20 : 17) {
                        UsageOverview(report: report, period: $period, compact: compact, loading: chat.loading)
                        ActivityHeatmap(report: report, availableWidth: width - 2 * padding)
                        if report.totals.requests > 0 {
                            UsageReportView(report: report, period: period, wide: wide)
                        }
                        reportNote
                    }
                    .padding(.horizontal, padding)
                    .padding(.vertical, compact ? 17 : 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(height: height)
        .modifier(AperturePanelStyle(compact: compact))
        .background { WindowEscapeHandler(handle: dismiss).accessibilityHidden(true) }
    }

    private var profileHeader: some View {
        HStack(spacing: compact ? 9 : 12) {
            ProfileAvatar(name: preferences.displayName, size: compact ? 36 : 42)
            VStack(alignment: .leading, spacing: 2) {
                Text(language.text("个人档案", "Your profile", "プロフィール"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Appearance.muted)
                    .accessibilityAddTraits(.isHeader)
                if editingName {
                    TextField(language.text("显示名称", "Display name", "表示名"), text: $draftName)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14, weight: .medium))
                        .padding(.horizontal, 8)
                        .frame(height: 29)
                        .modifier(SettingsFieldStyle())
                        .focused($nameFocused)
                        .onSubmit(saveName)
                        .onChange(of: draftName) { _, value in
                            if value.count > 50 { draftName = String(value.prefix(50)) }
                        }
                } else {
                    Text(preferences.displayName.trimmed.isEmpty ? "Aperture" : preferences.profileName)
                        .font(.system(size: compact ? 20 : 24, weight: .semibold))
                        .tracking(-0.45)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 2)
            if editingName {
                IconButton(icon: .check, label: language.text("保存名称", "Save name", "表示名を保存"),
                           width: 29, height: 30, tone: .outline, action: saveName)
                IconButton(icon: .x, label: language.text("取消编辑", "Cancel editing", "編集をキャンセル"), width: 27, height: 30) {
                    editingName = false
                }
            } else {
                editButton
            }
            Rectangle().fill(Appearance.edge).frame(width: 1, height: 19).accessibilityHidden(true)
            IconButton(icon: .x, label: language.text("关闭", "Close", "閉じる"),
                       size: 16, width: 30, height: 30, action: close)
        }
        .padding(.horizontal, padding)
        .frame(height: compact ? 65 : 71)
    }

    private var editButton: some View {
        let title = language.text("编辑名称", "Edit name", "表示名を変更")
        return Button {
            draftName = preferences.displayName
            editingName = true
            nameFocused = true
        } label: {
            HStack(spacing: 5) {
                Icon(.pencil, size: 14)
                if !compact {
                    Text(title).font(.system(size: 11, weight: .medium))
                }
            }
            .foregroundStyle(Appearance.muted)
            .padding(.horizontal, 8)
            .frame(height: 30)
        }
        .buttonStyle(ApertureButtonStyle(radius: 7))
        .accessibilityLabel(title)
        .help(title)
    }

    private var reportNote: some View {
        Text(language.text("统计从 v0.1.0 开始，包含重试。删除对话后，用量记录仍会保留。",
                           "Tracking starts with v0.1.0 and includes retries. Usage records remain when you delete a conversation.",
                           "使用量はバージョン 0.1.0 から、再試行を含めて記録します。チャットを削除しても使用量の記録は残ります。"))
            .font(.system(size: 10))
            .foregroundStyle(Appearance.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func dismiss() -> Bool {
        if editingName { editingName = false }
        else { close() }
        return true
    }

    private func saveName() {
        preferences.displayName = draftName.trimmed
        editingName = false
    }
}
