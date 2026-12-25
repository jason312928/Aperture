import SwiftUI

struct WorkspaceRoot: View {
    let chat: ChatStore
    let preferences: AppPreferences
    let privacy: PrivateWorkspace
    @State private var editorDrafts = ConnectionEditorDrafts()

    var body: some View {
        let isPrivate = privacy.chat != nil
        ZStack {
            let activeChat = privacy.chat ?? chat
            ContentView(chat: activeChat, preferences: preferences, editorDrafts: editorDrafts, togglePrivacy: privacy.toggle,
                        moveConversation: { try await privacy.move($0, from: activeChat) })
                .id(isPrivate)
                .accessibilityHidden(privacy.unlocking || privacy.error != nil)
                .allowsHitTesting(!privacy.unlocking && privacy.error == nil)
            if privacy.unlocking || privacy.error != nil {
                privacyPrompt
            }
        }
    }

    private var privacyPrompt: some View {
        let language = preferences.language
        let close = { privacy.lock(); privacy.dismissError() }
        return ZStack {
            PanelBackdrop(close: close)
            VStack(spacing: 14) {
                Image(systemName: "touchid").font(.system(size: 34, weight: .light))
                    .foregroundStyle(Appearance.muted)
                    .frame(width: 73, height: 73)
                    .background(Appearance.raised, in: Circle())
                Text(language.text("隐私空间", "Private Space", "プライベートスペース"))
                    .apertureFont(23, weight: .semibold)
                    .accessibilityAddTraits(.isHeader)
                Text(privacy.error ?? language.text(
                    "使用 Touch ID 解锁。若修改已录入的指纹，此空间可能无法恢复。",
                    "Unlock with Touch ID. Changing enrolled fingerprints may make this space unrecoverable.",
                    "Touch ID でロックを解除します。登録済み指紋を変更すると復元できなくなる場合があります。"
                ))
                .apertureFont(13)
                .foregroundStyle(Appearance.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button(language.text("取消", "Cancel", "キャンセル"), action: close)
                        .keyboardShortcut(.cancelAction)
                    if privacy.error != nil {
                        Button(language.text("重试", "Try again", "再試行"), action: privacy.toggle)
                            .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(.top, 4)
            }
            .padding(27)
            .frame(maxWidth: 340)
            .modifier(AperturePanelStyle(compact: false))
            .padding(18)
            .accessibilityAddTraits(.isModal)
        }
        .foregroundStyle(Appearance.ink)
        .environment(\.apertureStyle, preferences.style)
    }
}

struct PrivateSpaceStatus: View {
    @Environment(\.apertureLanguage) private var language
    var body: some View {
        Label(language.text("隐私空间", "Private Space", "プライベートスペース"), systemImage: "lock.shield")
            .apertureFont(11, weight: .medium)
            .foregroundStyle(Appearance.ink)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Appearance.raised, in: Capsule())
            .overlay { Capsule().strokeBorder(Appearance.edge) }
            .help(language.text("聊天和附件在此 Mac 上加密保存。发送时，所选服务商仍会收到对话内容。",
                                "Chats and attachments are encrypted on this Mac. Your model provider still receives the conversation when you send.",
                                "チャットと添付ファイルはこの Mac 上で暗号化されます。送信するとモデルの提供元に内容が届きます。"))
    }
}

struct PrivateSpaceWelcome: View {
    @Environment(\.apertureLanguage) private var language

    var body: some View {
        VStack(spacing: 9) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(Appearance.muted)
                .frame(width: 55, height: 55)
                .background(Appearance.raised, in: RoundedRectangle(cornerRadius: 17))
                .overlay { RoundedRectangle(cornerRadius: 17).strokeBorder(Appearance.edge) }
                .accessibilityHidden(true)
                .padding(.bottom, 4)
            Text(language.text("隐私空间已解锁", "Private Space is unlocked", "ロックが解除されました"))
                .apertureFont(19, weight: .semibold)
                .accessibilityAddTraits(.isHeader)
            Text(language.text("聊天与附件在本机加密。发送消息时，所选模型服务商会收到对话内容。",
                                "Chats and attachments are encrypted on this Mac. Sending a message shares the conversation with the selected model provider.",
                                "チャットと添付ファイルはこの Mac で暗号化されます。送信すると選択したモデルの提供元に内容が届きます。"))
                .apertureFont(12)
                .foregroundStyle(Appearance.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
