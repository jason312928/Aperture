import SwiftUI

struct GenerationControls: View {
    let chat: ChatStore
    let openWebSettings: () -> Void
    @Environment(\.apertureLanguage) private var language
    @AperturePalette private var palette
    @State private var open = false
    @State private var advanced = false

    var body: some View {
        let title = language.text("生成选项", "Generation options", "生成オプション")
        Button {
            advanced = false
            open.toggle()
        } label: {
            Group {
                if chat.searchEnabled { Image(systemName: "globe").font(.system(size: 13, weight: .medium)) }
                else { Icon(.ellipsis, size: 15) }
            }
            .foregroundStyle(chat.searchEnabled ? palette.tint : palette.muted)
            .frame(width: 26, height: WorkspaceChrome.controlSize)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(title)
        .help(title)
        .restoresWorkspaceFocus(to: .generation)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            Group {
                if advanced {
                    GenerationEditor(chat: chat) { advanced = false }
                } else {
                    compactOptions
                }
            }
            .padding(13)
            .frame(width: advanced ? 303 : 249)
            .apertureFont(12)
        }
        .onChange(of: chat.draftKey) { _, _ in open = false }
    }

    private var compactOptions: some View {
        VStack(alignment: .leading, spacing: 8) {
            let webTitle = language.text("联网辅助回答", "Use web sources", "ウェブ情報源を使用")
            Toggle(webTitle, isOn: Binding(get: { chat.searchEnabled }, set: { _ in
                Task {
                    do { try await chat.toggleSearch() }
                    catch { chat.notice = error.localizedDescription }
                }
            }))
            .toggleStyle(.switch).controlSize(.small).disabled(chat.isGenerating)
            HStack {
                Text(engineLabel).foregroundStyle(palette.muted)
                Spacer()
                Button(language.text("搜索设置…", "Search settings…", "検索設定…")) {
                    open = false
                    openWebSettings()
                }
                .buttonStyle(.plain)
            }
            .apertureFont(11)
            Divider()
            Button {
                advanced = true
            } label: {
                HStack {
                    Text(language.text("高级参数", "Advanced parameters", "詳細パラメータ"))
                    Spacer()
                    Icon(.chevronRight, size: 12).foregroundStyle(palette.muted)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(chat.isGenerating)
            ExactTokenCount(chat: chat)
        }
    }

    private var engineLabel: String {
        chat.webSearchPreferences.engine == .pageOnly
            ? language.text("仅读取消息中的链接", "Read links in the message", "メッセージ内のリンクを読む")
            : chat.webSearchPreferences.engine.title
    }
}

struct ExactTokenCount: View {
    let chat: ChatStore
    @Environment(\.apertureLanguage) private var language
    @State private var counting = false
    @State private var output: String?
    @State private var task: Task<Void, Never>?

    private struct Input: Equatable {
        let selection: Selection?
        let draft: SavedDraft?
        let history: Conversation?
        let options: GenerationOptions?
    }

    var body: some View {
        let input = Input(selection: chat.selection, draft: chat.drafts.snapshot(for: chat.draftKey),
                          history: chat.active, options: chat.options)
        VStack(alignment: .leading, spacing: 3) {
            Button {
                count()
            } label: {
                HStack(spacing: 6) {
                    if counting { ProgressView().controlSize(.mini) }
                    Text(language.text("向服务商计算输入 Token", "Count input tokens with provider", "プロバイダで入力トークンを計算"))
                }
            }
            .buttonStyle(.plain)
            .disabled(counting || chat.isGenerating || chat.selection == nil)
            if let output { Text(output).font(.caption).foregroundStyle(Appearance.muted) }
        }
        .onChange(of: input) { _, _ in cancel() }
        .onDisappear(perform: cancel)
    }

    private func count() {
        counting = true
        output = nil
        task = Task {
            defer { if !Task.isCancelled { counting = false } }
            do {
                let count = try await chat.exactInputCount()
                guard !Task.isCancelled else { return }
                if let count {
                    let value = count.formatted()
                    output = language.text("输入 \(value) Token（服务商返回）", "\(value) input tokens (provider count)", "入力 \(value) トークン（プロバイダ計数）")
                } else {
                    output = language.text("当前连接没有返回计数。", "The connection didn't return a count.", "この接続からカウントを取得できませんでした。")
                }
            } catch { if !Task.isCancelled { output = error.localizedDescription } }
        }
    }

    private func cancel() { task?.cancel(); task = nil; output = nil; counting = false }
}

private struct GenerationEditor: View {
    let chat: ChatStore
    let close: () -> Void
    @Environment(\.apertureLanguage) private var language
    @State private var temperature = ""
    @State private var topP = ""
    @State private var maxTokens = ""
    @State private var stop = ""
    @State private var custom = ""
    @State private var automatic = true
    @State private var error = ""
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                IconButton(icon: .chevronLeft, label: language.text("返回", "Back", "戻る"), size: 12, width: 20, height: 24, action: close)
                Text(language.text("高级参数", "Advanced parameters", "詳細パラメータ")).apertureFont(13, weight: .semibold)
                Spacer()
            }
            field("Temperature", text: $temperature, hint: "0–2")
            field("Top-P", text: $topP, hint: "0–1")
            field(language.text("最大输出", "Max output", "最大出力"), text: $maxTokens, hint: "Token")
            field(language.text("停止词", "Stop sequences", "停止シーケンス"), text: $stop, hint: language.text("用逗号分隔", "Comma separated", "カンマ区切り"))
            field(language.text("自定义 JSON", "Custom JSON", "カスタム JSON"), text: $custom, hint: "{ }")
            Toggle(language.text("自动压缩长对话", "Auto-compact long chats", "長いチャットを自動圧縮"), isOn: $automatic)
                .toggleStyle(.checkbox)
            if let summary = chat.active?.contextSummary {
                Divider()
                DisclosureGroup(language.text("上下文摘要", "Context summary", "コンテキスト要約")) {
                    ScrollView { Text(summary.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(maxHeight: 120)
                    Button(language.text("清除摘要", "Clear summary", "要約を消去")) { run { try await chat.clearSummary() } }
                        .buttonStyle(.plain)
                }
            }
            if !error.isEmpty { Text(error).font(.caption).foregroundStyle(Appearance.danger) }
            HStack {
                Button(language.text("恢复默认", "Reset", "初期化")) { run { try await chat.setOptions(nil); close() } }
                    .buttonStyle(ApertureButtonStyle())
                Spacer()
                Button(language.text("保存", "Save", "保存"), action: save)
                    .buttonStyle(ApertureButtonStyle(tone: .outline))
            }
            .disabled(busy || chat.isGenerating)
        }
        .onAppear { load() }
    }

    private func field(_ title: String, text: Binding<String>, hint: String) -> some View {
        HStack(spacing: 6) {
            Text(title).frame(width: 105, alignment: .leading)
            TextField(title, text: text, prompt: Text(hint))
                .textFieldStyle(.plain).padding(6).modifier(SettingsFieldStyle())
        }
    }

    private func load() {
        let options = chat.options
        temperature = options?.temperature.map { String($0) } ?? ""
        topP = options?.topP.map { String($0) } ?? ""
        maxTokens = options?.maxOutputTokens.map { String($0) } ?? ""
        stop = options?.stopSequences?.joined(separator: ", ") ?? ""
        custom = options?.customJSON ?? ""
        automatic = options?.automaticCompaction != false
    }

    private func save() {
        run {
            let parsedTemp = try number(temperature, range: 0...2)
            let parsedTop = try number(topP, range: 0...1)
            let parsedMax = Int(maxTokens.trimmed)
            guard maxTokens.trimmed.isEmpty || parsedMax.map({ (1...2_000_000).contains($0) }) == true else { throw invalid }
            let stages = stop.split(whereSeparator: { ",，\n".contains($0) }).map { String($0).trimmed }.filter { !$0.isEmpty }
            guard stages.count <= 16, stages.allSatisfy({ $0.count <= 400 }), custom.utf8.count <= 24_000 else { throw invalid }
            let json = custom.trimmed
            if !json.isEmpty {
                let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
                guard let object else { throw invalid }
                let reserved: Set<String> = ["model", "messages", "input", "contents", "system", "systemInstruction",
                    "system_instruction", "instructions", "stream", "stream_options", "tools", "store", "background",
                    "previous_response_id", "conversation", "__proto__", "constructor", "prototype"]
                guard reserved.isDisjoint(with: object.keys) else {
                    throw ApertureError("自定义 JSON 包含保留的请求字段。", "Custom JSON contains a reserved request field.", "カスタム JSON に予約済みのフィールドがあります。")
                }
            }
            try await chat.setOptions(GenerationOptions(temperature: parsedTemp, topP: parsedTop, maxOutputTokens: parsedMax,
                stopSequences: stages.isEmpty ? nil : stages, customJSON: json.isEmpty ? nil : json,
                automaticCompaction: automatic ? nil : false))
            close()
        }
    }

    private var invalid: ApertureError {
        ApertureError("请检查参数范围与 JSON 格式。", "Check the parameter ranges and JSON format.", "パラメータの範囲と JSON 形式を確認してください。")
    }

    private func number(_ value: String, range: ClosedRange<Double>) throws -> Double? {
        let source = value.trimmed
        if source.isEmpty { return nil }
        guard let number = Double(source), range.contains(number) else { throw invalid }
        return number
    }

    private func run(_ action: @escaping () async throws -> Void) {
        busy = true
        error = ""
        Task {
            defer { busy = false }
            do { try await action() }
            catch { self.error = error.localizedDescription }
        }
    }
}
