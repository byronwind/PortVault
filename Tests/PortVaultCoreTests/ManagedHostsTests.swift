import Foundation
import Testing
@testable import PortVaultCore

struct ManagedHostsTests {
    private func managed(_ env: TestEnvironment) -> ManagedHosts {
        ManagedHosts(environment: env.environment())
    }

    private func parse(_ env: TestEnvironment, _ name: String = "config") throws -> SSHConfigDocument {
        SSHConfigParser().parse(primaryFile: env.sshDirectory.appendingPathComponent(name),
                                sshDirectory: env.sshDirectory, home: env.home)
    }

    private func hostDraft(alias: String, hostname: String) -> HostDraft {
        var draft = HostDraft()
        draft.alias = alias
        draft.hostname = hostname
        return draft
    }

    @Test func savingCreatesTheFileWithSafePermissionsAndItParses() throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let hosts = managed(env)
        var draft = hostDraft(alias: "web", hostname: "web.example.com")
        draft.user = "deploy"
        draft.port = 2222
        draft.identity = .disk("id_ed25519")
        try hosts.save(draft, replacing: nil, backupDirectory: env.dataDirectory.appendingPathComponent("backups"))

        let text = try String(contentsOf: hosts.file, encoding: .utf8)
        #expect(text.contains("PortVault"), "the file says who manages it")
        #expect(text.contains("Host web\n    HostName web.example.com\n    User deploy\n    Port 2222\n    IdentityFile ~/.ssh/id_ed25519\n    IdentitiesOnly yes"))
        #expect(FileIO.permissions(of: hosts.file) == 0o600)
        #expect(FileIO.permissions(of: hosts.file.deletingLastPathComponent()) == 0o700)

        let document = SSHConfigParser().parse(primaryFile: hosts.file, sshDirectory: env.sshDirectory, home: env.home)
        let entry = try #require(document.hostEntries(localUser: "me").first)
        #expect(entry.alias == "web" && entry.resolved.user == "deploy" && entry.resolved.port == 2222)
        #expect(entry.resolved.identitiesOnly)
        #expect(entry.resolved.explicitIdentityFiles == ["~/.ssh/id_ed25519"])

        // A main config that does not mention the file leaves ssh blind to it.
        #expect(!hosts.isIncluded(in: try parse(env)))
    }

    @Test func moreHostsAreAppendedAndEditsRewriteOnlyTheirBlock() throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let hosts = managed(env)
        try hosts.save(hostDraft(alias: "web", hostname: "web.example.com"), replacing: nil, backupDirectory: nil)
        try hosts.save(hostDraft(alias: "db", hostname: "db.internal"), replacing: nil, backupDirectory: nil)

        let document = SSHConfigParser().parse(primaryFile: hosts.file, sshDirectory: env.sshDirectory, home: env.home)
        let block = try #require(document.blocks.first { $0.kind == .host && $0.patterns == ["web"] })
        var edit = try #require(hosts.draft(for: block))
        #expect(edit.hostname == "web.example.com")
        edit.alias = "web2"
        edit.port = 2200
        edit.extraOptions = ["ServerAliveInterval 30", "# a hand-written comment"]
        try hosts.save(edit, replacing: "web", backupDirectory: nil)

        let text = try String(contentsOf: hosts.file, encoding: .utf8)
        #expect(text.contains("Host web2\n    HostName web.example.com\n    Port 2200\n    ServerAliveInterval 30\n    # a hand-written comment"))
        #expect(text.contains("ServerAliveInterval 30\n    # a hand-written comment"))
        #expect(text.contains("Host db\n    HostName db.internal"))
        #expect(!text.contains("Host web\n"))

        let entries = SSHConfigParser().parse(primaryFile: hosts.file, sshDirectory: env.sshDirectory, home: env.home)
            .hostEntries(localUser: "me")
        #expect(entries.map(\.alias).sorted() == ["db", "web2"])
    }

    @Test func theAgentReferenceRendersWithoutIdentitiesOnly() throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let hosts = managed(env)
        var draft = hostDraft(alias: "agent-host", hostname: "agent.example.com")
        draft.identity = .agent
        try hosts.save(draft, replacing: nil, backupDirectory: nil)
        let text = try String(contentsOf: hosts.file, encoding: .utf8)
        #expect(text.contains("    IdentityAgent \""), Comment(rawValue: "rendered: \(text)"))
        #expect(!text.contains("IdentitiesOnly"), "IdentitiesOnly would filter out the agent's own keys")
        #expect(!text.contains("IdentitiesOnly"), "IdentitiesOnly would filter out the agent's own keys")
        #expect(!text.contains("IdentitiesOnly"), "IdentitiesOnly would filter out the agent's own keys")
    }

    @Test func removingAHostLeavesTheRestReadable() throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let hosts = managed(env)
        try hosts.save(hostDraft(alias: "web", hostname: "web.example.com"), replacing: nil, backupDirectory: nil)
        try hosts.save(hostDraft(alias: "db", hostname: "db.internal"), replacing: nil, backupDirectory: nil)
        try hosts.remove(alias: "web", backupDirectory: nil)

        let text = try String(contentsOf: hosts.file, encoding: .utf8)
        #expect(text.contains("Host db"))
        #expect(!text.contains("Host web"))
        #expect(try parse(env, "config").isEmpty, "the main config is never written by remove()")

        try #expect(throws: UserFacingError.self) { try hosts.remove(alias: "web", backupDirectory: nil) }
    }

    @Test func removingANonManagedHostIsRefused() throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let hosts = managed(env)
        try env.write("Host main\n    HostName main.example.com\n", named: "config")
        // The managed file does not exist at all: there is nothing to remove.
        try #expect(throws: UserFacingError.self) { try hosts.remove(alias: "main", backupDirectory: nil) }
    }

    @Test func includeDetectionCoversTheShapesSshAccepts() throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        func isIncluded(_ config: String) throws -> Bool {
            _ = try env.write(config, named: "config", permissions: 0o644)
            return managed(env).isIncluded(in: try parse(env))
        }
        #expect(try isIncluded("Include ~/.ssh/config.d/portvault.conf\n") == true)
        #expect(try isIncluded("Include config.d/portvault.conf\n") == true)
        #expect(try isIncluded("Include ~/.ssh/config.d/*\n") == true, "the glob matches even before the file exists")
        #expect(try isIncluded("Include ~/.ssh/other.conf\nInclude ~/.ssh/config.d/*.conf\n") == true)
        #expect(try isIncluded("Include ~/.orbstack/ssh/config\n") == false)
        #expect(try isIncluded("Include ~/.ssh/config.d/other.conf\n") == false)
        #expect(try isIncluded("Include ~/.ssh/config.d/portvault.conf.bak\n") == false)
        #expect(try isIncluded("") == false)

        // Once the file exists, ssh really reads it through the glob.
        try managed(env).save(hostDraft(alias: "web", hostname: "web.example.com"), replacing: nil, backupDirectory: nil)
        #expect(try isIncluded("Include ~/.ssh/config.d/*\n") == true)
        let entries = try parse(env).hostEntries(localUser: "me")
        #expect(entries.contains { $0.alias == "web" })
    }

    @Test func theIncludeLineIsAddedOnceWithABackup() throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let hosts = managed(env)
        let backups = env.dataDirectory.appendingPathComponent("backups")
        let config = env.sshDirectory.appendingPathComponent("config")
        try env.write("Host old\n    HostName old.example.com\n", named: "config", permissions: 0o644)

        try hosts.addInclude(backupDirectory: backups, comment: "# added by test")
        let text = try String(contentsOf: config, encoding: .utf8)
        #expect(text.hasPrefix("# added by test\n" + hosts.includeLine + "\n\nHost old"))
        #expect(FileIO.permissions(of: config) == 0o644)

        let backupFiles = try FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)
        #expect(backupFiles.count == 1 && backupFiles[0].lastPathComponent.hasPrefix("config."))
        #expect(try String(contentsOf: backupFiles[0], encoding: .utf8) == "Host old\n    HostName old.example.com\n")

        // A second call is a no-op, whatever the wording around it.
        try hosts.addInclude(backupDirectory: backups, comment: "# added again")
        #expect(try String(contentsOf: config, encoding: .utf8) == text)

        // An include that reaches the file through a glob counts as present, too.
        _ = try env.write("# other\nInclude config.d/*.conf\nHost old\n    HostName old.example.com\n", named: "config", permissions: 0o644)
        try hosts.addInclude(backupDirectory: backups, comment: "# third")
        #expect(try String(contentsOf: config, encoding: .utf8).hasPrefix("# other"))

        // And ssh resolves a host added to the managed file through the main config.
        try hosts.save(hostDraft(alias: "web", hostname: "web.example.com"), replacing: nil, backupDirectory: nil)
        #expect(hosts.isIncluded(in: try parse(env)))
        #expect(try parse(env).hostEntries(localUser: "me").contains { $0.alias == "web" && $0.resolved.hostname == "web.example.com" })
    }

    @Test func aSymlinkedConfigIsWrittenThroughToItsTarget() throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let hosts = managed(env)
        let real = env.sshDirectory.appendingPathComponent("real-config")
        try Data("Host old\n".utf8).write(to: real)
        let link = env.sshDirectory.appendingPathComponent("config")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)

        try hosts.addInclude(backupDirectory: env.dataDirectory, comment: "# test")
        #expect(try String(contentsOf: real, encoding: .utf8).contains(hosts.includeLine))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil, "the symlink survives")
    }

    @Test func aMissingMainConfigIsCreatedWithJustTheIncludeLine() throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let hosts = managed(env)
        try hosts.addInclude(backupDirectory: env.dataDirectory, comment: "# test")
        let text = try String(contentsOf: env.sshDirectory.appendingPathComponent("config"), encoding: .utf8)
        #expect(text == "# test\n" + hosts.includeLine + "\n")
        #expect(FileIO.permissions(of: env.sshDirectory.appendingPathComponent("config")) == 0o600)
    }

    @Test func draftsAreValidated() {
        var draft = HostDraft()
        #expect(draft.structuralError()?.isLocalized("请填写主机别名") == true)
        draft.alias = "-web"
        #expect(draft.structuralError()?.isLocalized("别名不能以减号开头") == true)
        draft.alias = "web prod"
        #expect(draft.structuralError()?.isLocalized("别名不能包含空格或引号") == true)
        draft.alias = "web*"
        #expect(draft.structuralError()?.containsLocalized("通配") == true)
        draft.alias = "web"
        #expect(draft.structuralError()?.isLocalized("请填写主机名") == true)
        draft.hostname = "a b"
        #expect(draft.structuralError()?.isLocalized("主机名不能包含空格或引号") == true)
        draft.hostname = "db.internal"
        draft.port = 0
        #expect(draft.structuralError()?.isLocalized("端口须在 1–65535 之间") == true)
        draft.port = 5432
        draft.extraOptions = ["LocalCommand"]
        #expect(draft.structuralError()?.containsLocalized("额外选项") == true)
        draft.extraOptions = ["ServerAliveInterval 30"]
        #expect(draft.structuralError() == nil)

        #expect(draft.validationError(existingAliases: ["web"], keyNames: [], jumpAliases: [], excluding: nil)?
            .equalsFilled("已有同名主机 %@", ["web"]) == true)
        #expect(draft.validationError(existingAliases: ["web"], keyNames: [], jumpAliases: [], excluding: "Web") == nil)
        draft.identity = .disk("gone_key")
        #expect(draft.validationError(existingAliases: [], keyNames: ["id_ed25519"], jumpAliases: [], excluding: nil)?
            .equalsFilled("~/.ssh 里没有密钥 %@", ["gone_key"]) == true)
        draft.identity = .disk("id_ed25519")
        draft.proxyJump = "ghost"
        #expect(draft.validationError(existingAliases: [], keyNames: ["id_ed25519"], jumpAliases: ["bastion"], excluding: nil)?
            .equalsFilled("跳板机 %@ 不在 ssh config 里", ["ghost"]) == true)
        draft.proxyJump = "deploy@bastion, second"
        #expect(draft.validationError(existingAliases: [], keyNames: ["id_ed25519"], jumpAliases: ["bastion", "second"], excluding: nil) == nil)

        draft.user = ""
        draft.hostname = "deploy@web.example.com"
        draft.splitUserFromHostname()
        #expect(draft.user == "deploy" && draft.hostname == "web.example.com")
    }

    @Test func readBackCoversWhatTheFormWrites() throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let hosts = managed(env)
        var draft = hostDraft(alias: "web", hostname: "web.example.com")
        draft.identity = .disk("id_ed25519")
        draft.extraOptions = ["ServerAliveInterval 30", "ProxyCommand nc %h %p"]
        try hosts.save(draft, replacing: nil, backupDirectory: nil)

        let document = SSHConfigParser().parse(primaryFile: hosts.file, sshDirectory: env.sshDirectory, home: env.home)
        let block = try #require(document.blocks.first { $0.kind == .host && $0.patterns == ["web"] })
        let readBack = try #require(hosts.draft(for: block))
        #expect(readBack == draft, "the form round-trips exactly")

        // A block the form cannot represent is refused, not mangled.
        let existing = try String(contentsOf: hosts.file, encoding: .utf8)
        try Data((existing + "Host a b\n    HostName x.example.com\n\nHost *.corp\n    User me\n").utf8).write(to: hosts.file)
        let multi = SSHConfigParser().parse(primaryFile: hosts.file, sshDirectory: env.sshDirectory, home: env.home)
        let unrepresentable = multi.blocks.filter { $0.kind == .host && $0.patterns != ["web"] }
        #expect(unrepresentable.count == 2 && unrepresentable.allSatisfy { hosts.draft(for: $0) == nil })
    }
}
