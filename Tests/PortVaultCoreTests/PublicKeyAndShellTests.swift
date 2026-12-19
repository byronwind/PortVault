import CryptoKit
import Foundation
import Testing
@testable import PortVaultCore

struct PublicKeyTests {
    @Test func parsesEveryCommonKeyTypeLikeSshKeygen() async throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let algorithms: [(String, [String], String, Int)] = [
            ("ed25519", [], "ED25519", 256),
            ("rsa", ["-b", "3072"], "RSA", 3072),
            ("ecdsa", ["-b", "384"], "ECDSA", 384),
        ]
        for (index, item) in algorithms.enumerated() {
            let name = "k\(index)"
            let generated = try await TestSupport.sshKeygen(["-q", "-t", item.0] + item.1 + ["-N", "", "-C", "test@\(item.0)", "-f", env.sshDirectory.appendingPathComponent(name).path])
            #expect(generated.isSuccess, Comment(rawValue: generated.stderr))

            let pubURL = env.sshDirectory.appendingPathComponent(name + ".pub")
            let info = try PublicKeyParser.parse(line: String(contentsOf: pubURL, encoding: .utf8))
            #expect(info.familyName == item.2)
            #expect(info.bits == item.3)
            #expect(info.comment == "test@\(item.0)")

            let reference = try await TestSupport.sshKeygen(["-l", "-f", pubURL.path])
            let referenceMD5 = try await TestSupport.sshKeygen(["-l", "-E", "md5", "-f", pubURL.path])
            #expect(reference.stdout.contains(info.sha256Fingerprint), "SHA256 must match ssh-keygen")
            #expect(referenceMD5.stdout.contains(info.md5Fingerprint), "MD5 must match ssh-keygen")

            // The private key file embeds the same public blob, readable without a passphrase.
            let header = KeyScanner.openSSHHeader(FileIO.readPrefix(of: env.sshDirectory.appendingPathComponent(name), count: 8192))
            #expect(header?.encrypted == false)
            #expect(header?.publicKey?.sha256Fingerprint == info.sha256Fingerprint)
        }
    }

    @Test func detectsEncryptionFromTheHeaderWithoutThePassphrase() async throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let path = env.sshDirectory.appendingPathComponent("locked").path
        let generated = try await TestSupport.sshKeygen(["-q", "-t", "ed25519", "-N", "hunter2", "-f", path])
        #expect(generated.isSuccess, Comment(rawValue: generated.stderr))
        let header = KeyScanner.openSSHHeader(FileIO.readPrefix(of: URL(fileURLWithPath: path), count: 8192))
        #expect(header?.encrypted == true)
        #expect(header?.publicKey != nil, "public half is readable even when the key is encrypted")
    }

    @Test func malformedInputIsRejected() {
        #expect(throws: PublicKeyError.self) { try PublicKeyParser.parse(line: "") }
        #expect(throws: PublicKeyError.self) { try PublicKeyParser.parse(line: "# comment") }
        #expect(throws: PublicKeyError.self) { try PublicKeyParser.parse(line: "ssh-ed25519 not-base64!! comment") }
        #expect(throws: PublicKeyError.self) { try PublicKeyParser.parse(line: "ssh-rsa AAAAC3NzaC1lZDI1NTE5AAAAIKIeEmSQl/68czWgrd8vHT1xBmoXHJfJpWNMVB0C8MgW x") }
    }

    @Test func authorizedKeysOptionsBeforeTheTypeAreAccepted() throws {
        let line = #"command="echo hi",no-pty ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKIeEmSQl/68czWgrd8vHT1xBmoXHJfJpWNMVB0C8MgW deploy"#
        let info = try PublicKeyParser.parse(line: line)
        #expect(info.keyType == "ssh-ed25519")
        #expect(info.comment == "deploy")
        #expect(info.line == "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKIeEmSQl/68czWgrd8vHT1xBmoXHJfJpWNMVB0C8MgW deploy")
    }

    @Test func fingerprintsAreStable() throws {
        let info = try PublicKeyParser.parse(line: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKIeEmSQl/68czWgrd8vHT1xBmoXHJfJpWNMVB0C8MgW a")
        // Independent computation of the same value.
        let digest = Data(SHA256.hash(data: info.blob)).base64EncodedString().replacingOccurrences(of: "=", with: "")
        #expect(info.sha256Fingerprint == "SHA256:" + digest)
        #expect(!info.sha256Fingerprint.hasSuffix("="))
    }
}

struct ShellAndStoreTests {
    @Test func shellQuoteRoundTrips() {
        #expect(shellQuote("plain-arg_1.0") == "plain-arg_1.0")
        #expect(shellQuote("has space") == "'has space'")
        #expect(shellQuote("it's") == "'it'\\''s'")
        #expect(shellSplit("-o \"Connect Timeout=10\" -v key\\ with\\ space") == ["-o", "Connect Timeout=10", "-v", "key with space"])
        #expect(shellSplit("ssh -N -L 8080:localhost:80") == ["ssh", "-N", "-L", "8080:localhost:80"])
    }

    @Test func portProbeOnlyConnectsToOpenPorts() {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) }
        }
        #expect(bound == 0)
        #expect(listen(fd, 4) == 0)
        var name = sockaddr_in()
        var nameLength = length
        _ = withUnsafeMutablePointer(to: &name) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &nameLength) }
        }
        let port = UInt16(bigEndian: name.sin_port)

        #expect(PortProbe.canConnect(host: "127.0.0.1", port: port, timeout: 1))
        let closed = UInt16(clamping: TestSupport.freePort())
        #expect(!PortProbe.canConnect(host: "127.0.0.1", port: closed, timeout: 0.3))
    }

    @Test func processRunnerCapturesOutputAndTimesOut() async throws {
        let echo = try await runProcess(URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "echo out; echo err 1>&2; exit 3"], timeout: 10)
        #expect(echo.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "out")
        #expect(echo.stderr.trimmingCharacters(in: .whitespacesAndNewlines) == "err")
        #expect(echo.status == 3)

        await #expect(throws: ProcessFailure.self) {
            try await runProcess(URL(fileURLWithPath: "/bin/sleep"), arguments: ["5"], timeout: 0.5)
        }
    }

    @Test func storeRoundTripsWithOwnerOnlyPermissions() throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let store = AppStore(directory: env.dataDirectory)
        var model = StoredModel()
        model.settings.terminalID = TerminalApps.iTerm2.identifier
        model.setMeta(HostMeta(tags: ["prod"], isFavorite: true, notes: "n"), for: "Web-1")
        var tunnel = TunnelDefinition()
        tunnel.name = "db"
        tunnel.host = "db1"
        tunnel.rules = [ForwardRule(kind: .local, port: 5432, targetHost: "db.internal", targetPort: 5432)]
        model.tunnels = [tunnel]
        try store.save(model)

        let loaded = store.load()
        #expect(loaded.settings.terminalID == TerminalApps.iTerm2.identifier)
        #expect(loaded.meta(for: "web-1").tags == ["prod"], "aliases are matched case-insensitively")
        #expect(loaded.tunnels.first?.commandLine(configPath: nil) == tunnel.commandLine(configPath: nil))
        #expect(FileIO.permissions(of: store.fileURL) == 0o600)
        #expect(FileIO.permissions(of: env.dataDirectory) == 0o700)
    }

    @Test func unreadableStoreIsKeptAside() throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let store = AppStore(directory: env.dataDirectory)
        try FileIO.atomicWrite(Data("{not json".utf8), to: store.fileURL)
        #expect(store.load().tunnels.isEmpty)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: env.dataDirectory.path).filter { $0.hasPrefix("store.unreadable") }
        #expect(leftovers.count == 1)
    }

    @Test func hostMetaTagParsing() {
        #expect(HostMeta.parseTags("prod, db #web PROD; ") == ["prod", "db", "web"])
        #expect(HostMeta().isEmpty)
        var model = StoredModel()
        model.setMeta(HostMeta(tags: ["x"]), for: "a")
        #expect(model.meta(for: "A").tags == ["x"])
        model.setMeta(HostMeta(), for: "a")
        #expect(model.hostMeta.isEmpty, "empty metadata is not persisted")
    }
}
