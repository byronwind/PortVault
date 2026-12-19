import Foundation
import Testing
@testable import PortVaultCore

struct KeyOperationsTests {
    private func keygen(_ env: TestEnvironment, _ name: String, _ arguments: [String]) async throws {
        let output = try await TestSupport.sshKeygen(["-q"] + arguments + ["-f", env.sshDirectory.appendingPathComponent(name).path])
        #expect(output.isSuccess, Comment(rawValue: output.stderr))
    }

    /// Proves the key can be unlocked with `passphrase` ("" = no passphrase expected to be needed).
    private func unlock(_ env: TestEnvironment, _ name: String, passphrase: String) async -> Bool {
        let output = try? await TestSupport.sshKeygen(["-y", "-P", passphrase, "-f", env.sshDirectory.appendingPathComponent(name).path])
        return output?.isSuccess == true
    }

    @Test func generationWritesAProtectedPair() async throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let toolbox = KeyToolbox(environment: env.environment(), askPass: nil)
        var request = KeyGenerationRequest()
        request.algorithm = .rsa
        request.bits = 4096
        request.fileName = "deploy_rsa"
        request.comment = "deploy bot"
        let created = try await toolbox.generate(request)
        #expect(created.lastPathComponent == "deploy_rsa")
        #expect(FileIO.permissions(of: created) == 0o600)
        #expect(FileIO.permissions(of: created.appendingPathExtension("pub")) == 0o644)
        let info = try PublicKeyParser.parse(line: String(contentsOf: created.appendingPathExtension("pub"), encoding: .utf8))
        #expect(info.familyName == "RSA")
        #expect(info.bits == 4096)
        #expect(info.comment == "deploy bot")
        #expect(await unlock(env, "deploy_rsa", passphrase: ""))

        // Second call with the same name must refuse rather than prompt to overwrite.
        await #expect(throws: UserFacingError.self) { try await toolbox.generate(request) }
        let checked1 = try PublicKeyParser.parse(line: String(contentsOf: created.appendingPathExtension("pub"), encoding: .utf8))
        #expect(checked1 == info)
    }

    @Test func invalidRequestsAreRejectedBeforeAnythingRuns() {
        var request = KeyGenerationRequest()
        request.fileName = "../escape"
        #expect(request.validationError != nil)
        request.fileName = "-leading"
        #expect(request.validationError != nil)
        request.fileName = "ok_name"
        request.passphrase = "a"
        request.confirmation = "b"
        #expect(request.validationError?.containsLocalized("不一致") == true)
        request.confirmation = "a"
        request.algorithm = .rsa
        request.bits = 1024
        #expect(request.validationError?.contains("1024") == true)
        request.bits = 4096
        #expect(request.validationError == nil)
        #expect(KeyNaming.validate("id_ed25519@2026") == nil)
        #expect(KeyNaming.validate("") != nil)
        #expect(KeyNaming.validate(".hidden") != nil)
    }

    @Test(.enabled(if: TestSupport.askPassHelper != nil)) func passphraseTravelsThroughAskPassNotArgv() async throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let server = try AskPassServer(helperURL: #require(TestSupport.askPassHelper))
        let environment = env.environment()
        let toolbox = KeyToolbox(environment: environment, askPass: server)

        var request = KeyGenerationRequest(algorithm: .ed25519, bits: 0, fileName: "locked", comment: "", passphrase: "correct horse", confirmation: "correct horse")
        _ = try await toolbox.generate(request)
        #expect(!(await unlock(env, "locked", passphrase: "")), "key is protected")
        #expect(await unlock(env, "locked", passphrase: "correct horse"))

        let scan = await KeyScanner(environment: environment).scan()
        #expect(scan.records.first?.isEncrypted == true)

        // Rotate the passphrase: both old and new values go through the socket as well.
        let record = try #require(scan.records.first)
        try await toolbox.changePassphrase(for: record, old: "correct horse", new: "battery staple")
        #expect(!(await unlock(env, "locked", passphrase: "correct horse")))
        #expect(await unlock(env, "locked", passphrase: "battery staple"))

        // A wrong current passphrase is reported as such.
        await #expect(throws: UserFacingError.self) {
            try await toolbox.changePassphrase(for: record, old: "nope", new: "something-else")
        }

        // Removing the passphrase again.
        try await toolbox.changePassphrase(for: record, old: "battery staple", new: "")
        #expect(await unlock(env, "locked", passphrase: ""))
    }

    @Test(.enabled(if: TestSupport.askPassHelper != nil)) func helperRoutesInteractivePromptsToTheApp() async throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let server = try AskPassServer(helperURL: #require(TestSupport.askPassHelper))
        try await keygen(env, "interactive", ["-t", "ed25519", "-N", "topsecret"])
        try FileManager.default.removeItem(at: env.sshDirectory.appendingPathComponent("interactive.pub"))

        let asked = PromptRecorder()
        let toolbox = KeyToolbox(environment: env.environment(), askPass: server, interactiveHandler: { request in
            await asked.record(request.prompt)
            return .text("topsecret")
        })
        let record = SSHKeyRecord(id: "x", name: "interactive", privateKeyURL: env.sshDirectory.appendingPathComponent("interactive"),
                                  publicKeyURL: nil, certificateURL: nil, format: .openSSH, isEncrypted: true, permissions: 0o600,
                                  publicKey: nil, familyName: "ED25519", bits: 256, fingerprint: nil, comment: "keep me",
                                  createdAt: nil, modifiedAt: nil, fileSize: nil)
        let publicURL = try await toolbox.regeneratePublicKey(for: record, comment: "keep me")
        let info = try PublicKeyParser.parse(line: String(contentsOf: publicURL, encoding: .utf8))
        #expect(info.familyName == "ED25519")
        #expect(info.comment == "keep me", "the original comment is restored")
        #expect(FileIO.permissions(of: publicURL) == 0o644)
        let prompts = await asked.prompts
        #expect(prompts.count == 1)
        #expect(AskPassRequest(prompt: prompts[0], session: nil, callerPID: 1).kind == .passphrase)
    }

    @Test(.enabled(if: TestSupport.askPassHelper != nil)) func cancelledPromptFailsCleanly() async throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let server = try AskPassServer(helperURL: #require(TestSupport.askPassHelper))
        try await keygen(env, "cancelled", ["-t", "ed25519", "-N", "topsecret"])
        try FileManager.default.removeItem(at: env.sshDirectory.appendingPathComponent("cancelled.pub"))
        let toolbox = KeyToolbox(environment: env.environment(), askPass: server, interactiveHandler: { _ in .cancel })
        let record = SSHKeyRecord(id: "x", name: "cancelled", privateKeyURL: env.sshDirectory.appendingPathComponent("cancelled"),
                                  publicKeyURL: nil, certificateURL: nil, format: .openSSH, isEncrypted: true, permissions: 0o600,
                                  publicKey: nil, familyName: "ED25519", bits: 256, fingerprint: nil, comment: "",
                                  createdAt: nil, modifiedAt: nil, fileSize: nil)
        await #expect(throws: (any Error).self) { try await toolbox.regeneratePublicKey(for: record) }
        #expect(!FileManager.default.fileExists(atPath: env.sshDirectory.appendingPathComponent("cancelled.pub").path))
    }

    @Test func renameMovesTheWholeFamilyAndRefusesToOverwrite() async throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        try await keygen(env, "old_name", ["-t", "ed25519", "-N", ""])
        try env.write("cert", named: "old_name-cert.pub")
        try await keygen(env, "taken", ["-t", "ed25519", "-N", ""])
        let scan = await KeyScanner(environment: env.environment()).scan()
        let toolbox = KeyToolbox(environment: env.environment(), askPass: nil)
        let old = try #require(scan.records.first { $0.name == "old_name" })
        #expect(old.hasCertificate)

        await #expect(throws: (any Error).self) { try await toolbox.rename(old, to: "taken") }
        #expect(FileManager.default.fileExists(atPath: env.sshDirectory.appendingPathComponent("old_name").path))

        try toolbox.rename(old, to: "new_name")
        for name in ["new_name", "new_name.pub", "new_name-cert.pub"] {
            #expect(FileManager.default.fileExists(atPath: env.sshDirectory.appendingPathComponent(name).path), Comment(rawValue: name))
        }
        for name in ["old_name", "old_name.pub", "old_name-cert.pub"] {
            #expect(!FileManager.default.fileExists(atPath: env.sshDirectory.appendingPathComponent(name).path), Comment(rawValue: name))
        }
    }

    @Test func permissionsAndImport() async throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        try await keygen(env, "loose", ["-t", "ed25519", "-N", ""])
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: env.sshDirectory.appendingPathComponent("loose").path)
        let toolbox = KeyToolbox(environment: env.environment(), askPass: nil)
        let loose = try #require(await KeyScanner(environment: env.environment()).scan().records.first { $0.name == "loose" })
        try toolbox.fixPermissions(loose)
        #expect(FileIO.permissions(of: env.sshDirectory.appendingPathComponent("loose")) == 0o600)

        // Import from somewhere else on disk: private + public land in ~/.ssh with safe modes.
        let elsewhere = env.root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let output = try await TestSupport.sshKeygen(["-q", "-t", "ed25519", "-N", "", "-f", elsewhere.appendingPathComponent("brought").path])
        #expect(output.isSuccess, Comment(rawValue: output.stderr))
        let imported = try await toolbox.importFiles([elsewhere.appendingPathComponent("brought"), elsewhere.appendingPathComponent("brought.pub")])
        #expect(imported.map(\.lastPathComponent) == ["brought"])
        #expect(FileIO.permissions(of: env.sshDirectory.appendingPathComponent("brought")) == 0o600)
        #expect(FileIO.permissions(of: env.sshDirectory.appendingPathComponent("brought.pub")) == 0o644)

        // Importing again is refused, never overwritten.
        await #expect(throws: (any Error).self) {
            _ = try await toolbox.importFiles([elsewhere.appendingPathComponent("brought")])
        }

        // A private key without a .pub gets one on import.
        let bare = elsewhere.appendingPathComponent("bare")
        let bareOutput = try await TestSupport.sshKeygen(["-q", "-t", "ed25519", "-N", "", "-C", "bare comment", "-f", bare.path])
        #expect(bareOutput.isSuccess, Comment(rawValue: bareOutput.stderr))
        _ = try await toolbox.importFiles([bare])
        let barePublic = try String(contentsOf: env.sshDirectory.appendingPathComponent("bare.pub"), encoding: .utf8)
        let checked2 = try PublicKeyParser.parse(line: barePublic).comment
        #expect(checked2 == "bare comment")
    }

    @Test func exportedPublicKeyIsValid() async throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        try await keygen(env, "export_me", ["-t", "ed25519", "-N", "", "-C", "who"])
        let scan = await KeyScanner(environment: env.environment()).scan()
        let toolbox = KeyToolbox(environment: env.environment(), askPass: nil)
        let destination = env.root.appendingPathComponent("exported.pub")
        try toolbox.exportPublicKey(try #require(scan.records.first), to: destination)
        let exported = try PublicKeyParser.parse(line: String(contentsOf: destination, encoding: .utf8))
        #expect(exported.comment == "who")
    }
}

private actor PromptRecorder {
    private(set) var prompts: [String] = []
    func record(_ prompt: String) { prompts.append(prompt) }
}
