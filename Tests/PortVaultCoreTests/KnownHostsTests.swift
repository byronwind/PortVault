import Foundation
import Testing
@testable import PortVaultCore

private let ed25519Blob = "AAAAC3NzaC1lZDI1NTE5AAAAIKIeEmSQl/68czWgrd8vHT1xBmoXHJfJpWNMVB0C8MgW"

struct KnownHostsTests {
    @Test func parsesPlainHashedAndMarkedLines() throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        guard case .hashed(let salt, let hash) = KnownHostsEntry.hash(host: "secret.example.com") else {
            Issue.record("hashing failed")
            return
        }
        let text = """
        # comment line

        github.com ssh-ed25519 \(ed25519Blob)
        |1|\(salt)|\(hash) ssh-ed25519 \(ed25519Blob)
        @cert-authority *.corp.example.com ssh-rsa \(ed25519Blob)
        @revoked bad.example.com ssh-ed25519 \(ed25519Blob)
        [host.with.port]:2222 ssh-ed25519 \(ed25519Blob)
        10.0.0.*,10.0.1.5 ssh-ed25519 \(ed25519Blob) trailing comment
        this is broken
        """
        let file = try env.write(text, named: "known_hosts")
        let entries = KnownHostsParser.parse(text: text, file: file)

        #expect(entries.count == 7)
        #expect(entries[0].hosts == [.plain("github.com")])
        #expect(entries[0].isValid)
        #expect(entries[0].bits == 256)
        #expect(entries[0].fingerprint?.hasPrefix("SHA256:") == true)
        #expect(entries[0].lineNumber == 3)
        #expect(entries[0].id == "\(file.path)#3")

        #expect(entries[1].isHashed)
        #expect(!entries[1].hostDisplay.contains("secret"))
        #expect(entries[1].matches(host: "Secret.Example.com", port: 22))
        #expect(entries[1].matches(host: "secret.example.com", port: 0))
        #expect(!entries[1].matches(host: "secret.example.com", port: 2222))
        #expect(!entries[1].matches(host: "other.example.com", port: 22))

        #expect(entries[2].isCertAuthority)
        #expect(!entries[2].isRevoked)
        #expect(entries[2].matches(host: "db.corp.example.com", port: 22))
        #expect(entries[3].isRevoked)

        #expect(entries[4].matches(host: "host.with.port", port: 2222))
        #expect(!entries[4].matches(host: "host.with.port", port: 22))
        #expect(entries[4].hostDisplay == "[host.with.port]:2222")

        #expect(entries[5].matches(host: "10.0.0.7", port: 22))
        #expect(entries[5].matches(host: "10.0.1.5", port: 22))
        #expect(!entries[5].matches(host: "10.0.2.5", port: 22))
        #expect(entries[5].comment == "trailing comment")
        #expect(entries[5].hosts.count == 2)

        #expect(!entries[6].isValid)
        #expect(entries[6].parseError != nil)
    }

    @Test func hashedLookupAgreesWithSshKeygen() async throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let file = try env.write("""
        github.com ssh-ed25519 \(ed25519Blob)
        [gitlab.com]:2222 ssh-ed25519 \(ed25519Blob)
        """, named: "known_hosts")
        // ssh-keygen -H rewrites the file in place with salted hashes.
        let hashed = try await TestSupport.sshKeygen(["-H", "-f", file.path])
        #expect(hashed.isSuccess, Comment(rawValue: hashed.stderr))
        let entries = KnownHostsEditor.load(files: [file])
        #expect(entries.count == 2)
        #expect(entries.allSatisfy { $0.isHashed })

        let found = try await TestSupport.sshKeygen(["-F", "github.com", "-f", file.path])
        #expect(found.isSuccess)
        #expect(found.stdout.contains(ed25519Blob))
        #expect(entries.contains { $0.matches(host: "github.com", port: 22) })

        let notFound = try await TestSupport.sshKeygen(["-F", "example.net", "-f", file.path])
        #expect(!notFound.isSuccess)
        #expect(!entries.contains { $0.matches(host: "example.net", port: 22) })

        let withPort = try await TestSupport.sshKeygen(["-F", "[gitlab.com]:2222", "-f", file.path])
        #expect(withPort.isSuccess)
        #expect(entries.contains { $0.matches(host: "gitlab.com", port: 2222) })
        #expect(!entries.contains { $0.matches(host: "gitlab.com", port: 22) })
    }

    @Test func removeRewritesAtomicallyAndCanBeUndone() throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let text = "a.example.com ssh-ed25519 \(ed25519Blob)\nb.example.com ssh-ed25519 \(ed25519Blob)\nc.example.com ssh-ed25519 \(ed25519Blob)\n"
        let file = try env.write(text, named: "known_hosts", permissions: 0o644)
        let originalMode = FileIO.permissions(of: file)
        let entries = KnownHostsEditor.load(files: [file])
        #expect(entries.count == 3)

        let rewrites = try KnownHostsEditor.remove([entries[0], entries[2]], backupDirectory: env.dataDirectory)
        #expect(rewrites.count == 1)
        #expect(rewrites[0].removedCount == 2)
        let after = try String(contentsOf: file, encoding: .utf8)
        #expect(after == "b.example.com ssh-ed25519 \(ed25519Blob)\n")
        #expect(FileIO.permissions(of: file) == originalMode, "permissions are preserved")
        #expect(rewrites[0].backupURL.map { FileManager.default.fileExists(atPath: $0.path) } == true)

        try KnownHostsEditor.restore(rewrites[0])
        let checked1 = try String(contentsOf: file, encoding: .utf8)
        #expect(checked1 == text)
        #expect(KnownHostsEditor.load(files: [file]).count == 3)
    }

    @Test func removalRefusesWhenTheFileChangedUnderneath() throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let file = try env.write("a.example.com ssh-ed25519 \(ed25519Blob)\n", named: "known_hosts")
        let entries = KnownHostsEditor.load(files: [file])
        _ = try env.write("different.example.com ssh-ed25519 \(ed25519Blob)\n", named: "known_hosts")
        #expect(throws: UserFacingError.self) {
            try KnownHostsEditor.remove(entries, backupDirectory: env.dataDirectory)
        }
    }

    @Test func systemWideFilesAreNeverRewritten() throws {
        let entry = KnownHostsParser.parse(text: "h ssh-ed25519 \(ed25519Blob)", file: URL(fileURLWithPath: "/etc/ssh/ssh_known_hosts"))[0]
        #expect(entry.isReadOnlyFile)
        #expect(throws: UserFacingError.self) {
            try KnownHostsEditor.remove([entry], backupDirectory: nil)
        }
    }
}
