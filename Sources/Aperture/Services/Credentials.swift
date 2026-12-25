import CommonCrypto
import Foundation
import LocalAuthentication
import Security

actor Credentials {
    private let vault: BiometricVault
    private let deviceVault: BiometricVault
    private var deviceCipher: VaultCipher?
    private static let biometricPrefix = "touch-id:"
    private static let devicePrefix = "device-key:"
    private static let keychainInteraction = NSLock()

    nonisolated static func holdsBiometricKey(_ reference: String?) -> Bool {
        reference?.hasPrefix(biometricPrefix) == true
    }
    private var cipher: VaultCipher?
    private var expiry: Task<Void, Never>?
    private var deadline: ContinuousClock.Instant?
    private var unlock: (id: UUID, context: LAContext, task: Task<VaultCipher, Error>)?

    init(directory: URL) {
        let credentials = directory.appendingPathComponent("credentials", isDirectory: true)
        vault = BiometricVault(directory: credentials, purpose: .apiKeys)
        deviceVault = BiometricVault(directory: credentials, purpose: .deviceAPIKeys)
    }

    func lock() {
        unlock?.context.invalidate()
        unlock?.task.cancel()
        unlock = nil
        expiry?.cancel()
        expiry = nil
        deadline = nil
        cipher?.lock()
        cipher = nil
        deviceCipher?.lock()
        deviceCipher = nil
        legacyKey = nil
    }

    private func unlockedCipher(create: Bool) async throws -> VaultCipher {
        if let cipher, let deadline, ContinuousClock.now < deadline { return cipher }
        if let unlock { return try await completeUnlock(id: unlock.id, task: unlock.task) }
        let context = LAContext()
        let id = UUID()
        let task = Task.detached { [vault] in try await vault.unlock(context: context, create: create) }
        unlock = (id, context, task)
        return try await completeUnlock(id: id, task: task)
    }

    private func completeUnlock(id: UUID, task: Task<VaultCipher, Error>) async throws -> VaultCipher {
        do {
            let value = try await task.value
            if cipher === value { try value.requireUnlocked(); return value }
            guard unlock?.id == id else { value.lock(); throw CancellationError() }
            unlock?.context.invalidate()
            unlock = nil
            cipher = value
            expiry?.cancel()
            let validUntil = ContinuousClock.now + .seconds(600)
            deadline = validUntil
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(600)) } catch { return }
                await self?.expireSession(validUntil)
            }
            return value
        } catch {
            if unlock?.id == id {
                unlock?.context.invalidate()
                unlock = nil
            }
            throw error
        }
    }

    private func expireSession(_ validUntil: ContinuousClock.Instant) {
        guard deadline == validUntil else { return }
        cipher?.lock()
        cipher = nil
        deadline = nil
        expiry = nil
    }

    private let service = "local.aperture.chat.api-key"
    private let referencePrefix = "keychain:"
    private var storedKeyError: ApertureError {
        ApertureError("无法读取已保存的 API Key。请在「设置 → API 连接」重新粘贴一次。",
                      "Could not read the saved API key. Paste it again in Settings → API Connections.",
                      "保存済みの API キーを読み取れませんでした。設定 → API 接続で貼り直してください。")
    }
    private var legacyKeyError: ApertureError {
        ApertureError("无法静默读取旧钥匙串中的 API Key。请在「设置 → API 连接」重新粘贴一次。",
                      "The old keychain entry could not be read silently. Paste the API key again in Settings → API Connections.",
            "旧キーチェーンから API キーを読み取れませんでした。設定 → API 接続で貼り直してください。")
    }
    private var legacyKey: Data?

    func read(_ reference: String?, profileID: String, requireTouchID: Bool,
              allowBiometricMigration: Bool = false) async throws -> (key: String, replacement: String?) {
        guard let reference, !reference.isEmpty else { return ("", nil) }
        let key: String
        if Self.holdsBiometricKey(reference) {
            guard requireTouchID || allowBiometricMigration else {
                throw ApertureError("这个连接还在使用旧版指纹密钥。请到「设置 → API 连接」转换旧密钥，或重新粘贴一次 API Key。",
                                    "This connection still uses the old Touch ID key. Convert it or paste the API key again in Settings → API Connections.",
                                    "古い Touch ID キーを使用しています。設定 → API 接続で変換するか、API キーを貼り直してください。")
            }
            let cipher = try await unlockedCipher(create: false)
            key = try open(reference, prefix: Self.biometricPrefix, cipher: cipher, profileID: profileID)
            if requireTouchID { return (key, nil) }
        } else if reference.hasPrefix(Self.devicePrefix) {
            key = try open(reference, prefix: Self.devicePrefix, cipher: deviceStorage(create: false), profileID: profileID)
            if !requireTouchID { return (key, nil) }
        } else {
            key = try decodeLegacy(reference)
            if !requireTouchID && !BiometricVault.deviceStorageAvailable && reference.hasPrefix(referencePrefix) {
                return (key, nil)
            }
        }
        let replacement = try await seal(key, profileID: profileID, requireTouchID: requireTouchID)
        return (key, replacement)
    }

    func seal(_ key: String, profileID: String, requireTouchID: Bool) async throws -> String {
        if requireTouchID {
            let cipher = try await unlockedCipher(create: true)
            return try encode(key, prefix: Self.biometricPrefix, cipher: cipher, profileID: profileID)
        }
        if BiometricVault.deviceStorageAvailable {
            return try encode(key, prefix: Self.devicePrefix, cipher: deviceStorage(create: true), profileID: profileID)
        }
        return try sealInLoginKeychain(key)
    }

    private func deviceStorage(create: Bool) throws -> VaultCipher {
        if let deviceCipher { return deviceCipher }
        let opened = try deviceVault.openDeviceStorage(create: create)
        deviceCipher = opened
        return opened
    }

    private func encode(_ key: String, prefix: String, cipher: VaultCipher, profileID: String) throws -> String {
        prefix + (try cipher.seal(Data(key.utf8), scope: "api-key:" + profileID)).base64EncodedString()
    }

    private func open(_ reference: String, prefix: String, cipher: VaultCipher, profileID: String) throws -> String {
        guard let data = Data(base64Encoded: String(reference.dropFirst(prefix.count))) else { throw storedKeyError }
        let opened = try cipher.open(data, scope: "api-key:" + profileID)
        guard let key = String(data: opened, encoding: .utf8) else { throw storedKeyError }
        return key
    }

    private func decodeLegacy(_ reference: String) throws -> String {
        if reference.hasPrefix(referencePrefix) {
            let account = String(reference.dropFirst(referencePrefix.count))
            return try password(service: service, account: account)
        }

        // Existing Aperture installations used Chromium's macOS v10 format.
        guard let encrypted = Data(base64Encoded: reference), encrypted.starts(with: "v10".utf8),
              encrypted.count > 3 else { throw storedKeyError }
        let key = try legacyKey ?? deriveLegacyKey()
        legacyKey = key
        let ciphertext = Data(encrypted.dropFirst(3))
        let iv = Data(repeating: 0x20, count: kCCBlockSizeAES128)
        var decoded = Data(count: ciphertext.count + kCCBlockSizeAES128)
        let capacity = decoded.count
        var length = 0
        let result = decoded.withUnsafeMutableBytes { output in
            ciphertext.withUnsafeBytes { input in
                iv.withUnsafeBytes { iv in
                    key.withUnsafeBytes { secret in
                        CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                secret.baseAddress, key.count, iv.baseAddress, input.baseAddress, ciphertext.count,
                                output.baseAddress, capacity, &length)
                    }
                }
            }
        }
        guard result == kCCSuccess, let value = String(data: decoded.prefix(length), encoding: .utf8) else {
            throw storedKeyError
        }
        return value
    }

    private func sealInLoginKeychain(_ key: String) throws -> String {
        let account = newID()
        var attributes = query(service: service, account: account)
        attributes[kSecValueData as String] = Data(key.utf8)
        attributes[kSecAttrLabel as String] = "Aperture API Key"
        guard withoutKeychainPrompt({ SecItemAdd(attributes as CFDictionary, nil) }) == errSecSuccess else {
            throw ApertureError("macOS 安全存储暂不可用。", "macOS secure storage is temporarily unavailable.", "macOS のセキュアストレージを利用できません。")
        }
        return referencePrefix + account
    }

    func remove(_ reference: String?) {
        guard let reference, reference.hasPrefix(referencePrefix) else { return }
        let account = String(reference.dropFirst(referencePrefix.count))
        _ = withoutKeychainPrompt { SecItemDelete(query(service: service, account: account) as CFDictionary) }
    }

    private func deriveLegacyKey() throws -> Data {
        let secret = try password(service: "Aperture Safe Storage", account: "Aperture Key")
        let salt = Array("saltysalt".utf8)
        var key = [UInt8](repeating: 0, count: kCCKeySizeAES128)
        let count = key.count
        let result = secret.withCString { pointer in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pointer, secret.utf8.count, salt, salt.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003, &key, count)
        }
        guard result == kCCSuccess else { throw storedKeyError }
        return Data(key)
    }

    private func password(service: String, account: String) throws -> String {
        var attributes = query(service: service, account: account)
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard withoutKeychainPrompt({ SecItemCopyMatching(attributes as CFDictionary, &item) }) == errSecSuccess,
              let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
            throw legacyKeyError
        }
        return value
    }

    // The older file-based keychain can put up its own password alert independently of LAContext.
    private func withoutKeychainPrompt(_ operation: () -> OSStatus) -> OSStatus {
        Self.keychainInteraction.withLock {
            var allowed: DarwinBoolean = true
            guard SecKeychainGetUserInteractionAllowed(&allowed) == errSecSuccess,
                  SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else { return errSecInteractionNotAllowed }
            defer { SecKeychainSetUserInteractionAllowed(allowed.boolValue) }
            return operation()
        }
    }

    private func query(service: String, account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }
}
