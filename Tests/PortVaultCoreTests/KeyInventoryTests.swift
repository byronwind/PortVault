import Foundation
import Testing
@testable import PortVaultCore

struct KeyInventoryTests {
    private func keygen(_ env: TestEnvironment, _ name: String, _ arguments: [String]) async throws {
        let output = try await TestSupport.sshKeygen(["-q"] + arguments + ["-f", env.sshDirectory.appendingPathComponent(name).path])
        #expect(output.isSuccess, Comment(rawValue: output.stderr))
    }

    @Test func scanClassifiesEveryFileInTheSshDirectory() async throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        try await keygen(env, "id_ed25519", ["-t", "ed25519", "-N", "", "-C", "me@mac"])
        try await keygen(env, "work_rsa", ["-t", "rsa", "-b", "3072", "-N", ""])
        try FileManager.default.removeItem(at: env.sshDirectory.appendingPathComponent("work_rsa.pub"))
        try await keygen(env, "locked_ec", ["-t", "ecdsa", "-b", "256", "-N", "secret", "-C", "locked"])
        try await keygen(env, "legacy_pem", ["-m", "PEM", "-t", "rsa", "-b", "2048", "-N", ""])
        try FileManager.default.removeItem(at: env.sshDirectory.appendingPathComponent("legacy_pem.pub"))
        try await keygen(env, "old_locked", ["-m", "PEM", "-t", "rsa", "-b", "2048", "-N", "pw-long-enough"])
        try FileManager.default.removeItem(at: env.sshDirectory.appendingPathComponent("old_locked.pub"))
        try env.write("Host x\n", named: "config")
        try env.write("old config\n", named: "config.bak")
        try env.write("h ssh-ed25519 \(ed25519BlobForKeys)\n", named: "known_hosts")
        try env.write("just text\n", named: "notes.txt")
        try env.write("ssh-ed25519 \(ed25519BlobForKeys) someone\n", named: "friend.pub", permissions: 0o644)
        try env.write("ssh-ed25519 \(ed25519BlobForKeys) friend\n", named: "authorized_keys")

        let scan = await KeyScanner(environment: env.environment()).scan()
        let names = scan.records.map(\.name)
        #expect(names == ["friend", "id_ed25519", "legacy_pem", "locked_ec", "old_locked", "work_rsa"])
        #expect(scan.residueFiles == ["config.bak"])
        #expect(scan.unreadable.isEmpty)

        func record(_ name: String) -> SSHKeyRecord {
            guard let record = scan.records.first(where: { $0.name == name }) else {
                Issue.record("missing record \(name)")
                return scan.records[0]
            }
            return record
        }

        let identity = record("id_ed25519")
        #expect(identity.isEncrypted == false)
        #expect(identity.hasPublicKeyFile)
        #expect(identity.familyName == "ED25519")
        #expect(identity.bits == 256)
        #expect(identity.comment == "me@mac")
        #expect(identity.permissions == 0o600)
        #expect(identity.hasSafePermissions)
        let reference = try await TestSupport.sshKeygen(["-l", "-f", identity.publicKeyURL!.path])
        #expect(reference.stdout.contains(identity.fingerprint ?? "no-fingerprint"))

        let rsa = record("work_rsa")
        #expect(rsa.familyName == "RSA")
        #expect(rsa.bits == 3072)
        #expect(!rsa.hasPublicKeyFile, "public half is read from the private file when .pub is missing")
        #expect(rsa.fingerprint != nil)
        #expect(rsa.displayName == "RSA 3072")

        let locked = record("locked_ec")
        #expect(locked.isEncrypted == true)
        #expect(locked.familyName == "ECDSA")
        #expect(locked.comment == "locked")

        let pem = record("legacy_pem")
        #expect(pem.format == .pemRSA)
        #expect(pem.isEncrypted == false)
        #expect(pem.familyName == "RSA", "ssh-keygen identifies formats the app does not parse itself")
        #expect(pem.bits == 2048)
        #expect(pem.fingerprint != nil)

        let oldLocked = record("old_locked")
        #expect(oldLocked.isEncrypted == true, "Proc-Type: ENCRYPTED header is detected")
        #expect(oldLocked.permissions == 0o600)

        let friend = record("friend")
        #expect(friend.isPublicOnly)
        #expect(friend.format == .publicOnly)
        #expect(friend.comment == "someone")
    }

    @Test func unsafePermissionsAndUnreadableFilesAreReported() async throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        try await keygen(env, "loose", ["-t", "ed25519", "-N", ""])
        try FileManager.default.setAttributes([.posixPermissions: 0o664], ofItemAtPath: env.sshDirectory.appendingPathComponent("loose").path)
        try env.write("ssh-ed25519 \(ed25519BlobForKeys) x\n", named: "hidden.pub")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: env.sshDirectory.appendingPathComponent("hidden.pub").path)

        let scan = await KeyScanner(environment: env.environment()).scan()
        let loose = scan.records.first { $0.name == "loose" }
        #expect(loose?.permissions == 0o664)
        #expect(loose?.hasSafePermissions == false)
        #expect(loose?.octalPermissions == "664")
        #expect(scan.unreadable == ["hidden.pub"])
    }

    @Test func usageMapsExplicitAndDefaultIdentityFiles() async throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        try await keygen(env, "prod_key", ["-t", "ed25519", "-N", ""])
        try await keygen(env, "id_ed25519", ["-t", "ed25519", "-N", ""])
        try await keygen(env, "orphan_key", ["-t", "ed25519", "-N", ""])
        let configFile = try env.write("""
        Host explicit
            HostName e.example.com
            IdentityFile ~/.ssh/prod_key

        Host defaultonly
            HostName d.example.com
        """, named: "config")
        let environment = env.environment()
        let document = SSHConfigParser().parse(primaryFile: configFile, sshDirectory: env.sshDirectory, home: env.home)
        let scan = await KeyScanner(environment: environment).scan()
        let inventory = KeyInventory(scan: scan, defaultIdentityFiles: ["~/.ssh/id_ed25519"],
                                     hostEntries: document.hostEntries(localUser: "me", defaultIdentityFiles: ["~/.ssh/id_ed25519"]), environment: environment)

        func record(_ name: String) -> SSHKeyRecord { inventory.records.first { $0.name == name }! }
        #expect(inventory.explicitHosts(for: record("prod_key")) == ["explicit"])
        #expect(inventory.defaultHosts(for: record("id_ed25519")) == ["defaultonly"])
        #expect(inventory.defaultHosts(for: record("id_ed25519")).isEmpty == false)
        #expect(inventory.isUnused(record("orphan_key")))
        #expect(!inventory.isUnused(record("prod_key")))
        #expect(!inventory.isUnused(record("id_ed25519")))
    }

    @Test func agentListParsing() {
        let identities = KeyScanner.parseAgentList("256 SHA256:abc def ghi (ED25519)\n3072 SHA256:xyz no comment (RSA)\n")
        #expect(identities.count == 2)
        #expect(identities[0].familyName == "ED25519")
        #expect(identities[0].comment == "def ghi")
        #expect(identities[1].bits == 3072)
        #expect(identities[1].comment == "")
    }
}

private let ed25519BlobForKeys = "AAAAC3NzaC1lZDI1NTE5AAAAIKIeEmSQl/68czWgrd8vHT1xBmoXHJfJpWNMVB0C8MgW"
