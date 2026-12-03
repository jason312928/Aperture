import SwiftUI

struct UsageOverview: View {
    let report: UsageReport
    @Binding var period: UsagePeriod
    let compact: Bool
    let loading: Bool

    @Environment(\.apertureLanguage) private var language

    private var totals: UsageReport.Totals { report.totals }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center) {
                Text(language.text("用量概览", "Usage overview", "使用量の概要"))
                    .font(.system(size: 16, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 6)
                periodPicker
            }

            VStack(alignment: .leading, spacing: 11) {
                if compact {
                    VStack(alignment: .leading, spacing: 12) {
                        headline
                        tokenBreakdown
                    }
                } else {
                    HStack(alignment: .center, spacing: 24) {
                        headline.frame(maxWidth: .infinity, alignment: .leading)
                        tokenBreakdown.frame(maxWidth: 280)
                    }
                }
                Rectangle().fill(Appearance.edge).frame(height: 1)
                activityMetrics
            }
            .padding(.horizontal, compact ? 13 : 17)
            .padding(.vertical, 12)
            .background(Appearance.profileOverview, in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12).strokeBorder(Appearance.edge).allowsHitTesting(false)
            }

            if totals.requests == 0 {
                Text(loading ? language.text("正在读取本地记录…", "Loading local activity…", "端末の記録を読み込み中…")
                             : language.text("所选时段暂无请求。", "No requests in this period.", "この期間のリクエストはありません。"))
                    .font(.system(size: 11))
                    .foregroundStyle(Appearance.muted)
            } else {
                requestStatus
            }
        }
    }

    private var periodPicker: some View {
        HStack(spacing: 2) {
            ForEach(UsagePeriod.allCases, id: \.self) { range in
                let selected = range == period
                Button { period = range } label: {
                    Text(range.title(in: language))
                        .font(.system(size: 11, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Appearance.ink : Appearance.muted)
                        .frame(minWidth: compact ? 36 : 41, minHeight: 24)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 6).fill(Appearance.profilePeriodSelected)
                                    .shadow(color: Color.black.opacity(0.07), radius: 1.5, y: 1)
                            }
                        }
                }
                .buttonStyle(ApertureButtonStyle(radius: 6))
                .accessibilityLabel(language.text("最近 \(range.rawValue) 天", "Last \(range.rawValue) days", "過去 \(range.rawValue) 日間"))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Appearance.chartTrack, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(language.text("统计范围", "Date range", "集計期間"))
    }

    private var headline: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(language.text("总 Token", "Total tokens", "合計トークン"))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Appearance.muted)
            Text(number(totals.tokens))
                .font(.system(size: compact ? 32 : 38, weight: .semibold))
                .tracking(-1.1)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .accessibilityElement(children: .combine)
    }

    private var tokenBreakdown: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                tokenMetric(language.text("输入 Token", "Input tokens", "入力トークン"), count: totals.input,
                            color: Appearance.chart.opacity(0.36))
                tokenMetric(language.text("输出 Token", "Output tokens", "出力トークン"), count: totals.output,
                            color: Appearance.chart)
            }
            if let input = totals.input, let output = totals.output, input > 0 || output > 0 {
                GeometryReader { geometry in
                    let ratio = Double(input) / (Double(input) + Double(output))
                    Capsule().fill(Appearance.chart)
                        .overlay(alignment: .leading) {
                            Rectangle().fill(Appearance.profileOverview)
                                .overlay(Appearance.chart.opacity(0.36))
                                .frame(width: geometry.size.width * ratio)
                        }
                        .clipShape(Capsule())
                }
                .frame(height: 4)
                .accessibilityHidden(true)
            }
            if totals.requests > 0 {
                let coverage = "\(number(totals.reported))/\(number(totals.requests))"
                Text(language.text("总 Token 覆盖 \(coverage) 次请求", "Token totals reported for \(coverage)", "合計トークン数の報告 \(coverage) 件"))
                    .font(.system(size: 10))
                    .foregroundStyle(Appearance.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func tokenMetric(_ title: String, count: Int?, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 5, height: 5).accessibilityHidden(true)
                Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(Appearance.muted)
            }
            Text(number(count))
                .font(.system(size: 17, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var activityMetrics: some View {
        HStack(spacing: 0) {
            activityMetric(language.text("请求", "Requests", "リクエスト"), totals.requests)
            activityMetric(language.text("活跃天数", "Active days", "利用日数"), report.activeDays)
            activityMetric(language.text("使用模型", "Models used", "使用モデル"), report.models.count)
        }
    }

    private func activityMetric(_ title: String, _ value: Int) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                activityMetricValue(value)
                activityMetricLabel(title)
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 2) {
                activityMetricValue(value)
                activityMetricLabel(title)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func activityMetricValue(_ value: Int) -> some View {
        Text(number(value)).font(.system(size: 15, weight: .semibold)).monospacedDigit().lineLimit(1)
    }

    private func activityMetricLabel(_ title: String) -> some View {
        Text(title).font(.system(size: 11)).foregroundStyle(Appearance.muted).lineLimit(1)
    }

    private var requestStatus: some View {
        let complete = number(totals.completed)
        let stopped = number(totals.stopped)
        let failed = number(totals.failed)
        return Text(language.text("完成 \(complete) · 停止 \(stopped) · 失败 \(failed)",
                                  "\(complete) completed · \(stopped) stopped · \(failed) failed",
                                  "完了 \(complete) · 停止 \(stopped) · 失敗 \(failed)"))
            .font(.system(size: 11))
            .foregroundStyle(Appearance.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func number(_ value: Int?) -> String {
        value?.formatted(.number.locale(language.locale)) ?? "—"
    }
}
