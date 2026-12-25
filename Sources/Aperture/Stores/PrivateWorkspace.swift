import Foundation
import LocalAuthentication
import Observation

@MainActor @Observable
final class PrivateWorkspace {
    private let publicChat: ChatStore
    private let vault: BiometricVault
    private(set) var chat: ChatStore?
    private(set) var unlocking = false
    private(set) var closing = false
    private(set) var error: String?
    private var authentication: LAContext?
    private var attempt: Task<Void, Never>?
    private var cleanup: Task<Void, Never>?
    private var transfer: Task<Void, Error>?
    private var windowVisible = false

    init(publicChat: ChatStore, directory: URL) {
        self.publicChat = publicChat
        vault = BiometricVault(directory: directory.appendingPathComponent("private", isDirectory: true),
                              purpose: .privateChats)
    }

    func setWindowVisible(_ visible: Bool) {
        windowVisible = visible
        publicChat.setWindowVisible(visible)
        chat?.setWindowVisible(visible)
    }

    func toggle() {
        if chat != nil { lock(); return }
        guard !unlocking, !closing, transfer == nil else { return }
        let context = LAContext()
        authentication = context
        unlocking = true
        error = nil
        attempt = Task { [weak self, vault, publicChat] in
            do {
                let cipher = try await Task.detached {
                    try await vault.unlock(context: context, create: true)
                }.value
                guard !Task.isCancelled else { cipher.lock(); return }
                let local = LocalStore(directory: vault.directory, cipher: cipher)
                let workspace = ChatStore(local: local, providerSource: publicChat)
                try await workspace.loadPrivateHistory()
                guard let self, authentication === context, !Task.isCancelled else {
                    await local.lock()
                    return
                }
                publicChat.setWorkspaceVisible(false)
                workspace.setWindowVisible(windowVisible)
                chat = workspace
                finishAttempt(context)
            } catch {
                guard let self, authentication === context else { return }
                finishAttempt(context)
                if let authenticationError = error as? LAError,
                   [.userCancel, .systemCancel, .appCancel].contains(authenticationError.code) { return }
                self.error = error.localizedDescription
            }
        }
    }

    func move(_ id: String, from source: ChatStore) async throws {
        guard transfer == nil, !unlocking, !closing,
              source === (chat ?? publicChat) else {
            throw ApertureError("请等隐私空间完成当前操作。", "Wait for Private Space to finish its current operation.",
                                "プライベートスペースの処理が完了するまでお待ちください。")
        }
        let task = Task {
            try Task.checkCancellation()
            if source.isPrivate {
                let result = try await source.moveConversation(id, to: publicChat.local)
                publicChat.acceptMovedConversation(result)
            } else {
                let context = LAContext()
                authentication = context
                unlocking = true
                defer { if authentication === context { finishAttempt(context) } }
                let cipher = try await vault.unlock(context: context, create: true)
                defer { cipher.lock() }
                try Task.checkCancellation()
                let destination = LocalStore(directory: vault.directory, cipher: cipher)
                _ = try await source.moveConversation(id, to: destination)
            }
        }
        transfer = task
        defer { transfer = nil }
        do { try await task.value }
        catch let error as LAError where [.userCancel, .systemCancel, .appCancel].contains(error.code) {
            throw CancellationError()
        }
    }

    private func finishAttempt(_ context: LAContext) {
        context.invalidate()
        authentication = nil
        unlocking = false
        attempt = nil
    }

    func dismissError() { error = nil }

    @discardableResult func lock() -> Task<Void, Never>? {
        authentication?.invalidate()
        authentication = nil
        attempt?.cancel()
        attempt = nil
        unlocking = false
        error = nil
        let moving = transfer
        moving?.cancel()
        let chat = self.chat
        guard chat != nil || moving != nil else { return cleanup }
        if closing { return cleanup }
        chat?.setWorkspaceVisible(false)
        self.chat = nil
        publicChat.setWorkspaceVisible(true)
        closing = true
        let task = Task { [weak self, publicChat] in
            _ = await moving?.result
            await publicChat.local.lockCredentials()
            await chat?.closePrivateSession()
            self?.closing = false
            self?.cleanup = nil
        }
        cleanup = task
        return task
    }
}
