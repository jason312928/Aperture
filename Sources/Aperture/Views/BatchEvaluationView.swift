import SwiftUI

struct BatchEvaluationView: View {
    let chat: ChatStore
    @Environment(\.apertureLanguage) private var language
    @State private var prompts = ""
    @State private var selected: Set<Selection> = []
    @State private var results: [Attempt] = []
    @State private var task: Task<Void, Never>?
    @State private var total = 0
    @State private var invalid = ""

    private struct Attempt: Identifiable {
        let id = UUID()
        let selection: Selection
        let prompt: String
        let result: EvaluationResult?
        let error: String?
    }

    private var lines: [String] { prompts.split(whereSeparator: \.isNewline).map { String($0).trimmed }.filter { !$0.isEmpty } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(language.text("每行一条提示。每个所选模型都会独立回答同一组提示，计入正常 API 用量。",
                               "Enter one prompt per line. Each selected model answers the same prompts independently and uses its normal API quota.",
                               "1 行に 1 つのプロンプトを入力してください。各モデルに同じプロンプトが送信され、通常の API 使用量に含まれます。"))
                .font(.caption).foregroundStyle(Appearance.muted)
            TextEditor(text: $prompts)
                .scrollContentBackground(.hidden).padding(5).frame(height: 82)
                .modifier(SettingsFieldStyle())
                .accessibilityLabel(language.text("评测提示", "Evaluation prompts", "評価プロンプト"))
                .disabled(task != nil)
            modelPicker
            if !invalid.isEmpty { Text(invalid).foregroundStyle(Appearance.danger) }
            HStack {
                if total > 0 {
                    Text("\(results.count)/\(total)").monospacedDigit().foregroundStyle(Appearance.muted)
                }
                Spacer()
                if task != nil {
                    Button(language.text("停止", "Stop", "停止")) { task?.cancel() }
                        .buttonStyle(ApertureButtonStyle())
                } else {
                    Button(language.text("运行评测", "Run evaluation", "評価を実行"), action: run)
                        .buttonStyle(ApertureButtonStyle(tone: .outline))
                        .disabled(lines.isEmpty || selected.isEmpty)
                }
            }
            ForEach(results) { result in
                resultRow(result)
                Divider()
            }
        }
        .apertureFont(12)
        .onAppear { if selected.isEmpty, let selection = chat.selection { selected = [selection] } }
        .onDisappear { task?.cancel() }
    }

    private var modelPicker: some View {
        let title = language.text("选择模型（\(selected.count)）", "Select models (\(selected.count))", "モデルを選択（\(selected.count)）")
        return Menu(title) {
            ForEach(chat.profiles) { profile in
                Menu(profile.name) {
                    ForEach(profile.models, id: \.self) { model in
                        let selection = Selection(profileId: profile.id, model: model)
                        Toggle(model, isOn: Binding(get: { selected.contains(selection) }, set: {
                            if $0 { selected.insert(selection) }
                            else { selected.remove(selection) }
                        }))
                    }
                }
            }
        }
        .menuStyle(.borderlessButton).fixedSize()
        .disabled(task != nil)
    }

    private func resultRow(_ attempt: Attempt) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 5) {
                Text(attempt.prompt).foregroundStyle(Appearance.muted).textSelection(.enabled)
                if let result = attempt.result, !result.reply.isEmpty {
                    MarkdownView(id: result.id, content: result.reply)
                }
                if let error = attempt.error {
                    Text(error).foregroundStyle(Appearance.danger)
                }
            }
            .padding(.vertical, 5)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(attempt.selection.model).apertureFont(12, weight: .semibold).lineLimit(1)
                    Text(attempt.prompt).apertureFont(11).foregroundStyle(Appearance.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
                if let metrics = attempt.result?.usage.metrics {
                    Text(metrics.duration.formatted(.number.precision(.fractionLength(2))) + " s")
                        .monospacedDigit().foregroundStyle(Appearance.muted)
                }
            }
        }
    }

    private func run() {
        let prompts = lines
        let models = chat.profiles.flatMap { profile in profile.models.map { Selection(profileId: profile.id, model: $0) } }
            .filter(selected.contains)
        guard prompts.count <= 40, prompts.allSatisfy({ $0.utf8.count <= 40_000 }),
              !models.isEmpty, prompts.count * models.count <= 120 else {
            invalid = language.text("最多 40 条提示、120 次模型请求。", "Use up to 40 prompts and 120 model requests.", "最大 40 件のプロンプト、120 件のモデルリクエストに対応します。")
            return
        }
        invalid = ""
        total = prompts.count * models.count
        results = []
        task = Task {
            defer { task = nil }
            for prompt in prompts {
                for model in models {
                    if Task.isCancelled { return }
                    do {
                        let result = try await chat.evaluate(prompt, selection: model)
                        if Task.isCancelled { return }
                        results.append(Attempt(selection: model, prompt: prompt, result: result, error: result.error))
                    } catch {
                        if Task.isCancelled { return }
                        results.append(Attempt(selection: model, prompt: prompt, result: nil, error: error.localizedDescription))
                    }
                }
            }
        }
    }
}
