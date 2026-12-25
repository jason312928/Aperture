import Foundation

enum SendKey: String, Codable, CaseIterable {
    case returnKey, commandReturn, optionReturn

    var title: String {
        switch self {
        case .returnKey: "Return"
        case .commandReturn: "⌘ Return"
        case .optionReturn: "⌥ Return"
        }
    }
}

enum ChatShortcut: String, Codable, CaseIterable {
    case newConversation, findConversations, findInConversation, quoteSelection, settings

    var fallback: ShortcutBinding {
        switch self {
        case .newConversation: ShortcutBinding(key: "n")
        case .findConversations: ShortcutBinding(key: "f")
        case .findInConversation: ShortcutBinding(key: "f", modifier: .shift)
        case .quoteSelection: ShortcutBinding(key: "r", modifier: .shift)
        case .settings: ShortcutBinding(key: ",")
        }
    }

    func title(_ language: AppLanguage) -> String {
        switch self {
        case .newConversation: language.text("新对话", "New conversation", "新規チャット")
        case .findConversations: language.text("搜索历史", "Find conversations", "履歴を検索")
        case .findInConversation: language.text("会话内查找", "Find in conversation", "チャット内を検索")
        case .quoteSelection: language.text("引用选中文字", "Quote selected text", "選択したテキストを引用")
        case .settings: language.text("设置", "Settings", "設定")
        }
    }
}

struct ShortcutBinding: Codable, Equatable {
    enum Modifier: String, Codable, CaseIterable {
        case command, shift, option
        var display: String {
            switch self {
            case .command: "⌘"
            case .shift: "⌘⇧"
            case .option: "⌘⌥"
            }
        }
    }

    let key: String
    var modifier = Modifier.command
    var display: String { modifier.display + key.uppercased() }
}
