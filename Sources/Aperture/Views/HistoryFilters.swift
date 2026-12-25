import SwiftUI

struct HistoryFilters: Equatable {
    enum Scope: String, CaseIterable {
        case inbox, archive, trash
        func title(_ language: AppLanguage) -> String {
            switch self {
            case .inbox: language.text("当前对话", "Conversations", "チャット")
            case .archive: language.text("归档", "Archive", "アーカイブ")
            case .trash: language.text("回收站", "Trash", "ゴミ箱")
            }
        }
    }

    enum AttachmentScope: String, CaseIterable {
        case any, present, absent
        func title(_ language: AppLanguage) -> String {
            switch self {
            case .any: language.text("任意", "Any", "すべて")
            case .present: language.text("有附件", "Has attachments", "添付あり")
            case .absent: language.text("无附件", "No attachments", "添付なし")
            }
        }
    }

    var scope = Scope.inbox
    var model: String?
    var attachment = AttachmentScope.any
    var hasSelection: Bool { model != nil || attachment != .any }

    func includes(_ item: Conversation, index: ConversationHistoryIndex? = nil) -> Bool {
        switch scope {
        case .inbox: guard !item.isArchived && !item.isTrashed else { return false }
        case .archive: guard item.isArchived && !item.isTrashed else { return false }
        case .trash: guard item.isTrashed else { return false }
        }
        if let model, item.selection?.model != model && !(index?.models.contains(model) ?? item.messages.contains(where: { $0.model == model })) { return false }
        if attachment != .any {
            let hasAttachment = index?.hasAttachment ?? item.messages.contains { $0.attachments?.isEmpty == false }
            if hasAttachment != (attachment == .present) { return false }
        }
        return true
    }

}

struct HistoryFilterPanel: View {
    @Binding var filters: HistoryFilters
    @Binding var selecting: Bool
    let conversations: [Conversation]
    let indexes: [String: ConversationHistoryIndex]
    let done: () -> Void
    @Environment(\.apertureLanguage) private var language

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Picker(language.text("范围", "Scope", "範囲"), selection: $filters.scope) {
                ForEach(HistoryFilters.Scope.allCases, id: \.self) { scope in Text(scope.title(language)).tag(scope) }
            }
            let models = conversations.flatMap { item in
                Array(indexes[item.id]?.models ?? []) + [item.selection?.model].compactMap { $0 }
            }
            choices(language.text("模型", "Model", "モデル"), selection: $filters.model, values: models)
            Picker(language.text("附件", "Attachments", "添付"), selection: $filters.attachment) {
                ForEach(HistoryFilters.AttachmentScope.allCases, id: \.self) { type in Text(type.title(language)).tag(type) }
            }
            Divider()
            Button(selecting ? language.text("结束多选", "End selection", "選択を終了")
                   : language.text("选择多条对话", "Select conversations", "チャットを複数選択")) {
                selecting.toggle()
                done()
            }
            .buttonStyle(.plain)
        }
        .pickerStyle(.menu)
        .apertureFont(12)
        .padding(12)
    }

    private func choices(_ title: String, selection: Binding<String?>, values: [String]) -> some View {
        Picker(title, selection: selection) {
            Text(language.text("全部", "All", "すべて")).tag(nil as String?)
            ForEach(Set(values).sorted { $0.localizedStandardCompare($1) == .orderedAscending }, id: \.self) { value in
                Text(value).tag(Optional(value))
            }
        }
    }
}
