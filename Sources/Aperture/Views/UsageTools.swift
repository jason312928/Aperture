import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum UsagePage: CaseIterable, Identifiable {
    case details, budget, evaluation
    var id: Self { self }

    func title(_ language: AppLanguage) -> String {
        switch self {
        case .details: language.text("请求明细", "Request details", "リクエスト詳細")
        case .budget: language.text("价格与预算", "Pricing and budget", "料金と予算")
        case .evaluation: language.text("批量模型评测", "Batch model evaluation", "モデル一括評価")
        }
    }
}

struct UsageTools: View {
    let records: [UsageRecord]
    let preferences: AppPreferences
    @Binding var page: UsagePage?
    @Environment(\.apertureLanguage) private var language

    var body: some View {
        HStack(spacing: 8) {
            let known = records.compactMap { $0.cost(rates: preferences.usageRates) }
            if !known.isEmpty {
                let approximate = records.contains { $0.tokens?.costUSD == nil && $0.cost(rates: preferences.usageRates) != nil }
                let cost = known.reduce(0, +).formatted(.currency(code: "USD").precision(.fractionLength(2...5)))
                Text((approximate ? "≈ " : "") + cost)
                    .monospacedDigit()
                    .help(language.text("已知费用，含已配置单价的估算", "Known cost, including configured estimates", "設定単価による推定を含む既知の費用"))
            }
            Spacer(minLength: 0)
            let title = language.text("更多用量操作", "More usage options", "使用量の詳細操作")
            Menu {
                ForEach(UsagePage.allCases) { option in Button(option.title(language)) { page = option } }
                Divider()
                Button(language.text("导出当前周期 CSV…", "Export this period as CSV…", "期間の使用量を CSV に書き出す…")) {
                    CSVFile.save(UsageRecord.csv(records, rates: preferences.usageRates), name: "Aperture-usage.csv")
                }
                .disabled(records.isEmpty)
            } label: {
                Icon(.ellipsis, size: 19).frame(width: 29, height: 26)
            }
            .accessibilityLabel(title).help(title)
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
        .apertureFont(12, weight: .medium)
        .foregroundStyle(Appearance.muted)
    }
}

enum CSVFile {
    @MainActor static func save(_ csv: String, name: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = name
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            do { try csv.write(to: url, atomically: true, encoding: .utf8) }
            catch { NSApp.presentError(error) }
        }
    }
}

struct UsageDetailsPage: View {
    let records: [UsageRecord]
    let rates: [String: UsageRate]
    @Environment(\.apertureLanguage) private var language
    @State private var maximum = 30

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if records.isEmpty {
                Text(language.text("这个周期没有请求。", "No requests in this period.", "この期間にリクエストはありません。"))
                    .foregroundStyle(Appearance.muted)
            } else {
                HStack {
                    Text(language.text("显示当前周期的模型请求。", "Model requests for the selected period.", "選択した期間のモデルリクエスト。"))
                        .foregroundStyle(Appearance.muted)
                    Spacer()
                    Button(language.text("导出 CSV…", "Export CSV…", "CSV に書き出す…")) {
                        CSVFile.save(UsageRecord.csv(records, rates: rates), name: "Aperture-usage.csv")
                    }
                    .buttonStyle(ApertureButtonStyle(tone: .outline))
                }
                ForEach(records.sorted { $0.date > $1.date }.prefix(maximum)) { record in
                    request(record)
                    Divider()
                }
                if records.count > maximum {
                    Button(language.text("显示更多", "Show more", "さらに表示")) { maximum += 30 }
                        .buttonStyle(ApertureButtonStyle())
                }
            }
        }
        .apertureFont(12)
    }

    private func request(_ record: UsageRecord) -> some View {
        DisclosureGroup {
            UsageRequestMetrics(record: record, rates: rates, showRequestID: true)
                .padding(.vertical, 7)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(record.model).lineLimit(1).apertureFont(12, weight: .semibold)
                    Text(record.date.formatted(.dateTime.month().day().hour().minute()) + " · " + purpose(record.purpose))
                        .apertureFont(10).foregroundStyle(Appearance.muted)
                }
                Spacer(minLength: 0)
                Text(status(record.status)).apertureFont(10).foregroundStyle(Appearance.muted)
            }
            .padding(.vertical, 3)
        }
    }

    private func status(_ value: Message.Status) -> String {
        switch value {
        case .complete: language.text("完成", "Complete", "完了")
        case .stopped: language.text("已停止", "Stopped", "停止")
        case .error: language.text("失败", "Failed", "失敗")
        }
    }

    private func purpose(_ value: UsagePurpose?) -> String {
        switch value ?? .chat {
        case .chat: language.text("对话", "Chat", "チャット")
        case .compaction: language.text("上下文压缩", "Compaction", "圧縮")
        case .evaluation: language.text("评测", "Evaluation", "評価")
        }
    }
}

struct UsageRequestMetrics: View {
    let record: UsageRecord
    let rates: [String: UsageRate]
    var showRequestID = false
    @Environment(\.apertureLanguage) private var language

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if showRequestID { data(language.text("请求 ID", "Request ID", "リクエスト ID"), record.id) }
            data(language.text("总 Token", "Total tokens", "合計トークン"), record.tokens?.totalTokens?.formatted())
            data(language.text("输入 / 输出", "Input / output", "入力 / 出力"),
                 "\(record.tokens?.inputTokens?.formatted() ?? "—") / \(record.tokens?.outputTokens?.formatted() ?? "—")")
            data(language.text("缓存读取 / 写入", "Cache read / write", "キャッシュ読み取り / 書き込み"),
                 "\(record.tokens?.cacheReadTokens?.formatted() ?? "—") / \(record.tokens?.cacheWriteTokens?.formatted() ?? "—")")
            data(language.text("推理 Token", "Reasoning tokens", "推論トークン"), record.tokens?.reasoningTokens?.formatted())
            if let cost = record.cost(rates: rates) {
                data(record.tokens?.costUSD == nil ? language.text("估算费用", "Estimated cost", "推定料金") :
                     language.text("服务商费用", "Reported cost", "プロバイダ報告料金"),
                     cost.formatted(.currency(code: "USD").precision(.fractionLength(2...6))))
            }
            if let metrics = record.metrics {
                data(language.text("耗时 / 首字", "Duration / first token", "所要時間 / 初回トークン"),
                     "\(seconds(metrics.duration)) / \(metrics.firstToken.map(seconds) ?? "—")")
                data(language.text("输出 Token / 秒", "Output tokens / second", "出力トークン / 秒"),
                     metrics.tokensPerSecond(record.tokens)?.formatted(.number.precision(.fractionLength(1))))
                data(language.text("尝试次数 / HTTP", "Attempts / HTTP", "試行数 / HTTP"),
                     "\(metrics.attempts) / \(metrics.response?.statusCode.map(String.init) ?? "—")")
                if let response = metrics.response {
                    data(language.text("剩余请求 / Token", "Remaining requests / tokens", "残りリクエスト / トークン"),
                         "\(response.remainingRequests?.formatted() ?? "—") / \(response.remainingTokens?.formatted() ?? "—")")
                }
            }
        }
    }

    private func data(_ name: String, _ value: String?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name).foregroundStyle(Appearance.muted)
            Spacer(minLength: 6)
            Text(value ?? "—").font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                .lineLimit(1).truncationMode(.middle)
        }
    }

    private func seconds(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(2))) + " s" }

}

struct UsageBudgetPage: View {
    let chat: ChatStore
    let preferences: AppPreferences
    let records: [UsageRecord]
    @Environment(\.apertureLanguage) private var language
    @State private var selection: Selection?
    @State private var budget = ""
    @State private var input = ""
    @State private var output = ""
    @State private var read = ""
    @State private var write = ""
    @State private var feedback = ""
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            field(language.text("月度预算（USD）", "Monthly budget (USD)", "月間予算（USD）"), value: $budget)
            if let interval = Calendar.current.dateInterval(of: .month, for: .now) {
                let known = records.filter { interval.contains($0.date) }.compactMap { $0.cost(rates: preferences.usageRates) }
                if !known.isEmpty {
                    let total = known.reduce(0, +).formatted(.currency(code: "USD").precision(.fractionLength(2...6)))
                    Text(language.text("本月已知费用（含估算） \(total)", "Known spend this month, including estimates  \(total)", "今月の既知の使用額（推定含む） \(total)"))
                        .font(.caption).foregroundStyle(Appearance.muted)
                }
            }
            Divider()
            Picker(language.text("模型", "Model", "モデル"), selection: $selection) {
                Text(language.text("选择模型", "Select a model", "モデルを選択")).tag(nil as Selection?)
                ForEach(chat.profiles) { profile in
                    Section(profile.name) {
                        ForEach(profile.models, id: \.self) { model in
                            Text(model).tag(Selection(profileId: profile.id, model: model) as Selection?)
                        }
                    }
                }
            }
            .pickerStyle(.menu)
            Text(language.text("每百万 Token 的美元单价。服务商回传费用时，以回传值为准。",
                               "USD per million tokens. A reported charge takes precedence over an estimate.",
                               "100 万トークンあたりの USD 料金。プロバイダが報告した料金が優先されます。"))
                .font(.caption).foregroundStyle(Appearance.muted)
            Group {
                field(language.text("输入", "Input", "入力"), value: $input)
                field(language.text("输出", "Output", "出力"), value: $output)
                field(language.text("缓存读取", "Cache read", "キャッシュ読み取り"), value: $read)
                field(language.text("缓存写入", "Cache write", "キャッシュ書き込み"), value: $write)
            }
            .disabled(selection == nil)
            HStack {
                if !feedback.isEmpty { Text(feedback).foregroundStyle(failed ? Appearance.danger : Appearance.muted) }
                Spacer()
                Button(language.text("保存", "Save", "保存"), action: save)
                    .buttonStyle(ApertureButtonStyle(tone: .outline))
            }
        }
        .apertureFont(12)
        .onAppear {
            budget = preferences.monthlyBudget.map { String($0) } ?? ""
            selection = chat.selection
            loadRates()
        }
        .onChange(of: selection) { _, _ in loadRates() }
    }

    private func field(_ title: String, value: Binding<String>) -> some View {
        HStack(spacing: 7) {
            Text(title)
            Spacer(minLength: 5)
            TextField(title, text: value, prompt: Text("—"))
                .textFieldStyle(.plain).multilineTextAlignment(.trailing)
                .padding(6).modifier(SettingsFieldStyle()).frame(width: 92)
        }
    }

    private func loadRates() {
        let rate = selection.flatMap { preferences.usageRates[$0.pricingKey] }
        input = rate.map { String($0.input) } ?? ""
        output = rate.map { String($0.output) } ?? ""
        read = rate?.cachedInput.map { String($0) } ?? ""
        write = rate?.cacheWrite.map { String($0) } ?? ""
    }

    private func save() {
        do {
            let limit = try positiveNumber(budget, allowZero: false)
            var rate: UsageRate?
            if selection != nil, ![input, output, read, write].allSatisfy({ $0.trimmed.isEmpty }) {
                guard let input = try positiveNumber(input), let output = try positiveNumber(output) else { throw invalid }
                rate = UsageRate(input: input, output: output, cachedInput: try positiveNumber(read), cacheWrite: try positiveNumber(write))
            }
            if let selection { preferences.usageRates[selection.pricingKey] = rate }
            preferences.monthlyBudget = limit
            failed = false
            feedback = language.text("已保存", "Saved", "保存済み")
            if limit != nil { Task { await ChatNotifications.authorize() } }
        } catch {
            failed = true
            feedback = error.localizedDescription
        }
    }

    private func positiveNumber(_ text: String, allowZero: Bool = true) throws -> Double? {
        guard !text.trimmed.isEmpty else { return nil }
        guard let value = Double(text.trimmed), value.isFinite, value >= 0, value <= 1_000_000, allowZero || value > 0 else { throw invalid }
        return value
    }

    private var invalid: ApertureError {
        ApertureError("请输入有效金额。设置单价时，请同时填写输入和输出价格。",
                      "Enter valid amounts. Set both input and output prices for a rate.",
                      "有効な金額を入力してください。単価を設定する場合は入力と出力の両方が必要です。")
    }
}
