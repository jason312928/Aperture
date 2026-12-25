import AppKit
import SwiftUI

extension Notification.Name {
    static let apertureFindInConversation = Self("Aperture.findInConversation")
    static let apertureQuoteSelection = Self("Aperture.quoteSelection")
    static let apertureFindConversation = Self("Aperture.findConversation")
    static let apertureNewConversation = Self("Aperture.newConversation")
    static let apertureOpenSettings = Self("Aperture.openSettings")
    static let apertureOpenProfile = Self("Aperture.openProfile")
}

@main
enum ApertureApp {
    @MainActor static func main() {
        signal(SIGPIPE, SIG_IGN)
        let directory = ProcessInfo.processInfo.environment["APERTURE_DATA_DIRECTORY"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        } ?? LocalStore.defaultDirectory
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        do {
            let writer = try DataDirectoryWriter(directory: directory)
            let delegate = AppDelegate(directory: directory)
            app.delegate = delegate
            withExtendedLifetime((delegate, writer)) { app.run() }
        } catch {
            app.finishLaunching()
            let language = AppLanguage.current
            let alert = NSAlert()
            alert.messageText = language.text("无法打开 Aperture 数据目录", "Could not open Aperture’s data folder",
                                              "Aperture のデータフォルダを開けませんでした")
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: language.text("退出", "Quit", "終了"))
            app.activate()
            alert.runModal()
        }
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let chat: ChatStore
    private let privacy: PrivateWorkspace
    private let preferences = AppPreferences()
    private var window: NSWindow?
    private var backgroundQuit: Task<Void, Never>?
    private var quitConfirmed = false
    private var quitWarningOpen = false
    private var budgetNotice: Date?
    private var quotaNotification = Set<String>()

    init(directory: URL) {
        let chat = ChatStore(local: LocalStore(directory: directory))
        self.chat = chat
        privacy = PrivateWorkspace(publicChat: chat, directory: directory)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        applyTheme(preferences.theme)
        installMenu(preferences.language)
        preferences.applyTheme = { [weak self] in self?.applyTheme($0) }
        preferences.applyLanguage = { [weak self] in self?.installMenu($0) }
        preferences.applyShortcuts = { [weak self] in
            if let self { installMenu(preferences.language) }
        }
        chat.onCompletion = { [weak self] isPrivate, otherConversation in
            guard let self, !isPrivate, preferences.completionNotifications,
                  otherConversation || !NSApp.isActive || !windowIsVisible else { return }
            let language = preferences.language
            ChatNotifications.post("Aperture", body: language.text("回复已完成。", "Your reply is ready.", "回答が完了しました。"))
        }
        chat.onUsage = { [weak self] usage, isPrivate in
            if !isPrivate { self?.checkUsage(usage) }
        }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
                     NSWorkspace.screensDidSleepNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(lockForWorkspaceEvent(_:)), name: name, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(lockForWorkspaceEvent(_:)), name: .init("com.apple.screenIsLocked"), object: nil
        )
        openWindow()
        NSApp.activate()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        preferences.refreshLanguage()
        updateWindowVisibility()
    }

    func applicationDidHide(_ notification: Notification) { updateWindowVisibility() }
    func applicationDidUnhide(_ notification: Notification) { updateWindowVisibility() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if backgroundQuit != nil {
            backgroundQuit?.cancel()
            backgroundQuit = nil
            sender.setActivationPolicy(.regular)
        }
        if !hasVisibleWindows { openWindow() }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !quitWarningOpen else { return .terminateCancel }
        let privateCleanup = privacy.lock()
        let generation = chat.finishBeforeTermination()
        guard generation != nil || privateCleanup != nil else { return .terminateNow }
        Task {
            await generation?.value
            await privateCleanup?.value
            if !quitConfirmed, let unsavedID = chat.unsavedReplies.keys.first {
                chat.cancelTermination()
                quitWarningOpen = true
                sender.reply(toApplicationShouldTerminate: false)
                DispatchQueue.main.async { self.showQuitWarning(for: unsavedID) }
            } else {
                sender.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }

    private func showQuitWarning(for unsavedID: String) {
        NSApp.setActivationPolicy(.regular)
        openWindow()
        NSApp.activate()
        guard let window else { quitWarningOpen = false; return }
        let language = preferences.language
        let alert = NSAlert()
        alert.messageText = language.text("仍有回复未保存", "Some replies are still unsaved", "未保存の回答があります")
        alert.informativeText = language.text("返回会话可以重试保存。退出后将丢失这些回复。",
                                             "Return to the conversation to retry saving. Quitting will discard these replies.",
                                             "チャットに戻ると保存を再試行できます。終了するとこれらの回答は失われます。")
        alert.addButton(withTitle: language.text("返回会话", "Return to Chat", "チャットに戻る"))
        alert.addButton(withTitle: language.text("仍然退出", "Quit Anyway", "終了する"))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            quitWarningOpen = false
            if response == .alertSecondButtonReturn {
                quitConfirmed = true
                RunLoop.main.perform { NSApp.terminate(self) }
            } else {
                chat.select(unsavedID)
            }
        }
    }

    @objc private func requestQuit() {
        guard backgroundQuit == nil else { return }
        guard preferences.finishInBackground, chat.hasActiveWork else { NSApp.terminate(self); return }
        window?.orderOut(nil)
        updateWindowVisibility()
        privacy.lock()
        NSApp.setActivationPolicy(.accessory)
        backgroundQuit = Task { [weak self] in
            guard let self else { return }
            await chat.waitForWork()
            guard !Task.isCancelled else { return }
            backgroundQuit = nil
            // AppKit may spin its termination run loop while asynchronous saves are finishing.
            RunLoop.main.perform { NSApp.terminate(self) }
        }
    }

    private func checkUsage(_ record: UsageRecord) {
        let language = preferences.language
        let metrics = record.metrics?.response
        if metrics?.statusCode == 429 || (metrics?.remainingRequests.map { $0 <= 2 } == true) ||
            (metrics?.remainingTokens.map { $0 <= 1000 } == true) {
            let key = record.profileID ?? record.provider.rawValue
            if quotaNotification.insert(key).inserted {
                let warning = language.text("接近服务商请求限额。", "The provider is nearing its rate limit.", "プロバイダのレート制限に近づいています。")
                chat.usageNotice = warning
                if preferences.completionNotifications { ChatNotifications.post("Aperture", body: warning) }
            }
        } else if let key = record.profileID {
            quotaNotification.remove(key)
        }
        let month = Calendar.current.dateInterval(of: .month, for: .now)
        if let month, let budget = preferences.monthlyBudget, budget > 0, budgetNotice != month.start {
            Task {
                guard let records = try? await chat.local.usageRecords(in: month.start..<month.end),
                      budgetNotice != month.start, let budget = preferences.monthlyBudget, budget > 0 else { return }
                let spend = records.compactMap { $0.cost(rates: preferences.usageRates) }.reduce(0, +)
                guard spend >= budget else { return }
                budgetNotice = month.start
                let warning = language.text("本月用量已达到预算。", "The monthly usage budget has been reached.", "今月の使用量が予算に達しました。")
                chat.usageNotice = warning
                if !NSApp.isActive || !windowIsVisible { ChatNotifications.post("Aperture", body: warning) }
            }
        }
    }

    @objc private func lockForWorkspaceEvent(_ notification: Notification) { lockWorkspaces() }

    private func lockWorkspaces() {
        privacy.lock()
        Task { await chat.local.lockCredentials() }
    }

    private var windowIsVisible: Bool {
        guard let window else { return false }
        return window.isVisible && !window.isMiniaturized && !NSApp.isHidden && window.occlusionState.contains(.visible)
    }

    private func updateWindowVisibility() { privacy.setWindowVisible(windowIsVisible) }

    func windowDidChangeOcclusionState(_ notification: Notification) { updateWindowVisibility() }
    func windowDidDeminiaturize(_ notification: Notification) { updateWindowVisibility() }
    func windowWillClose(_ notification: Notification) {
        privacy.setWindowVisible(false)
        lockWorkspaces()
    }
    func windowDidMiniaturize(_ notification: Notification) {
        updateWindowVisibility()
        lockWorkspaces()
    }

    private func openWindow() {
        if let window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            updateWindowVisibility()
            return
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 800),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.delegate = self
        window.title = "Aperture"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 370, height: 510)
        window.backgroundColor = Appearance.canvasColor
        window.contentView = NSHostingView(rootView: WorkspaceRoot(chat: chat, preferences: preferences, privacy: privacy).ignoresSafeArea())
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
        updateWindowVisibility()
    }

    private func applyTheme(_ theme: AppTheme) {
        switch theme {
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        case .system: NSApp.appearance = nil
        }
    }

    @objc private func findConversation() { notify(.apertureFindConversation) }
    @objc private func findInConversation() { notify(.apertureFindInConversation) }
    @objc private func quoteSelection() { notify(.apertureQuoteSelection) }
    @objc private func openProfile() { notify(.apertureOpenProfile) }
    @objc private func newConversation() { notify(.apertureNewConversation) }
    @objc private func openSettings() { notify(.apertureOpenSettings) }

    private func notify(_ name: Notification.Name) {
        openWindow()
        NotificationCenter.default.post(name: name, object: nil)
    }

    private func installMenu(_ language: AppLanguage) {
        let menu = NSMenu()
        func section(_ title: String) -> NSMenu {
            let submenu = NSMenu(title: title)
            let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
            item.submenu = submenu
            return submenu
        }
        func addShortcut(_ command: ChatShortcut, to menu: NSMenu, action: Selector) {
            let binding = preferences.shortcut(command)
            let item = menu.addItem(withTitle: command.title(language), action: action, keyEquivalent: binding.key)
            item.target = self
            switch binding.modifier {
            case .command: item.keyEquivalentModifierMask = .command
            case .shift: item.keyEquivalentModifierMask = [.command, .shift]
            case .option: item.keyEquivalentModifierMask = [.command, .option]
            }
        }
        let app = section("Aperture")
        app.addItem(withTitle: language.text("关于 Aperture", "About Aperture", "Aperture について"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        addShortcut(.settings, to: app, action: #selector(openSettings))
        app.addItem(withTitle: language.text("个人档案…", "Your Profile…", "プロフィール…"), action: #selector(openProfile), keyEquivalent: "").target = self
        app.addItem(.separator())
        app.addItem(withTitle: language.text("隐藏 Aperture", "Hide Aperture", "Aperture を隠す"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = app.addItem(withTitle: language.text("隐藏其他", "Hide Others", "ほかを隠す"), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        app.addItem(withTitle: language.text("显示全部", "Show All", "すべてを表示"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: language.text("退出 Aperture", "Quit Aperture", "Aperture を終了"), action: #selector(requestQuit), keyEquivalent: "q").target = self

        let file = section(language.text("文件", "File", "ファイル"))
        addShortcut(.newConversation, to: file, action: #selector(newConversation))
        file.addItem(withTitle: language.text("关闭窗口", "Close Window", "ウインドウを閉じる"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let edit = section(language.text("编辑", "Edit", "編集"))
        edit.addItem(withTitle: language.text("撤销", "Undo", "取り消す"), action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: language.text("重做", "Redo", "やり直す"), action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: language.text("剪切", "Cut", "カット"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: language.text("复制", "Copy", "コピー"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: language.text("粘贴", "Paste", "ペースト"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: language.text("全选", "Select All", "すべてを選択"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        edit.addItem(.separator())
        addShortcut(.findConversations, to: edit, action: #selector(findConversation))
        addShortcut(.findInConversation, to: edit, action: #selector(findInConversation))
        addShortcut(.quoteSelection, to: edit, action: #selector(quoteSelection))

        let windows = section(language.text("窗口", "Window", "ウインドウ"))
        windows.addItem(withTitle: language.text("最小化", "Minimize", "しまう"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: language.text("缩放", "Zoom", "拡大／縮小"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        NSApp.windowsMenu = windows
        NSApp.mainMenu = menu
    }
}

struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {}

    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
                case "Minimize": window?.performMiniaturize(nil)
                case "None": break
                case "Fill": window?.zoom(nil)
                default: window?.performZoom(nil)
                }
            } else {
                window?.performDrag(with: event)
            }
        }
    }
}


struct WindowEscapeHandler: NSViewRepresentable {
    let handle: () -> Bool

    func makeNSView(context: Context) -> Monitor { Monitor() }

    func updateNSView(_ view: Monitor, context: Context) { view.handle = handle }

    static func dismantleNSView(_ view: Monitor, coordinator: ()) { view.removeMonitor() }

    final class Monitor: NSView {
        var handle: (() -> Bool)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window === self.window, event.keyCode == 53,
                      (self.window?.firstResponder as? NSTextView)?.hasMarkedText() != true,
                      self.handle?() == true else { return event }
                return nil
            }
        }

        func removeMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
