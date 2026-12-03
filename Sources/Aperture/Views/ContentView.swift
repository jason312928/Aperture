import AppKit
import SwiftUI

struct ContentView: View {
    let chat: ChatStore
    let preferences: AppPreferences

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var sidebarOpen: Bool
    @State private var drawerOpen = false
    @State private var settingsPage: SettingsPage?
    @State private var profileOpen = false
    @State private var modelOpen = false
    @State private var attachment: Attachment?
    @State private var focusRequest = 0
    @State private var bottomRequest = 0
    @FocusState private var modelButtonFocused: Bool

    init(chat: ChatStore, preferences: AppPreferences) {
        self.chat = chat
        self.preferences = preferences
        _sidebarOpen = State(initialValue: preferences.showSidebarOnLaunch)
    }

    private var language: AppLanguage { preferences.language }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            let wide = width >= 760
            let docked = wide && sidebarOpen
            let historyWidth = min(320, max(230, width * 0.25))
            let sidebarWidth = docked ? historyWidth : 0
            let lane = min(810, max(0, width - sidebarWidth - (docked ? 112 : wide ? 72 : 32)))
            let modal = drawerOpen || settingsPage != nil || profileOpen || attachment != nil

            ZStack(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    Appearance.canvas
                    sidebarBackground(width: historyWidth, windowSize: geometry.size, visible: docked)

                    HStack(spacing: 0) {
                        if wide {
                            HistoryView(chat: chat, preferences: preferences, open: select,
                                        openSettings: { showSettings() }, openProfile: showProfile)
                                .frame(width: historyWidth)
                                .offset(x: docked ? 0 : -15)
                                .animation(reduceMotion ? nil : Appearance.fade) { content in
                                    content.opacity(docked ? 1 : 0)
                                }
                                .frame(width: sidebarWidth, alignment: .trailing)
                                .clipped()
                                .allowsHitTesting(docked)
                                .accessibilityHidden(!docked)
                        }
                        VStack(spacing: 0) {
                            topbar(docked: docked, visible: docked || drawerOpen, compact: width <= 480, width: width) {
                                modelOpen = false
                                if wide { sidebarOpen.toggle() } else {
                                    if !drawerOpen { NSApp.keyWindow?.makeFirstResponder(nil) }
                                    animate { drawerOpen.toggle() }
                                }
                            }
                            .zIndex(2)

                            ConversationReader(
                                history: chat.active, reply: chat.reply, waiting: chat.generatingID != nil,
                                canRetry: chat.selection != nil, lane: lane, wide: wide, bottomRequest: bottomRequest,
                                retry: { chat.retry() }, prompt: applyPrompt, preview: showAttachment,
                                attachments: chat.local.attachments
                            ) { jump in
                                ComposerView(chat: chat, draftKey: chat.draftKey, focusRequest: focusRequest,
                                             jump: jump, send: send, preview: showAttachment)
                                    .frame(width: lane)
                                    .padding(.top, 5)
                                    .padding(.bottom, wide ? 27 : 19)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .animation(reduceMotion ? nil : Appearance.slide, value: docked)
                }
                .compositingGroup()
                .blur(radius: !reduceTransparency && (profileOpen || attachment?.kind == .image) ? 2.25 : 0)
                .allowsHitTesting(!modal)
                .accessibilityHidden(modal)

                if modelOpen && !modal {
                    let left = docked ? historyWidth + 18 : 100
                    let center = width <= 480 ? (139 + width - 78) / 2 : (left + width - 18) / 2
                    let menuWidth = min(326, width - 24)
                    let x = min(width - menuWidth - 12, max(12, center - menuWidth / 2))
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { closeModels() }
                        .accessibilityHidden(true)
                    ModelMenu(profiles: chat.profiles, selection: chat.selection, maxHeight: min(420, height - 69)) { selection in
                        chat.chosen = selection
                        closeModels()
                    }
                    .frame(width: menuWidth)
                    .padding(.leading, x)
                    .padding(.top, 52.5)
                    .transition(Appearance.transition(y: -6, scale: 0.985, anchor: .top))
                    .zIndex(3)
                }

                if drawerOpen && !wide {
                    PanelBackdrop { closeDrawer() }.transition(.opacity).zIndex(4)
                    HistoryView(chat: chat, preferences: preferences, open: select,
                                openSettings: { showSettings() }, openProfile: showProfile, close: closeDrawer)
                        .frame(width: min(315, width - 34))
                        .background {
                            UnevenRoundedRectangle(bottomTrailingRadius: 22, topTrailingRadius: 22)
                                .fill(LinearGradient(colors: [Appearance.graphite, Color(hex: 0x414145), Color(hex: 0x4b4b50)],
                                                     startPoint: .leading, endPoint: .trailing))
                                .shadow(color: Color.black.opacity(0.13), radius: 25, y: 15)
                        }
                        .transition(Appearance.transition(x: -26, scale: 0.994, anchor: .leading))
                        .zIndex(5)
                }

                if let settingsPage {
                    PanelBackdrop { closeSettings() }.transition(.opacity).zIndex(6)
                    let atBottom = width <= 480
                    let panelWidth = atBottom ? width : min(680, width - 32)
                    SettingsView(chat: chat, preferences: preferences, initialPage: settingsPage,
                                 selectedID: chat.selection?.profileId, compact: panelWidth < 580,
                                 maxHeight: height - (atBottom ? 20 : 36), close: closeSettings)
                        .id(settingsPage)
                        .frame(width: panelWidth)
                        .frame(width: width, height: height, alignment: atBottom ? .bottom : .center)
                        .transition(Appearance.transition(y: atBottom ? 24 : 12, scale: atBottom ? 0.992 : 0.98,
                                                          anchor: atBottom ? .bottom : UnitPoint(x: 0.5, y: 0.6)))
                        .zIndex(7)
                }

                if profileOpen {
                    PanelBackdrop { closeProfile() }.transition(.opacity).zIndex(6)
                    let atBottom = width <= 480
                    let panelWidth = atBottom ? width : min(780, width - 32)
                    let idealHeight: CGFloat = chat.usage.isEmpty ? 545 : 680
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
            .onChange(of: wide) { _, wide in if wide { drawerOpen = false } }
        }
        .foregroundStyle(Appearance.ink)
        .font(.system(size: 15))
        .tint(Appearance.ink)
        .environment(\.apertureLanguage, language)
        .environment(\.locale, language.locale)
        .task { await chat.load() }
        .onReceive(NotificationCenter.default.publisher(for: .apertureNewConversation)) { _ in
            if settingsPage == nil && !profileOpen && attachment == nil { select(nil) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .apertureOpenSettings)) { _ in
            if attachment == nil && settingsPage == nil { showSettings() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .apertureOpenProfile)) { _ in
            if attachment == nil && !profileOpen { showProfile() }
        }
        .background { WindowEscapeHandler(handle: dismissPresentation).accessibilityHidden(true) }
    }

    private func dismissPresentation() -> Bool {
        if attachment != nil { closePreview() }
        else if modelOpen { closeModels() }
        else { return false }
        return true
    }

    private static let fadeMask = Bundle.module.url(forResource: "sidebar-fade", withExtension: "png")
        .flatMap(NSImage.init(contentsOf:))

    private func sidebarBackground(width: CGFloat, windowSize: CGSize, visible: Bool) -> some View {
        let tail = min(240, max(180, windowSize.width * 0.20))
        return Appearance.graphite
            .frame(width: reduceTransparency ? width : (width + tail) * 1.045, height: windowSize.height)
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

    private func topbar(docked: Bool, visible: Bool, compact: Bool, width: CGFloat,
                        toggle: @escaping () -> Void) -> some View {
        HStack(spacing: compact ? 5 : 8) {
            Button(action: toggle) {
                Icon(.panelLeft, size: 18)
                    .opacity(visible ? 1 : 0.72)
                    .offset(x: visible ? 0 : -1)
                    .animation(reduceMotion ? nil : Appearance.fade, value: visible)
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(ApertureButtonStyle(radius: 8))
            .accessibilityLabel(visible ? language.text("收起侧栏", "Hide sidebar", "サイドバーを隠す") : language.text("展开侧栏", "Show sidebar", "サイドバーを表示"))
            .help(visible ? language.text("收起侧栏", "Hide sidebar", "サイドバーを隠す") : language.text("展开侧栏", "Show sidebar", "サイドバーを表示"))
            .frame(maxWidth: compact ? 34 : .infinity, alignment: .leading)

            if chat.profiles.isEmpty {
                Button { showSettings(.connections) } label: {
                    HStack(spacing: 7) {
                        Icon(.plug, size: 15)
                        Text(language.text("连接 API", "Connect API", "API に接続"))
                    }
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 13)
                    .frame(height: 34)
                }
                .buttonStyle(ApertureButtonStyle(radius: 8))
                .disabled(chat.loading)
                .frame(maxWidth: compact ? .infinity : nil)
            } else {
                Button {
                    if modelOpen { closeModels() } else { animate { modelOpen = true } }
                } label: {
                    HStack(spacing: 9) {
                        Text(chat.selection?.model ?? language.text("选择模型", "Select model", "モデルを選択")).lineLimit(1)
                        Icon(.chevronDown, size: 13).foregroundStyle(Appearance.muted)
                            .rotationEffect(.degrees(modelOpen ? 180 : 0))
                    }
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 11)
                    .frame(height: 34)
                }
                .buttonStyle(ApertureButtonStyle(radius: 8))
                .focusable()
                .focused($modelButtonFocused)
                .accessibilityLabel(chat.selection.map { language.text("选择模型，当前 \($0.model)", "Select model, current: \($0.model)",
                    "モデルを選択（現在：\($0.model)）") } ?? language.text("选择模型", "Select model",
                    "モデルを選択"))
                .onKeyPress(keys: [.upArrow, .downArrow]) { _ in
                    if chat.generatingID != nil { return .ignored }
                    animate { modelOpen = true }
                    return .handled
                }
                .disabled(chat.generatingID != nil)
                .frame(maxWidth: compact ? .infinity : min(260, width * 0.45))
            }

            HStack(spacing: 5) {
                if !docked && chat.active?.messages.isEmpty == false {
                    IconButton(icon: .squarePen, label: language.text("新对话", "New conversation", "新規チャット"), width: compact ? 29 : 34) { select(nil) }
                        .transition(Appearance.transition(scale: 0.85))
                }
                if !docked {
                    IconButton(icon: .settings, label: language.text("设置", "Settings", "設定"), width: compact ? 29 : 34) { showSettings() }
                        .transition(Appearance.transition(scale: 0.85))
                }
            }
            .frame(minWidth: compact ? 63 : 34, maxWidth: compact ? 63 : .infinity, alignment: .trailing)
        }
        .padding(.leading, docked ? 18 : 100)
        .padding(.trailing, compact ? 10 : 18)
        .frame(height: 55)
        .background { WindowDragArea().accessibilityHidden(true) }
    }

    private func animate(_ action: () -> Void) {
        withAnimation(reduceMotion ? nil : Appearance.enter, action)
    }

    private func select(_ id: String?) {
        animate {
            chat.select(id)
            drawerOpen = false
            modelOpen = false
        }
        focusRequest += 1
    }

    private func applyPrompt(_ prefix: String) {
        chat.drafts.setText(prefix, for: chat.draftKey)
        focusRequest += 1
    }

    private func send() {
        if chat.generatingID != nil { return }
        let key = chat.draftKey
        let hasInput = !chat.drafts.text(for: key).trimmed.isEmpty || !chat.drafts.items(for: key).isEmpty
        guard hasInput, !chat.loading, !chat.drafts.preparing(key) else { return }
        if chat.selection == nil { showSettings(.connections); return }
        withAnimation(reduceMotion ? nil : Appearance.enter) {
            if chat.send() { bottomRequest += 1 }
        }
    }

    private func showSettings(_ page: SettingsPage = .general) {
        NSApp.keyWindow?.makeFirstResponder(nil)
        animate { drawerOpen = false; modelOpen = false; profileOpen = false; settingsPage = page }
    }

    private func closeSettings() {
        animate { settingsPage = nil }
        focusRequest += 1
    }

    private func showProfile() {
        NSApp.keyWindow?.makeFirstResponder(nil)
        animate { drawerOpen = false; modelOpen = false; settingsPage = nil; profileOpen = true }
    }

    private func closeProfile() {
        animate { profileOpen = false }
        focusRequest += 1
    }

    private func closeDrawer() {
        animate { drawerOpen = false }
        focusRequest += 1
    }

    private func closeModels() {
        animate { modelOpen = false }
        modelButtonFocused = true
    }

    private func showAttachment(_ file: Attachment) {
        NSApp.keyWindow?.makeFirstResponder(nil)
        animate { attachment = file }
    }

    private func closePreview() {
        animate { attachment = nil }
        focusRequest += 1
    }
}
