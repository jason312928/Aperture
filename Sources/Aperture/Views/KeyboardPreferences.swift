import SwiftUI

struct KeyboardPreferences: View {
    let preferences: AppPreferences
    @Environment(\.apertureLanguage) private var language
    @State private var error = ""
    @State private var refresh = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(ChatShortcut.allCases, id: \.self) { action in
                ShortcutEditor(title: action.title(language), original: preferences.shortcut(action)) { binding in
                    do { try preferences.setShortcut(action, value: binding); error = "" }
                    catch { self.error = error.localizedDescription; refresh += 1 }
                }
            }
            .id(refresh)
            if !error.isEmpty { Text(error).foregroundStyle(Appearance.danger) }
            Button(language.text("恢复默认快捷键", "Reset shortcuts", "ショートカットを初期化")) {
                preferences.resetShortcuts()
                error = ""
                refresh += 1
            }
            .buttonStyle(.plain)
            .foregroundStyle(Appearance.muted)
        }
        .apertureFont(11)
        .padding(.vertical, 8)
    }
}

private struct ShortcutEditor: View {
    let title: String
    let original: ShortcutBinding
    let save: (ShortcutBinding) -> Void
    @State private var key = ""
    @State private var modifier = ShortcutBinding.Modifier.command
    @FocusState private var keyFocused: Bool

    var body: some View {
        HStack(spacing: 4) {
            Text(title).lineLimit(1)
            Spacer(minLength: 4)
            Picker("", selection: $modifier) {
                ForEach(ShortcutBinding.Modifier.allCases, id: \.self) { modifier in
                    Text(modifier.display).tag(modifier)
                }
            }
            .labelsHidden().pickerStyle(.menu).fixedSize()
            .onChange(of: modifier) { _, newValue in
                if newValue != original.modifier { commit() }
            }
            TextField(title, text: $key)
                .textFieldStyle(.plain)
                .multilineTextAlignment(.center)
                .focused($keyFocused)
                .frame(width: 31, height: 22)
                .modifier(SettingsFieldStyle())
                .onSubmit { commit() }
                .onChange(of: keyFocused) { _, focused in if !focused { commit() } }
                .onChange(of: key) { _, value in
                    if value.count > 1 { key = String(value.suffix(1)) }
                }
        }
        .onAppear { key = original.key.uppercased(); modifier = original.modifier }
    }

    private func commit() {
        let changed = ShortcutBinding(key: key.lowercased(), modifier: modifier)
        if changed != original { save(changed) }
    }
}
