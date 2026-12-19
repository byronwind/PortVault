import Foundation
import Testing
@testable import PortVaultCore

private let healthKeyBlob = "AAAAC3NzaC1lZDI1NTE5AAAAIKIeEmSQl/68czWgrd8vHT1xBmoXHJfJpWNMVB0C8MgW"

struct HealthCheckTests {
    private func keygen(_ env: TestEnvironment, _ name: String, _ arguments: [String]) async throws {
        let output = try await TestSupport.sshKeygen(["-q"] + arguments + ["-f", env.sshDirectory.appendingPathComponent(name).path])
        #expect(output.isSuccess, Comment(rawValue: output.stderr))
    }

    @Test func rulesFireOnRealisticProblems() async throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        try await keygen(env, "naked_key", ["-t", "ed25519", "-N", ""])
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: env.sshDirectory.appendingPathComponent("naked_key").path)
        try await keygen(env, "old_rsa", ["-t", "rsa", "-b", "2048", "-N", "pw"])
        try await keygen(env, "orphan_key", ["-t", "ed25519", "-N", "pw"])
        try await keygen(env, "id_ed25519", ["-t", "ed25519", "-N", "pw"])
        try FileManager.default.removeItem(at: env.sshDirectory.appendingPathComponent("old_rsa.pub"))
        try env.write("Host x\n", named: "config.bak")
        try env.write("known host\n", named: "known_hosts")
        let config = try env.write("""
        Host web
            HostName web.example.com
            IdentityFile ~/.ssh/naked_key
            IdentityFile ~/.ssh/ghost_key

        Host plain
            HostName plain.example.com
        """, named: "config", permissions: 0o644)
        try FileManager.default.setAttributes([.posixPermissions: 0o775], ofItemAtPath: env.sshDirectory.path)

        let environment = env.environment()
        let document = SSHConfigParser().parse(primaryFile: config, sshDirectory: env.sshDirectory, home: env.home)
        let entries = document.hostEntries(localUser: "me", defaultIdentityFiles: ["~/.ssh/id_ed25519"])
        let scan = await KeyScanner(environment: environment).scan()
        let inventory = KeyInventory(scan: scan, defaultIdentityFiles: ["~/.ssh/id_ed25519"], hostEntries: entries, environment: environment)
        let knownHosts = [KnownHostsParser.parse(text: "web.example.com ssh-ed25519 \(healthKeyBlob)", file: config)[0]]
        let findings = HealthChecker.run(environment: environment, config: document, hostEntries: entries,
                                         inventory: inventory, knownHosts: knownHosts)
        func finding(_ id: String) -> HealthFinding? { findings.first { $0.id == id } }

        #expect(finding("key-no-passphrase")?.level == .high)
        #expect(finding("key-no-passphrase")?.evidence.first?.hasPrefix("naked_key") == true)
        #expect(finding("key-perm-readable")?.evidence.first?.contains("644") == true)
        #expect(finding("key-missing-pub")?.evidence == ["old_rsa"])
        #expect(finding("key-rsa-2048")?.evidence.first?.contains("RSA 2048") == true)
        #expect(finding("key-unused")?.evidence == ["old_rsa", "orphan_key"])
        #expect(finding("identityfile-missing")?.level == .high)
        #expect(finding("identityfile-missing")?.evidence.first?.contains("ghost_key") == true)
        #expect(finding("host-default-identities")?.evidence == ["plain"])
        #expect(finding("ssh-dir-perm")?.evidence.first?.contains("775") == true)
        #expect(finding("config-perm-readable") != nil)
        #expect(finding("residue-files")?.evidence == ["config.bak"])
        #expect(finding("host-key-unknown")?.evidence == ["plain"], "web has a known_hosts record, plain does not")
        #expect(finding("key-perm-writable") == nil)
        #expect(finding("config-parse-error") == nil)
        #expect(findings.map(\.level) == findings.map(\.level).sorted(), "sorted by severity")

        let summary = HealthSummary(findings: findings)
        #expect(summary.total == findings.count)
        #expect(summary.count(.high) >= 2)
    }

    @Test func cleanSetupProducesNoWarnings() async throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        try await keygen(env, "id_ed25519", ["-t", "ed25519", "-N", "pw"])
        let config = try env.write("Host web\n    HostName web.example.com\n    IdentityFile ~/.ssh/id_ed25519\n", named: "config")
        try env.write("web.example.com ssh-ed25519 \(healthKeyBlob)\n", named: "known_hosts")
        let environment = env.environment()
        let document = SSHConfigParser().parse(primaryFile: config, sshDirectory: env.sshDirectory, home: env.home)
        let entries = document.hostEntries(localUser: "me", defaultIdentityFiles: ["~/.ssh/id_rsa"])
        let scan = await KeyScanner(environment: environment).scan()
        let inventory = KeyInventory(scan: scan, defaultIdentityFiles: ["~/.ssh/id_rsa"], hostEntries: entries, environment: environment)
        let knownHosts = KnownHostsEditor.load(files: [env.sshDirectory.appendingPathComponent("known_hosts")])
        let findings = HealthChecker.run(environment: environment, config: document, hostEntries: entries,
                                         inventory: inventory, knownHosts: knownHosts)
        let ids = Set(findings.map(\.id))
        #expect(!ids.contains("key-no-passphrase"))
        #expect(!ids.contains("identityfile-missing"))
        #expect(!ids.contains("host-default-identities"))
        #expect(!ids.contains("ssh-dir-perm"))
        #expect(!ids.contains("host-key-unknown"))
        #expect(!ids.contains("key-unused"))
    }
}
