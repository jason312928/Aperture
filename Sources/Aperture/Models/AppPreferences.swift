import Foundation
import Observation

enum AppLanguage: String, CaseIterable {
    case automatic
    case chinese = "zh-Hans"
    case english = "en"
    case japanese = "ja"

    static var current: Self {
        (UserDefaults.standard.string(forKey: "interfaceLanguage").flatMap(Self.init(rawValue:)) ?? .automatic).resolved
    }

    var resolved: Self { self == .automatic ? Self.detect(Locale.preferredLanguages) : self }

    static func detect(_ preferred: [String]) -> Self {
        for identifier in preferred {
            guard let code = Locale(identifier: identifier).language.languageCode?.identifier else { continue }
            switch code {
            case "zh": return .chinese
            case "ja": return .japanese
            case "en": return .english
            default: continue
            }
        }
        return .english
    }

    func title(in language: Self) -> String {
        switch self {
        case .automatic: language.text("自动检测", "Detect automatically", "自動検出")
        case .chinese: "简体中文"
        case .english: "English"
        case .japanese: "日本語"
        }
    }
    var locale: Locale { Locale(identifier: resolved.rawValue) }

    func text(_ chinese: String, _ english: String, _ japanese: String) -> String {
        switch self {
        case .automatic: resolved.text(chinese, english, japanese)
        case .chinese: chinese
        case .english: english
        case .japanese: japanese
        }
    }
}

enum AppTheme: String, CaseIterable {
    case light, dark, system

    func title(in language: AppLanguage) -> String {
        switch self {
        case .light: language.text("浅色", "Light", "ライト")
        case .dark: language.text("深色", "Dark", "ダーク")
        case .system: language.text("跟随系统", "System", "システム")
        }
    }

    var symbol: String {
        switch self {
        case .light: "sun.max"
        case .dark: "moon"
        case .system: "circle.lefthalf.filled"
        }
    }
}

@MainActor @Observable
final class AppPreferences {
    var languageOption: AppLanguage {
        didSet {
            defaults.set(languageOption.rawValue, forKey: "interfaceLanguage")
            refreshLanguage()
        }
    }
    private(set) var language: AppLanguage

    func refreshLanguage() {
        let resolved = languageOption.resolved
        if language != resolved {
            language = resolved
            applyLanguage?(resolved)
        }
    }

    var showContextUsage: Bool {
        didSet { defaults.set(showContextUsage, forKey: "showContextUsage") }
    }

    var style: InterfaceStyle {
        didSet {
            defaults.set(style.font.rawValue, forKey: "interfaceFont")
            defaults.set(style.textSize.rawValue, forKey: "interfaceTextSize")
            defaults.set(style.accent.rawValue, forKey: "interfaceAccent")
            defaults.set(style.background, forKey: "interfaceBackground")
            defaults.set(style.foreground, forKey: "interfaceForeground")
            defaults.set(style.sidebar, forKey: "interfaceSidebar")
        }
    }

    var theme: AppTheme {
        didSet {
            defaults.set(theme.rawValue, forKey: "interfaceTheme")
            if theme != oldValue { applyTheme?(theme) }
        }
    }

    var showSidebarOnLaunch: Bool {
        didSet { defaults.set(showSidebarOnLaunch, forKey: "showSidebarOnLaunch") }
    }

    var displayName: String {
        didSet { defaults.set(displayName, forKey: "displayName") }
    }

    var sendKey: SendKey {
        didSet { defaults.set(sendKey.rawValue, forKey: "sendKey") }
    }
    var completionNotifications: Bool {
        didSet { defaults.set(completionNotifications, forKey: "completionNotifications") }
    }
    var finishInBackground: Bool {
        didSet { defaults.set(finishInBackground, forKey: "finishInBackground") }
    }
    private(set) var shortcuts: [ChatShortcut: ShortcutBinding] {
        didSet { defaults.set(try? JSONEncoder().encode(shortcuts), forKey: "chatShortcuts"); applyShortcuts?() }
    }
    var usageRates: [String: UsageRate] {
        didSet { defaults.set(try? JSONEncoder().encode(usageRates), forKey: "usageRates") }
    }
    var monthlyBudget: Double? {
        didSet { defaults.set(monthlyBudget, forKey: "monthlyBudget") }
    }
    @ObservationIgnored var applyShortcuts: (() -> Void)?

    func shortcut(_ command: ChatShortcut) -> ShortcutBinding { shortcuts[command] ?? command.fallback }

    func setShortcut(_ command: ChatShortcut, value: ShortcutBinding) throws {
        let key = value.key.lowercased()
        let modifiers = value.modifier
        let binding = ShortcutBinding(key: key, modifier: modifiers)
        let invalid = key.count != 1 || !key.unicodeScalars.allSatisfy {
            CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789,./;[]-=+").contains($0)
        }
        let reserved = modifiers == .command && ["a", "c", "h", "m", "q", "v", "w", "x", "z"].contains(key)
            || modifiers == .shift && key == "z" || modifiers == .option && key == "h"
        let collision = ChatShortcut.allCases.contains { $0 != command && shortcut($0) == binding }
        guard !invalid, !reserved, !collision else {
            throw ApertureError("该快捷键不可用或已被占用。", "This shortcut is unavailable or already in use.", "このショートカットは無効か、すでに使用されています。")
        }
        shortcuts[command] = binding == command.fallback ? nil : binding
    }

    func resetShortcuts() { shortcuts = [:] }

    @ObservationIgnored var applyLanguage: ((AppLanguage) -> Void)?
    @ObservationIgnored var applyTheme: ((AppTheme) -> Void)?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let option = defaults.string(forKey: "interfaceLanguage").flatMap(AppLanguage.init(rawValue:)) ?? .automatic
        languageOption = option
        language = option.resolved
        showContextUsage = defaults.bool(forKey: "showContextUsage")
        style = InterfaceStyle(
            font: defaults.string(forKey: "interfaceFont").flatMap(InterfaceFont.init(rawValue:)) ?? .system,
            textSize: defaults.string(forKey: "interfaceTextSize").flatMap(InterfaceTextSize.init(rawValue:)) ?? .standard,
            accent: defaults.string(forKey: "interfaceAccent").flatMap(InterfaceAccent.init(rawValue:)) ?? .aperture,
            background: defaults.dictionary(forKey: "interfaceBackground") as? [String: Int] ?? [:],
            foreground: defaults.dictionary(forKey: "interfaceForeground") as? [String: Int] ?? [:],
            sidebar: defaults.dictionary(forKey: "interfaceSidebar") as? [String: Int] ?? [:]
        )
        theme = defaults.string(forKey: "interfaceTheme").flatMap(AppTheme.init(rawValue:)) ?? .light
        showSidebarOnLaunch = defaults.object(forKey: "showSidebarOnLaunch") as? Bool ?? true
        displayName = defaults.string(forKey: "displayName") ?? ""
        sendKey = defaults.string(forKey: "sendKey").flatMap(SendKey.init(rawValue:)) ?? .returnKey
        completionNotifications = defaults.bool(forKey: "completionNotifications")
        finishInBackground = defaults.object(forKey: "finishInBackground") as? Bool ?? true
        shortcuts = defaults.data(forKey: "chatShortcuts").flatMap {
            try? JSONDecoder().decode([ChatShortcut: ShortcutBinding].self, from: $0)
        } ?? [:]
        usageRates = defaults.data(forKey: "usageRates").flatMap {
            try? JSONDecoder().decode([String: UsageRate].self, from: $0)
        } ?? [:]
        monthlyBudget = defaults.object(forKey: "monthlyBudget") as? Double
    }

    var profileName: String {
        let name = displayName.trimmed
        return name.isEmpty ? language.text("个人档案", "Your profile", "プロフィール") : name
    }
}
