import SwiftUI

struct ActivityHeatmap: View {
    let report: UsageReport
    let availableWidth: CGFloat

    @Environment(\.apertureLanguage) private var language
    @State private var selected: Date?
    @State private var hovered: Date?

    private let weekdayWidth: CGFloat = 26
    private let gridInset: CGFloat = 12

    private var gap: CGFloat { report.activity.count == 52 ? 2 : 3 }

    private var cellSize: CGFloat {
        let weeks = CGFloat(report.activity.count)
        let side = (availableWidth - 2 * gridInset - weekdayWidth - weeks * gap) / weeks
        return max(1, min(17, floor(side * 2) / 2))
    }

    private var focusedDate: Date {
        guard let candidate = hovered ?? selected,
              let first = report.activity.first?.first?.date,
              candidate >= first, candidate <= report.today else { return report.today }
        return candidate
    }

    var body: some View {
        let days = report.activity.flatMap { $0 }
        let focused = days.first { $0.date == focusedDate }
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(language.text("活动热力图", "Activity heatmap", "アクティビティのヒートマップ"))
                    .font(.system(size: 16, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 6)
                Text(language.text("最近 \(report.activity.count) 周", "Last \(report.activity.count) weeks", "過去 \(report.activity.count) 週間"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Appearance.muted)
            }
            grid
                .padding(.horizontal, gridInset)
                .padding(.vertical, 9)
                .background(Appearance.profileCalendar, in: RoundedRectangle(cornerRadius: 10))
            if let focused {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        dayDetail(focused)
                        Spacer(minLength: 10)
                        legend
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        dayDetail(focused)
                        legend
                    }
                }
            }
        }
    }

    private var grid: some View {
        let months = monthLabels
        return VStack(alignment: .leading, spacing: gap) {
            HStack(spacing: gap) {
                Color.clear.frame(width: weekdayWidth, height: 12)
                ForEach(report.activity.indices, id: \.self) { week in
                    Color.clear.frame(width: cellSize, height: 12)
                        .overlay(alignment: .leading) {
                            if let day = months[week] {
                                Text(day.formatted(.dateTime.month(.abbreviated).locale(language.locale)))
                                    .font(.system(size: 9, weight: .medium))
                                    .fixedSize()
                                    .foregroundStyle(Appearance.muted)
                            }
                        }
                }
            }
            .accessibilityHidden(true)
            ForEach(0..<7) { weekday in
                HStack(spacing: gap) {
                    Text(weekday.isMultiple(of: 2) ? weekdayLabel(weekday) : "")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(Appearance.muted)
                        .frame(width: weekdayWidth, height: cellSize, alignment: .leading)
                        .accessibilityHidden(true)
                    ForEach(report.activity.indices, id: \.self) { week in
                        cell(report.activity[week][weekday])
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var monthLabels: [Int: Date] {
        var months: [Int: Date] = [:]
        for (index, week) in report.activity.enumerated() {
            if let first = week.first(where: {
                $0.date <= report.today && report.calendar.component(.day, from: $0.date) == 1
            }) {
                months[index] = first.date
            }
        }
        if (months.keys.min() ?? report.activity.count) >= 3 {
            months[0] = report.activity.first?.first?.date
        }
        return months
    }

    @ViewBuilder private func cell(_ day: UsageReport.Day) -> some View {
        let shape = RoundedRectangle(cornerRadius: 2)
        if day.date > report.today {
            Color.clear.frame(width: cellSize, height: cellSize).accessibilityHidden(true)
        } else {
            Button { selected = day.date } label: {
                shape.fill(color(level(day.totals.requests)))
                    .frame(width: cellSize, height: cellSize)
                    .overlay {
                        if focusedDate == day.date {
                            shape.strokeBorder(Appearance.chart, lineWidth: 1)
                        }
                    }
            }
            .buttonStyle(.plain)
            .onHover { inside in
                if inside { hovered = day.date }
                else if hovered == day.date { hovered = nil }
            }
            .accessibilityLabel(dateLabel(day.date))
            .accessibilityValue(requestLabel(day.totals.requests))
            .accessibilityAddTraits(selected == day.date ? .isSelected : [])
        }
    }

    private func level(_ requests: Int) -> Int {
        switch requests {
        case 0: 0
        case 1...2: 1
        case 3...5: 2
        case 6...10: 3
        default: 4
        }
    }

    private func color(_ level: Int) -> Color {
        level == 0 ? Appearance.chartTrack : Appearance.chart.opacity(Double(level) * 0.23 + 0.08)
    }

    private var legend: some View {
        HStack(spacing: 4) {
            Text(language.text("少", "Less", "少"))
            ForEach(0...4, id: \.self) { level in
                RoundedRectangle(cornerRadius: 2).fill(color(level)).frame(width: 9, height: 9)
            }
            Text(language.text("多", "More", "多"))
        }
        .font(.system(size: 9))
        .foregroundStyle(Appearance.muted)
        .fixedSize()
        .accessibilityHidden(true)
    }

    private func dayDetail(_ day: UsageReport.Day) -> some View {
        let date = dateLabel(day.date)
        let requests = requestLabel(day.totals.requests)
        let tokens = day.totals.tokens.map { count in
            let value = count.formatted(.number.locale(language.locale))
            return language.text("\(value) tokens", "\(value) tokens", "\(value) トークン")
        }
        let details = [requests, tokens].compactMap { $0 }.joined(separator: " · ")
        let title = Text(date).fontWeight(.medium).foregroundColor(Appearance.ink)
        return Text("\(title)  ·  \(details)")
            .font(.system(size: 11))
            .foregroundStyle(Appearance.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func dateLabel(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day().weekday(.abbreviated).locale(language.locale))
    }

    private func weekdayLabel(_ weekday: Int) -> String {
        report.activity[0][weekday].date.formatted(.dateTime.weekday(.abbreviated).locale(language.locale))
    }

    private func requestLabel(_ count: Int) -> String {
        let value = count.formatted(.number.locale(language.locale))
        return language.text("\(value) 次请求", "\(value) \(count == 1 ? "request" : "requests")", "リクエスト \(value) 件")
    }
}
