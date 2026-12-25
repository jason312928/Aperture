import CryptoKit
import Foundation
import LocalAuthentication
import Security

final class VaultCipher: @unchecked Sendable {
    private let mutex = NSLock()
    private var key: SymmetricKey?

    init(key: SymmetricKey) { self.key = key }

    func seal(_ data: Data, scope: String) throws -> Data {
        try withKey {
            guard let sealed = try AES.GCM.seal(data, using: $0, authenticating: Data(scope.utf8)).combined else {
                throw CocoaError(.fileWriteUnknown)
            }
            return sealed
        }
    }

    func open(_ data: Data, scope: String) throws -> Data {
        try withKey { try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: $0, authenticating: Data(scope.utf8)) }
    }

    func recordKey(_ id: String) throws -> String {
        try withKey { Data(HMAC<SHA256>.authenticationCode(for: Data("records:key:\(id)".utf8), using: $0)).base64EncodedString() }
    }

    func lock() { mutex.withLock { key = nil } }

    func requireUnlocked() throws { try withKey { _ in () } }

    private func withKey<T>(_ operation: (SymmetricKey) throws -> T) throws -> T {
        try mutex.withLock {
            guard let key else {
                throw ApertureError("隐私空间已锁定。", "Private Space is locked.", "プライベートスペースはロックされています。")
            }
            return try operation(key)
        }
    }
}

struct BiometricVault: Sendable {
    enum Purpose: String, Sendable {
        case privateChats = "private-chats"
        case apiKeys = "api-keys"
        case deviceAPIKeys = "device-api-keys"

        var access: SecAccessControlCreateFlags {
            switch self {
            case .privateChats: [.privateKeyUsage, .biometryCurrentSet]
            case .apiKeys: [.privateKeyUsage, .biometryAny]
            case .deviceAPIKeys: [.privateKeyUsage]
            }
        }
    }

    private struct Envelope: Codable {
        let version: Int
        let enclaveKey: Data
        let ephemeralPublicKey: Data
        let wrappedKey: Data
    }

    let directory: URL
    let purpose: Purpose

    private var envelopeURL: URL { directory.appendingPathComponent(purpose.rawValue + ".key") }

    static var deviceStorageAvailable: Bool { SecureEnclave.isAvailable }

    static var touchIDConfigured: Bool {
        let context = LAContext()
        var error: NSError?
        if SecureEnclave.isAvailable, context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) {
            return context.biometryType == .touchID
        }
        return SecureEnclave.isAvailable && error?.code == LAError.biometryLockout.rawValue
    }

    func unlock(context: LAContext, create: Bool) async throws -> VaultCipher {
        var error: NSError?
        guard purpose != .deviceAPIKeys, SecureEnclave.isAvailable,
              context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error),
              context.biometryType == .touchID else {
            if let error { throw error }
            throw ApertureError("此 Mac 需要先设置 Touch ID。", "Set up Touch ID on this Mac first.",
                                "この Mac で先に Touch ID を設定してください。")
        }
        context.localizedFallbackTitle = ""
        let language = AppLanguage.current
        let reason = purpose == .privateChats
            ? language.text("解锁 Aperture 的隐私空间", "Unlock Aperture Private Space", "Aperture のプライベートスペースを解除")
            : language.text("解锁 Aperture 的 API 密钥", "Unlock Aperture’s API keys", "Aperture の API キーをロック解除")
        context.localizedReason = reason
        guard try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) else {
            throw LAError(.authenticationFailed)
        }
        try Task.checkCancellation()
        return try loadOrCreate(context: context, create: create)
    }

    func openDeviceStorage(create: Bool) throws -> VaultCipher {
        guard purpose == .deviceAPIKeys, Self.deviceStorageAvailable else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let context = LAContext()
        context.interactionNotAllowed = true
        defer { context.invalidate() }
        return try loadOrCreate(context: context, create: create)
    }

    private func loadOrCreate(context: LAContext, create: Bool) throws -> VaultCipher {
        do {
            let data = try Data(contentsOf: envelopeURL)
            let envelope = try JSONDecoder().decode(Envelope.self, from: data)
            return try open(envelope, context: context)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile && create {
            // A missing key must never cause an existing conversation vault to be overwritten.
            guard purpose != .privateChats || !FileManager.default.fileExists(atPath: directory.appendingPathComponent("conversations.sealed").path) else {
                throw error
            }
            return try createEnvelope(context: context)
        }
    }

    private func createEnvelope(context: LAContext) throws -> VaultCipher {
        guard let control = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                            purpose.access, nil) else {
            throw LAError(.authenticationFailed)
        }
        let enclave = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: control, authenticationContext: context)
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let secret = try ephemeral.sharedSecretFromKeyAgreement(with: enclave.publicKey)
        let key = SymmetricKey(size: .bits256)
        let wrapper = VaultCipher(key: wrappingKey(secret))
        let envelope = Envelope(version: 1, enclaveKey: enclave.dataRepresentation,
                                ephemeralPublicKey: ephemeral.publicKey.x963Representation,
                                wrappedKey: try wrapper.seal(key.withUnsafeBytes { Data($0) }, scope: purpose.rawValue))
        let result = try open(envelope, context: context)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // Publish the completed envelope atomically without replacing another process’s key.
        let staging = directory.appendingPathComponent(newID())
        defer { try? FileManager.default.removeItem(at: staging) }
        try JSONEncoder().encode(envelope).write(to: staging, options: .withoutOverwriting)
        if link(staging.path, envelopeURL.path) != 0 {
            if errno == EEXIST {
                return try open(JSONDecoder().decode(Envelope.self, from: Data(contentsOf: envelopeURL)), context: context)
            }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return result
    }

    private func open(_ envelope: Envelope, context: LAContext) throws -> VaultCipher {
        guard envelope.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
        let enclave = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: envelope.enclaveKey,
                                                                      authenticationContext: context)
        let peer = try P256.KeyAgreement.PublicKey(x963Representation: envelope.ephemeralPublicKey)
        let secret = try enclave.sharedSecretFromKeyAgreement(with: peer)
        let wrapper = VaultCipher(key: wrappingKey(secret))
        let key = try wrapper.open(envelope.wrappedKey, scope: purpose.rawValue)
        guard key.count == 32 else { throw CocoaError(.fileReadCorruptFile) }
        return VaultCipher(key: SymmetricKey(data: key))
    }

    private func wrappingKey(_ secret: SharedSecret) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data("Aperture Secure Enclave v1".utf8),
                                       sharedInfo: Data(purpose.rawValue.utf8), outputByteCount: 32)
    }
}
