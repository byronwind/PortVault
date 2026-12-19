import Foundation
import Testing
@testable import PortVaultCore

struct SSHConfigTests {
    private func parse(_ text: String, environment env: TestEnvironment) throws -> SSHConfigDocument {
        let file = try env.write(text, named: "config")
        return SSHConfigParser().parse(primaryFile: file, sshDirectory: env.sshDirectory, home: env.home)
    }

    @Test func wildcardMatching() {
        #expect(sshPatternMatches("*", "anything"))
        #expect(sshPatternMatches("*.example.com", "Web.Example.COM"))
        #expect(!sshPatternMatches("*.example.com", "example.com"))
        #expect(sshPatternMatches("web?", "web1"))
        #expect(!sshPatternMatches("web?", "web12"))
        #expect(sshPatternMatches("10.0.0.?", "10.0.0.9"))
        #expect(sshPatternListMatches(["!bad", "web*"], "web1") == .matched)
        #expect(sshPatternListMatches(["!bad", "b*"], "bad") == .negated)
        #expect(sshPatternListMatches(["a"], "b") == .notMatched)
        #expect(splitPatternList("a, b\tc") == ["a", "b", "c"])
    }

    @Test func tokenizerHandlesQuotesAndEqualsSigns() {
        #expect(SSHConfigParser.tokenize(#"IdentityFile "~/.ssh/my key""#) == ["IdentityFile", "~/.ssh/my key"])
        #expect(SSHConfigParser.tokenize("Port=22") == ["Port", "22"])
        #expect(SSHConfigParser.tokenize("Port= 22") == ["Port", "22"])
        #expect(SSHConfigParser.tokenize("Port = 22") == ["Port", "22"])
        #expect(SSHConfigParser.tokenize(#"SetEnv FOO=bar"#) == ["SetEnv", "FOO=bar"])
        #expect(SSHConfigParser.tokenize("HostName example.com # trailing comment") == ["HostName", "example.com"])
        #expect(SSHConfigParser.tokenize("   # full comment") == [])
        #expect(SSHConfigParser.tokenize("hostname").isEmpty == false)
    }

    @Test func parsingNeverWritesToTheConfig() throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let text = "Host a\n    HostName a.example.com\n"
        let file = try env.write(text, named: "config")
        let before = try Data(contentsOf: file)
        _ = SSHConfigParser().parse(primaryFile: file, sshDirectory: env.sshDirectory, home: env.home)
        let checked1 = try Data(contentsOf: file)
        #expect(checked1 == before)
        #expect(FileIO.permissions(of: file) == 0o600)
    }

    @Test func blocksCommentsAndResolution() throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let document = try parse("""
        # Global defaults
        AddKeysToAgent yes
        UseKeychain yes

        # Production web
        # via bastion
        Host prod-web-1 prod-web-2
            HostName 10.0.0.5
            User ubuntu
            Port 2222
            IdentityFile ~/.ssh/prod_key
            ProxyJump bastion

        Host bastion
            HostName bastion.example.com
            User admin
            ProxyJump edge

        Host edge
            HostName edge.example.com

        Host *.staging
            User stage
            IdentityFile ~/.ssh/stage_key

        Host adminbox
            HostName 10.0.0.9
            User admin

        Match host "10.0.0.*" user admin
            Port 2200

        Host *
            ServerAliveInterval 60
            IdentityFile ~/.ssh/default_key

        Match exec "uname Linux"
            ForwardAgent yes
        """, environment: env)

        #expect(document.blocks.count == 9)
        #expect(document.blocks[0].kind == .global)
        #expect(document.blocks[0].options.map(\.keyword) == ["addkeystoagent", "usekeychain"])
        #expect(document.blocks[1].leadingComment == "Production web\nvia bastion")
        #expect(document.blocks[1].line == 7)

        let resolved = document.resolve(alias: "PROD-WEB-2", localUser: "me")
        #expect(resolved.hostname == "10.0.0.5")
        #expect(resolved.user == "ubuntu")
        #expect(resolved.port == 2222)
        #expect(resolved.proxyJump == "bastion")
        #expect(resolved.explicitIdentityFiles == ["~/.ssh/prod_key", "~/.ssh/default_key"])
        #expect(resolved.serverAliveInterval == 60)
        #expect(resolved.matchedBlockIDs == [0, 1, 7])

        let admin = document.resolve(alias: "adminbox", localUser: "me")
        #expect(admin.port == 2200, "Match host/user is evaluated")
        #expect(admin.hasUnevaluatedMatch, "Match exec cannot be evaluated without running commands")

        let bastion = document.resolve(alias: "bastion", localUser: "me")
        #expect(bastion.port == 22)
        #expect(bastion.identityFiles == ["~/.ssh/default_key"])

        let defaultsOnly = document.resolve(alias: "unconfigured", localUser: "me", defaultIdentityFiles: ["~/.ssh/id_ed25519"])
        #expect(defaultsOnly.hostname == "unconfigured")
        #expect(defaultsOnly.user == "me")
        #expect(defaultsOnly.port == 22)
        #expect(defaultsOnly.identityFiles == ["~/.ssh/default_key"])

        let entries = document.hostEntries(localUser: "me")
        #expect(entries.filter { !$0.isPattern }.map(\.alias) == ["prod-web-1", "prod-web-2", "bastion", "edge", "adminbox"])
        #expect(entries.filter(\.isPattern).map(\.alias) == ["*.staging", "*"])
        #expect(entries.first { $0.alias == "*.staging" }?.sampleName == "x.staging")
        #expect(document.jumpChain(for: "prod-web-1", localUser: "me") == ["edge", "bastion", "prod-web-1"])
        #expect(document.jumpChain(for: "edge", localUser: "me") == ["edge"])
        #expect(document.issues.isEmpty)
    }

    @Test func includesAreExpandedInEvaluationOrder() throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        try FileManager.default.createDirectory(at: env.sshDirectory.appendingPathComponent("conf.d"), withIntermediateDirectories: true)
        try env.write("Host included\n    HostName inc.example.com\n", named: "conf.d/a.conf")
        try env.write("Port 2223\n", named: "extra.conf")
        let document = try parse("""
        Include conf.d/*.conf
        Host main
            HostName main.example.com
            Include extra.conf
        Include missing.conf
        """, environment: env)

        #expect(document.files.count == 3)
        #expect(document.resolve(alias: "main", localUser: "me").port == 2223)
        #expect(document.hostEntries(localUser: "me").map(\.alias) == ["included", "main"])
        let includes = document.nodes.compactMap { node -> SSHConfigInclude? in if case .include(let info) = node { return info } else { return nil } }
        #expect(includes.count == 3)
        #expect(includes[0].resolvedFiles.first?.lastPathComponent == "a.conf")
        #expect(includes[1].resolvedFiles.first?.lastPathComponent == "extra.conf")
        #expect(includes[2].isMissing)
        #expect(document.missingIncludes.count == 1)
    }

    @Test func includeCyclesAreReportedNotFollowed() throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        try env.write("Include b.conf\n", named: "a.conf")
        try env.write("Include a.conf\n", named: "b.conf")
        let document = try parse("Include a.conf\n", environment: env)
        #expect(document.issues.contains { $0.message.containsLocalized("循环") })
    }

    @Test func malformedLinesBecomeIssues() throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let document = try parse("Host\nHost ok\n    Port abc\n", environment: env)
        #expect(document.issues.contains { $0.message.containsLocalized("缺少参数") })
        #expect(document.resolve(alias: "ok", localUser: "me").port == 22)
    }
}
