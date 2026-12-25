import SwiftUI

struct WorkspaceFooter: View {
    let chat: ChatStore
    let compact: Bool
    let showContextUsage: Bool
    @AperturePalette private var palette
    @Binding var modelOpen: Bool
    let connect: () -> Void
    let newConversation: () -> Void
    let openWebSettings: () -> Void
    let newChatShortcut: String

    @Environment(\.apertureLanguage) private var language
    @Environment(\.workspaceFocusReturn) private var returnFocus
    @FocusState private var modelButtonFocused: Bool
    @AccessibilityFocusState private var modelAccessibilityFocused: Bool

    var body: some View {
        HStack(spacing: compact ? 4 : 8) {
            HStack(spacing: 1) {
                modelControl
                    .layoutPriority(-1)
                if chat.selection != nil {
                    ReasoningControl(chat: chat)
                    GenerationControls(chat: chat, openWebSettings: openWebSettings)
                }
            }
            Spacer(minLength: 0)
            if showContextUsage { ContextUsageRing(chat: chat) }
            Button(action: newConversation) {
                HStack(spacing: 6) {
                    Icon(.squarePen, size: 15)
                    Text(language.text("新对话", "New chat", "新規チャット"))
                }
                .padding(.horizontal, 8)
                .frame(height: WorkspaceChrome.controlSize)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .fixedSize(horizontal: true, vertical: false)
            .help(language.text("新对话（\(newChatShortcut)）", "New chat (\(newChatShortcut))", "新規チャット（\(newChatShortcut)）"))
        }
        .apertureFont(12, weight: .medium)
        .task(id: chat.modelSettingsKey) {
            if let key = chat.modelSettingsKey { await chat.loadModelSettings(key) }
        }
        .foregroundStyle(palette.ink)
        .padding(.horizontal, compact ? 12 : WorkspaceChrome.sidebarInset)
        .padding(.bottom, 12)
    }

    private var modelControl: some View {
        let needsConnection = chat.profiles.isEmpty
        let label = needsConnection
            ? language.text("连接 API", "Connect API", "API に接続")
            : language.text("选择模型", "Select model", "モデルを選択")
        let currentModel = chat.selection?.model
        let unavailable = chat.unavailableSelection
        let summary = unavailable.map {
            language.text("模型已失效 · \($0.model)", "Model unavailable · \($0.model)", "モデルを利用できません · \($0.model)")
        }
        let accessibleLabel = summary ?? currentModel.map { "\(label) · \($0)" } ?? label

        return Button(action: needsConnection ? connect : { modelOpen.toggle() }) {
            HStack(spacing: compact ? 4 : 7) {
                if needsConnection { Icon(.plug, size: 14) }
                Text(summary ?? currentModel ?? label)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(unavailable == nil ? palette.ink : Appearance.danger)
                if !needsConnection {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 8, weight: .semibold))
                }
            }
            .padding(.horizontal, compact ? 4 : 8)
            .frame(height: WorkspaceChrome.controlSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .focusable()
        .focused($modelButtonFocused)
        .accessibilityFocused($modelAccessibilityFocused)
        .task(id: returnFocus) {
            guard returnFocus == .model else { return }
            modelButtonFocused = true
            modelAccessibilityFocused = true
        }
        .accessibilityLabel(accessibleLabel)
        .help(accessibleLabel)
        .onKeyPress(keys: [.upArrow, .downArrow]) { _ in
            guard !needsConnection, !modelOpen, !chat.isGenerating else { return .ignored }
            modelOpen = true
            return .handled
        }
        .disabled(needsConnection ? chat.loading : chat.isGenerating)
        .popover(isPresented: $modelOpen, arrowEdge: .bottom) {
            ModelMenu(profiles: chat.profiles, selection: chat.selection, maxHeight: 400) { selection in
                chat.chooseModel(selection)
                modelOpen = false
                modelButtonFocused = true
            }
            .frame(width: 306)
        }
    }
}
