import Foundation
import Testing
@testable import PortVaultCore

struct TunnelModelTests {
    @Test func argumentsMatchWhatSshExpects() {
        var tunnel = TunnelDefinition()
        tunnel.host = "bastion"
        tunnel.keepaliveInterval = 30
        tunnel.rules = [
            ForwardRule(kind: .local, port: 8080, targetHost: "localhost", targetPort: 80),
            ForwardRule(kind: .local, bindAddress: "::1", port: 9090, targetHost: "10.0.0.5", targetPort: 9090),
            ForwardRule(kind: .remote, port: 7000, targetHost: "127.0.0.1", targetPort: 3000),
            ForwardRule(kind: .dynamic, port: 1080),
        ]
        tunnel.extraArguments = "-v -o \"Connect Timeout=5\""
        #expect(tunnel.sshArguments(configPath: nil) == [
            "-N", "-o", "ControlMaster=no", "-o", "ControlPath=none",
            "-o", "ExitOnForwardFailure=yes", "-o", "ServerAliveInterval=30", "-o", "ServerAliveCountMax=3",
            "-L", "8080:localhost:80", "-L", "[::1]:9090:10.0.0.5:9090", "-R", "7000:127.0.0.1:3000", "-D", "1080",
            "-v", "-o", "Connect Timeout=5", "--", "bastion",
        ])
        #expect(tunnel.commandLine(configPath: nil).hasSuffix("-- bastion"))
        #expect(tunnel.commandLine(configPath: nil).contains("-o 'Connect Timeout=5'"))
        #expect(tunnel.summary == "8080 → localhost:80  ·  ::1:9090 → 10.0.0.5:9090  ·  7000 → 127.0.0.1:3000  ·  SOCKS 1080")

        // Without keepalives and with a custom config file.
        tunnel.keepaliveInterval = 0
        tunnel.exitOnForwardFailure = false
        tunnel.extraArguments = ""
        #expect(tunnel.sshArguments(configPath: URL(fileURLWithPath: "/tmp/ssh_config")) == [
            "-N", "-o", "ControlMaster=no", "-o", "ControlPath=none",
            "-F", "/tmp/ssh_config",
            "-L", "8080:localhost:80", "-L", "[::1]:9090:10.0.0.5:9090", "-R", "7000:127.0.0.1:3000", "-D", "1080",
            "--", "bastion",
        ])
    }

    @Test func validationCatchesUnusableDefinitions() {
        var tunnel = TunnelDefinition()
        #expect(tunnel.validationError?.containsLocalized("主机") == true)
        tunnel.name = "db"
        #expect(tunnel.validationError?.containsLocalized("主机") == true)
        tunnel.host = "-oProxyCommand=x"
        #expect(tunnel.validationError != nil, "option injection through the host is rejected")
        tunnel.host = "db1"
        var rule = ForwardRule(kind: .local, port: 0)
        #expect(rule.validationError != nil)
        rule.port = 70000
        #expect(rule.validationError != nil)
        rule.port = 5432
        rule.targetHost = ""
        #expect(rule.validationError != nil)
        rule.targetHost = "a b"
        #expect(rule.validationError != nil)
        rule.targetHost = "db"
        rule.targetPort = 0
        #expect(rule.validationError != nil)
        tunnel.rules = [rule]
        #expect(tunnel.validationError != nil)
        rule.targetPort = 5432
        tunnel.rules = [rule]
        #expect(tunnel.validationError == nil)
        #expect(ForwardRule(kind: .dynamic, port: 1080).validationError == nil)
    }

    @Test func failureReasonsAreHumanReadable() {
        func line(_ text: String) -> TunnelLogLine { TunnelLogLine(id: 0, date: Date(), text: text, isError: true) }
        #expect(TunnelManager.failureReason(log: [line("ssh: connect to host 10.0.0.1 port 22: Connection refused")], status: 255).isLocalized("连接被拒绝"))
        #expect(TunnelManager.failureReason(log: [line("someone@host: Permission denied (publickey).")], status: 255).containsLocalized("认证被拒绝"))
        #expect(TunnelManager.failureReason(log: [line("bind [127.0.0.1]:8080: Address already in use")], status: 255).isLocalized("本地端口已被占用"))
        #expect(TunnelManager.failureReason(log: [line("could not resolve hostname nope: nodename nor servname")], status: 255).isLocalized("无法解析主机名"))
        #expect(TunnelManager.failureReason(log: [line("arbitrary failure")], status: 255) == "arbitrary failure")
        #expect(TunnelManager.failureReason(log: [], status: 0).isLocalized("ssh 已正常退出"))
    }

    @Test @MainActor func liveTunnelReportsRefusedConnectionsAndStopsCleanly() async throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let closedPort = TestSupport.freePort()
        let config = try env.write("""
        Host closed
            HostName 127.0.0.1
            Port \(closedPort)
            BatchMode yes
            StrictHostKeyChecking no
            UserKnownHostsFile /dev/null
        """, named: "config")
        let manager = TunnelManager(ssh: URL(fileURLWithPath: "/usr/bin/ssh"), askPass: nil, promptHandler: nil)
        manager.configPath = config

        var tunnel = TunnelDefinition()
        tunnel.name = "refused"
        tunnel.host = "closed"
        tunnel.autoReconnect = false
        tunnel.keepaliveInterval = 0
        tunnel.rules = [ForwardRule(kind: .dynamic, port: TestSupport.freePort())]
        manager.start(tunnel)
        let session = manager.session(for: tunnel.id)
        #expect([TunnelState.starting, .failed("x")].contains(session.state) || session.state.isActive || session.state.isFailure)

        // A refused TCP connection makes ssh exit quickly; no 20 s probe wait should be needed.
        var waited = 0
        while !session.state.isFailure && waited < 150 {
            try await Task.sleep(nanoseconds: 100_000_000)
            waited += 1
        }
        #expect(session.state.failure?.isLocalized("连接被拒绝") == true)
        #expect(session.lastExitStatus == 255)
        #expect(session.log.first?.text.hasPrefix("$ ssh -N") == true, "the exact command is logged")
        #expect(session.log.contains { $0.text.contains("Connection refused") })
        #expect(session.pid == nil)
        #expect(manager.activeCount == 0)

        // Stopping a failed tunnel returns it to idle and does not spawn anything.
        manager.stop(tunnel.id)
        #expect(session.state == .idle)
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(session.pid == nil)
    }

    @Test @MainActor func invalidDefinitionFailsWithoutStartingSsh() async throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let manager = TunnelManager(ssh: URL(fileURLWithPath: "/usr/bin/ssh"), askPass: nil, promptHandler: nil)
        manager.configPath = nil
        var tunnel = TunnelDefinition()
        tunnel.name = ""
        tunnel.host = "x"
        manager.start(tunnel)
        let session = manager.session(for: tunnel.id)
        #expect(session.state.failure?.containsLocalized("名称") == true)
        #expect(session.pid == nil)
        #expect(manager.commandLine(for: tunnel).hasPrefix("ssh -N"))
    }
}
