import CommonCrypto
import Foundation
import Security

struct Credentials {
    private let service = "local.aperture.chat.api-key"
    private let referencePrefix = "keychain:"
    private var storedKeyError: ApertureError {
        ApertureError("无法读取已保存的 API Key，请在 API 设置中重新填写。",
                      "Could not read the saved API key. Re-enter it in API Connections.",
            "保存済みの API キーを読み込めませんでした。API 接続の設定で入力し直してください。")
    }
    private var legacyKey: Data?

    mutating func read(_ reference: String?) throws -> String {
        guard let reference, !reference.isEmpty else { return "" }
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

    func seal(_ key: String) throws -> String {
        let account = newID()
        var attributes = query(service: service, account: account)
        attributes[kSecValueData as String] = Data(key.utf8)
        attributes[kSecAttrLabel as String] = "Aperture API Key"
        guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess else {
            throw ApertureError("macOS 安全存储暂不可用。", "macOS secure storage is temporarily unavailable.", "macOS のセキュアストレージを利用できません。")
        }
        return referencePrefix + account
    }

    func remove(_ reference: String?) {
        guard let reference, reference.hasPrefix(referencePrefix) else { return }
        let account = String(reference.dropFirst(referencePrefix.count))
        SecItemDelete(query(service: service, account: account) as CFDictionary)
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
        guard SecItemCopyMatching(attributes as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
            throw storedKeyError
        }
        return value
    }

    private func query(service: String, account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }
}
