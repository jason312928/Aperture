import SwiftUI

struct ModelLibrary: View {
    @Environment(\.apertureLanguage) private var language
    enum Tab { case available, added }

    @Binding var models: [String]
    let catalog: [String]
    let capabilities: [String: Set<ModelCapability>]
    let connectionName: String
    let height: CGFloat
    let compact: Bool
    let editManually: (Tab) -> Void
    let done: () -> Void

    @State private var tab: Tab
    @State private var query = ""
    @State private var selected: Set<String> = []
    @FocusState private var searchFocused: Bool

    init(models: Binding<[String]>, catalog: [String], capabilities: [String: Set<ModelCapability>],
         connectionName: String, initialTab: Tab, height: CGFloat, compact: Bool,
         editManually: @escaping (Tab) -> Void, done: @escaping () -> Void) {
        _models = models
        self.catalog = catalog
        self.capabilities = capabilities
        self.connectionName = connectionName
        self.height = height
        self.compact = compact
        self.editManually = editManually
        self.done = done
        _tab = State(initialValue: initialTab)
    }

    var body: some View {
        let added = Set(models)
        let available = catalog.filter { !added.contains($0) }
        let entries = tab == .available ? available : models
        let terms = ModelIDs.searchTerms(query)
        let groups = ModelGroup.groups(for: entries, fallback: connectionName.isEmpty ? language.text("其他模型", "Other models", "その他のモデル") : connectionName,
                                       terms: terms)
        let results = groups.flatMap(\.models)

        VStack(spacing: 0) {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    searchField
                    SettingsActionButton(title: language.text("手动输入", "Enter manually", "手動で入力"), tone: .outline) { editManually(tab) }
                        .help(language.text("手动输入或粘贴模型 ID", "Type or paste model IDs", "モデル ID を入力またはペースト"))
                }
                HStack(spacing: 4) {
                    if !catalog.isEmpty {
                        tabButton(language.text("可添加", "Available", "追加可能"), count: available.count, for: .available)
                        tabButton(language.text("已添加", "Added", "追加済み"), count: models.count, for: .added)
                    } else {
                        Text(language.text("已添加 · \(models.count)", "Added · \(models.count)", "追加済み · \(models.count) 件"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Appearance.muted)
                            .padding(.leading, 9)
                            .frame(height: 28)
                    }
                    Spacer(minLength: 4)
                    if !results.isEmpty {
                        selectResults(results, filtered: !terms.isEmpty)
                    }
                }
                modelList(groups, emptyMessage: emptyMessage(hasQuery: !terms.isEmpty, noEntries: entries.isEmpty))
            }
            .padding(.horizontal, compact ? 15 : 22)
            .padding(.vertical, 14)
            .frame(height: height)

            SettingsFooter(compact: compact) {
                Text(language.text("已选 \(selected.count) 项", "\(selected.count) selected", "\(selected.count) 件を選択中"))
                    .foregroundStyle(Appearance.muted)
                    .monospacedDigit()
                Spacer(minLength: 4)
                SettingsActionButton(title: language.text("返回设置", "Back to settings", "設定に戻る"), tone: .outline, action: done)
                SettingsActionButton(title: actionTitle, tone: tab == .available ? .primary : .danger) {
                    applySelection(from: entries)
                }
                .disabled(selected.isEmpty)
            }
        }
        .task { searchFocused = true }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Icon(.search, size: 15).foregroundStyle(Appearance.muted)
            TextField(language.text("搜索模型或品牌", "Search models or brands", "モデルやブランドを検索"), text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($searchFocused)
            if !query.isEmpty {
                IconButton(icon: .x, label: language.text("清除搜索", "Clear search", "検索をクリア"), size: 13, width: 25, height: 25) {
                    query = ""
                    searchFocused = true
                }
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .frame(height: SettingsFieldStyle.height)
        .modifier(SettingsFieldStyle())
    }

    private func tabButton(_ title: String, count: Int, for value: Tab) -> some View {
        Button {
            guard tab != value else { return }
            tab = value
            selected.removeAll()
        } label: {
            HStack(spacing: 5) {
                Text(title)
                Text(count, format: .number)
                    .foregroundStyle(Appearance.muted)
                    .monospacedDigit()
            }
            .font(.system(size: 12, weight: tab == value ? .semibold : .medium))
            .padding(.horizontal, 9)
            .frame(height: 28)
        }
        .buttonStyle(ApertureButtonStyle(tone: tab == value ? .muted : .plain, radius: 7))
        .accessibilityLabel(title)
        .accessibilityValue(language.text("\(count) 个模型", "\(count) models", "モデル \(count) 件"))
        .accessibilityAddTraits(tab == value ? [.isSelected] : [])
    }

    private func selectResults(_ results: [String], filtered: Bool) -> some View {
        let allSelected = results.allSatisfy { selected.contains($0) }
        let title = allSelected ? (filtered ? language.text("取消全选结果", "Deselect all matches", "検索結果の選択をすべて解除") : language.text("取消全选", "Deselect all", "すべての選択を解除"))
            : (filtered ? language.text("全选 \(results.count) 个结果", "Select all \(results.count) matches", "検索結果 \(results.count) 件をすべて選択") : language.text("全选 \(results.count) 个", "Select all \(results.count)",
                "\(results.count) 件をすべて選択"))
        return SettingsActionButton(title: title, tone: .plain, height: 28) {
            if allSelected { selected.subtract(results) }
            else { selected.formUnion(results) }
        }
    }

    private func modelList(_ groups: [ModelGroup], emptyMessage: String) -> some View {
        Group {
            if groups.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "square.stack")
                        .font(.system(size: 20, weight: .light))
                        .accessibilityHidden(true)
                    Text(emptyMessage)
                        .font(.system(size: 13))
                }
                .foregroundStyle(Appearance.muted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 1) {
                            Color.clear.frame(height: 0).id(0).accessibilityHidden(true)
                            ForEach(groups) { group in
                                brandHeader(group)
                                ForEach(group.models, id: \.self) { model in modelRow(model) }
                            }
                        }
                        .padding(5)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .onChange(of: query) { _, _ in proxy.scrollTo(0, anchor: .top) }
                    .onChange(of: tab) { _, _ in proxy.scrollTo(0, anchor: .top) }
                }
            }
        }
        .clipShape(.rect(cornerRadius: 8))
        .modifier(SettingsFieldStyle())
    }

    private func brandHeader(_ group: ModelGroup) -> some View {
        HStack(spacing: 7) {
            Text(group.name).fontWeight(.semibold)
            Text(group.models.count, format: .number)
                .monospacedDigit()
            Spacer(minLength: 0)
        }
        .font(.system(size: 11))
        .foregroundStyle(Appearance.muted)
        .padding(.horizontal, 9)
        .frame(height: 29)
        .overlay(alignment: .bottom) { Divider().padding(.horizontal, 9) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func modelRow(_ model: String) -> some View {
        let checked = selected.contains(model)
        let supported = ModelCapability.allCases.filter { capabilities[model]?.contains($0) == true }
        return HStack(spacing: 0) {
            Button {
                if checked { selected.remove(model) }
                else { selected.insert(model) }
            } label: {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(checked ? Appearance.accent : .clear)
                        .strokeBorder(checked ? Color.clear : Appearance.line)
                        .overlay {
                            if checked {
                                Icon(.check, size: 11, stroke: 2.5).foregroundStyle(Appearance.primaryLabel)
                            }
                        }
                        .frame(width: 15, height: 15)
                        .accessibilityHidden(true)
                    Text(model)
                        .font(.system(size: 13))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 9)
                .frame(minHeight: 32)
            }
            .buttonStyle(ApertureButtonStyle(radius: 5))
            .accessibilityAddTraits(checked ? [.isSelected] : [])
            .accessibilityValue(supported.map { $0.label(in: language) }.joined(separator: language.text("、", ", ", "、")))
            .help(model)

            if !supported.isEmpty {
                CapabilityBadges(capabilities: supported)
                    .padding(.trailing, 9)
            }
        }
        .background(checked ? Appearance.raised : .clear, in: RoundedRectangle(cornerRadius: 5))
    }

    private func emptyMessage(hasQuery: Bool, noEntries: Bool) -> String {
        if hasQuery && !noEntries { return language.text("没有匹配的模型", "No matching models", "一致するモデルが見つかりません") }
        return tab == .available ? language.text("目录中的模型均已添加", "All models in this catalog have been added", "カタログのモデルはすべて追加済みです") : language.text("尚未添加模型", "No models added",
            "モデルはまだ追加されていません")
    }

    private var actionTitle: String {
        if tab == .available {
            return selected.isEmpty ? language.text("添加模型", "Add models", "モデルを追加")
                : language.text("添加 \(selected.count) 个模型", "Add \(selected.count) models", "モデルを \(selected.count) 件追加")
        }
        return selected.isEmpty ? language.text("移除模型", "Remove models", "モデルを削除")
            : language.text("移除 \(selected.count) 个模型", "Remove \(selected.count) models", "モデルを \(selected.count) 件削除")
    }

    private func applySelection(from entries: [String]) {
        if tab == .available {
            models.append(contentsOf: entries.filter { selected.contains($0) })
            done()
        } else {
            models.removeAll { selected.contains($0) }
            selected.removeAll()
        }
    }
}

private struct CapabilityBadges: View {
    @Environment(\.apertureLanguage) private var language
    let capabilities: [ModelCapability]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(capabilities, id: \.self) { capability in
                Image(systemName: symbol(for: capability))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Appearance.muted)
                    .frame(width: 20, height: 19)
                    .background(Appearance.raised, in: RoundedRectangle(cornerRadius: 5))
                    .help(capability.label(in: language))
            }
        }
        .fixedSize()
        .accessibilityHidden(true)
    }

    private func symbol(for capability: ModelCapability) -> String {
        switch capability {
        case .imageInput: "eye"
        case .videoInput: "video"
        case .reasoning: "lightbulb"
        case .tools: "wrench"
        case .webSearch: "globe"
        }
    }
}

struct ManualModelEntry: View {
    @Environment(\.apertureLanguage) private var language
    let existing: Set<String>
    let height: CGFloat
    let compact: Bool
    let cancel: () -> Void
    let add: ([String]) -> Void

    @State private var text = ""
    @FocusState private var editorFocused: Bool

    var body: some View {
        let ids = ModelIDs.parse(text).filter { !existing.contains($0) }
        let hasLongID = ids.contains { $0.utf16.count > ModelIDs.maximumLength }

        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $text)
                    .font(.system(size: 12.5, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(7)
                    .focused($editorFocused)
                    .accessibilityLabel(language.text("模型 ID", "Model IDs", "モデル ID"))
                    .accessibilityHint(language.text("每行一个，也可用逗号分隔", "Use one per line or separate with commas", "1 行に 1 件、またはカンマ区切りで入力"))
                if text.isEmpty {
                    Text(language.text("每行一个模型 ID，也可用逗号分隔", "Enter one model ID per line or separate them with commas", "モデル ID を 1 行に 1 件、またはカンマ区切りで入力"))
                        .font(.system(size: 13))
                        .foregroundStyle(Appearance.muted)
                        .padding(.horizontal, 12)
                        .padding(.top, 11)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .modifier(SettingsFieldStyle())
            .padding(.horizontal, compact ? 15 : 22)
            .padding(.vertical, 14)
            .frame(height: height)

            SettingsFooter(compact: compact) {
                Text(hasLongID ? language.text("每个 ID 最多 \(ModelIDs.maximumLength) 个字符", "Each ID can have up to \(ModelIDs.maximumLength) characters",
                    "ID は 1 件あたり \(ModelIDs.maximumLength) 文字まで")
                     : text.trimmed.isEmpty ? "" : language.text("可添加 \(ids.count) 个模型", "\(ids.count) models ready to add", "\(ids.count) 件のモデルを追加できます"))
                    .foregroundStyle(hasLongID ? Appearance.danger : Appearance.muted)
                Spacer(minLength: 4)
                SettingsActionButton(title: language.text("取消", "Cancel", "キャンセル"), tone: .outline, action: cancel)
                SettingsActionButton(title: ids.isEmpty ? language.text("添加模型", "Add models", "モデルを追加") : language.text("添加 \(ids.count) 个模型", "Add \(ids.count) models",
                    "モデルを \(ids.count) 件追加"), tone: .primary) {
                    add(ids)
                }
                .disabled(hasLongID || ids.isEmpty)
            }
        }
        .task { editorFocused = true }
    }
}
