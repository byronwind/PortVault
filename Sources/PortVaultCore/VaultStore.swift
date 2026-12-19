import CommonCrypto
import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// What can go wrong with the vault. Messages are user-facing.
public enum VaultError: Error, Equatable, CustomStringConvertible {
    case notSetup
    case locked
    case wrongPassword
    case tooShortPassword
    case malformed
    case noBiometrics
    case keychain(String)

    public var description: String {
        switch self {
        case .notSetup: return Localized.text("保险库还没有设置")
        case .locked: return Localized.text("保险库已锁定")
        case .wrongPassword: return Localized.text("主密码不对")
        case .tooShortPassword: return Localized.text("主密码至少 8 位")
        case .malformed: return Localized.text("保险库文件无法解密，可能已损坏")
        case .noBiometrics: return Localized.text("这台 Mac 没有可用的 Touch ID")
        case .keychain(let reason): return Localized.text("钥匙串出错：\(reason)")
        }
    }
}

/// The state of the vault file that is readable while it is locked.
public struct VaultHeader: Sendable, Equatable {
    public let version: UInt8
    public let kdfSalt: Data           // 16 bytes
    public let kdfIterations: UInt32
    public let autoLockMinutes: UInt32
}

/// What an unlocked vault hands back: the app's data, the remembered key passphrases, and
/// the private keys kept in the vault (C 方案的 agent 密钥；旧保险库没有这个字段).
public struct VaultPayload: Codable, Sendable, Equatable {
    public var model: Data             // JSON of the app's own store
    public var passphrases: [String: String]
    public var agentKeys: [VaultKeyRecord]?

    public init(model: Data, passphrases: [String: String], agentKeys: [VaultKeyRecord]? = nil) {
        self.model = model
        self.passphrases = passphrases
        self.agentKeys = agentKeys
    }
}

/// Keeps the vault's data-encryption key behind Touch ID / device passcode.
/// Implementations must not write the key anywhere readable without user presence.
public protocol SecureItemStore {
    func save(_ data: Data) throws
    func read(context: LAContext) throws -> Data
    func delete() throws
    var hasItem: Bool { get }
}

/// The login keychain, guarded by Touch ID (or the device passcode as fallback).
public struct KeychainSecureItemStore: SecureItemStore {
    public let service: String
    private let account = "data-key"

    public init(service: String = "com.portvault.app.vault") {
        self.service = service
    }

    private var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    public var hasItem: Bool {
        var query = baseQuery
        query[kSecReturnData as String] = false
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    public func save(_ data: Data) throws {
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, [.biometryCurrentSet, .devicePasscode], nil
        ) else {
            throw VaultError.keychain("access control")
        }
        var query = baseQuery
        query[kSecAttrAccessControl as String] = access
        query[kSecValueData as String] = data
        SecItemDelete(baseQuery as CFDictionary)
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw VaultError.keychain("add (\(status))")
        }
    }

    public func read(context: LAContext) throws -> Data {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecUseAuthenticationContext as String] = context
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            if status == errSecItemNotFound { throw VaultError.keychain("item missing") }
            throw VaultError.keychain("read (\(status))")
        }
        return data
    }

    public func delete() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw VaultError.keychain("delete (\(status))")
        }
    }
}

/// The encrypted replacement for `store.json` once a master password is set.
///
/// File layout (all offsets in bytes):
///     0…8    magic "PVLT0001"         8    version (1)
///     9…25   PBKDF2 salt             25…29  PBKDF2 iterations (UInt32 LE)
///     29…33  auto-lock minutes (UInt32 LE)
///     33…93  data key wrapped with the password-derived key (AES-GCM combined)
///     93…    payload: AES-GCM combined, authenticated against everything before it
///
/// The payload is encrypted with a random data key, so the password can be changed without
/// re-encrypting the data, and Touch ID can unwrap the same key from the keychain.
public final class VaultStore: @unchecked Sendable {
    private static let magic = Data([0x50, 0x56, 0x4C, 0x54, 0x30, 0x30, 0x30, 0x31])  // "PVLT0001"
    private static let keyLength = 32
    public static let defaultIterations: UInt32 = 600_000
    private static let headerLength = 33 + 60  // header + wrapped key
    /// Both boxes authenticate this stable prefix; the auto-lock minutes after it may change
    /// freely, and a password change rewrites only its own box.
    private static let stableAADLength = 29

    public let file: URL
    private let secureItem: SecureItemStore?
    private let stateLock = NSLock()
    private var dataKey: Data?

    public init(file: URL, secureItem: SecureItemStore?) {
        self.file = file
        self.secureItem = secureItem
    }

    public static func exists(at file: URL) -> Bool {
        FileManager.default.fileExists(atPath: file.path)
    }

    /// Whether the keychain holds the data key for Touch ID unlock.
    public var biometricEnabled: Bool {
        secureItem?.hasItem ?? false
    }

    // MARK: Locked state

    public func header() throws -> VaultHeader {
        guard FileManager.default.fileExists(atPath: file.path) else { throw VaultError.notSetup }
        let data = try Data(contentsOf: file)
        return try Self.header(of: data)
    }

    public var isUnlocked: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return dataKey != nil
    }

    public func unlock(password: String) throws {
        let data = try Data(contentsOf: file)
        let header = try Self.header(of: data)
        let key = try Self.deriveKey(password: password, salt: header.kdfSalt, iterations: header.kdfIterations)
        let dek: Data
        do {
            dek = try Self.open(box: data[33..<93], key: key, authenticating: data[0..<Self.stableAADLength])
        } catch {
            throw VaultError.wrongPassword
        }
        // The password wrapped something; make sure the payload still decrypts with it.
        do {
            _ = try Self.open(box: data[93...], key: dek, authenticating: data[0..<Self.stableAADLength])
        } catch {
            throw VaultError.malformed
        }
        stateLock.lock()
        dataKey = dek
        stateLock.unlock()
    }

    /// Touch ID (or the device passcode) unlocks the keychain item that holds the data key.
    public func unlockBiometric(context: LAContext = LAContext()) throws {
        guard let secureItem else { throw VaultError.noBiometrics }
        let dek: Data
        do {
            dek = try secureItem.read(context: context)
        } catch let error as VaultError {
            throw error
        } catch {
            throw VaultError.keychain(String(describing: error))
        }
        let data = try Data(contentsOf: file)
        do {
            _ = try Self.open(box: data[93...], key: dek, authenticating: data[0..<Self.stableAADLength])
        } catch {
            throw VaultError.malformed
        }
        stateLock.lock()
        dataKey = dek
        stateLock.unlock()
    }

    /// Drops the data key from memory. Running tunnels are unaffected; anything not saved
    /// before the lock is gone.
    public func lock() {
        stateLock.lock()
        defer { stateLock.unlock() }
        let count = dataKey?.count ?? 0
        if count > 0 { dataKey?.resetBytes(in: 0..<count) }
        dataKey = nil
    }

    // MARK: Unlocked state

    public func read() throws -> VaultPayload {
        let dek = try currentKey()
        let data = try Data(contentsOf: file)
        let plain: Data
        do {
            plain = try Self.open(box: data[93...], key: dek, authenticating: data[0..<Self.stableAADLength])
        } catch {
            throw VaultError.malformed
        }
        return try JSONDecoder().decode(VaultPayload.self, from: plain)
    }

    public func write(modelJSON: Data, passphrases: [String: String], agentKeys: [VaultKeyRecord]) throws {
        let dek = try currentKey()
        let data = try Data(contentsOf: file)
        let plain = try JSONEncoder().encode(VaultPayload(model: modelJSON, passphrases: passphrases, agentKeys: agentKeys))
        let box = try Self.seal(plain, key: dek, authenticating: data[0..<Self.stableAADLength])
        try Self.write(data[0..<93] + box, to: file, permissions: FileIO.permissions(of: file) ?? 0o600)
    }

    /// Creates the vault, replacing whatever was there. `password` needs at least 8 characters.
    public func setup(password: String, modelJSON: Data, passphrases: [String: String],
                      agentKeys: [VaultKeyRecord] = [],
                      autoLockMinutes: UInt32 = 15, iterations: UInt32 = VaultStore.defaultIterations) throws {
        guard password.count >= 8 else { throw VaultError.tooShortPassword }
        var salt = Data(count: 16)
        _ = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        var dek = Data(count: Self.keyLength)
        _ = dek.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, Self.keyLength, $0.baseAddress!) }

        let key = try Self.deriveKey(password: password, salt: salt, iterations: iterations)
        var file = Data()
        file.append(Self.magic)
        file.append(1)
        file.append(salt)
        file.append(withUnsafeBytes(of: iterations.littleEndian) { Data($0) })
        file.append(withUnsafeBytes(of: autoLockMinutes.littleEndian) { Data($0) })
        file.append(try Self.seal(dek, key: key, authenticating: file.prefix(Self.stableAADLength)))
        file.append(try Self.seal(try JSONEncoder().encode(VaultPayload(model: modelJSON, passphrases: passphrases, agentKeys: agentKeys)),
                                  key: dek, authenticating: file.prefix(Self.stableAADLength)))
        try Self.write(file, to: self.file, permissions: 0o600)
        stateLock.lock()
        dataKey = dek
        stateLock.unlock()
    }

    /// Rewraps the data key under a new password; the payload is untouched.
    public func changeMasterPassword(current: String, new: String) throws {
        guard new.count >= 8 else { throw VaultError.tooShortPassword }
        let dek = try currentKey()
        let data = try Data(contentsOf: file)
        let header = try Self.header(of: data)
        do {
            _ = try Self.open(box: data[33..<93],
                              key: try Self.deriveKey(password: current, salt: header.kdfSalt, iterations: header.kdfIterations),
                              authenticating: data[0..<Self.stableAADLength])
        } catch {
            throw VaultError.wrongPassword
        }
        let newKey = try Self.deriveKey(password: new, salt: header.kdfSalt, iterations: header.kdfIterations)
        let box = try Self.seal(dek, key: newKey, authenticating: data[0..<Self.stableAADLength])
        var updated = data
        updated.replaceSubrange(33..<93, with: box)
        try Self.write(updated, to: file, permissions: FileIO.permissions(of: file) ?? 0o600)
    }

    public func setAutoLock(minutes: UInt32) throws {
        let dek = try currentKey()
        _ = dek  // the payload is not touched; only the header byte changes
        var data = try Data(contentsOf: file)
        withUnsafeBytes(of: minutes.littleEndian) { bytes in
            data.replaceSubrange(29..<33, with: bytes)
        }
        try Self.write(data, to: file, permissions: FileIO.permissions(of: file) ?? 0o600)
    }

    public func enableBiometricUnlock() throws {
        let dek = try currentKey()
        guard let secureItem else { throw VaultError.noBiometrics }
        try secureItem.save(dek)
    }

    public func disableBiometricUnlock() throws {
        guard let secureItem else { return }
        try secureItem.delete()
    }

    /// Destroys the vault file and the keychain item. The caller is responsible for offering
    /// a fresh start; the data is gone.
    public func destroy() throws {
        lock()
        try? FileManager.default.removeItem(at: file)
        try? secureItem?.delete()
    }

    // MARK: Primitives

    private func currentKey() throws -> Data {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let dataKey else { throw VaultError.locked }
        return dataKey
    }

    private static func header(of data: Data) throws -> VaultHeader {
        guard data.count > Self.headerLength, data.prefix(8) == magic, data[8] == 1 else {
            throw VaultError.malformed
        }
        let salt = data.subdata(in: 9..<25)
        let iterations = data.subdata(in: 25..<29).withUnsafeBytes { UInt32(littleEndian: $0.load(as: UInt32.self)) }
        let autoLock = data.subdata(in: 29..<33).withUnsafeBytes { UInt32(littleEndian: $0.load(as: UInt32.self)) }
        return VaultHeader(version: data[8], kdfSalt: salt, kdfIterations: iterations, autoLockMinutes: autoLock)
    }

    /// PBKDF2-HMAC-SHA256 with the stored salt and iteration count; system CommonCrypto only.
    private static func deriveKey(password: String, salt: Data, iterations: UInt32) throws -> Data {
        var key = Data(count: keyLength)
        let passwordBytes = Array(password.utf8)
        let status = key.withUnsafeMutableBytes { keyBytes -> Int32 in
            salt.withUnsafeBytes { saltBytes -> Int32 in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passwordBytes, passwordBytes.count,
                    saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    iterations,
                    keyBytes.bindMemory(to: UInt8.self).baseAddress, keyLength
                )
            }
        }
        guard status == kCCSuccess else { throw VaultError.keychain("kdf (\(status))") }
        return key
    }

    private static func seal(_ plain: Data, key: Data, authenticating aad: Data) throws -> Data {
        try AES.GCM.seal(plain, using: SymmetricKey(data: key), authenticating: aad).combined!
    }

    private static func open(box: Data, key: Data, authenticating aad: Data) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: box), using: SymmetricKey(data: key), authenticating: aad)
    }

    private static func write(_ data: Data, to file: URL, permissions: Int) throws {
        try FileIO.atomicWrite(data, to: file, permissions: permissions)
    }
}
