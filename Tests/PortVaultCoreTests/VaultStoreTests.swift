import Foundation
import LocalAuthentication
import Testing
@testable import PortVaultCore

private final class FakeSecureItemStore: SecureItemStore {
    private let lock = NSLock()
    private var item: Data?

    func save(_ data: Data) throws {
        lock.lock()
        item = data
        lock.unlock()
    }

    func read(context: LAContext) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        guard let item else { throw VaultError.keychain("item missing") }
        return item
    }

    func delete() throws {
        lock.lock()
        item = nil
        lock.unlock()
    }

    var hasItem: Bool {
        lock.lock()
        defer { lock.unlock() }
        return item != nil
    }
}

struct VaultStoreTests {
    private let modelJSON = Data("{\"demo\":true}".utf8)

    private func vault(_ env: TestEnvironment, secure: SecureItemStore? = nil) -> VaultStore {
        VaultStore(file: env.dataDirectory.appendingPathComponent("vault.bin"), secureItem: secure)
    }

    @Test func setupUnlockAndRoundTrip() throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let store = vault(env)
        try store.setup(password: "correct horse", modelJSON: modelJSON, passphrases: ["fp:abc": "pw"])
        #expect(VaultStore.exists(at: store.file))
        #expect(FileIO.permissions(of: store.file) == 0o600)
        #expect(store.isUnlocked, "setup leaves the vault open")
        #expect(try store.read().model == modelJSON)
        #expect(try store.read().passphrases == ["fp:abc": "pw"])

        store.lock()
        #expect(!store.isUnlocked)
        try #expect(throws: VaultError.locked) { try store.read() }

        try store.unlock(password: "correct horse")
        #expect(try store.read().model == modelJSON)

        // A wrong password fails and leaves the vault locked.
        store.lock()
        try #expect(throws: VaultError.wrongPassword) { try store.unlock(password: "wrong horse") }
        #expect(!store.isUnlocked)

        // Changing the password: the old one stops working, the payload stays intact.
        try store.unlock(password: "correct horse")
        try #expect(throws: VaultError.wrongPassword) {
            try store.changeMasterPassword(current: "nope-nope", new: "another pass")
        }
        try store.changeMasterPassword(current: "correct horse", new: "another pass")
        store.lock()
        try #expect(throws: VaultError.wrongPassword) { try store.unlock(password: "correct horse") }
        try store.unlock(password: "another pass")
        #expect(try store.read().passphrases == ["fp:abc": "pw"])

        try store.write(modelJSON: Data("{\"demo\":2}".utf8), passphrases: ["fp:xyz": "next"], agentKeys: [])
        #expect(try store.read().model == Data("{\"demo\":2}".utf8))
        #expect(try store.read().passphrases == ["fp:xyz": "next"])
    }

    @Test func theAutoLockSettingSurvivesALockCycle() throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let store = vault(env)
        try store.setup(password: "correct horse", modelJSON: modelJSON, passphrases: [:])
        #expect(try store.header().autoLockMinutes == 15)
        try store.setAutoLock(minutes: 5)
        store.lock()
        #expect(try store.header().autoLockMinutes == 5, "the header is readable while locked")
        try store.unlock(password: "correct horse")
        #expect(try store.header().autoLockMinutes == 5)
        #expect(try store.read().model == modelJSON, "the payload is untouched")
    }

    @Test func tamperedFilesAreRejected() throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let store = vault(env)
        try store.setup(password: "correct horse", modelJSON: modelJSON, passphrases: [:])
        store.lock()

        var data = try Data(contentsOf: store.file)
        data[data.count - 5] ^= 0xFF  // a flipped payload bit must break authentication
        try Data(data).write(to: store.file)
        try #expect(throws: VaultError.malformed) { try store.unlock(password: "correct horse") }

        data = try Data(contentsOf: store.file)
        data[8] = 9  // unknown version
        try Data(data).write(to: store.file)
        try #expect(throws: VaultError.malformed) { try store.unlock(password: "correct horse") }
    }

    @Test func theTouchIDPathUsesTheSecureItem() throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let fake = FakeSecureItemStore()
        let store = vault(env, secure: fake)
        try store.setup(password: "correct horse", modelJSON: modelJSON, passphrases: [:])
        #expect(!fake.hasItem, "biometric saving is opt-in")

        try store.enableBiometricUnlock()
        #expect(fake.hasItem)
        store.lock()
        try store.unlockBiometric(context: LAContext())
        #expect(store.isUnlocked)
        #expect(try store.read().model == modelJSON)

        // An item that does not match the vault (keychain reset, new vault) is caught, not trusted.
        try fake.save(Data(repeating: 7, count: 32))
        store.lock()
        try #expect(throws: VaultError.malformed) { try store.unlockBiometric(context: LAContext()) }
        #expect(!store.isUnlocked)

        try store.disableBiometricUnlock()
        #expect(!fake.hasItem)
        try store.unlock(password: "correct horse")
        #expect(store.isUnlocked)

        try store.destroy()
        #expect(!VaultStore.exists(at: store.file))
        #expect(!fake.hasItem)
    }

    @Test func shortPasswordsAreRejected() throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let store = vault(env)
        try #expect(throws: VaultError.tooShortPassword) {
            try store.setup(password: "short", modelJSON: modelJSON, passphrases: [:])
        }
        try #expect(throws: VaultError.tooShortPassword) {
            try store.setup(password: "correct horse", modelJSON: modelJSON, passphrases: [:])
            try store.changeMasterPassword(current: "correct horse", new: "short")
        }
    }
}
