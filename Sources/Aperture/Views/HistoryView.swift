import SwiftUI

struct HistoryView: View {
    @Environment(\.apertureLanguage) private var language
    let chat: ChatStore
    let preferences: AppPreferences
    @Binding var searchRequested: Bool
    let open: (String?, MessageJump?) -> Void
    let openSettings: () -> Void
    let openProfile: () -> Void
    let closeSidebar: () -> Void
    let togglePrivacy: () -> Void
    let moveConversation: (String) async throws -> Void
    let drawer: Bool
    let active: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var searchOpen = false
    @State private var query = ""
    @State private var matches: [String: HistorySearchHit] = [:]
    @State private var matchedQuery = ""
    @State private var filterOpen = false
    @State private var filters = HistoryFilters()
    @State private var historyIndexes: [String: ConversationHistoryIndex] = [:]
    @State private var selecting = false
    @State private var selectedIDs: Set<String> = []
    @State private var moveToPublic: String?
    @State private var batchConfirm = false
    @State private var editing: String?
    @State private var title = ""
    @State private var confirming: String?
    @State private var menuID: String?
    @State private var busy = false
    @State private var error = ""
    @FocusState private var focus: Focus?

    private enum Focus: Hashable { case search, searchButton, rename, cancel }
    private struct Search: Equatable {
        let query: String
        let conversations: [Conversation]
    }

    var body: some View {
        let needle = query.trimmed
        let search = Search(query: needle, conversations: needle.isEmpty ? [] : chat.conversations)
        let filterItems = filterOpen || filters.hasSelection ? chat.conversations : []
        let filtered = chat.conversations.filter {
            let index = historyIndexes[$0.id]
            return (!filters.hasSelection || index != nil) && filters.includes($0, index: index) &&
                (needle.isEmpty || (matchedQuery == needle && matches[$0.id] != nil))
        }
        let items = filters.scope == .inbox ? filtered.filter(\.isPinned) + filtered.filter { !$0.isPinned } : filtered
        let visibleIDs = Set(items.map(\.id))
        let visibleSelection = selectedIDs.intersection(visibleIDs)
        VStack(spacing: 0) {
            WindowDragArea().frame(height: WorkspaceChrome.titlebarHeight).accessibilityHidden(true)
            toolbar
            scopeBar
            if searchOpen {
                searchField
                    .transition(reduceMotion ? .identity : Appearance.transition(y: -5, scale: 0.985, anchor: .top))
            }
            if filters.hasSelection || selecting { selectionBar(items.map(\.id)) }
            if !error.isEmpty {
                Text(error).apertureFont(12).foregroundStyle(Color(hex: 0xffbac0))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24).padding(.bottom, 8)
            }
            conversationList(items, hasQuery: !needle.isEmpty)
            if selecting && !visibleSelection.isEmpty { batchBar(visibleSelection) }
            accountControls
        }
        .foregroundStyle(Appearance.sidebarInk)
        .environment(\.colorScheme, .dark)
        .overlayPreferenceValue(HistoryMenuAnchor.self) { anchor in
            if let anchor, let menuID, let item = chat.conversations.first(where: { $0.id == menuID }) {
                GeometryReader { proxy in
                    let anchor = proxy[anchor]
                    let height: CGFloat = item.isTrashed ? 76 : 144
                    let y = anchor.maxY + 5 + height <= proxy.size.height ? anchor.maxY + 5 : max(4, anchor.minY - height - 5)
                    ZStack(alignment: .topLeading) {
                        Color.clear.contentShape(Rectangle()).onTapGesture { self.menuID = nil }
                        menu(for: item).offset(x: max(4, anchor.maxX - 164), y: y)
                    }
                }
            }
        }
        .task(id: search) {
            guard !needle.isEmpty else { matches = [:]; matchedQuery = ""; return }
            do {
                try await Task.sleep(for: .milliseconds(120))
                let results = try await chat.historySearch(needle, in: search.conversations)
                if !Task.isCancelled, query.trimmed == needle { matches = results; matchedQuery = needle }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
        .task(id: filterItems) {
            guard !filterItems.isEmpty else { return }
            do {
                let result = try await chat.historyFilters(for: filterItems)
                if !Task.isCancelled { historyIndexes = result }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
        .alert(language.text("移回普通会话？", "Move to regular chats?", "通常のチャットに戻しますか？"),
               isPresented: Binding(get: { moveToPublic != nil }, set: { if !$0 { moveToPublic = nil } }),
               presenting: moveToPublic) { id in
            Button(language.text("移回", "Move back", "戻す")) { move(id) }
            Button(language.text("取消", "Cancel", "キャンセル"), role: .cancel) {}
        } message: { _ in
            Text(language.text("会话和附件将保存在普通历史中。", "The conversation and attachments will be stored in regular history.",
                               "チャットと添付ファイルは通常の履歴に保存されます。"))
        }
        .alert(language.text("永久删除所选对话？", "Permanently delete selected chats?", "選択したチャットを完全に削除しますか？"),
               isPresented: $batchConfirm) {
            Button(language.text("永久删除", "Delete permanently", "完全に削除"), role: .destructive) { change(visibleSelection, .purge) }
            Button(language.text("取消", "Cancel", "キャンセル"), role: .cancel) {}
        }
        .onChange(of: filters.scope) { _, _ in
            selectedIDs.removeAll()
            batchConfirm = false
            confirming = nil
            menuID = nil
        }
        .onChange(of: needle) { _, _ in
            selectedIDs.removeAll()
            batchConfirm = false
        }
        .onChange(of: visibleIDs) { _, ids in
            if !selectedIDs.isSubset(of: ids) {
                selectedIDs.formIntersection(ids)
                batchConfirm = false
            }
        }
        .onChange(of: searchRequested, initial: true) { _, requested in
            guard requested else { return }
            DispatchQueue.main.async {
                guard searchRequested else { return }
                searchRequested = false
                revealSearch()
            }
        }
        .onExitCommand { _ = handleEscape() }
        .background {
            if drawer { WindowEscapeHandler(handle: handleEscape).accessibilityHidden(true) }
        }
    }

    private func conversationList(_ items: [Conversation], hasQuery: Bool) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 3) {
                if items.isEmpty {
                    Text(emptyTitle(hasQuery: hasQuery))
                        .apertureFont(13).foregroundStyle(Appearance.sidebarMuted)
                        .padding(.horizontal, 12).padding(.vertical, 9)
                }
                ForEach(items, content: row)
            }
            .padding(.horizontal, WorkspaceChrome.sidebarInset - 4)
            .padding(.vertical, 5)
        }
        .scrollIndicators(.never)
        .frame(maxHeight: .infinity)
    }

    private func emptyTitle(hasQuery: Bool) -> String {
        if hasQuery || filters.hasSelection {
            return language.text("未找到匹配的对话", "No matching conversations", "一致するチャットが見つかりません")
        }
        switch filters.scope {
        case .inbox: return language.text("还没有对话记录", "No conversations yet", "チャット履歴はまだありません")
        case .archive: return language.text("还没有归档会话", "No archived conversations", "アーカイブ済みのチャットはありません")
        case .trash: return language.text("回收站为空", "Trash is empty", "ゴミ箱は空です")
        }
    }

    private var scopeBar: some View {
        HStack(spacing: 4) {
            scopeButton(.inbox)
            scopeButton(.archive)
            if filters.scope == .trash { scopeButton(.trash) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, WorkspaceChrome.sidebarInset)
        .padding(.top, 5).padding(.bottom, 4)
    }

    private func scopeButton(_ scope: HistoryFilters.Scope) -> some View {
        let current = filters.scope == scope
        return Button { filters.scope = scope } label: {
            HStack(spacing: 5) {
                if scope == .archive {
                    Image(systemName: "archivebox").font(.system(size: 10))
                }
                Text(scope.title(language)).apertureFont(11, weight: current ? .semibold : .medium)
            }
            .foregroundStyle(current ? Appearance.sidebarInk : Appearance.sidebarMuted)
            .padding(.horizontal, 8).frame(height: 24)
            .background(current ? Appearance.sidebarSelected : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(current ? .isSelected : [])
    }

    private func handleEscape() -> Bool {
        guard active else { return false }
        if menuID != nil { menuID = nil }
        else if editing != nil { editing = nil }
        else if confirming != nil { confirming = nil }
        else if selecting { selecting = false; selectedIDs = [] }
        else if searchOpen { hideSearch(returnFocus: true) }
        else if drawer { closeSidebar() }
        else { return false }
        return true
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            let title = chat.isPrivate ? language.text("隐私空间", "Private Space", "プライベートスペース") : "Aperture"
            let action = chat.isPrivate ? language.text("锁定隐私空间", "Lock Private Space", "プライベートスペースをロック")
                : language.text("打开隐私空间", "Open Private Space", "プライベートスペースを開く")
            Button(action: togglePrivacy) {
                HStack(spacing: 8) {
                    if chat.isPrivate {
                        Image(systemName: "lock.shield.fill").font(.system(size: 17)).frame(width: 20)
                    } else {
                        ApertureMark(size: 20).foregroundStyle(Color(hex: 0xe6dce6))
                    }
                    Text(title).apertureFont(16, weight: .semibold).tracking(-0.32).lineLimit(1)
                }
                .frame(minHeight: 31)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(action)
            .help(action)
            Spacer(minLength: 0)
            HStack(spacing: 3) {
                let searchLabel = searchOpen
                    ? language.text("收起搜索", "Hide search", "検索を閉じる")
                    : language.text("搜索对话", "Search conversations", "チャットを検索")
                IconButton(icon: .search, label: searchLabel, size: 17,
                           tone: searchOpen ? .muted : .plain, dark: true) {
                    if searchOpen { hideSearch(returnFocus: true) }
                    else { revealSearch() }
                }
                .focusable()
                .focused($focus, equals: .searchButton)
                .accessibilityAddTraits(searchOpen ? .isSelected : [])
                IconButton(icon: drawer ? .x : .panelLeft,
                           label: language.text("收起侧栏", "Hide sidebar", "サイドバーを隠す"),
                           size: 17, dark: true) {
                    if searchOpen { hideSearch(returnFocus: false) }
                    closeSidebar()
                }
            }
        }
        .padding(.leading, WorkspaceChrome.sidebarInset + 1)
        .padding(.trailing, WorkspaceChrome.sidebarInset - 4)
        .padding(.top, 8)
        .frame(height: WorkspaceChrome.rowHeight)
        .background { WindowDragArea().accessibilityHidden(true) }
    }

    private var searchField: some View {
        let title = language.text("搜索对话", "Search conversations", "チャットを検索")
        return HStack(spacing: 7) {
            Icon(.search, size: 14).foregroundStyle(Appearance.sidebarMuted)
            TextField(title, text: $query, prompt: Text(""))
                .focused($focus, equals: .search)
                .textFieldStyle(.plain)
                .accessibilityLabel(title)
                .overlay(alignment: .leading) {
                    if query.isEmpty {
                        Text(title)
                            .foregroundStyle(Appearance.sidebarMuted)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .apertureFont(12)
            let filterLabel = language.text("筛选与整理历史", "Filter and organize history", "履歴を絞り込む・整理")
            Button { filterOpen.toggle() } label: {
                Image(systemName: filters.hasSelection ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
                    .font(.system(size: 13, weight: .medium)).frame(width: 22, height: 22)
            }
            .buttonStyle(ApertureButtonStyle(dark: true))
            .accessibilityLabel(filterLabel)
            .help(filterLabel)
            .popover(isPresented: $filterOpen, arrowEdge: .trailing) {
                historyFilters.frame(width: 236)
            }
            if !query.isEmpty {
                IconButton(icon: .x, label: language.text("清除搜索", "Clear search", "検索をクリア"),
                           size: 12, width: 22, height: 22, dark: true) {
                    query = ""
                    focus = .search
                }
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 32)
        .background(Appearance.sidebarField, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Appearance.sidebarLine).allowsHitTesting(false) }
        .padding(.horizontal, WorkspaceChrome.sidebarInset)
        .padding(.top, 7)
        .padding(.bottom, 10)
        .onAppear {
            DispatchQueue.main.async {
                if searchOpen { focus = .search }
            }
        }
    }

    private func revealSearch() {
        if searchOpen {
            focus = .search
        } else {
            withAnimation(reduceMotion ? nil : Appearance.enter) { searchOpen = true }
        }
    }

    private func hideSearch(returnFocus: Bool) {
        focus = returnFocus ? .searchButton : nil
        withAnimation(reduceMotion ? nil : Appearance.enter) {
            query = ""
            searchOpen = false
        }
    }

    private var accountControls: some View {
        VStack(spacing: 7) {
            Rectangle().fill(Appearance.sidebarLine).frame(height: 1)
            HStack(spacing: 5) {
                Button(action: openProfile) {
                    HStack(spacing: 8) {
                        ProfileAvatar(name: preferences.displayName, size: 24, sidebar: true)
                        Text(preferences.profileName)
                            .apertureFont(12, weight: .medium)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 5)
                    .frame(height: WorkspaceChrome.controlSize)
                }
                .buttonStyle(ApertureButtonStyle(dark: true, radius: 8))
                .accessibilityLabel(language.text("打开个人档案", "Open your profile", "プロフィールを開く"))
                .help(language.text("个人档案和用量", "Profile and usage", "プロフィールと使用量"))
                .restoresWorkspaceFocus(to: .profile)
                IconButton(icon: .settings, label: language.text("设置", "Settings", "設定"),
                           size: 16, dark: true, action: openSettings)
                    .restoresWorkspaceFocus(to: .settings)
            }
        }
        .padding(.horizontal, WorkspaceChrome.sidebarInset)
        .padding(.top, 7)
        .padding(.bottom, 12)
    }

    private func row(_ item: Conversation) -> some View {
        let selected = chat.activeID == item.id
        let generating = chat.isGenerating(in: item.id)
        let unread = item.unreadReplyID != nil
        let unsaved = chat.unsavedReplies[item.id] != nil
        let disabled = busy || generating
        let status = unsaved ? language.text("回复未保存", "Reply not saved", "回答は未保存")
            : generating ? language.text("正在生成", "Generating", "生成中")
            : unread ? language.text("有未读回复", "Unread reply", "未読の回答あり") : ""
        return HistoryRow(selected: selected, reduceMotion: reduceMotion) { hover in
            if editing == item.id {
                HStack(spacing: 3) {
                    TextField(language.text("对话名称", "Conversation name", "チャット名"), text: $title)
                        .textFieldStyle(.plain)
                        .apertureFont(13)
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
                Button { openRow(item) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            if selecting {
                                Image(systemName: selectedIDs.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 12)).foregroundStyle(Appearance.sidebarMuted)
                            }
                            Text(item.title)
                                .apertureFont(14, weight: selected ? .semibold : .regular)
                                .lineLimit(1)
                        }
                        if let snippet = matches[item.id]?.snippet, !query.trimmed.isEmpty {
                            Text(markedText(snippet, query: query.trimmed))
                                .apertureFont(10).foregroundStyle(Appearance.sidebarMuted).lineLimit(2)
                        }
                    }
                        .padding(.leading, 12)
                        .padding(.vertical, 3)
                        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(item.title)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
                .accessibilityValue(status)
                if unsaved {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 12))
                        .foregroundStyle(Color(hex: 0xffbac0))
                        .help(status)
                        .accessibilityHidden(true)
                }
                if confirming == item.id {
                    smallButton(language.text("确认删除", "Confirm deletion", "削除を確定"), tone: .danger) {
                        change([item.id], item.isTrashed ? .purge : .trash)
                    }.disabled(disabled)
                    IconButton(icon: .x, label: language.text("取消删除", "Cancel deletion", "削除を取り消す"), size: 15, width: 26, height: 30, dark: true) { confirming = nil }
                        .focusable().focused($focus, equals: .cancel)
                        .onAppear { focus = .cancel }
                        .disabled(busy)
                } else if generating {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.75)
                        .frame(width: 30, height: 28)
                        .accessibilityHidden(true)
                } else if !selecting {
                    if !item.isTrashed {
                        historyIcon(item.isPinned ? "pin.fill" : "pin",
                                    title: item.isPinned ? language.text("取消置顶", "Unpin", "固定を解除")
                                        : language.text("置顶", "Pin", "固定"),
                                    shown: hover || selected || item.isPinned, disabled: disabled) {
                            change([item.id], .pin(!item.isPinned))
                        }
                        historyIcon(item.isArchived ? "arrow.uturn.backward" : "archivebox",
                                    title: item.isArchived ? language.text("取消归档", "Unarchive", "アーカイブを解除")
                                        : language.text("归档", "Archive", "アーカイブ"),
                                    shown: hover || selected || item.isArchived, disabled: disabled) {
                            change([item.id], .archive(!item.isArchived))
                        }
                    }
                    let label = language.text("\(item.title)的更多操作", "More actions for \(item.title)", "「\(item.title)」のその他の操作")
                    Button {
                        menuID = menuID == item.id ? nil : item.id
                    } label: {
                        Group {
                            if unread && menuID != item.id {
                                Circle().fill(Appearance.pulse).frame(width: 7, height: 7)
                            } else {
                                Icon(.ellipsis, size: 14)
                            }
                        }
                        .frame(width: 23, height: 28)
                    }
                    .buttonStyle(ApertureButtonStyle(dark: true))
                    .accessibilityLabel(label)
                    .help(label)
                    .disabled(disabled)
                    .opacity(unread || hover || selected || menuID == item.id ? 1 : 0)
                    .animation(reduceMotion ? nil : Appearance.quick, value: hover)
                    .anchorPreference(key: HistoryMenuAnchor.self, value: .bounds) { menuID == item.id ? $0 : nil }
                }
            }
        }
    }

    private func historyIcon(_ name: String, title: String, shown: Bool, disabled: Bool,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(Appearance.sidebarMuted)
                .frame(width: 23, height: 28)
        }
        .buttonStyle(ApertureButtonStyle(dark: true, radius: 6))
        .help(title)
        .accessibilityLabel(title)
        .disabled(disabled)
        .opacity(shown ? 1 : 0)
        .allowsHitTesting(shown)
    }

    private func smallButton(_ title: String, tone: ApertureButtonStyle.Tone, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).apertureFont(12, weight: .medium)
                .padding(.horizontal, 7).frame(height: 30)
        }
        .buttonStyle(ApertureButtonStyle(tone: tone, dark: true))
    }

    private func menu(for item: Conversation) -> some View {
        VStack(spacing: 0) {
            if item.isTrashed {
                menuItem(language.text("恢复", "Restore", "復元"), icon: .rotateCcw) { change([item.id], .restore) }
            } else {
                menuItem(language.text("重命名", "Rename", "名前を変更"), icon: .pencil) {
                    menuID = nil; confirming = nil; editing = item.id; title = item.title
                }
                menuItem(chat.isPrivate ? language.text("移回普通会话", "Move to regular chats", "通常のチャットに戻す")
                         : language.text("转入隐私会话", "Move to Private Space", "プライベートスペースに移動"),
                         systemImage: chat.isPrivate ? "lock.open" : "lock") {
                    menuID = nil
                    if chat.isPrivate { moveToPublic = item.id }
                    else { move(item.id) }
                }
                menuItem(language.text("复制为新对话", "Duplicate conversation", "チャットを複製"), icon: .copy) {
                    menuID = nil
                    perform {
                        try await chat.fork(in: item.id)
                        open(chat.activeID, nil)
                    }
                }
            }
            menuItem(item.isTrashed ? language.text("永久删除", "Delete permanently", "完全に削除")
                     : language.text("删除", "Delete", "削除"), icon: .trash2, danger: true) {
                menuID = nil; editing = nil; confirming = item.id
            }
        }
        .padding(4)
        .frame(width: 164)
        .background(Color(hex: 0x414145), in: RoundedRectangle(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(Appearance.sidebarLine) }
        .shadow(color: Color(hex: 0x17131a, alpha: 0.33), radius: 10, y: 8)
    }

    private var historyFilters: some View {
        HistoryFilterPanel(filters: $filters, selecting: $selecting, conversations: chat.conversations, indexes: historyIndexes) {
            selectedIDs = []
            filterOpen = false
        }
        .environment(\.colorScheme, .dark)
    }

    private func openRow(_ item: Conversation) {
        if selecting {
            guard !chat.isGenerating(in: item.id) else { return }
            if !selectedIDs.insert(item.id).inserted { selectedIDs.remove(item.id) }
        } else if !item.isTrashed {
            let hit = matches[item.id]?.messageID.map { MessageJump(id: $0, term: query.trimmed) }
            open(item.id, hit)
        }
    }

    private func selectionBar(_ ids: [String]) -> some View {
        HStack(spacing: 5) {
            if !filters.hasSelection && selecting {
                Button(language.text("全选", "Select all", "すべて選択")) {
                    selectedIDs.formUnion(ids.filter { !chat.isGenerating(in: $0) })
                }
                .buttonStyle(.borderless)
            } else {
                Text(language.text("已筛选", "Filtered", "絞り込み中")).lineLimit(1)
            }
            Spacer()
            if selecting {
                if filters.hasSelection {
                    Button(language.text("全选", "Select all", "すべて選択")) {
                        selectedIDs.formUnion(ids.filter { !chat.isGenerating(in: $0) })
                    }
                    .buttonStyle(.borderless)
                }
                Button(language.text("完成", "Done", "完了")) { selecting = false; selectedIDs = [] }
                    .buttonStyle(.borderless)
            } else if filters.hasSelection {
                IconButton(icon: .x, label: language.text("清除筛选", "Clear filters", "絞り込みを解除"),
                           size: 11, width: 22, height: 22, dark: true) { filters.model = nil; filters.attachment = .any }
            }
        }
        .apertureFont(11)
        .foregroundStyle(Appearance.sidebarMuted)
        .padding(.horizontal, WorkspaceChrome.sidebarInset + 2)
        .padding(.bottom, 8)
    }

    private func batchBar(_ ids: Set<String>) -> some View {
        HStack {
            Text(language.text("选择了 \(ids.count) 条", "\(ids.count) selected", "\(ids.count) 件選択"))
                .apertureFont(11)
            Spacer()
            if filters.scope == .trash {
                smallButton(language.text("恢复", "Restore", "復元"), tone: .muted) { change(ids, .restore) }
                IconButton(icon: .trash2, label: language.text("永久删除", "Delete permanently", "完全に削除"),
                           size: 13, dark: true) { batchConfirm = true }
            } else {
                IconButton(icon: .trash2, label: language.text("移到回收站", "Move to Trash", "ゴミ箱に移動"),
                           size: 13, dark: true) { change(ids, .trash) }
            }
        }
        .padding(.horizontal, WorkspaceChrome.sidebarInset)
        .disabled(busy)
    }

    private func move(_ id: String) {
        perform { try await moveConversation(id) }
    }

    private func change(_ ids: Set<String>, _ action: HistoryChange) {
        menuID = nil
        perform {
            try await chat.changeHistory(ids, action)
            selectedIDs.subtract(ids)
        }
    }

    private func menuItem(_ title: String, icon: Glyph? = nil, systemImage: String? = nil,
                          danger: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { Icon(icon, size: 15) }
                else if let systemImage { Image(systemName: systemImage).font(.system(size: 13)).frame(width: 15) }
                Text(title).lineLimit(1)
            }
            .apertureFont(13, weight: .medium)
            .foregroundStyle(danger ? Color(hex: 0xffbac0) : Appearance.sidebarInk)
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
        }
        .buttonStyle(ApertureButtonStyle(dark: true))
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
            } catch is CancellationError {
                return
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
    let reduceMotion: Bool
    @ViewBuilder var content: (Bool) -> Content

    @State private var hover = false

    var body: some View {
        HStack(spacing: 2) { content(hover) }
            .padding(.trailing, 5)
            .frame(minHeight: 32)
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(selected ? Appearance.sidebarSelected : Appearance.sidebarHover.opacity(hover ? 0.7 : 0))
            }
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .animation(reduceMotion ? nil : Appearance.quick, value: selected)
            .animation(reduceMotion ? nil : Appearance.quick, value: hover)
    }
}
