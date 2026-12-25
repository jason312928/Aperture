import SwiftUI

struct ProfileView: View {
    let chat: ChatStore
    let preferences: AppPreferences
    let width: CGFloat
    let height: CGFloat
    let close: () -> Void

    @Environment(\.apertureLanguage) private var language
    @State private var period = UsagePeriod.month
    @State private var records: [UsageRecord] = []
    @State private var loadedRange: Range<Date>?
    @State private var usageError = ""

    private struct UsageRequest: Equatable {
        let range: Range<Date>
        let revision: Int
    }
    @State private var page: UsagePage?
    @State private var editingName = false
    @State private var draftName = ""
    @FocusState private var nameFocused: Bool
    @FocusState private var closeFocused: Bool
    @AccessibilityFocusState private var closeAccessibilityFocused: Bool

    private var wide: Bool { width >= 650 }
    private var compact: Bool { width <= 480 }
    private var padding: CGFloat { compact ? 17 : 26 }
    private var activityWeeks: Int { wide ? 52 : width >= 500 ? 26 : 13 }

    var body: some View {
        VStack(spacing: 0) {
            profileHeader
            Rectangle().fill(Appearance.edge).frame(height: 1)
            if !usageError.isEmpty {
                Text(usageError).font(.caption)
                    .foregroundStyle(Appearance.danger)
                    .padding(.horizontal, padding).padding(.top, 8)
            }
            if let page {
                ScrollView {
                    usagePage(page)
                        .padding(.horizontal, padding).padding(.vertical, 16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
            } else {
                overview
            }
        }
        .frame(height: height)
        .modifier(AperturePanelStyle(compact: compact))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .defaultFocus($closeFocused, true)
        .task {
            closeFocused = true
            closeAccessibilityFocused = true
        }
        .background {
            TimelineView(.everyMinute) { context in
                let range = usageRange(at: context.date)
                Color.clear.task(id: UsageRequest(range: range, revision: chat.usageRevision)) {
                    usageError = ""
                    do {
                        let result = try await chat.local.usageRecords(in: range)
                        guard !Task.isCancelled else { return }
                        records = result
                        loadedRange = range
                    } catch {
                        if !Task.isCancelled { usageError = error.localizedDescription }
                    }
                }
            }
        }
        .background { WindowEscapeHandler(handle: dismiss).accessibilityHidden(true) }
    }

    private var overview: some View {
        ScrollView {
            TimelineView(.everyMinute) { context in
                    let report = UsageReport(records: records, days: period.rawValue,
                                             activityWeeks: activityWeeks, now: context.date)
                    VStack(alignment: .leading, spacing: compact ? 20 : 17) {
                        UsageOverview(report: report, period: $period, compact: compact, loading: chat.loading || (loadedRange != usageRange(at: context.date) && usageError.isEmpty))
                        ActivityHeatmap(report: report, availableWidth: width - 2 * padding)
                        if report.totals.requests > 0 {
                            UsageReportView(report: report, period: period, wide: wide)
                        }
                        UsageTools(records: periodRecords, preferences: preferences, page: $page)
                        reportNote
                    }
                    .padding(.horizontal, padding)
                    .padding(.vertical, compact ? 17 : 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var periodRecords: [UsageRecord] {
        let calendar = Calendar.current
        let start = calendar.date(byAdding: .day, value: 1 - period.rawValue, to: calendar.startOfDay(for: .now)) ?? .distantPast
        return records.filter { $0.date >= start }
    }

    private func usageRange(at date: Date) -> Range<Date> {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: date)
        let week = calendar.dateInterval(of: .weekOfYear, for: today)?.start ?? today
        let reportStart = calendar.date(byAdding: .day, value: 1 - period.rawValue, to: today) ?? today
        let activityStart = calendar.date(byAdding: .weekOfYear, value: 1 - activityWeeks, to: week) ?? week
        let monthStart = calendar.dateInterval(of: .month, for: today)?.start ?? today
        let end = calendar.date(byAdding: .day, value: 1, to: today) ?? .distantFuture
        return min(reportStart, activityStart, monthStart)..<end
    }

    private func usagePage(_ page: UsagePage) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 6) {
                IconButton(icon: .chevronLeft, label: language.text("返回", "Back", "戻る"), size: 14, width: 25, height: 27) {
                    self.page = nil
                }
                Text(page.title(language)).apertureFont(17, weight: .semibold).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
            }
            switch page {
            case .details: UsageDetailsPage(records: periodRecords, rates: preferences.usageRates)
            case .budget: UsageBudgetPage(chat: chat, preferences: preferences, records: records)
            case .evaluation: BatchEvaluationView(chat: chat)
            }
        }
    }

    private var profileHeader: some View {
        HStack(spacing: compact ? 9 : 12) {
            ProfileAvatar(name: preferences.displayName, size: compact ? 36 : 42)
            VStack(alignment: .leading, spacing: 2) {
                Text(language.text("个人档案", "Your profile", "プロフィール"))
                    .apertureFont(11, weight: .medium)
                    .foregroundStyle(Appearance.muted)
                    .accessibilityAddTraits(.isHeader)
                if editingName {
                    TextField(language.text("显示名称", "Display name", "表示名"), text: $draftName)
                        .textFieldStyle(.plain)
                        .apertureFont(14, weight: .medium)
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
                        .apertureFont(compact ? 20 : 24, weight: .semibold)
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
                .focusable()
                .focused($closeFocused)
                .accessibilityFocused($closeAccessibilityFocused)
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
                    Text(title).apertureFont(11, weight: .medium)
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
            .apertureFont(10)
            .foregroundStyle(Appearance.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func dismiss() -> Bool {
        if editingName { editingName = false }
        else if page != nil { page = nil }
        else { close() }
        return true
    }

    private func saveName() {
        preferences.displayName = draftName.trimmed
        editingName = false
    }
}
