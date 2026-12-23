import CryptoKit
import Foundation
import Security

/// Abstraction over Keychain storage so unit tests run deterministically without host Keychain state.
protocol CloudKeychainStore: Sendable {
    func read(service: String, account: String) throws -> Data?
    func write(_ data: Data, service: String, account: String) throws
    func delete(service: String, account: String) throws
}

struct SystemCloudKeychainStore: CloudKeychainStore {
    func read(service: String, account: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw CloudError.keychainError
        }
        return data
    }

    func write(_ data: Data, service: String, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = query
            addQuery.merge(attributes) { _, new in new }
            guard SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess else {
                throw CloudError.keychainError
            }
        } else if status != errSecSuccess {
            throw CloudError.keychainError
        }
    }

    func delete(service: String, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw CloudError.keychainError
        }
    }
}

/// High-entropy 256-bit recovery key formatter/parser using Crockford Base32 (no ambiguous I/L/O/U).
enum RecoveryKeyFormat {
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    private static let decodeMap: [Character: UInt8] = {
        var map: [Character: UInt8] = [:]
        for (i, c) in alphabet.enumerated() { map[c] = UInt8(i) }
        map["O"] = 0
        map["I"] = 1
        map["L"] = 1
        return map
    }()

    /// Encodes 32 random bytes + 2-byte SHA-256 checksum (34 bytes -> 55 chars, grouped in 5s).
    static func encode(secret: Data) -> String {
        precondition(secret.count == 32)
        let checksum = Data(SHA256.hash(data: secret).prefix(2))
        let payload = secret + checksum
        var output = ""
        var buffer = 0
        var bits = 0
        for byte in payload {
            buffer = (buffer << 8) | Int(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                output.append(alphabet[(buffer >> bits) & 0x1F])
            }
        }
        if bits > 0 {
            output.append(alphabet[(buffer << (5 - bits)) & 0x1F])
        }
        return stride(from: 0, to: output.count, by: 5).map { start -> String in
            let s = output.index(output.startIndex, offsetBy: start)
            let e = output.index(s, offsetBy: min(5, output.count - start))
            return String(output[s..<e])
        }.joined(separator: "-")
    }

    static func decode(_ formatted: String) -> Data? {
        let cleaned = formatted.uppercased().filter { $0 != "-" && !$0.isWhitespace }
        guard cleaned.count == 55 else { return nil }
        var buffer = 0
        var bits = 0
        var bytes = [UInt8]()
        bytes.reserveCapacity(34)
        for char in cleaned {
            guard let val = decodeMap[char] else { return nil }
            buffer = (buffer << 5) | Int(val)
            bits += 5
            if bits >= 8 {
                bits -= 8
                bytes.append(UInt8((buffer >> bits) & 0xFF))
            }
        }
        guard bytes.count == 34 else { return nil }
        let secret = Data(bytes.prefix(32))
        let checksum = Data(bytes.suffix(2))
        let expected = Data(SHA256.hash(data: secret).prefix(2))
        guard checksum == expected else { return nil }
        return secret
    }
}

/// Manages per-account 256-bit AES-GCM master keys, recovery key wrapping, and versioned encrypted envelopes.
final class CredentialVault: Sendable {
    static let keychainService = "io.github.pdmiv.Tuba.CloudVault"
    private let keychain: any CloudKeychainStore

    init(keychain: any CloudKeychainStore = SystemCloudKeychainStore()) {
        self.keychain = keychain
    }

    static func keyID(for key: SymmetricKey) -> String {
        let raw = key.withUnsafeBytes { Data($0) }
        return CloudAccountIdentity.sha256Hex(Data("tuba-key-id-v1:".utf8) + raw).prefix(16).description
    }

    private func keychainAccount(for accountHash: String) -> String {
        "mek:\(accountHash)"
    }

    func loadMasterKey(accountHash: String) throws -> SymmetricKey? {
        guard let data = try keychain.read(service: Self.keychainService, account: keychainAccount(for: accountHash)) else {
            return nil
        }
        guard data.count == 32 else { throw CloudError.keychainError }
        return SymmetricKey(data: data)
    }

    func hasMasterKey(accountHash: String) -> Bool {
        (try? loadMasterKey(accountHash: accountHash)) != nil
    }

    func storeMasterKey(_ key: SymmetricKey, accountHash: String) throws {
        let data = key.withUnsafeBytes { Data($0) }
        guard data.count == 32 else { throw CloudError.encryptionFailed }
        try keychain.write(data, service: Self.keychainService, account: keychainAccount(for: accountHash))
    }

    func removeMasterKey(accountHash: String) throws {
        try keychain.delete(service: Self.keychainService, account: keychainAccount(for: accountHash))
    }

    /// Generates a fresh 256-bit master key and a high-entropy recovery key, wrapping the MEK with HKDF-SHA256 + AES-256-GCM.
    func createNewVault(accountHash: String, now: Date = Date()) throws -> (masterKey: SymmetricKey, recoveryKey: String, wrapped: CloudWrappedMasterKey) {
        let masterKey = SymmetricKey(size: .bits256)
        let recoverySecret = try Self.randomBytes(count: 32)
        let recoveryKey = RecoveryKeyFormat.encode(secret: recoverySecret)
        let wrapped = try wrapMasterKey(masterKey, withRecoverySecret: recoverySecret, accountHash: accountHash, now: now)
        try storeMasterKey(masterKey, accountHash: accountHash)
        return (masterKey, recoveryKey, wrapped)
    }

    /// Rotates only the recovery key while keeping the existing master key intact.
    func rotateRecoveryKey(accountHash: String, now: Date = Date()) throws -> (recoveryKey: String, wrapped: CloudWrappedMasterKey) {
        guard let masterKey = try loadMasterKey(accountHash: accountHash) else {
            throw CloudError.vaultLocked
        }
        let recoverySecret = try Self.randomBytes(count: 32)
        let recoveryKey = RecoveryKeyFormat.encode(secret: recoverySecret)
        let wrapped = try wrapMasterKey(masterKey, withRecoverySecret: recoverySecret, accountHash: accountHash, now: now)
        return (recoveryKey, wrapped)
    }

    /// Derives the wrapping key from the recovery secret and decrypts the wrapped master key.
    func unlockVault(
        recoveryKey: String,
        wrapped: CloudWrappedMasterKey,
        accountHash: String,
        persist: Bool = true
    ) throws -> SymmetricKey {
        guard wrapped.version == CloudSchema.envelopeVersion,
              wrapped.algorithm == "AES-256-GCM",
              wrapped.kdf == "HKDF-SHA256",
              wrapped.accountHash == accountHash,
              let salt = Data(base64Encoded: wrapped.salt),
              let nonceBytes = Data(base64Encoded: wrapped.nonce),
              let combined = Data(base64Encoded: wrapped.ciphertext) else {
            throw CloudError.corruptedPayload
        }
        guard let recoverySecret = RecoveryKeyFormat.decode(recoveryKey) else {
            throw CloudError.invalidRecoveryKey
        }
        let wrappingKey = Self.deriveWrappingKey(secret: recoverySecret, salt: salt, accountHash: accountHash)
        let aad = Self.wrapAAD(version: wrapped.version, keyID: wrapped.keyID, accountHash: accountHash)
        do {
            let nonce = try AES.GCM.Nonce(data: nonceBytes)
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: combined.dropLast(16), tag: combined.suffix(16))
            let plaintext = try AES.GCM.open(box, using: wrappingKey, authenticating: aad)
            guard plaintext.count == 32 else { throw CloudError.invalidRecoveryKey }
            let masterKey = SymmetricKey(data: plaintext)
            guard Self.keyID(for: masterKey) == wrapped.keyID else { throw CloudError.vaultMismatch }
            if persist { try storeMasterKey(masterKey, accountHash: accountHash) }
            return masterKey
        } catch let error as CloudError {
            throw error
        } catch {
            throw CloudError.invalidRecoveryKey
        }
    }

    func encrypt<T: Encodable>(
        _ value: T,
        category: CloudFileGroup,
        schemaVersion: Int = CloudSchema.currentVersion,
        accountHash: String,
        masterKey: SymmetricKey,
        now: Date = Date()
    ) throws -> Data {
        let plaintext = try CloudJSON.makeEncoder().encode(value)
        let envelope = try seal(
            plaintext: plaintext,
            category: category,
            schemaVersion: schemaVersion,
            accountHash: accountHash,
            masterKey: masterKey,
            now: now
        )
        return try CloudJSON.makeEncoder().encode(envelope)
    }

    func decrypt<T: Decodable>(
        _ type: T.Type,
        from envelopeData: Data,
        expectedCategory: CloudFileGroup,
        accountHash: String,
        masterKey: SymmetricKey
    ) throws -> (value: T, envelope: CloudEncryptedEnvelope) {
        let envelope: CloudEncryptedEnvelope
        do {
            envelope = try CloudJSON.makeDecoder().decode(CloudEncryptedEnvelope.self, from: envelopeData)
        } catch {
            throw CloudError.corruptedPayload
        }
        let plaintext = try open(
            envelope: envelope,
            expectedCategory: expectedCategory,
            accountHash: accountHash,
            masterKey: masterKey
        )
        do {
            let value = try CloudJSON.makeDecoder().decode(type, from: plaintext)
            return (value, envelope)
        } catch {
            throw CloudError.corruptedPayload
        }
    }

    func seal(
        plaintext: Data,
        category: CloudFileGroup,
        schemaVersion: Int = CloudSchema.currentVersion,
        accountHash: String,
        masterKey: SymmetricKey,
        now: Date = Date()
    ) throws -> CloudEncryptedEnvelope {
        let keyID = Self.keyID(for: masterKey)
        let nonce = AES.GCM.Nonce()
        let aad = CloudEncryptedEnvelope.makeAAD(
            version: CloudSchema.envelopeVersion,
            algorithm: "AES-256-GCM",
            keyID: keyID,
            category: category,
            schemaVersion: schemaVersion,
            accountHash: accountHash
        )
        do {
            let sealed = try AES.GCM.seal(plaintext, using: masterKey, nonce: nonce, authenticating: aad)
            var combined = Data()
            combined.reserveCapacity(sealed.ciphertext.count + sealed.tag.count)
            combined.append(sealed.ciphertext)
            combined.append(sealed.tag)
            return CloudEncryptedEnvelope(
                version: CloudSchema.envelopeVersion,
                algorithm: "AES-256-GCM",
                keyID: keyID,
                category: category,
                schemaVersion: schemaVersion,
                accountHash: accountHash,
                nonce: Data(nonce).base64EncodedString(),
                ciphertext: combined.base64EncodedString(),
                createdAt: now
            )
        } catch {
            throw CloudError.encryptionFailed
        }
    }

    func open(
        envelope: CloudEncryptedEnvelope,
        expectedCategory: CloudFileGroup,
        accountHash: String,
        masterKey: SymmetricKey
    ) throws -> Data {
        guard envelope.version == CloudSchema.envelopeVersion,
              envelope.algorithm == "AES-256-GCM",
              envelope.category == expectedCategory,
              envelope.accountHash == accountHash else {
            throw CloudError.decryptionFailed
        }
        guard envelope.schemaVersion <= CloudSchema.currentVersion else {
            throw CloudError.incompatibleSchema(remoteVersion: envelope.schemaVersion, minSupported: envelope.schemaVersion)
        }
        let localKeyID = Self.keyID(for: masterKey)
        guard envelope.keyID == localKeyID else {
            throw CloudError.vaultMismatch
        }
        guard let nonceBytes = Data(base64Encoded: envelope.nonce),
              let combined = Data(base64Encoded: envelope.ciphertext),
              combined.count >= 16 else {
            throw CloudError.corruptedPayload
        }
        do {
            let nonce = try AES.GCM.Nonce(data: nonceBytes)
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: combined.dropLast(16), tag: combined.suffix(16))
            return try AES.GCM.open(box, using: masterKey, authenticating: envelope.associatedData)
        } catch {
            throw CloudError.decryptionFailed
        }
    }

    private func wrapMasterKey(
        _ masterKey: SymmetricKey,
        withRecoverySecret secret: Data,
        accountHash: String,
        now: Date
    ) throws -> CloudWrappedMasterKey {
        let salt = try Self.randomBytes(count: 32)
        let wrappingKey = Self.deriveWrappingKey(secret: secret, salt: salt, accountHash: accountHash)
        let keyID = Self.keyID(for: masterKey)
        let nonce = AES.GCM.Nonce()
        let aad = Self.wrapAAD(version: CloudSchema.envelopeVersion, keyID: keyID, accountHash: accountHash)
        let plaintext = masterKey.withUnsafeBytes { Data($0) }
        do {
            let sealed = try AES.GCM.seal(plaintext, using: wrappingKey, nonce: nonce, authenticating: aad)
            var combined = Data()
            combined.reserveCapacity(sealed.ciphertext.count + sealed.tag.count)
            combined.append(sealed.ciphertext)
            combined.append(sealed.tag)
            return CloudWrappedMasterKey(
                version: CloudSchema.envelopeVersion,
                algorithm: "AES-256-GCM",
                kdf: "HKDF-SHA256",
                keyID: keyID,
                accountHash: accountHash,
                salt: salt.base64EncodedString(),
                nonce: Data(nonce).base64EncodedString(),
                ciphertext: combined.base64EncodedString(),
                createdAt: now
            )
        } catch {
            throw CloudError.encryptionFailed
        }
    }

    private static func deriveWrappingKey(secret: Data, salt: Data, accountHash: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: secret),
            salt: salt,
            info: Data("tuba-cloud-master-key-wrap-v1:\(accountHash)".utf8),
            outputByteCount: 32
        )
    }

    private static func wrapAAD(version: Int, keyID: String, accountHash: String) -> Data {
        Data("tuba-mek-wrap-v\(version)|\(keyID)|\(accountHash)".utf8)
    }

    private static func randomBytes(count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else {
            throw CloudError.encryptionFailed
        }
        return Data(bytes)
    }
}
