import Charts
import SwiftUI

enum UsagePeriod: Int, CaseIterable {
    case week = 7
    case month = 30
    case quarter = 90

    func title(in language: AppLanguage) -> String {
        language.text("\(rawValue) 天", "\(rawValue)d", "\(rawValue) 日")
    }

    var axisStride: Int {
        switch self {
        case .week: 2
        case .month: 7
        case .quarter: 21
        }
    }
}

struct UsageReportView: View {
    let report: UsageReport
    let period: UsagePeriod
    let wide: Bool

    @Environment(\.apertureStyle) private var style
    @Environment(\.apertureLanguage) private var language

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Rectangle().fill(Appearance.edge).frame(height: 1)
            if wide {
                HStack(alignment: .top, spacing: 21) {
                    trend.frame(maxWidth: .infinity, alignment: .leading)
                    Rectangle().fill(Appearance.edge).frame(width: 1)
                    modelBreakdown.frame(width: 222, alignment: .leading)
                }
                .fixedSize(horizontal: false, vertical: true)
            } else {
                trend
                Rectangle().fill(Appearance.edge).frame(height: 1)
                modelBreakdown
            }
        }
    }

    private var trend: some View {
        let showTokens = report.totals.tokens != nil
        let title = showTokens ? language.text("每日 Token", "Daily tokens", "日別トークン数")
                               : language.text("每日请求", "Daily requests", "日別リクエスト数")
        return VStack(alignment: .leading, spacing: 10) {
            sectionTitle(title)
            Chart(report.daily) { day in
                if let count = showTokens ? day.totals.tokens : day.totals.requests {
                    BarMark(x: .value(language.text("日期", "Date", "日付"), day.date, unit: .day),
                            y: .value(title, count), width: .ratio(0.72))
                        .foregroundStyle(Appearance.chart)
                        .cornerRadius(2)
                }
            }
            .chartXScale(domain: chartDomain, range: .plotDimension(startPadding: 11, endPadding: 11))
            .chartXAxis {
                AxisMarks(values: axisDates) { _ in
                    AxisValueLabel(format: .dateTime.month(.defaultDigits).day().locale(language.locale), anchor: .top)
                        .font(style.typography(10))
                        .foregroundStyle(Appearance.muted)
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine().foregroundStyle(Appearance.edge)
                    AxisValueLabel().font(style.typography(10)).foregroundStyle(Appearance.muted)
                }
            }
            .frame(height: 94)
            .accessibilityLabel(title)
        }
    }

    private var chartDomain: ClosedRange<Date> {
        let start = report.daily.first?.date ?? report.today
        let end = report.calendar.date(byAdding: .day, value: 1, to: report.today) ?? report.today
        return start...end
    }

    private var axisDates: [Date] {
        let ticks = report.daily.dropLast(period.axisStride).enumerated().compactMap { index, day in
            index.isMultiple(of: period.axisStride) ? day.date : nil
        }
        return (ticks + [report.today]).map { date in
            guard let day = report.calendar.dateInterval(of: .day, for: date) else { return date }
            return day.start.addingTimeInterval(day.duration / 2)
        }
    }

    private var modelBreakdown: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle(language.text("按模型统计", "Model breakdown", "モデル別の使用量"))
            ForEach(report.models) { model in
                modelRow(model)
            }
        }
    }

    private func modelRow(_ model: UsageReport.Model) -> some View {
        let requests = number(model.totals.requests)
        let share = Double(model.totals.requests) / Double(report.totals.requests)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.id.name)
                        .apertureFont(12, weight: .semibold)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(model.id.provider.providerName(in: language))
                        .apertureFont(10)
                        .foregroundStyle(Appearance.muted)
                        .lineLimit(1)
                }
                .help(model.id.name)
                Spacer(minLength: 3)
                VStack(alignment: .trailing, spacing: 3) {
                    if let tokens = model.totals.tokens {
                        let count = number(tokens)
                        Text(language.text("\(count) tokens", "\(count) tokens", "\(count) トークン"))
                            .apertureFont(11, weight: .medium)
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize()
                    }
                    Text(language.text("\(requests) 次请求",
                                       "\(requests) \(model.totals.requests == 1 ? "request" : "requests")",
                                       "リクエスト \(requests) 件"))
                        .apertureFont(10)
                        .foregroundStyle(Appearance.muted)
                        .fixedSize()
                }
            }
            GeometryReader { geometry in
                Capsule().fill(Appearance.chartTrack)
                    .overlay(alignment: .leading) {
                        Capsule().fill(Appearance.chart).frame(width: geometry.size.width * share)
                    }
            }
            .frame(height: 3)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .apertureFont(14, weight: .semibold)
            .accessibilityAddTraits(.isHeader)
    }

    private func number(_ value: Int) -> String {
        value.formatted(.number.locale(language.locale))
    }
}
