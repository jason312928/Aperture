import AppKit
import SwiftUI

struct ContentView: View {
    let chat: ChatStore
    let preferences: AppPreferences
    let togglePrivacy: () -> Void
    let moveConversation: (String) async throws -> Void
    let editorDrafts: ConnectionEditorDrafts

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var sidebarOpen: Bool
    @State private var drawerOpen = false
    @State private var searchRequested = false
    @State private var settingsPage: SettingsPage?
    @State private var profileOpen = false
    @State private var modelOpen = false
    @State private var attachment: Attachment?
    @State private var panelTrigger: WorkspaceFocusTarget?
    @State private var returnFocus: WorkspaceFocusTarget?
    @State private var focusRequest = 0
    @State private var bottomRequest = 0
    @State private var threadFindRequest = 0
    @State private var searchJump: MessageJump?
    @State private var editing: ComposerEdit?
    @State private var editJump: MessageJump?

    init(chat: ChatStore, preferences: AppPreferences, editorDrafts: ConnectionEditorDrafts, togglePrivacy: @escaping () -> Void,
         moveConversation: @escaping (String) async throws -> Void) {
        self.chat = chat
        self.preferences = preferences
        self.editorDrafts = editorDrafts
        self.togglePrivacy = togglePrivacy
        self.moveConversation = moveConversation
        _sidebarOpen = State(initialValue: preferences.showSidebarOnLaunch)
    }

    private var language: AppLanguage { preferences.language }

    var body: some View {
        let palette = InterfacePalette(style: preferences.style, dark: colorScheme == .dark)
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            let wide = width >= 760
            let docked = wide && sidebarOpen && !chat.historyLoadFailed
            let historyWidth = min(275, max(226, width * 0.232))
            let sidebarWidth = docked ? historyWidth : 0
            let paneWidth = width - sidebarWidth
            let lane = min(776, max(0, paneWidth - (docked ? 102 : wide ? 72 : 32)))
            let panelOpen = settingsPage != nil || profileOpen || attachment != nil
            let modal = drawerOpen || panelOpen

            ZStack(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    palette.canvas.overlay(alignment: .topLeading) {
                        sidebarBackground(width: historyWidth, windowSize: geometry.size, visible: docked)
                    }

                    HStack(spacing: 0) {
                        if wide && !chat.historyLoadFailed {
                            HistoryView(chat: chat, preferences: preferences, searchRequested: $searchRequested,
                                        open: select, openSettings: { showSettings(trigger: .settings) }, openProfile: { showProfile(trigger: .profile) },
                                        closeSidebar: closeDockedSidebar, togglePrivacy: togglePrivacy, moveConversation: moveConversation,
                                        drawer: false, active: docked && !panelOpen)
                                .frame(width: historyWidth)
                                .offset(x: docked ? 0 : -15)
                                .animation(reduceMotion ? nil : Appearance.fade) { content in
                                    content.opacity(docked ? 1 : 0)
                                }
                                .frame(width: sidebarWidth, alignment: .trailing)
                                .clipped()
                                .allowsHitTesting(docked)
                                .disabled(!docked)
                                .accessibilityHidden(!docked)
                        }
                        VStack(spacing: 0) {
                            WorkspaceToolbar(showSidebar: docked || chat.historyLoadFailed ? nil : { openSidebar(wide: wide) },
                                             privateSpace: chat.isPrivate, lock: togglePrivacy)
                                .zIndex(2)

                            if chat.historyLoadFailed {
                                historyRecovery
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            } else {
                                conversation(lane: lane, wide: wide, modal: modal)
                                WorkspaceFooter(chat: chat, compact: paneWidth < 440, showContextUsage: preferences.showContextUsage, modelOpen: $modelOpen,
                                                connect: { showSettings(.connections, trigger: .model) },
                                                newConversation: { select(nil, nil) }, openWebSettings: { showSettings(.webSearch, trigger: .generation) },
                                                newChatShortcut: preferences.shortcut(.newConversation).display)
                            }
                        }
                        .foregroundStyle(Appearance.ink)
                        .tint(palette.tint)
                        .frame(width: paneWidth)
                        .frame(maxHeight: .infinity)
                    }
                    .frame(width: width, height: height, alignment: .leading)
                    .animation(reduceMotion ? nil : Appearance.slide, value: docked)
                }
                .blur(radius: !reduceTransparency && (profileOpen || attachment?.kind == .image) ? 2.25 : 0)
                .allowsHitTesting(!modal)
                .disabled(modal)
                .accessibilityElement(children: .contain)
                .accessibilityHidden(modal)

                if drawerOpen && !wide && !chat.historyLoadFailed {
                    PanelBackdrop { closeDrawer() }.transition(.opacity).zIndex(4)
                        .allowsHitTesting(!panelOpen)
                    HistoryView(chat: chat, preferences: preferences, searchRequested: $searchRequested,
                                open: select, openSettings: { showSettings(trigger: .settings) }, openProfile: { showProfile(trigger: .profile) },
                                closeSidebar: closeDrawer, togglePrivacy: togglePrivacy, moveConversation: moveConversation,
                                drawer: true, active: !panelOpen)
                        .disabled(panelOpen)
                        .accessibilityElement(children: .contain)
                        .accessibilityHidden(panelOpen)
                        .allowsHitTesting(!panelOpen)
                        .frame(width: min(315, width - 34))
                        .background {
                            UnevenRoundedRectangle(bottomTrailingRadius: 22, topTrailingRadius: 22)
                                .fill(LinearGradient(colors: preferences.style.sidebarColors(dark: palette.dark, privateSpace: chat.isPrivate),
                                                     startPoint: .leading, endPoint: .trailing))
                                .shadow(color: Color.black.opacity(0.13), radius: 25, y: 15)
                        }
                        .transition(Appearance.transition(x: -26, scale: 0.994, anchor: .leading))
                        .zIndex(5)
                }

                if let settingsPage {
                    let atBottom = width <= 480
                    let panelWidth = atBottom ? width : min(825, width - 32)
                    SettingsView(chat: chat.providerSource ?? chat, preferences: preferences, initialPage: settingsPage,
                                 selectedID: chat.selection?.profileId, panelWidth: panelWidth,
                                 viewport: geometry.size, atBottom: atBottom, editorDrafts: editorDrafts, close: closeSettings)
                        .id(settingsPage)
                        .transition(.opacity)
                        .zIndex(7)
                }

                if profileOpen {
                    PanelBackdrop { closeProfile() }.transition(.opacity).zIndex(6)
                    let atBottom = width <= 480
                    let panelWidth = atBottom ? width : min(780, width - 32)
                    let idealHeight: CGFloat = chat.hasUsage ? 680 : 545
                    ProfileView(chat: chat, preferences: preferences, width: panelWidth,
                                height: min(idealHeight, height - (atBottom ? 20 : 36)), close: closeProfile)
                        .frame(width: panelWidth)
                        .frame(width: width, height: height, alignment: atBottom ? .bottom : .center)
                        .transition(Appearance.transition(y: atBottom ? 24 : 12, scale: 0.98,
                                                          anchor: atBottom ? .bottom : .center))
                        .zIndex(7)
                }

                if let attachment {
                    AttachmentPreview(file: attachment, files: chat.local.attachments, close: closePreview)
                        .transition(.opacity)
                        .zIndex(8)
                }
            }
            .frame(width: width, height: height)
            .clipped()
            .onChange(of: wide) { _, wide in
                modelOpen = false
                if wide, drawerOpen { sidebarOpen = true; drawerOpen = false }
            }
            .onReceive(NotificationCenter.default.publisher(for: .apertureFindConversation)) { _ in
                guard !panelOpen, !chat.historyLoadFailed else { return }
                openSidebar(wide: wide)
                searchRequested = true
            }
        }
        .foregroundStyle(Appearance.ink)
        .font(preferences.style.typography(15))
        .tint(preferences.style.accent == .aperture ? Appearance.ink : palette.accent)
        .environment(\.apertureStyle, preferences.style)
        .environment(\.aperturePrivate, chat.isPrivate)
        .environment(\.apertureMathCache, chat.mathCache)
        .environment(\.apertureLanguage, language)
        .environment(\.locale, language.locale)
        .environment(\.workspaceFocusReturn, returnFocus)
        .task { await chat.load() }
        .onChange(of: chat.activeID) { _, _ in editing = nil; editJump = nil }
        .onReceive(NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)) { _ in
            preferences.refreshLanguage()
        }
        .onReceive(NotificationCenter.default.publisher(for: .apertureFindInConversation)) { _ in
            if !presentationOpen && !drawerOpen && chat.active != nil { threadFindRequest += 1 }
        }
        .onReceive(NotificationCenter.default.publisher(for: .apertureQuoteSelection)) { _ in
            if !presentationOpen && !drawerOpen && !chat.historyLoadFailed, let text = MessageClipboard.selectedText() {
                chat.quote(text)
                focusRequest += 1
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .apertureNewConversation)) { _ in
            if !presentationOpen && !chat.historyLoadFailed { select(nil, nil) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .apertureOpenSettings)) { _ in
            if !presentationOpen && !chat.historyLoadFailed { showSettings() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .apertureOpenProfile)) { _ in
            if !presentationOpen && !chat.historyLoadFailed { showProfile() }
        }
        .background { WindowEscapeHandler(handle: dismissPresentation).accessibilityHidden(true) }
    }

    private var presentationOpen: Bool { settingsPage != nil || profileOpen || attachment != nil }

    private var historyRecovery: some View {
        VStack(spacing: 12) {
            Text(language.text("无法读取本地历史", "Could not load local history", "ローカル履歴を読み込めませんでした"))
                .apertureFont(22, weight: .semibold)
                .accessibilityAddTraits(.isHeader)
            Text(language.text("原始数据仍保存在本地。恢复数据文件或其访问权限后，可以重试读取。",
                               "Your original data is still on disk. Try again after restoring the data file or its access permissions.",
                               "元のデータはディスクに残っています。データファイルまたはアクセス権を復元してから再試行できます。"))
                .apertureFont(13)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(language.text("重试读取", "Retry loading", "読み込みを再試行")) {
                Task { await chat.retryHistoryLoad() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(chat.loading)
        }
        .frame(maxWidth: 390)
        .padding(.horizontal, 24)
    }

    private func conversation(lane: CGFloat, wide: Bool, modal: Bool) -> some View {
        ConversationReader(
            chat: chat, history: chat.active, usageRates: preferences.usageRates,
            searchJump: searchJump, findRequest: threadFindRequest,
            focusComposer: { focusRequest += 1 }, reply: chat.reply,
            canRetry: chat.selection != nil && !chat.activeReplyIsUnsaved, lane: lane, wide: wide, bottomRequest: bottomRequest,
            retry: { chat.retry() }, preview: showAttachment, attachments: chat.local.attachments,
            editingID: editing?.message.id, editJump: editJump, edit: beginEditing
        ) { jump in
            ComposerView(chat: chat, draftKey: chat.draftKey, focusRequest: focusRequest,
                         available: !modal && !chat.loading && chat.activeHistoryReady, sendKey: preferences.sendKey,
                         restoreFocus: { focusRequest += 1 }, jump: jump, send: send, preview: showAttachment,
                         editing: $editing, locateEdit: locateEdit, cancelEdit: closeEditor)
        }
    }

    private func dismissPresentation() -> Bool {
        if attachment != nil { closePreview() }
        else if modelOpen { modelOpen = false }
        else if !presentationOpen && !drawerOpen && editing != nil { closeEditor() }
        else { return false }
        return true
    }

    private static let fadeMask = Bundle.module.url(forResource: "sidebar-fade", withExtension: "png")
        .flatMap(NSImage.init(contentsOf:))

    private func sidebarBackground(width: CGFloat, windowSize: CGSize, visible: Bool) -> some View {
        let fadeWidth = min(320, max(230, windowSize.width * 0.25))
        let tail = min(240, max(180, windowSize.width * 0.20))
        let colors = preferences.style.sidebarColors(dark: colorScheme == .dark, privateSpace: chat.isPrivate)
        return colors[0]
            .frame(width: reduceTransparency ? width : (fadeWidth + tail) * 1.045, height: windowSize.height)
            .mask {
                if !reduceTransparency, let mask = Self.fadeMask {
                    Image(nsImage: mask).resizable()
                } else { Rectangle() }
            }
            .opacity(visible ? 1 : 0)
            .animation(reduceMotion ? nil : Appearance.fade, value: visible)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func openSidebar(wide: Bool) {
        animate {
            modelOpen = false
            if wide { sidebarOpen = true }
            else {
                if !drawerOpen { NSApp.keyWindow?.makeFirstResponder(nil) }
                drawerOpen = true
            }
        }
    }

    private func animate(_ action: () -> Void) {
        withAnimation(reduceMotion ? nil : Appearance.enter, action)
    }

    private func select(_ id: String?, _ jump: MessageJump?) {
        animate {
            chat.select(id)
            searchJump = jump
            drawerOpen = false
            modelOpen = false
        }
        if jump == nil { focusRequest += 1 }
    }

    private func send() {
        guard !presentationOpen, !drawerOpen, !chat.isCompacting, !chat.activeReplyIsUnsaved else { return }
        if let editing {
            guard editing.conversationID == chat.activeID, chat.edit(editing.message.id, text: editing.text) else { return }
            closeEditor()
            bottomRequest += 1
            return
        }
        if chat.selection == nil {
            let key = chat.draftKey
            guard !chat.loading, !chat.drafts.preparing(key),
                  !chat.drafts.text(for: key).trimmed.isEmpty || !chat.drafts.items(for: key).isEmpty else { return }
            if chat.active == nil || chat.profiles.isEmpty { showSettings(.connections) }
            else { modelOpen = true }
            return
        }
        if chat.send() { bottomRequest += 1 }
    }

    private func beginEditing(_ message: Message) {
        guard let id = chat.activeID else { return }
        editing = ComposerEdit(conversationID: id, message: message, text: message.content)
        focusRequest += 1
    }

    private func closeEditor() {
        editing = nil
        editJump = nil
        focusRequest += 1
    }

    private func locateEdit() {
        if let editing { editJump = MessageJump(id: editing.message.id, term: "") }
    }

    private func showSettings(_ page: SettingsPage = .general, trigger: WorkspaceFocusTarget? = nil) {
        beginPanel(trigger)
        animate { modelOpen = false; settingsPage = page }
    }

    private func closeSettings() {
        animate { settingsPage = nil }
        restorePanelFocus()
    }

    private func showProfile(trigger: WorkspaceFocusTarget? = nil) {
        beginPanel(trigger)
        animate { modelOpen = false; profileOpen = true }
    }

    private func closeProfile() {
        animate { profileOpen = false }
        restorePanelFocus()
    }

    private func closeDockedSidebar() {
        animate { modelOpen = false; sidebarOpen = false }
        focusRequest += 1
    }

    private func closeDrawer() {
        animate { modelOpen = false; drawerOpen = false }
        focusRequest += 1
    }

    private func showAttachment(_ file: Attachment) {
        beginPanel(.attachment(file.id))
        animate { modelOpen = false; attachment = file }
    }

    private func closePreview() {
        animate { attachment = nil }
        restorePanelFocus()
    }

    private func beginPanel(_ trigger: WorkspaceFocusTarget?) {
        NSApp.keyWindow?.makeFirstResponder(nil)
        panelTrigger = trigger
        returnFocus = nil
    }

    private func restorePanelFocus() {
        if let panelTrigger { returnFocus = panelTrigger }
        else if !drawerOpen { focusRequest += 1 }
        panelTrigger = nil
    }
}

enum WorkspaceFocusTarget: Equatable {
    case settings, profile, model, generation, attachment(String)
}

extension EnvironmentValues {
    @Entry var workspaceFocusReturn: WorkspaceFocusTarget?
}

private struct WorkspaceFocusReturn: ViewModifier {
    let target: WorkspaceFocusTarget
    @Environment(\.workspaceFocusReturn) private var returnFocus
    @FocusState private var focused: Bool
    @AccessibilityFocusState private var accessibilityFocused: Bool

    func body(content: Content) -> some View {
        content
            .focusable()
            .focused($focused)
            .accessibilityFocused($accessibilityFocused)
            .task(id: returnFocus) {
                guard returnFocus == target else { return }
                focused = true
                accessibilityFocused = true
            }
    }
}

extension View {
    func restoresWorkspaceFocus(to target: WorkspaceFocusTarget) -> some View {
        modifier(WorkspaceFocusReturn(target: target))
    }
}
