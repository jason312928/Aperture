import SwiftUI

struct WebSearchSettings: View {
    let chat: ChatStore
    @Environment(\.apertureLanguage) private var language
    @State private var engine = SearchEngine.pageOnly
    @State private var endpoint = ""
    @State private var key = ""
    @State private var clearKey = false
    @State private var saving = false
    @State private var feedback = ""
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(language.text("先在生成选项中开启联网。搜索服务会收到当前消息中的查询词，读取的网页会作为本轮的引用资料。",
                               "Turn on web sources in Generation options. The search provider receives the query from the current message. Readable pages become sources for that reply.",
                               "生成オプションでウェブ情報源を有効にします。検索サービスには現在のメッセージの検索語が送られ、取得したページが回答の情報源になります。"))
                .foregroundStyle(Appearance.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text(language.text("搜索服务", "Search provider", "検索サービス")).apertureFont(13, weight: .medium)
                Spacer()
                Picker("", selection: $engine) {
                    ForEach(SearchEngine.allCases) { option in Text(label(option)).tag(option) }
                }
                .labelsHidden().pickerStyle(.menu).fixedSize()
            }
            Divider()
            if engine == .searxng {
                TextField("https://search.example.com", text: $endpoint)
                    .textFieldStyle(.plain).padding(8).modifier(SettingsFieldStyle())
                Text(language.text("在 SearXNG 实例上启用 JSON 搜索格式。", "Enable JSON search format on your SearXNG instance.", "SearXNG インスタンスで JSON 検索を有効にしてください。"))
                    .foregroundStyle(Appearance.muted).apertureFont(11)
            } else if engine != .pageOnly {
                SecureField(keepingKey ? language.text("留空继续使用已保存的密钥", "Leave blank to keep the saved key", "空欄で保存済みキーを使用") : "API Key", text: $key)
                    .textFieldStyle(.plain).padding(8).modifier(SettingsFieldStyle())
                if keepingKey && key.isEmpty {
                    Toggle(language.text("移除已保存的密钥", "Remove saved key", "保存済みのキーを削除"), isOn: $clearKey)
                        .toggleStyle(.checkbox)
                }
            }
            HStack {
                if !feedback.isEmpty { Text(feedback).foregroundStyle(failed ? Appearance.danger : Appearance.muted) }
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button(language.text("保存", "Save", "保存"), action: save)
                    .buttonStyle(ApertureButtonStyle(tone: .outline))
                    .disabled(saving || engine == .searxng && endpoint.trimmed.isEmpty)
            }
        }
        .apertureFont(12)
        .onAppear {
            engine = chat.webSearchPreferences.engine
            endpoint = chat.webSearchPreferences.endpoint
        }
        .onChange(of: engine) { _, _ in key = ""; clearKey = false; feedback = "" }
    }

    private var keepingKey: Bool { engine == chat.webSearchPreferences.engine && chat.webSearchPreferences.hasKey }

    private func label(_ engine: SearchEngine) -> String {
        engine == .pageOnly ? language.text("仅读取链接", "Read links only", "リンクの読み込みのみ") : engine.title
    }

    private func save() {
        saving = true
        feedback = ""
        Task {
            defer { saving = false }
            do {
                try await chat.saveWebSearch(engine, endpoint: endpoint, apiKey: key, clearKey: clearKey)
                key = ""
                clearKey = false
                failed = false
                feedback = language.text("已保存", "Saved", "保存済み")
            } catch {
                failed = true
                feedback = error.localizedDescription
            }
        }
    }
}
