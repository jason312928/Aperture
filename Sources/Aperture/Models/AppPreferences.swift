import Foundation
import Observation

enum AppLanguage: String, CaseIterable {
    case chinese = "zh-Hans"
    case english = "en"
    case japanese = "ja"

    static var current: Self {
        UserDefaults.standard.string(forKey: "interfaceLanguage").flatMap(Self.init(rawValue:)) ?? .chinese
    }

    var label: String {
        switch self {
        case .chinese: "简体中文"
        case .english: "English"
        case .japanese: "日本語"
        }
    }
    var locale: Locale { Locale(identifier: rawValue) }

    func text(_ chinese: String, _ english: String, _ japanese: String) -> String {
        switch self {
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
    var language: AppLanguage {
        didSet {
            defaults.set(language.rawValue, forKey: "interfaceLanguage")
            if language != oldValue { applyLanguage?(language) }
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

    @ObservationIgnored var applyLanguage: ((AppLanguage) -> Void)?
    @ObservationIgnored var applyTheme: ((AppTheme) -> Void)?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        language = defaults.string(forKey: "interfaceLanguage").flatMap(AppLanguage.init(rawValue:)) ?? .chinese
        theme = defaults.string(forKey: "interfaceTheme").flatMap(AppTheme.init(rawValue:)) ?? .light
        showSidebarOnLaunch = defaults.object(forKey: "showSidebarOnLaunch") as? Bool ?? true
        displayName = defaults.string(forKey: "displayName") ?? ""
    }

    var profileName: String {
        let name = displayName.trimmed
        return name.isEmpty ? language.text("个人档案", "Your profile", "プロフィール") : name
    }
}
