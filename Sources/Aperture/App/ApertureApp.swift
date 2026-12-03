import AppKit
import SwiftUI

extension Notification.Name {
    static let apertureNewConversation = Self("Aperture.newConversation")
    static let apertureOpenSettings = Self("Aperture.openSettings")
    static let apertureOpenProfile = Self("Aperture.openProfile")
}

@main
enum ApertureApp {
    @MainActor static func main() {
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    private let chat: ChatStore
    private let preferences = AppPreferences()
    private var window: NSWindow?

    override init() {
        let directory = ProcessInfo.processInfo.environment["APERTURE_DATA_DIRECTORY"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        } ?? LocalStore.defaultDirectory
        chat = ChatStore(local: LocalStore(directory: directory))
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        applyTheme(preferences.theme)
        installMenu(preferences.language)
        preferences.applyTheme = { [weak self] in self?.applyTheme($0) }
        preferences.applyLanguage = { [weak self] in self?.installMenu($0) }
        openWindow()
        NSApp.activate()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { openWindow() }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let generation = chat.finishBeforeTermination() else { return .terminateNow }
        Task {
            await generation.value
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func openWindow() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 800),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Aperture"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 370, height: 510)
        window.backgroundColor = Appearance.canvasColor
        window.contentView = NSHostingView(rootView: ContentView(chat: chat, preferences: preferences).ignoresSafeArea())
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
    }

    private func applyTheme(_ theme: AppTheme) {
        switch theme {
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        case .system: NSApp.appearance = nil
        }
    }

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
        let app = section("Aperture")
        app.addItem(withTitle: language.text("关于 Aperture", "About Aperture", "Aperture について"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: language.text("设置…", "Settings…", "設定…"), action: #selector(openSettings), keyEquivalent: ",").target = self
        app.addItem(withTitle: language.text("个人档案…", "Your Profile…", "プロフィール…"), action: #selector(openProfile), keyEquivalent: "").target = self
        app.addItem(.separator())
        app.addItem(withTitle: language.text("隐藏 Aperture", "Hide Aperture", "Aperture を隠す"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = app.addItem(withTitle: language.text("隐藏其他", "Hide Others", "ほかを隠す"), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        app.addItem(withTitle: language.text("显示全部", "Show All", "すべてを表示"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: language.text("退出 Aperture", "Quit Aperture", "Aperture を終了"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = section(language.text("文件", "File", "ファイル"))
        file.addItem(withTitle: language.text("新对话", "New Conversation", "新規チャット"), action: #selector(newConversation), keyEquivalent: "n").target = self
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
