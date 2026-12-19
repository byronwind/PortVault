import CryptoKit
import Foundation
import Testing
@testable import PortVaultCore

struct AgentProtocolTests {
    /// Builds an unencrypted openssh-key-v1 container around an Ed25519 key, like ssh-keygen
    /// writes for `-N ""`, and returns it with the public key for verification.
    private func ed25519Container(comment: String = "probe") throws -> (Data, Curve25519.Signing.PublicKey) {
        let key = Curve25519.Signing.PrivateKey()
        let blob = AgentProtocol.lengthPrefixed(Data("ssh-ed25519".utf8))
            + AgentProtocol.lengthPrefixed(key.publicKey.rawRepresentation)

        var container = Data("openssh-key-v1\u{0}".utf8)
        container += AgentProtocol.lengthPrefixed(Data("none".utf8))
        container += AgentProtocol.lengthPrefixed(Data("none".utf8))
        container += AgentProtocol.lengthPrefixed(Data())
        container += Data(AgentProtocol.uint32Bytes(1))
        container += AgentProtocol.lengthPrefixed(blob)

        var privateSection = Data([0x11, 0x22, 0x33, 0x44, 0x11, 0x22, 0x33, 0x44])
        privateSection += AgentProtocol.lengthPrefixed(Data("ssh-ed25519".utf8))
        privateSection += AgentProtocol.lengthPrefixed(key.publicKey.rawRepresentation)
        privateSection += AgentProtocol.lengthPrefixed(key.rawRepresentation + key.publicKey.rawRepresentation)
        privateSection += AgentProtocol.lengthPrefixed(Data(comment.utf8))
        privateSection += Data([1, 2, 3, 4])
        container += AgentProtocol.lengthPrefixed(privateSection)
        container += AgentProtocol.lengthPrefixed(Data())
        return (container, key.publicKey)
    }

    @Test func parsesAnUnencryptedEd25519ContainerAndSigns() throws {
        let (container, publicKey) = try ed25519Container(comment: "probe key")
        let parsed = try SSHPrivateKeyParser.parse(container)
        #expect(parsed.keyType == "ssh-ed25519")
        #expect(parsed.comment == "probe key")
        #expect(parsed.publicKeyBlob == AgentProtocol.lengthPrefixed(Data("ssh-ed25519".utf8))
            + AgentProtocol.lengthPrefixed(publicKey.rawRepresentation))
        #expect(parsed.fingerprintID.hasPrefix("fp:"))

        let data = Data("sign me".utf8)
        let signed = try #require(try parsed.sign(data: data, flags: 0))
        #expect(signed.algorithm == "ssh-ed25519")
        #expect(publicKey.isValidSignature(signed.signature, for: data))
    }

    @Test func rejectsGarbageAndEncryptedContainers() throws {
        #expect((try? SSHPrivateKeyParser.parse(Data("not a key".utf8))) == nil)
        var encrypted = Data("openssh-key-v1\u{0}".utf8)
        encrypted += AgentProtocol.lengthPrefixed(Data("aes256-ctr".utf8))
        encrypted += AgentProtocol.lengthPrefixed(Data("bcrypt".utf8))
        encrypted += AgentProtocol.lengthPrefixed(Data())
        encrypted += Data(AgentProtocol.uint32Bytes(1))
        encrypted += AgentProtocol.lengthPrefixed(Data())
        encrypted += AgentProtocol.lengthPrefixed(Data())
        encrypted += AgentProtocol.lengthPrefixed(Data())
        do {
            _ = try SSHPrivateKeyParser.parse(encrypted)
            Issue.record("an encrypted container should be refused")
        } catch {
            #expect(error is AgentKeyError)
        }
    }

    @Test func theAgentAnswersIdentitiesAndSignsAndRefusesTheRest() throws {
        let (container, publicKey) = try ed25519Container()
        let parsed = try SSHPrivateKeyParser.parse(container)
        let key = AgentServer.Key(blob: parsed.publicKeyBlob, comment: parsed.comment) { data, flags in
            guard let signed = try parsed.sign(data: data, flags: flags) else { throw AgentKeyError.malformed }
            return signed
        }

        let identities = AgentProtocol.handle(request: Data([AgentProtocol.requestIdentities]), keys: [key])
        #expect(identities.first == AgentProtocol.answerIdentities)
        var reader = WireReader(identities.dropFirst())
        let count = reader.uint32()
        #expect(count == 1)
        let blobBox = reader.string()
        #expect(blobBox != nil, "the identities list carries the blob")
        let commentBox = reader.string()
        #expect(commentBox != nil, "the identities list carries the comment")
        if let blobBox, let commentBox {
            #expect(blobBox == parsed.publicKeyBlob)
            #expect(String(data: commentBox, encoding: .utf8) == "probe",
                    Comment(rawValue: "comment was \(String(data: commentBox, encoding: .utf8) ?? "?")"))
        }

        let data = Data("authenticate this".utf8)
        var request = Data([AgentProtocol.signRequest])
        request += AgentProtocol.lengthPrefixed(parsed.publicKeyBlob)
        request += AgentProtocol.lengthPrefixed(data)
        request += Data(AgentProtocol.uint32Bytes(0))
        let answer = AgentProtocol.handle(request: request, keys: [key])
        #expect(answer.first == AgentProtocol.answerSign)
        var answerReader = WireReader(answer.dropFirst())
        let innerBox = answerReader.string()
        let inner = try #require(innerBox, "the sign answer carries one string")
        var innerReader = WireReader(inner)
        let algorithmBox = innerReader.string()
        let algorithm = try #require(algorithmBox, "the signature names its algorithm")
        let signatureBox = innerReader.string()
        let signature = try #require(signatureBox, "the signature blob")
        #expect(String(data: algorithm, encoding: .utf8) == "ssh-ed25519")
        #expect(publicKey.isValidSignature(signature, for: data))

        // The agent is read-only: adds, removes and unknown requests all fail — but the
        // session-bind extension that OpenSSH sends first is answered with success.
        for kind in [UInt8(17), UInt8(18), UInt8(22), UInt8(23), UInt8(99)] {
            let reply = AgentProtocol.handle(request: Data([kind]), keys: [key])
            #expect(reply == Data([AgentProtocol.failure]))
        }
        var bind = Data([AgentProtocol.extensionRequest])
        bind += AgentProtocol.lengthPrefixed(Data("session-bind@openssh.com".utf8))
        bind += AgentProtocol.lengthPrefixed(Data())
        #expect(AgentProtocol.handle(request: bind, keys: [key]) == Data([AgentProtocol.success]))
        var unknownExtension = Data([AgentProtocol.extensionRequest])
        unknownExtension += AgentProtocol.lengthPrefixed(Data("something@else".utf8))
        #expect(AgentProtocol.handle(request: unknownExtension, keys: [key]) == Data([AgentProtocol.failure]))
        // Signing for an unknown blob fails, too.
        var stranger = Data([AgentProtocol.signRequest])
        stranger += AgentProtocol.lengthPrefixed(Data("unknown".utf8))
        stranger += AgentProtocol.lengthPrefixed(data)
        stranger += Data(AgentProtocol.uint32Bytes(0))
        #expect(AgentProtocol.handle(request: stranger, keys: [key]) == Data([AgentProtocol.failure]))
    }

    @Test func parsesRealECDSAKeysAndSigns() async throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let output = try await TestSupport.sshKeygen(["-q", "-t", "ecdsa", "-b", "256", "-N", "", "-C", "ecdsa probe",
                                                      "-f", env.sshDirectory.appendingPathComponent("ecdsa_probe").path])
        try #require(output.isSuccess, Comment(rawValue: output.stderr))
        let parsed = try SSHPrivateKeyParser.parse(try Data(contentsOf: env.sshDirectory.appendingPathComponent("ecdsa_probe")))
        #expect(parsed.keyType == "ecdsa-sha2-nistp256")

        let data = Data("ecdsa signing probe".utf8)
        let signed = try #require(try parsed.sign(data: data, flags: 0))
        #expect(signed.algorithm == "ecdsa-sha2-nistp256")
        #expect(!signed.signature.isEmpty)
    }

    @Test func vaultPayloadCarriesAgentKeysAndStaysBackwardCompatible() throws {
        let legacy = Data(#"{"model":"e30=","passphrases":{"fp:x":"pw"}}"#.utf8)
        let payload = try JSONDecoder().decode(VaultPayload.self, from: legacy)
        #expect(payload.agentKeys == nil, "old vaults decode fine")

        let record = try SSHPrivateKeyParser.parse(try ed25519Container().0)
        let container = try ed25519Container().0
        let modern = VaultPayload(model: Data("{}".utf8), passphrases: [:],
                                  agentKeys: [VaultKeyRecord(name: "probe", privateKeyData: container,
                                                             parsed: record, originalFileName: "probe",
                                                             originalPassphrase: nil)])
        let round = try JSONDecoder().decode(VaultPayload.self, from: try JSONEncoder().encode(modern))
        #expect(round.agentKeys?.count == 1)
        #expect(round.agentKeys?.first?.name == "probe")
    }
}
