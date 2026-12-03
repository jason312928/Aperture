import SwiftUI

struct HistoryView: View {
    @Environment(\.apertureLanguage) private var language
    let chat: ChatStore
    let preferences: AppPreferences
    let open: (String?) -> Void
    let openSettings: () -> Void
    let openProfile: () -> Void
    var close: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var searchOpen = false
    @State private var query = ""
    @State private var matches: Set<String> = []
    @State private var editing: String?
    @State private var title = ""
    @State private var confirming: String?
    @State private var menuID: String?
    @State private var busy = false
    @State private var error = ""
    @FocusState private var focus: Focus?
    @Namespace private var highlight

    private enum Focus: Hashable { case search, searchButton, rename, cancel }
    private struct Search: Equatable {
        let query: String
        let conversations: [Conversation]
    }

    var body: some View {
        let needle = query.trimmed
        let search = Search(query: needle, conversations: chat.conversations)
        let filtered = needle.isEmpty ? search.conversations : search.conversations.filter { matches.contains($0.id) }
        let today = Calendar.current.startOfDay(for: .now)
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: today) ?? today
        let grouped = Dictionary(grouping: filtered) { item in
            item.date >= today ? language.text("今天", "Today", "今日") : item.date >= yesterday ? language.text("昨天", "Yesterday", "昨日") : language.text("更早", "Earlier",
                "それ以前")
        }

        VStack(spacing: 0) {
            WindowDragArea().frame(height: 43).accessibilityHidden(true)
            toolbar
            if searchOpen { searchField }
            if !error.isEmpty {
                Text(error).font(.system(size: 12)).foregroundStyle(Color(hex: 0xffbac0))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24).padding(.bottom, 8)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    if filtered.isEmpty {
                        Text(needle.isEmpty ? language.text("还没有对话记录", "No conversations yet", "チャット履歴はまだありません") : language.text("未找到匹配的对话", "No matching conversations",
                            "一致するチャットが見つかりません"))
                            .font(.system(size: 13))
                            .foregroundStyle(Appearance.sidebarMuted)
                            .padding(.horizontal, 12).padding(.vertical, 7)
                    }
                    ForEach([language.text("今天", "Today", "今日"), language.text("昨天", "Yesterday", "昨日"), language.text("更早", "Earlier", "それ以前")], id: \.self) { label in
                        if let items = grouped[label] {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                Text(label).font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Appearance.sidebarMuted)
                                    .frame(height: 20)
                                    .padding(.horizontal, 12).padding(.bottom, 6)
                                    .accessibilityAddTraits(.isHeader)
                                ForEach(items, content: row)
                            }
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
            }
            .scrollIndicators(.never)
            .frame(maxHeight: .infinity)

            HStack(spacing: 7) {
                Button(action: openProfile) {
                    HStack(spacing: 8) {
                        ProfileAvatar(name: preferences.displayName, size: 25, sidebar: true)
                        Text(preferences.profileName)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 6)
                    .frame(height: 34)
                }
                .buttonStyle(ApertureButtonStyle(dark: true, radius: 8))
                .accessibilityLabel(language.text("打开个人档案", "Open your profile", "プロフィールを開く"))
                .help(language.text("个人档案和用量", "Profile and usage", "プロフィールと使用量"))
                IconButton(icon: .settings, label: language.text("设置", "Settings", "設定"), size: 16, dark: true, action: openSettings)
            }
            .padding(.horizontal, 17).padding(.top, 9).padding(.bottom, 14)
        }
        .foregroundStyle(Appearance.sidebarInk)
        .environment(\.colorScheme, .dark)
        .overlayPreferenceValue(HistoryMenuAnchor.self) { anchor in
            if let anchor, let menuID, let item = chat.conversations.first(where: { $0.id == menuID }) {
                GeometryReader { proxy in
                    let anchor = proxy[anchor]
                    let y = anchor.maxY + 5 + 78 <= proxy.size.height ? anchor.maxY + 5 : anchor.minY - 83
                    ZStack(alignment: .topLeading) {
                        Color.clear.contentShape(Rectangle()).onTapGesture { self.menuID = nil }
                        menu(for: item).offset(x: max(4, anchor.maxX - 126), y: y)
                    }
                }
            }
        }
        .task(id: search) {
            guard !needle.isEmpty else { matches = []; return }
            let results = await Task.detached(priority: .userInitiated) {
                Set(search.conversations.lazy.filter { conversation in
                    conversation.title.localizedCaseInsensitiveContains(needle) || conversation.messages.contains {
                        $0.content.localizedCaseInsensitiveContains(needle)
                    }
                }.map(\.id))
            }.value
            if !Task.isCancelled { matches = results }
        }
        .onExitCommand { _ = handleEscape() }
        .background {
            if close != nil { WindowEscapeHandler(handle: handleEscape).accessibilityHidden(true) }
        }
    }

    private func handleEscape() -> Bool {
        if menuID != nil { menuID = nil }
        else if editing != nil { editing = nil }
        else if confirming != nil { confirming = nil }
        else if searchOpen { toggleSearch() }
        else if let close { close() }
        else { return false }
        return true
    }

    private var toolbar: some View {
        HStack(spacing: 3) {
            HStack(spacing: 9) {
                ApertureMark().foregroundStyle(Color(hex: 0xe6dce6))
                Text("Aperture").font(.system(size: 16, weight: .semibold)).tracking(-0.32)
            }
            .padding(.leading, 4)
            Spacer(minLength: 0)
            IconButton(icon: .search, label: language.text("搜索对话", "Search conversations", "チャットを検索"), size: 19, dark: true, action: toggleSearch)
                .focusable().focused($focus, equals: .searchButton)
            IconButton(icon: .squarePen, label: language.text("新对话", "New conversation", "新規チャット"), size: 18, dark: true) { open(nil) }
                .help(language.text("新对话（⌘N）", "New conversation (⌘N)", "新規チャット（⌘N）"))
            if let close { IconButton(icon: .x, label: language.text("关闭", "Close", "閉じる"), size: 19, dark: true, action: close) }
        }
        .padding(.horizontal, 17).padding(.top, 13).padding(.bottom, 17)
        .background { WindowDragArea().accessibilityHidden(true) }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Icon(.search, size: 17).foregroundStyle(Appearance.sidebarMuted)
            TextField(language.text("搜索对话", "Search conversations", "チャットを検索"), text: $query, prompt: Text(language.text("搜索对话", "Search conversations", "チャットを検索")).foregroundStyle(Appearance.sidebarMuted))
                .focused($focus, equals: .search)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(Appearance.sidebarField, in: RoundedRectangle(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(Appearance.sidebarLine) }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .onAppear { focus = .search }
    }

    private func row(_ item: Conversation) -> some View {
        let selected = chat.activeID == item.id
        let disabled = busy || chat.generatingID == item.id
        return HistoryRow(selected: selected, highlight: highlight, reduceMotion: reduceMotion) { hover in
            if editing == item.id {
                HStack(spacing: 3) {
                    TextField(language.text("对话名称", "Conversation name", "チャット名"), text: $title)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .padding(.horizontal, 7)
                        .frame(height: 32)
                        .background(Appearance.sidebarField, in: RoundedRectangle(cornerRadius: 9))
                        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Appearance.sidebarLine) }
                        .focused($focus, equals: .rename)
                        .onAppear { focus = .rename }
                        .onChange(of: title) { _, value in if value.count > 100 { title = String(value.prefix(100)) } }
                        .onSubmit { if !disabled && !title.trimmed.isEmpty { rename(item.id) } }
                    smallButton(language.text("保存", "Save", "保存"), tone: .primary) { rename(item.id) }.disabled(disabled || title.trimmed.isEmpty)
                    smallButton(language.text("取消", "Cancel", "キャンセル"), tone: .muted) { editing = nil }.disabled(busy)
                }
                .padding(.vertical, 4).padding(.leading, 4)
            } else {
                Button { open(item.id) } label: {
                    Text(item.title)
                        .font(.system(size: 14, weight: selected ? .semibold : .regular))
                        .lineLimit(1)
                        .padding(.leading, 12)
                        .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("\(item.title) · \(item.date.formatted(.dateTime.month().day().locale(language.locale)))")
                .accessibilityAddTraits(selected ? [.isSelected] : [])
                if confirming == item.id {
                    smallButton(language.text("确认删除", "Confirm deletion", "削除を確定"), tone: .danger) { perform { try await chat.delete(item.id) } }.disabled(disabled)
                    IconButton(icon: .x, label: language.text("取消删除", "Cancel deletion", "削除を取り消す"), size: 15, width: 26, height: 30, dark: true) { confirming = nil }
                        .focusable().focused($focus, equals: .cancel)
                        .onAppear { focus = .cancel }
                        .disabled(busy)
                } else {
                    IconButton(icon: .ellipsis, label: language.text("\(item.title)的更多操作", "More actions for \(item.title)", "「\(item.title)」のその他の操作"), size: 18, width: 30, height: 30, dark: true) {
                        menuID = menuID == item.id ? nil : item.id
                    }
                    .disabled(disabled)
                    .opacity(hover || selected || menuID == item.id ? 1 : 0)
                    .animation(reduceMotion ? nil : Appearance.quick, value: hover)
                    .anchorPreference(key: HistoryMenuAnchor.self, value: .bounds) { menuID == item.id ? $0 : nil }
                }
            }
        }
    }

    private func smallButton(_ title: String, tone: ApertureButtonStyle.Tone, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 7).frame(height: 30)
        }
        .buttonStyle(ApertureButtonStyle(tone: tone, dark: true))
    }

    private func menu(for item: Conversation) -> some View {
        VStack(spacing: 0) {
            menuItem(language.text("重命名", "Rename", "名前を変更"), icon: .pencil) {
                menuID = nil; confirming = nil; editing = item.id; title = item.title
            }
            menuItem(language.text("删除", "Delete", "削除"), icon: .trash2, danger: true) {
                menuID = nil; editing = nil; confirming = item.id
            }
        }
        .padding(4)
        .frame(width: 126)
        .background(Color(hex: 0x414145), in: RoundedRectangle(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(Appearance.sidebarLine) }
        .shadow(color: Color(hex: 0x17131a, alpha: 0.33), radius: 10, y: 8)
    }

    private func menuItem(_ title: String, icon: Glyph, danger: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Icon(icon, size: 15)
                Text(title)
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(danger ? Color(hex: 0xffbac0) : Appearance.sidebarInk)
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
        }
        .buttonStyle(ApertureButtonStyle(dark: true))
    }

    private func toggleSearch() {
        searchOpen.toggle()
        if !searchOpen { query = ""; focus = .searchButton }
    }

    private func rename(_ id: String) {
        let name = title
        perform { try await chat.rename(id, title: name) }
    }

    private func perform(_ operation: @escaping () async throws -> Void) {
        busy = true
        error = ""
        Task {
            defer { busy = false }
            do {
                try await operation()
                editing = nil
                confirming = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct HistoryMenuAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        if let next = nextValue() { value = next }
    }
}

private struct HistoryRow<Content: View>: View {
    let selected: Bool
    let highlight: Namespace.ID
    let reduceMotion: Bool
    @ViewBuilder var content: (Bool) -> Content

    @State private var hover = false

    var body: some View {
        HStack(spacing: 2) { content(hover) }
            .padding(.trailing, 5)
            .frame(minHeight: 38)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 13).fill(Appearance.sidebarSelected)
                        .matchedGeometryEffect(id: "selection", in: highlight)
                } else if hover {
                    RoundedRectangle(cornerRadius: 13).fill(Appearance.sidebarHover)
                }
            }
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .animation(reduceMotion ? nil : Appearance.spring, value: selected)
            .animation(reduceMotion ? nil : Appearance.quick, value: hover)
    }
}
