import Foundation
import Testing
@testable import PortVaultCore

// End-to-end: the real /usr/bin/ssh against a throwaway sshd on 127.0.0.1, run as the
// current user. Nothing here touches ~/.ssh or any remote machine.

private struct E2EFailure: Error, CustomStringConvertible { let description: String }

/// One sshd plus client keys and config, shared by every test in the suite.
private final class E2EServer: @unchecked Sendable {
    let directory: URL
    let port: UInt16
    let clientConfig: URL
    let knownHosts: URL
    let emptyKnownHosts: URL
    private let sshdConfigURL: URL
    private let logURL: URL
    private var sshd: Process?
    private var log: FileHandle?

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("portvault-e2e-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        emptyKnownHosts = directory.appendingPathComponent("empty_known_hosts")
        try FileIO.atomicWrite(Data(), to: emptyKnownHosts)
        sshdConfigURL = directory.appendingPathComponent("sshd_config")
        logURL = directory.appendingPathComponent("sshd.log")

        func keygen(_ arguments: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
            process.arguments = ["-q"] + arguments
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw E2EFailure(description: "ssh-keygen \(arguments.first ?? "") failed") }
        }
        try keygen(["-t", "ed25519", "-N", "", "-f", directory.appendingPathComponent("host_key").path])
        try keygen(["-t", "ed25519", "-N", "", "-C", "e2e-plain", "-f", directory.appendingPathComponent("client_plain").path])
        try keygen(["-t", "ed25519", "-N", "e2e-secret-pass", "-C", "e2e-locked", "-f", directory.appendingPathComponent("client_locked").path])
        try keygen(["-t", "rsa", "-b", "2048", "-N", "", "-C", "e2e-rsa", "-f", directory.appendingPathComponent("client_rsa").path])

        let plainPublic = try String(contentsOf: directory.appendingPathComponent("client_plain.pub"), encoding: .utf8)
        let lockedPublic = try String(contentsOf: directory.appendingPathComponent("client_locked.pub"), encoding: .utf8)
        let rsaPublic = try String(contentsOf: directory.appendingPathComponent("client_rsa.pub"), encoding: .utf8)
        try FileIO.atomicWrite(Data((plainPublic + lockedPublic + rsaPublic).utf8), to: directory.appendingPathComponent("authorized_keys"))

        port = UInt16(clamping: TestSupport.freePort())
        let hostKey = try String(contentsOf: directory.appendingPathComponent("host_key.pub"), encoding: .utf8)
        knownHosts = directory.appendingPathComponent("known_hosts")
        try FileIO.atomicWrite(Data("[127.0.0.1]:\(port) \(hostKey)".utf8), to: knownHosts)

        let sshdConfig = """
        Port \(port)
        ListenAddress 127.0.0.1
        HostKey \(directory.appendingPathComponent("host_key").path)
        AuthorizedKeysFile \(directory.appendingPathComponent("authorized_keys").path)
        PidFile \(directory.appendingPathComponent("sshd.pid").path)
        PasswordAuthentication no
        KbdInteractiveAuthentication no
        PubkeyAuthentication yes
        UsePAM no
        StrictModes no
        AllowTcpForwarding yes
        PermitOpen any
        PermitListen any
        GatewayPorts no
        LogLevel DEBUG
        """
        try FileIO.atomicWrite(Data(sshdConfig.utf8), to: sshdConfigURL)

        func host(_ name: String, identity: String, knownHosts: String, strict: String) -> String {
            """
            Host \(name)
                HostName 127.0.0.1
                Port \(port)
                User \(NSUserName())
                IdentityFile \(directory.appendingPathComponent(identity).path)
                IdentitiesOnly yes
                UserKnownHostsFile \(directory.appendingPathComponent(knownHosts).path)
                StrictHostKeyChecking \(strict)

            """
        }
        clientConfig = directory.appendingPathComponent("client_config")
        try FileIO.atomicWrite(Data((
            host("plain", identity: "client_plain", knownHosts: "known_hosts", strict: "yes")
            + host("locked", identity: "client_locked", knownHosts: "known_hosts", strict: "yes")
            + host("unknown", identity: "client_plain", knownHosts: "empty_known_hosts", strict: "ask")
        ).utf8), to: clientConfig)

        try startSSHD()
    }

    deinit {
        sshd?.terminate()
        try? log?.close()
        try? FileManager.default.removeItem(at: directory)
    }

    func startSSHD() throws {
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: logURL)
        // sshd runs under a tiny supervisor so it can never outlive the test process,
        // not even when the tests crash.
        let script = """
        trap 'kill $pid 2>/dev/null; exit 0' TERM INT HUP
        /usr/sbin/sshd -D -e -f \(sshdConfigURL.path) &
        pid=$!
        while kill -0 $PPID 2>/dev/null; do sleep 0.5; done
        kill $pid 2>/dev/null
        rm -rf \(directory.path)
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        process.standardOutput = handle
        process.standardError = handle
        try process.run()
        sshd = process
        log = handle
        var attempts = 0
        while !PortProbe.canConnect(host: "127.0.0.1", port: port, timeout: 0.2) && attempts < 100 {
            Thread.sleep(forTimeInterval: 0.05)
            attempts += 1
        }
        guard process.isRunning, attempts < 100 else { throw E2EFailure(description: "sshd did not start: \(logURL.path)") }
    }

    /// Kills the listener and every session process serving our port, so live connections drop too.
    func stopSSHD() {
        let lsof = Process()
        let pipe = Pipe()
        lsof.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        // Only the server side: the client's ssh is connected to this port as well.
        // -a ANDs the selectors; without it lsof would OR them and return the client again.
        lsof.arguments = ["-a", "-ti", "tcp:\(port)", "-c", "sshd"]
        lsof.standardOutput = pipe
        lsof.standardError = FileHandle.nullDevice
        if (try? lsof.run()) != nil {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            lsof.waitUntilExit()
            for token in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isWhitespace) {
                if let pid = Int32(token) { kill(pid, SIGKILL) }
            }
        }
        sshd?.terminate()
        sshd = nil
        try? log?.close()
        log = nil
        var attempts = 0
        while PortProbe.canConnect(host: "127.0.0.1", port: port, timeout: 0.2) && attempts < 100 {
            Thread.sleep(forTimeInterval: 0.05)
            attempts += 1
        }
    }
}

/// Accepts connections and answers with a fixed line: the "service behind the tunnel".
private final class EchoServer: @unchecked Sendable {
    let port: UInt16
    private let descriptor: Int32

    init(response: String) throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw E2EFailure(description: "socket") }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) }
        }
        guard bound == 0, listen(fd, 16) == 0 else { throw E2EFailure(description: "bind/listen") }
        var name = sockaddr_in()
        var nameLength = length
        _ = withUnsafeMutablePointer(to: &name) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &nameLength) }
        }
        descriptor = fd
        port = UInt16(bigEndian: name.sin_port)
        let payload = Array(response.utf8)
        Thread.detachNewThread { [descriptor] in
            while true {
                let client = accept(descriptor, nil, nil)
                guard client >= 0 else { return }
                payload.withUnsafeBytes { _ = send(client, $0.baseAddress, $0.count, 0) }
                close(client)
            }
        }
    }
}

private func connectLoopback(port: UInt16, timeout: TimeInterval) -> Int32? {
    let descriptor = socket(AF_INET, SOCK_STREAM, 0)
    guard descriptor >= 0 else { return nil }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    guard connected == 0 else {
        close(descriptor)
        return nil
    }
    var value = timeval(tv_sec: Int(timeout), tv_usec: 0)
    setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &value, socklen_t(MemoryLayout<timeval>.size))
    return descriptor
}

private func receive(_ descriptor: Int32, count: Int) -> [UInt8] {
    var buffer = [UInt8]()
    while buffer.count < count {
        var chunk = [UInt8](repeating: 0, count: count - buffer.count)
        let received = chunk.withUnsafeMutableBytes { recv(descriptor, $0.baseAddress, $0.count, 0) }
        guard received > 0 else { break }
        buffer.append(contentsOf: chunk[0..<received])
    }
    return buffer
}

private func fetchLine(port: UInt16) -> String? {
    guard let descriptor = connectLoopback(port: port, timeout: 8) else { return nil }
    defer { close(descriptor) }
    var line: [UInt8] = []
    while !line.contains(0x0A), line.count < 512 {
        var chunk = [UInt8](repeating: 0, count: 64)
        let received = chunk.withUnsafeMutableBytes { recv(descriptor, $0.baseAddress, $0.count, 0) }
        guard received > 0 else { break }
        line.append(contentsOf: chunk[0..<received])
    }
    return line.isEmpty ? nil : String(decoding: line, as: UTF8.self)
}

/// Minimal SOCKS5 client: enough to prove a `-D` tunnel really proxies.
private func socks5Fetch(port: UInt16, target: UInt16) -> String? {
    guard let descriptor = connectLoopback(port: port, timeout: 8) else { return nil }
    defer { close(descriptor) }
    func exchange(_ outgoing: [UInt8], expected: Int) -> [UInt8]? {
        let sent = outgoing.withUnsafeBytes { send(descriptor, $0.baseAddress, $0.count, 0) }
        guard sent == outgoing.count else { return nil }
        let reply = receive(descriptor, count: expected)
        return reply.count == expected ? reply : nil
    }
    guard let greeting = exchange([0x05, 0x01, 0x00], expected: 2), greeting == [0x05, 0x00] else { return nil }
    let request: [UInt8] = [0x05, 0x01, 0x00, 0x01, 127, 0, 0, 1, UInt8(target >> 8), UInt8(target & 0xff)]
    guard let reply = exchange(request, expected: 10), reply[0] == 0x05, reply[1] == 0x00 else { return nil }
    let payload = receive(descriptor, count: 64)
    return payload.isEmpty ? nil : String(decoding: payload.prefix(while: { $0 != 0x0A }), as: UTF8.self)
}

private actor PromptLog {
    private(set) var entries: [String] = []
    func record(_ prompt: String) { entries.append(prompt) }
}

/// Serialized because several tests stop and restart the shared sshd.
@Suite(.serialized)
struct TunnelEndToEndTests {
    private static let server: E2EServer? = {
        guard FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd"), TestSupport.askPassHelper != nil else { return nil }
        return try? E2EServer()
    }()

    private static var available: Bool { server != nil }

    @MainActor
    private func manager() throws -> TunnelManager {
        guard let server = Self.server, let helper = TestSupport.askPassHelper else {
            throw E2EFailure(description: "sshd or askpass helper unavailable")
        }
        let askPass = try AskPassServer(helperURL: helper)
        let manager = TunnelManager(ssh: URL(fileURLWithPath: "/usr/bin/ssh"), askPass: askPass, promptHandler: nil)
        manager.configPath = server.clientConfig
        return manager
    }

    @MainActor
    private func waitUntil(_ seconds: TimeInterval = 20, _ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return condition()
    }

    private func localTunnel(host: String, port: Int, backend: EchoServer) -> TunnelDefinition {
        var tunnel = TunnelDefinition()
        tunnel.name = host
        tunnel.host = host
        tunnel.keepaliveInterval = 15
        tunnel.rules = [ForwardRule(kind: .local, bindAddress: "127.0.0.1", port: port,
                                    targetHost: "127.0.0.1", targetPort: Int(backend.port))]
        return tunnel
    }

    @Test(.enabled(if: TunnelEndToEndTests.available)) @MainActor
    func localForwardCarriesTrafficWithAnUnencryptedKey() async throws {
        let manager = try manager()
        let backend = try EchoServer(response: "e2e-backend-ok\n")
        let port = TestSupport.freePort()
        let tunnel = localTunnel(host: "plain", port: port, backend: backend)
        manager.start(tunnel)
        let session = manager.session(for: tunnel.id)
        let running = await waitUntil { session.state == .running }
        #expect(running)
        #expect(session.listeningPorts == [port])
        #expect(fetchLine(port: UInt16(port)) == "e2e-backend-ok\n")
        #expect(session.pid != nil)

        manager.stop(tunnel.id)
        let stopped = await waitUntil(5) { session.state == .idle }
        #expect(stopped)
        #expect(session.pid == nil)
        try? await Task.sleep(nanoseconds: 300_000_000)
        #expect(!PortProbe.canConnect(host: "127.0.0.1", port: UInt16(port), timeout: 0.3))
    }

    @Test(.enabled(if: TunnelEndToEndTests.available)) @MainActor
    func encryptedKeyIsUnlockedThroughAskPass() async throws {
        let manager = try manager()
        let backend = try EchoServer(response: "locked-key-works\n")
        let port = TestSupport.freePort()
        let tunnel = localTunnel(host: "locked", port: port, backend: backend)

        let prompts = PromptLog()
        manager.promptHandler = { request in
            await prompts.record(request.prompt)
            return .text("e2e-secret-pass")
        }
        manager.start(tunnel)
        let session = manager.session(for: tunnel.id)
        let running = await waitUntil { session.state == .running }
        #expect(running, "the tunnel only comes up if the passphrase is delivered")
        #expect(fetchLine(port: UInt16(port)) == "locked-key-works\n")
        let seen = await prompts.entries
        #expect(seen.count == 1)
        if let prompt = seen.first {
            #expect(AskPassRequest(prompt: prompt, session: nil, callerPID: 1).kind == .passphrase)
            #expect(prompt.contains("client_locked"))
        }
        manager.stop(tunnel.id)
    }

    @Test(.enabled(if: TunnelEndToEndTests.available)) @MainActor
    func unknownHostKeyAsksTheUserAndContinuesWhenAccepted() async throws {
        let manager = try manager()
        let server = try #require(Self.server)
        try FileIO.atomicWrite(Data(), to: server.emptyKnownHosts)
        let backend = try EchoServer(response: "hostkey-accepted\n")
        let port = TestSupport.freePort()
        let tunnel = localTunnel(host: "unknown", port: port, backend: backend)

        let prompts = PromptLog()
        manager.promptHandler = { request in
            await prompts.record(request.prompt)
            return .text("yes")
        }
        manager.start(tunnel)
        let session = manager.session(for: tunnel.id)
        let running = await waitUntil { session.state == .running }
        #expect(running)
        let seen = await prompts.entries
        #expect(seen.contains { AskPassRequest(prompt: $0, session: nil, callerPID: 1).kind == .hostKeyConfirmation })
        let learned = (try? Data(contentsOf: server.emptyKnownHosts)) ?? Data()
        #expect(!learned.isEmpty, "ssh wrote the accepted key into known_hosts")
        #expect(fetchLine(port: UInt16(port)) == "hostkey-accepted\n")
        manager.stop(tunnel.id)
    }

    @Test(.enabled(if: TunnelEndToEndTests.available)) @MainActor
    func cancellingThePassphrasePromptFailsTheTunnelInsteadOfHanging() async throws {
        let manager = try manager()
        let backend = try EchoServer(response: "should-not-arrive\n")
        let port = TestSupport.freePort()
        var tunnel = localTunnel(host: "locked", port: port, backend: backend)
        tunnel.autoReconnect = false
        manager.promptHandler = { _ in .cancel }
        manager.start(tunnel)
        let session = manager.session(for: tunnel.id)
        let failed = await waitUntil { session.state.isFailure || session.state == .idle }
        #expect(failed)
        #expect(!session.state.isActive)
        #expect(fetchLine(port: UInt16(port)) == nil)
    }

    @Test(.enabled(if: TunnelEndToEndTests.available)) @MainActor
    func dynamicForwardSpeaksSocks5() async throws {
        let manager = try manager()
        let backend = try EchoServer(response: "socks-works\n")
        let port = TestSupport.freePort()
        var tunnel = TunnelDefinition()
        tunnel.name = "socks"
        tunnel.host = "plain"
        tunnel.rules = [ForwardRule(kind: .dynamic, bindAddress: "127.0.0.1", port: port)]
        manager.start(tunnel)
        let session = manager.session(for: tunnel.id)
        let running = await waitUntil { session.state == .running }
        #expect(running)
        #expect(socks5Fetch(port: UInt16(port), target: backend.port) == "socks-works")
        manager.stop(tunnel.id)
    }

    /// The full C chain with the real ssh: keys from the encrypted vault, served by the
    /// built-in agent over its socket, authenticate an actual ssh connection.
    @Test(.enabled(if: TunnelEndToEndTests.available)) @MainActor
    func theVaultAgentAuthenticatesRealSSHConnections() async throws {
        let server = try #require(Self.server)
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let vault = VaultStore(file: env.dataDirectory.appendingPathComponent("vault.bin"), secureItem: nil)

        var records: [VaultKeyRecord] = []
        for (file, expectedType) in [("client_plain", "ssh-ed25519")] {
            let container = try Data(contentsOf: server.directory.appendingPathComponent(file))
            let parsed = try SSHPrivateKeyParser.parse(container)
            #expect(parsed.keyType == expectedType)
            records.append(VaultKeyRecord(name: file, privateKeyData: container, parsed: parsed,
                                          originalFileName: file, originalPassphrase: nil))
        }
        // RSA goes in through PKCS#8: the CRT parameters are what Security.framework's
        // importer requires, and ssh-keygen -m PKCS8 produces them.
        let rsaCopy = env.dataDirectory.appendingPathComponent("client_rsa.pkcs8")
        try FileManager.default.copyItem(at: server.directory.appendingPathComponent("client_rsa"), to: rsaCopy)
        let converted = try await runProcess(URL(fileURLWithPath: "/usr/bin/ssh-keygen"),
                                             arguments: ["-q", "-p", "-m", "PKCS8", "-N", "", "-f", rsaCopy.path], timeout: 15)
        try #require(converted.isSuccess, Comment(rawValue: converted.stderr))
        let rsaPublicKey = try PublicKeyParser.parse(line: try String(contentsOf: server.directory.appendingPathComponent("client_rsa.pub"), encoding: .utf8))
        FileHandle.standardError.write(Data(("PKCS8 head: " + String(decoding: try Data(contentsOf: rsaCopy).prefix(40), as: UTF8.self) + "\n").utf8))
        records.append(VaultKeyRecord(name: "client_rsa", privateKeyData: try Data(contentsOf: rsaCopy),
                                      parsed: try PKCS8Support.parsedRSAPrivateKey(pkcs8PEM: try Data(contentsOf: rsaCopy),
                                                                                  publicKeyBlob: rsaPublicKey.blob,
                                                                                  comment: "client_rsa"),
                                      originalFileName: "client_rsa", originalPassphrase: nil))
        try vault.setup(password: "correct horse", modelJSON: Data("{}".utf8), passphrases: [:], agentKeys: records)
        try vault.unlock(password: "correct horse")
        let keys = try #require(try vault.read().agentKeys ?? nil, "the vault keeps the agent keys")
        #expect(keys.count == 2)

        // sun_path is 104 bytes: a short directory keeps the socket path within it.
        let socketDirectory = URL(fileURLWithPath: "/tmp/portvault-agent-e2e", isDirectory: true)
        try? FileManager.default.createDirectory(at: socketDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let socketURL = socketDirectory.appendingPathComponent("agent.sock")
        let agent = AgentServer(socketURL: socketURL)
        agent.setKeys(keys.compactMap { record -> AgentServer.Key? in
            guard let parsed = try? SSHPrivateKeyParser.parse(record.privateKeyData) else { return nil }
            return AgentServer.Key(blob: parsed.publicKeyBlob, comment: record.name) { data, flags in
                guard let signed = try parsed.sign(data: data, flags: flags) else { throw AgentKeyError.malformed }
                return signed
            }
        })
        try agent.start()
        defer {
            agent.stop()
            try? FileManager.default.removeItem(at: socketDirectory)
        }

        let config = server.directory.appendingPathComponent("agent_client_config")
        try FileIO.atomicWrite(Data(("Host agenthost\n    HostName 127.0.0.1\n    Port \(server.port)\n    User \(NSUserName())\n    IdentityAgent \(socketURL.path)\n    UserKnownHostsFile \(server.knownHosts.path)\n    StrictHostKeyChecking yes\n").utf8), to: config, permissions: 0o600)

        let output = try await runProcess(URL(fileURLWithPath: "/usr/bin/ssh"),
                                          arguments: ["-F", config.path, "-vvv", "-o", "BatchMode=yes", "agenthost", "echo agent-works"],
                                          timeout: 20)
        FileHandle.standardError.write(Data(("AGENTCONFIG:\n" + (try String(contentsOf: config, encoding: .utf8)) + "\n").utf8))
        try? Data(output.stderr.utf8).write(to: URL(fileURLWithPath: "/tmp/portvault-ssh-debug.txt"))
        if output.status != 0 {
            FileHandle.standardError.write(Data((output.stderr + "\nSSHDBG\n" + output.stdout).utf8))
        }
        #expect(output.status == 0, Comment(rawValue: output.stderr))
        #expect(output.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "agent-works", Comment(rawValue: output.stdout))
    }

    @Test(.enabled(if: TunnelEndToEndTests.available)) @MainActor
    func occupiedPortFailsFastWithAClearReason() async throws {
        let manager = try manager()
        let backend = try EchoServer(response: "unused\n")
        let blocker = try EchoServer(response: "busy\n")
        var tunnel = localTunnel(host: "plain", port: Int(blocker.port), backend: backend)
        tunnel.autoReconnect = false
        manager.start(tunnel)
        let session = manager.session(for: tunnel.id)
        let failed = await waitUntil { session.state.isFailure }
        #expect(failed)
        #expect(session.state.failure?.isLocalized("本地端口已被占用") == true)
        #expect(session.pid == nil)
    }

    @Test(.enabled(if: TunnelEndToEndTests.available)) @MainActor
    func losingTheServerEndsTheTunnelAndReconnectsWhenItIsBack() async throws {
        let server = try #require(Self.server)
        let manager = try manager()
        let backend = try EchoServer(response: "reconnected\n")
        let port = TestSupport.freePort()
        var tunnel = localTunnel(host: "plain", port: port, backend: backend)
        tunnel.keepaliveInterval = 1
        manager.start(tunnel)
        let session = manager.session(for: tunnel.id)
        let running = await waitUntil { session.state == .running }
        #expect(running)
        #expect(fetchLine(port: UInt16(port)) == "reconnected\n")

        server.stopSSHD()
        let dropped = await waitUntil(40) { session.state.isFailure }
        #expect(dropped)
        let disconnects = ["连接已断开", "连接被重置", "连接被远端关闭", "连接超时（服务器没有响应）", "连接超时"]
        #expect(disconnects.contains { (session.state.failure ?? "").isLocalized($0) }, Comment(rawValue: session.log.suffix(4).map(\.text).joined(separator: " / ")))

        try server.startSSHD()
        let reconnected = await waitUntil(60) { session.state == .running }
        #expect(reconnected)
        #expect(fetchLine(port: UInt16(port)) == "reconnected\n")
        #expect(session.restartCount >= 1)
        manager.stop(tunnel.id)
    }
}
