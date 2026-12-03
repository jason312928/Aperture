import SwiftUI

struct SettingsView: View {
    let chat: ChatStore
    let preferences: AppPreferences
    let compact: Bool
    let maxHeight: CGFloat
    let close: () -> Void

    @Environment(\.apertureLanguage) private var language
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page: SettingsPage
    @State private var draft: ProfileDraft
    @State private var visibleKey = false
    @State private var discovered: [String] = []
    @State private var checking: Action?
    @State private var feedback: Feedback?
    @State private var confirmDelete = false
    @State private var editorHeight: CGFloat?
    @State private var openSelector: Selector?
    @State private var modelPage: ModelPage?

    private enum Selector { case configuration, preset, protocolKind }
    private enum ModelPage { case library(ModelLibrary.Tab), manual(returnTo: ModelLibrary.Tab?) }

    private enum Action { case list, verify, save, delete }
    private struct Feedback: Equatable { let message: String; var error = false }

    private struct Preset: Hashable {
        let title: String
        let kind: ProviderKind
        let url: String
        var model = ""

        func title(in language: AppLanguage) -> String {
            url.isEmpty ? language.text(title, "OpenAI compatible", "OpenAI 互換") : title
        }
    }

    private static let presets: [Preset] = [
        .init(title: "OpenAI 兼容接口", kind: .compatible, url: ""),
        .init(title: "OpenAI", kind: .openAI, url: "https://api.openai.com/v1"),
        .init(title: "Anthropic", kind: .anthropic, url: "https://api.anthropic.com/v1"),
        .init(title: "Gemini", kind: .google, url: "https://generativelanguage.googleapis.com/v1beta"),
        .init(title: "DeepSeek", kind: .compatible, url: "https://api.deepseek.com", model: "deepseek-chat"),
        .init(title: "OpenRouter", kind: .compatible, url: "https://openrouter.ai/api/v1"),
        .init(title: "Ollama", kind: .compatible, url: "http://127.0.0.1:11434/v1")
    ]

    init(chat: ChatStore, preferences: AppPreferences, initialPage: SettingsPage, selectedID: String?,
         compact: Bool, maxHeight: CGFloat, close: @escaping () -> Void) {
        self.chat = chat
        self.preferences = preferences
        _page = State(initialValue: initialPage)
        self.compact = compact
        self.maxHeight = maxHeight
        self.close = close
        let profile = chat.profiles.first { $0.id == selectedID }
        _draft = State(initialValue: Self.values(profile, language: preferences.language))
    }

    private var current: Profile? { chat.profiles.first { $0.id == draft.id } }
    private var sameEndpoint: Bool {
        current?.kind == draft.kind && current?.baseURL == draft.baseURL.trimmed.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
    }
    private var keepingKey: Bool { current?.hasKey == true && sameEndpoint && !draft.clearKey }
    private var complete: Bool { checking == nil && !draft.models.isEmpty && !draft.baseURL.trimmed.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if modelPage == nil {
                navigation
                Divider()
            }
            switch modelPage {
            case .library(let tab):
                ModelLibrary(models: $draft.models, catalog: discovered, capabilities: draft.modelCapabilities,
                             connectionName: draft.name.trimmed, initialTab: tab,
                             height: modelPageHeight, compact: compact,
                             editManually: { modelPage = .manual(returnTo: $0) }, done: backFromModels)
            case .manual:
                ManualModelEntry(existing: Set(draft.models), height: modelPageHeight, compact: compact,
                                 cancel: backFromModels) { ids in
                    draft.models.append(contentsOf: ids)
                    backFromModels()
                }
            case nil:
                if page == .connections {
                    configuration
                } else {
                    ScrollView {
                        PreferencePages(preferences: preferences, page: page, compact: compact)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: min(174, max(0, maxHeight - 102)))
                }
            }
        }
        .modifier(AperturePanelStyle(compact: compact))
        .onChange(of: draft.kind) { _, _ in clearDiscovery() }
        .onChange(of: draft.baseURL) { _, _ in clearDiscovery() }
        .onChange(of: draft.apiKey) { _, _ in if !draft.apiKey.isEmpty { draft.clearKey = false }; clearDiscovery() }
        .onChange(of: draft.clearKey) { _, _ in clearDiscovery() }
        .onChange(of: draft.name) { _, _ in feedback = nil }
        .onChange(of: language) { old, new in
            if draft.id == nil && draft.name == old.text("自定义连接", "Custom connection", "カスタム接続") {
                draft.name = new.text("自定义连接", "Custom connection", "カスタム接続")
            }
        }
        .onChange(of: draft.models) { _, _ in feedback = nil }
        .background { WindowEscapeHandler(handle: dismiss).accessibilityHidden(true) }
    }

    private var navigation: some View {
        HStack(spacing: 4) {
            ForEach(SettingsPage.allCases, id: \.self) { option in
                let selected = page == option
                Button {
                    openSelector = nil
                    page = option
                } label: {
                    Label(option.title(in: language), systemImage: option.symbol)
                        .font(.system(size: 12, weight: selected ? .semibold : .medium))
                        .padding(.horizontal, compact ? 8 : 11)
                        .frame(height: 29)
                        .background(selected ? Appearance.connectionSelected : .clear, in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(ApertureButtonStyle(radius: 7))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, compact ? 12 : 18)
        .frame(height: 43)
        .disabled(checking != nil)
    }

    private var configuration: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if !compact {
                    connections.frame(width: 166)
                    Divider()
                }
                ScrollView {
                    fields
                        .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { editorHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .frame(height: min(editorHeight ?? 365, max(0, maxHeight - 160)))
            footer
        }
        .onSubmit { if complete && !confirmDelete { save() } }
    }

    private var modelPageHeight: CGFloat { min(420, max(0, maxHeight - 116)) }

    private func dismiss() -> Bool {
        if openSelector != nil { openSelector = nil }
        else if modelPage != nil { backFromModels() }
        else if confirmDelete { confirmDelete = false }
        else { close() }
        return true
    }

    private func backFromModels() {
        switch modelPage {
        case .manual(let tab): modelPage = tab.map(ModelPage.library)
        case .library, nil: modelPage = nil
        }
    }

    private func presented(_ selector: Selector) -> Binding<Bool> {
        Binding {
            openSelector == selector
        } set: { expanded in
            if expanded { openSelector = selector }
            else if openSelector == selector { openSelector = nil }
        }
    }

    private var header: some View {
        HStack(spacing: 9) {
            if modelPage != nil {
                Button(action: backFromModels) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Appearance.muted)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(ApertureButtonStyle(radius: 8))
                .accessibilityLabel(language.text("返回", "Back", "戻る"))
                .help(language.text("返回", "Back", "戻る"))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(headerTitle)
                    .font(.system(size: modelPage == nil ? 19 : 17, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                if modelPage != nil {
                    Text(draft.name.trimmed.isEmpty ? language.text("新建连接", "New connection", "新規接続") : draft.name.trimmed)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Appearance.muted)
                        .lineLimit(1)
                }
            }
            Spacer()
            if modelPage == nil {
                IconButton(icon: .x, label: language.text("关闭", "Close", "閉じる"), size: 16, width: 30, height: 30, action: close)
            }
        }
        .padding(.horizontal, 20)
        .frame(height: 56)
    }

    private var headerTitle: String {
        switch modelPage {
        case .library: language.text("管理模型", "Manage models", "モデルを管理")
        case .manual: language.text("手动输入模型 ID", "Enter model IDs", "モデル ID の手動入力")
        case nil: language.text("设置", "Settings", "設定")
        }
    }

    private var connections: some View {
        VStack(spacing: 6) {
            HStack {
                Text(language.text("连接配置", "Connections", "接続一覧"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Appearance.muted)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button { choose(nil) } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 27, height: 27)
                }
                .buttonStyle(ApertureButtonStyle(radius: 6))
                .disabled(draft.id == nil)
                .accessibilityLabel(language.text("新建连接", "New connection", "新規接続"))
                .help(language.text("新建连接", "New connection", "新規接続"))
            }
            .padding(.leading, 9)
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(chat.profiles) { profile in
                        connectionRow(profile.name, selected: draft.id == profile.id) {
                            if draft.id != profile.id { choose(profile) }
                        }
                    }
                    if draft.id == nil {
                        connectionLabel(language.text("新建连接", "New connection", "新規接続"), selected: true)
                            .background(Appearance.connectionSelected, in: RoundedRectangle(cornerRadius: 7))
                            .accessibilityAddTraits(.isSelected)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 12)
        .background(Appearance.connectionBackground)
        .disabled(checking != nil)
    }

    private func connectionRow(_ name: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            connectionLabel(name, selected: selected)
        }
        .buttonStyle(ApertureButtonStyle(radius: 7))
        .background(selected ? Appearance.connectionSelected : .clear, in: RoundedRectangle(cornerRadius: 7))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .help(name)
    }

    private func connectionLabel(_ name: String, selected: Bool) -> some View {
        Text(name)
            .font(.system(size: 13, weight: selected ? .semibold : .regular))
            .lineLimit(1)
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: 33, alignment: .leading)
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 16) {
            if compact && !chat.profiles.isEmpty {
                formRow(language.text("连接配置", "Connections", "接続一覧")) {
                    SettingsSelector(label: language.text("连接配置", "Connections", "接続一覧"), value: current?.name ?? language.text("新建连接", "New connection", "新規接続"),
                                     options: chat.profiles.map(\.id) + [""], selected: draft.id ?? "",
                                     title: { id in chat.profiles.first { $0.id == id }?.name ?? language.text("新建连接", "New connection", "新規接続") },
                                     choose: { id in choose(chat.profiles.first { $0.id == id }) },
                                     expanded: presented(.configuration))
                }
            }
            connectionFields
            Divider()
            modelFields
            if let feedback {
                Label {
                    Text(feedback.message)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Icon(feedback.error ? .x : .check, size: 14)
                }
                .font(.system(size: 12))
                .foregroundStyle(feedback.error ? Appearance.danger : Appearance.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(9)
                .background(feedback.error ? Appearance.errorFill : Appearance.noticeFill,
                            in: RoundedRectangle(cornerRadius: 7))
                .transition(.opacity)
            }
        }
        .padding(.horizontal, compact ? 18 : 22)
        .padding(.vertical, 17)
        .disabled(checking != nil)
    }

    private var connectionFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionTitle(language.text("连接信息", "Connection details", "接続情報"))
                Spacer()
                if current == nil {
                    SettingsSelector(label: language.text("服务商预设", "Provider presets", "プロバイダのプリセット"), value: language.text("服务商预设", "Provider presets", "プロバイダのプリセット"), options: Self.presets,
                                     title: { $0.title(in: language) }, choose: apply, expanded: presented(.preset))
                        .frame(width: 132)
                }
            }
            formRow(language.text("连接名称", "Connection name", "接続名")) {
                input(language.text("连接名称", "Connection name", "接続名"), text: $draft.name)
                    .onChange(of: draft.name) { _, value in
                        if value.count > 80 { draft.name = String(value.prefix(80)) }
                    }
            }
            formRow(language.text("接口协议", "API protocol", "API プロトコル")) {
                SettingsSelector(label: language.text("接口协议", "API protocol", "API プロトコル"), value: draft.kind.label(in: language), options: ProviderKind.allCases,
                                 selected: draft.kind, title: { $0.label(in: language) }, choose: { draft.kind = $0 },
                                 expanded: presented(.protocolKind))
            }
            formRow("API URL") {
                input("API URL", text: $draft.baseURL, prompt: "https://api.example.com/v1")
            }
            formRow("API Key") { keyField }
            if current?.hasKey == true && sameEndpoint && draft.apiKey.isEmpty {
                Toggle(language.text("移除已保存的密钥", "Remove saved API key", "保存済みの API キーを削除"), isOn: $draft.clearKey)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
                    .foregroundStyle(Appearance.muted)
                    .padding(.leading, 86)
            }
        }
    }

    private var keyField: some View {
        let hint = keepingKey ? language.text("已保存，留空继续使用", "Leave blank to use saved key", "空欄のままなら保存済みのキーを使用") : language.text("输入 API Key", "Enter API key", "API キーを入力")
        return HStack(spacing: 3) {
            Group {
                if visibleKey { TextField("API Key", text: $draft.apiKey, prompt: Text(hint)) }
                else { SecureField("API Key", text: $draft.apiKey, prompt: Text(hint)) }
            }
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            IconButton(icon: visibleKey ? .eyeOff : .eye, label: visibleKey ? language.text("隐藏密钥", "Hide key", "キーを隠す") : language.text("显示密钥", "Show key", "キーを表示"),
                       size: 16, width: 30, height: 28) { visibleKey.toggle() }
        }
        .padding(.leading, 10)
        .padding(.trailing, 3)
        .frame(height: SettingsFieldStyle.height)
        .modifier(SettingsFieldStyle())
    }

    private var modelFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                sectionTitle(language.text("模型", "Models", "モデル"))
                Spacer(minLength: 6)
                SettingsActionButton(title: checking == .list ? language.text("正在获取…", "Fetching…", "取得中…") : language.text("获取模型", "Fetch models", "モデルを取得"), tone: .outline, height: 29) {
                    listModels()
                }
                    .disabled(draft.baseURL.trimmed.isEmpty)
            }
            Button(action: openModelSummary) {
                HStack(spacing: 9) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(modelSummaryTitle)
                            .font(.system(size: 13, weight: .medium))
                        if !draft.models.isEmpty {
                            Text(draft.models.prefix(2).joined(separator: "  ·  "))
                                .font(.system(size: 11))
                                .foregroundStyle(Appearance.muted)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Appearance.muted)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .frame(minHeight: 36)
            }
            .buttonStyle(ApertureButtonStyle(radius: 8))
            .modifier(SettingsFieldStyle())
            .help(language.text("管理模型", "Manage models", "モデルを管理"))
        }
    }

    private var modelSummaryTitle: String {
        if !draft.models.isEmpty { return language.text("已添加 \(draft.models.count) 个模型", "\(draft.models.count) models added",
            "モデル \(draft.models.count) 件を追加済み") }
        return discovered.isEmpty ? language.text("添加模型 ID", "Add model IDs", "モデル ID を追加") : language.text("浏览模型目录", "Browse model catalog", "モデルカタログを表示")
    }

    private func openModelSummary() {
        if !draft.models.isEmpty { modelPage = .library(.added) }
        else if !discovered.isEmpty { modelPage = .library(.available) }
        else { modelPage = .manual(returnTo: nil) }
    }

    private var footer: some View {
        SettingsFooter(compact: compact) {
            if let id = current?.id {
                if confirmDelete {
                    SettingsActionButton(title: language.text("确认删除", "Confirm deletion", "削除を確定"), tone: .danger) {
                        run(.delete) {
                            try await chat.deleteProfile(id)
                            choose(nil)
                        }
                    }
                    SettingsActionButton(title: language.text("取消", "Cancel", "キャンセル"), tone: .plain) { confirmDelete = false }
                } else {
                    Button { confirmDelete = true } label: {
                        HStack(spacing: 6) {
                            Icon(.trash2, size: 15)
                            Text(language.text("删除连接", compact ? "Delete" : "Delete connection", "接続を削除"))
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Appearance.muted)
                        .padding(.horizontal, 8)
                        .frame(height: 34)
                    }
                    .buttonStyle(ApertureButtonStyle(radius: 8))
                    .accessibilityLabel(language.text("删除连接", "Delete connection", "接続を削除"))
                    .disabled(checking != nil)
                }
            }
            Spacer(minLength: 4)
            if !confirmDelete {
                SettingsActionButton(title: checking == .verify ? language.text("正在验证…", "Verifying…", "確認中…") : language.text("验证连接", compact ? "Verify" : "Verify connection",
                    "接続を確認"), tone: .outline) { verify() }
                    .disabled(!complete)
                SettingsActionButton(title: checking == .save ? language.text("正在保存…", "Saving…", "保存中…") : language.text("保存设置", compact ? "Save" : "Save settings",
                    "設定を保存"), tone: .primary) { save() }
                    .disabled(!complete)
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 14, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
    }

    private func formRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Appearance.muted)
                .frame(width: 76, alignment: .leading)
                .accessibilityHidden(true)
            content()
        }
    }

    private func input(_ label: String, text: Binding<String>, prompt: String? = nil) -> some View {
        TextField(label, text: text, prompt: prompt.map { Text($0).foregroundStyle(Appearance.muted) })
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .padding(.horizontal, 10)
            .frame(height: SettingsFieldStyle.height)
            .modifier(SettingsFieldStyle())
    }

    private static func values(_ profile: Profile?, language: AppLanguage) -> ProfileDraft {
        guard let profile else { return ProfileDraft(name: language.text("自定义连接", "Custom connection", "カスタム接続")) }
        let models = ModelIDs.unique(profile.models).filter { !$0.isEmpty }
        return ProfileDraft(id: profile.id, kind: profile.kind, baseURL: profile.baseURL, name: profile.name,
                            models: models, modelCapabilities: profile.modelCapabilities ?? [:])
    }

    private func clearDiscovery() {
        feedback = nil
        discovered = []
        draft.modelCapabilities = sameEndpoint ? current?.modelCapabilities ?? [:] : [:]
    }

    private func choose(_ profile: Profile?) {
        draft = Self.values(profile, language: language)
        visibleKey = false
        confirmDelete = false
        clearDiscovery()
    }

    private func apply(_ preset: Preset) {
        draft = ProfileDraft(kind: preset.kind, baseURL: preset.url, name: preset.title(in: language))
        draft.models = preset.model.isEmpty ? [] : [preset.model]
        clearDiscovery()
    }

    private func run(_ action: Action, operation: @escaping () async throws -> Void) {
        guard checking == nil else { return }
        checking = action
        feedback = nil
        Task {
            defer { checking = nil }
            do { try await operation() }
            catch { showFeedback(Feedback(message: error.localizedDescription, error: true)) }
        }
    }

    private func showFeedback(_ value: Feedback) {
        withAnimation(reduceMotion ? nil : Appearance.quick) { feedback = value }
    }

    private func listModels() {
        let request = draft
        run(.list) {
            let connection = try await chat.local.connection(request)
            let result = try await chat.worker.models(connection)
            discovered = result.map(\.id)
            var capabilities = draft.modelCapabilities
            for model in result {
                capabilities[model.id] = model.capabilities.isEmpty ? nil : model.capabilities
            }
            draft.modelCapabilities = capabilities
            if discovered.isEmpty {
                showFeedback(Feedback(message: language.text("服务商未返回模型，可手动输入 ID。", "The provider returned no models. You can enter an ID manually.",
                    "プロバイダからモデルが返されませんでした。ID を手動で入力できます。")))
            } else {
                confirmDelete = false
                modelPage = .library(.available)
            }
        }
    }

    private func verify() {
        guard let model = draft.models.first else { return }
        let request = draft
        run(.verify) {
            guard model.utf16.count <= ModelIDs.maximumLength else {
                throw ApertureError(language.text("模型 ID 最多 \(ModelIDs.maximumLength) 个字符。", "Model IDs can have up to \(ModelIDs.maximumLength) characters.",
                    "モデル ID は \(ModelIDs.maximumLength) 文字までです。"))
            }
            let connection = try await chat.local.connection(request)
            try await chat.worker.verify(connection, model: model)
            showFeedback(Feedback(message: language.text("\(model) 已成功返回回复。", "\(model) returned a reply.", "\(model) から応答がありました。")))
        }
    }

    private func save() {
        let request = draft
        run(.save) {
            try await chat.saveProfile(request)
            close()
        }
    }
}

struct SettingsFooter<Content: View>: View {
    let compact: Bool
    @ViewBuilder let content: Content

    var body: some View {
        Divider()
        HStack(spacing: 8) { content }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, compact ? 15 : 19)
            .frame(height: 58)
            .background(Appearance.modalFooter)
    }
}

struct SettingsActionButton: View {
    let title: String
    let tone: ApertureButtonStyle.Tone
    var height: CGFloat = 34
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 10)
                .frame(height: height)
        }
        .buttonStyle(ApertureButtonStyle(tone: tone, radius: 8))
    }
}
