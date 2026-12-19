import CryptoKit
import Foundation
import LocalAuthentication
import Testing
@testable import PortVaultCore

/// Chinese is the source language and the English table is keyed by the Chinese literals
/// (see scripts/l10n.py), so this is where the tables, the settings that pick a language,
/// and the text the core produces in English are verified.
///
/// Switching the language changes process-wide state. Every other test therefore compares
/// against `isLocalized` / `containsLocalized` instead of `Localized.text`, which is what
/// lets `englishCoversEverythingTheCoreSays` run alongside them.
@Suite(.serialized)
struct LocalizationTests {
    private static let resources = UIText.packageRoot.appendingPathComponent("Sources/App/Resources", isDirectory: true)

    private static let placeholder = try! NSRegularExpression(
        pattern: "%(?:\\d+\\$)?[-+ #0]*\\d*(?:\\.\\d+)?(?:hh|h|ll|l|q|z|t|L)?[@diufFeEgGxXoscpaA]")

    /// Core sentences no test can reach on a healthy Mac, each with the reason why.
    private static let unreachableHere: [String: String] = [
        "askpass 套接字路径过长": "the temporary directory would have to be about 100 characters long",
        "无法创建 askpass 套接字": "the process would have to run out of file descriptors",
        "无法绑定 askpass 套接字：%@": "the same socket name would have to be taken already",
        "无法监听 askpass 套接字": "listen(2) would have to fail on a fresh socket",
        "ssh-add 失败（退出码 %@）": "ssh-add would have to fail without saying why, against the user's real agent",
        "无法移到废纸篓：%@": "the Trash would have to refuse a file",
        "ssh-keygen 没有返回有效公钥": "ssh-keygen would have to print something that is not a key",
        "需要正确的口令才能导出公钥": "ssh-keygen has to be given a wrong passphrase through the askpass helper",
        "未设置": "SSH_AUTH_SOCK is only missing when nobody is logged in",
        "%@ 的内容和读取到的不一致，请重新扫描后再试": "the file would have to change between the parse and the write of a single call",
        "agent 套接字创建失败：%@": "bind(2) would have to fail on a fresh socket",
        "agent 套接字监听失败：%@": "listen(2) would have to fail on a fresh socket",
    ]

    private static func table(_ language: String) throws -> [String: String] {
        let url = resources.appendingPathComponent("\(language).lproj/Localizable.strings")
        let data = try Data(contentsOf: url)
        return try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
    }

    /// The placeholders of a sentence as l10n.py counts them, positional indices removed.
    private static func placeholders(_ sentence: String) -> [String] {
        let text = sentence.replacingOccurrences(of: "%%", with: "")
        return placeholder.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            var body = text[Range(match.range, in: text)!].dropFirst()
            while body.first?.isNumber == true { body = body.dropFirst() }
            return "%" + String(body.first == "$" ? body.dropFirst() : body)
        }
    }

    private static func containsChinese(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x3000...0x303F).contains(scalar.value) || (0x3400...0x9FFF).contains(scalar.value)
                || (0xFF00...0xFFEF).contains(scalar.value)
        }
    }

    private static let python: URL? = ["/usr/bin/python3", "/opt/homebrew/bin/python3", "/usr/local/bin/python3"]
        .map(URL.init(fileURLWithPath:))
        .first { FileManager.default.isExecutableFile(atPath: $0.path) }

    /// Runs `scripts/l10n.py` and returns what it printed, stdout and stderr alike.
    private static func l10n(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = try #require(python, "python3 is needed to run scripts/l10n.py")
        process.arguments = [UIText.packageRoot.appendingPathComponent("scripts/l10n.py").path] + arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return output
    }

    /// Every sentence the core module can say.
    private static func coreKeys() throws -> [String] {
        let output = try l10n(["keys", "core"])
        return try #require(try JSONDecoder().decode([String].self, from: Data(output.utf8)))
    }

    @Test func tablesListTheSameSentences() throws {
        let english = try Self.table("en")
        let chinese = try Self.table("zh-Hans")
        // zh-Hans is generated from en: every sentence maps to itself; plural variants are English only.
        #expect(Set(english.keys.filter { !$0.hasSuffix("#one") }) == Set(chinese.keys))
        #expect(chinese.allSatisfy { $0.key == $0.value })
        #expect(english.count > 500)
        let untranslated = ["简体中文"]  // the language names itself
        for (key, value) in english {
            #expect(!value.isEmpty, Comment(rawValue: key))
            #expect(value != key || !Self.containsChinese(key) || untranslated.contains(key),
                    Comment(rawValue: "no English for \(key)"))
            #expect(!Self.containsChinese(value) || untranslated.contains(key),
                    Comment(rawValue: "Chinese left in the English for \(key)"))
        }
    }

    @Test func translationsKeepThePlaceholders() throws {
        let english = try Self.table("en")
        for (key, value) in english {
            #expect(Self.placeholders(key) == Self.placeholders(value), Comment(rawValue: key))
        }
        for key in english.keys where key.hasSuffix("#one") {
            #expect(english[String(key.dropLast(4))] != nil, Comment(rawValue: "plural variant without its base entry: \(key)"))
        }
    }

    /// `scripts/l10n.py` is the one place that knows how to read the sources: it fails when a
    /// Chinese literal is not passed to `Localized.text`, has no English, or when a
    /// translation's placeholders differ from its key's.
    @Test(.enabled(if: LocalizationTests.python != nil), Comment(rawValue: "needs python3 for scripts/l10n.py"))
    func sourcesPassTheTranslationCheck() throws {
        let report = try Self.l10n(["check"])
        #expect(report.hasSuffix(" 0 problems\n"), Comment(rawValue: report))
    }

    @Test func settingsWrittenByOlderVersionsStillLoad() throws {
        func load(_ json: String) throws -> AppSettings {
            try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        }
        let legacy = try load(#"{"terminal":"iTerm","stopTunnelsOnQuit":false}"#)
        #expect(legacy.terminalID == TerminalApps.iTerm2.identifier)
        #expect(legacy.stopTunnelsOnQuit == false)
        #expect(legacy.language == .system && legacy.appearance == .system)
        #expect(try load(#"{"terminal":"terminal"}"#).terminalID == TerminalApps.terminal.identifier)
        // Unknown values fall back to the defaults instead of making the file unreadable.
        let unknown = try load(#"{"terminal":"something else","language":"klingon","appearance":"sepia"}"#)
        #expect(unknown.terminalID == TerminalApps.terminal.identifier)
        #expect(unknown.language == .system && unknown.appearance == .system)
    }

    @Test func settingsRoundTripWithLanguageAndAppearance() throws {
        var settings = AppSettings()
        settings.terminalID = TerminalApps.named("com.mitchellh.ghostty")!.identifier
        settings.language = .chinese
        settings.appearance = .dark
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(AppSettings.self, from: data) == settings)
        let stored = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(stored["terminalID"] as? String == settings.terminalID)
        #expect(stored["terminal"] == nil, "the legacy key is not written back")
        #expect(settings.language.localization == "zh-Hans")
        #expect(AppSettings.Language.english.localization == "en")
        #expect(AppSettings.Language.system.localization == nil)
    }

    @Test func terminalsAreToldApartByTheirBundleIdentifier() {
        #expect(Set(TerminalApps.all.map(\.identifier)).count == TerminalApps.all.count)
        #expect(TerminalApps.named("com.mitchellh.ghostty")?.name == "Ghostty")
        #expect(TerminalApps.named("nope") == nil)
        #expect(AppSettings().terminalID == TerminalApps.terminal.identifier)
    }

    @Test func theVaultLockedFindingIsProducedWhenTheAgentIsConfigured() async throws {
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let config = try env.write("Host agent-host\n    IdentityAgent \(AgentServer.defaultSocketURL(home: env.home).path)\n", named: "config")
        let document = SSHConfigParser().parse(primaryFile: config, sshDirectory: env.sshDirectory, home: env.home)
        let entries = document.hostEntries(localUser: "me", defaultIdentityFiles: [])
        let inventory = KeyInventory(scan: KeyScanResult(), defaultIdentityFiles: [], hostEntries: entries, environment: env.environment())
        let socketPath = AgentServer.defaultSocketURL(home: env.home).standardizedFileURL.path

        let findings = HealthChecker.run(environment: env.environment(), config: document, hostEntries: entries,
                                         inventory: inventory, knownHosts: [], vaultLocked: true,
                                         agentSocketPath: socketPath)
        let locked = findings.first { $0.id == "vault-locked-agent" }
        #expect(locked != nil, Comment(rawValue: findings.map(\.id).joined(separator: ", ")))
        #expect(locked?.evidence == ["agent-host"])
        let unlocked = HealthChecker.run(environment: env.environment(), config: document, hostEntries: entries,
                                         inventory: inventory, knownHosts: [], vaultLocked: false,
                                         agentSocketPath: AgentServer.defaultSocketURL(home: env.home).standardizedFileURL.path)
        #expect(unlocked.first { $0.id == "vault-locked-agent" } == nil)
    }

    @Test func textIsSubstitutedAsWritten() {
        // Without a language override the source wording is shown, whatever language
        // another test has switched on in the meantime.
        Localized.setOverride(nil)
        #expect(Localized.text("已移除 \(2, plural: true) 条记录") == "已移除 2 条记录")
        #expect(Localized.text("已移除 \(1, plural: true) 条记录") == "已移除 1 条记录")
        #expect(Localized.text("\(1) \(2) \(3)") == "1 2 3")
        #expect(Localized.text("100%%") == "100%")
        #expect(Localized.text("支持 %h 通配，现有 \(3) 条") == "支持 %h 通配，现有 3 条", "a lone % is ordinary text")
        #expect(Localized.text("已导入 %@") == "已导入 %@", "a missing argument leaves the placeholder visible")
    }

    @Test func placeholdersAreFilledPositionallyAndNeverInsideArguments() {
        #expect(LocalizedText.fill("%1$@ and %2$@", with: ["a", "b"]) == "a and b")
        #expect(LocalizedText.fill("%2$@ then %1$@", with: ["a", "b"]) == "b then a")
        #expect(LocalizedText.fill("%3$@", with: ["a"]) == "%3$@")
        #expect(LocalizedText.fill("a%%b %%@ %@", with: ["100%% %@"]) == "a%b %@ 100%% %@")
        #expect(LocalizedText.fill("needs %@ and %@", with: ["one"]) == "needs one and %@")
        #expect(LocalizedText.fill("100% of %d hosts", with: ["x"]) == "100% of %d hosts")
        #expect(LocalizedText.fill("no percent", with: ["x"]) == "no percent")
    }

    /// Says everything the core module can say with English selected, and checks both that
    /// no Chinese comes out and that nothing was missed: every core sentence is either
    /// produced here or listed in `unreachableHere`.
    @Test @MainActor func englishCoversEverythingTheCoreSays() async throws {
        let lookups = LookupRecorder()
        Localized.setLookupObserver(lookups.record)
        defer { Localized.setLookupObserver(nil) }
        Localized.setOverride("en", lprojDirectory: Self.resources.appendingPathComponent("en.lproj", isDirectory: true))
        defer { Localized.setOverride(nil) }
        #expect(Localized.language == "en" && Localized.isEnglish)
        #expect(Localized.text("连接被拒绝") == "Connection refused")

        var said: [String] = []
        func collect(_ text: String?) { if let text { said.append(text) } }

        // Tunnels: states, rule kinds and every validation message.
        for state in [TunnelState.idle, .starting, .running, .stopping, .failed("x")] { collect(state.label) }
        for kind in ForwardRule.Kind.allCases {
            collect(kind.title)
            collect(kind.detail)
            var rule = ForwardRule(kind: kind, port: 0)
            collect(rule.validationError)
            rule.port = 8080
            rule.bindAddress = "a b"
            collect(rule.validationError)
            rule.bindAddress = ""
            rule.targetHost = ""
            collect(rule.validationError)
            rule.targetHost = "a b"
            collect(rule.validationError)
            rule.targetHost = "db"
            rule.targetPort = 0
            collect(rule.validationError)
            collect(kind.summary(of: rule))
        }
        var tunnel = TunnelDefinition()
        tunnel.name = ""
        collect(tunnel.validationError)
        tunnel.name = "db"
        collect(tunnel.validationError)
        tunnel.host = "-oProxyCommand=x"
        collect(tunnel.validationError)
        tunnel.host = "a b"
        collect(tunnel.validationError)
        tunnel.host = "db"
        tunnel.rules = []
        collect(tunnel.validationError)
        tunnel.rules = [ForwardRule(kind: .local, port: 0)]
        collect(tunnel.validationError)

        func line(_ text: String) -> TunnelLogLine { TunnelLogLine(id: 0, date: Date(), text: text, isError: true) }
        let failures: [(String, Int32)] = [
            ("someone@host: Permission denied (publickey).", 255),
            ("Too many authentication failures", 255),
            ("ssh: Could not resolve hostname nope: nodename nor servname provided, or not known", 255),
            ("ssh: connect to host 10.0.0.1 port 22: Connection refused", 255),
            ("ssh: connect to host 10.0.0.2 port 22: No route to host", 255),
            ("ssh: connect to host 10.0.0.3 port 22: Network is unreachable", 255),
            ("ssh: connect to host 10.0.0.4 port 22: Connection timed out", 255),
            ("ssh: connect to host 10.0.0.4 port 22: Operation timed out", 255),
            ("Host key verification failed.", 255),
            ("remote port forwarding failed for listen port 7000", 255),
            ("bind [127.0.0.1]:8080: Address already in use", 255),
            ("cannot listen to port: 8080", 255),
            ("cannot bind: Address already in use", 255),
            ("Timeout, server 10.0.0.5 not responding.", 255),
            ("Connection to 10.0.0.5 closed by remote host.", 255),
            ("client_loop: Connection reset by peer", 255),
            ("packet_write_wait: Broken pipe", 255),
            ("command-line line 0: Bad key syntax", 255),
            ("Host not found in ssh config", 255),
            ("arbitrary failure", 255),
            ("", 0),
            ("", 1),
        ]
        for (text, status) in failures {
            collect(TunnelManager.failureReason(log: text.isEmpty ? [] : [line(text)], status: status))
        }

        for name in ["", ".", "..", ".hidden", "-leading", "a b", String(repeating: "a", count: 201)] {
            collect(KeyNaming.validate(name))
        }
        collect(PublicKeyError.empty.description)
        collect(PublicKeyError.malformed.description)
        collect(PublicKeyError.wrongType("ssh-rsa").description)
        collect(ProcessFailure.launchFailed(command: "ssh", reason: "not found").description)
        collect(ProcessFailure.timedOut(command: "ssh", seconds: 2).description)
        collect(ProcessFailure.failed(command: "ssh", status: 255, stderr: "").description)
        collect(ProcessFailure.failed(command: "ssh", status: 255, stderr: "boom").description)
        for algorithm in KeyAlgorithm.allCases {
            collect(algorithm.title)
            collect(algorithm.detail)
        }

        var request = KeyGenerationRequest()
        request.fileName = ""
        collect(request.validationError)
        request.fileName = "../escape"
        collect(request.validationError)
        request.fileName = "deploy"
        request.passphrase = "a\nb"
        collect(request.validationError)
        request.passphrase = "a"
        request.confirmation = "b"
        collect(request.validationError)
        request.confirmation = "a"
        request.algorithm = .rsa
        request.bits = 1024
        collect(request.validationError)

        // A throwaway ~/.ssh with every kind of problem in it.
        let env = try TestEnvironment()
        defer { env.cleanup() }
        let sshDirectory = env.sshDirectory
        func keygen(_ name: String, _ arguments: [String]) async throws {
            let output = try await TestSupport.sshKeygen(["-q"] + arguments + ["-f", sshDirectory.appendingPathComponent(name).path])
            try #require(output.isSuccess, Comment(rawValue: output.stderr))
        }
        try await keygen("naked_key", ["-t", "ed25519", "-N", ""])
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: sshDirectory.appendingPathComponent("naked_key").path)
        try await keygen("old_rsa", ["-t", "rsa", "-b", "2048", "-N", "pw"])
        try await keygen("orphan_key", ["-t", "ed25519", "-N", "pw"])
        try await keygen("id_ed25519", ["-t", "ed25519", "-N", "pw"])
        try FileManager.default.removeItem(at: sshDirectory.appendingPathComponent("old_rsa.pub"))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-800 * 86_400)],
                                              ofItemAtPath: sshDirectory.appendingPathComponent("orphan_key").path)
        let publicKey = try String(contentsOf: sshDirectory.appendingPathComponent("id_ed25519.pub"), encoding: .utf8)
            .split(separator: " ")
        _ = try env.write("\(publicKey[0]) \(publicKey[1]) lonely\n", named: "lonely.pub", permissions: 0o644)
        // A host that reaches ssh through the vault's agent: the vault-locked finding
        // needs one so its title, detail and evidence are produced.
        let agentSocket = AgentServer.defaultSocketURL(home: env.home).path
        let healthConfig = try env.write("""
        Host web
            HostName web.example.com
            IdentityFile ~/.ssh/naked_key
            IdentityFile ~/.ssh/ghost_key

        Host plain
            HostName plain.example.com
            IdentityAgent \(agentSocket)
        """, named: "health.conf", permissions: 0o644)
        _ = try env.write("Host x\n", named: "config.bak")

        // A config with every kind of parse problem, an Include chain that goes too deep,
        // and one that goes round in circles.
        let config = try env.write(
            "Include missing.conf\nInclude loop.conf\nInclude deep0.conf\nHost\n    Port abc\n    Nonsense yes\nHost ok\n",
            named: "config", permissions: 0o644)
        _ = try env.write("Include config\n", named: "loop.conf")
        for depth in 0...17 {
            _ = try env.write(depth == 17 ? "Host deepest\n" : "Include deep\(depth + 1).conf\n", named: "deep\(depth).conf")
        }

        try FileManager.default.setAttributes([.posixPermissions: 0o775], ofItemAtPath: sshDirectory.path)
        let environment = env.environment()
        let parser = SSHConfigParser()
        let document = parser.parse(primaryFile: config, sshDirectory: sshDirectory, home: env.home)
        for issue in document.issues { collect(issue.message) }
        for block in document.blocks { collect(block.title) }
        let unreadable = parser.parse(primaryFile: sshDirectory, sshDirectory: sshDirectory, home: env.home)
        for issue in unreadable.issues { collect(issue.message) }
        let scan = await KeyScanner(environment: environment).scan()
        for key in scan.records { collect(key.displayName) }
        func keyRecord(_ name: String) throws -> SSHKeyRecord {
            try #require(scan.records.first { $0.name == name }, "the scan must list \(name)")
        }
        func keyRecord(_ name: String, family: String, bits: Int?) -> SSHKeyRecord {
            SSHKeyRecord(id: name, name: name, privateKeyURL: nil, publicKeyURL: nil, certificateURL: nil, format: .openSSH,
                         isEncrypted: nil, permissions: nil, publicKey: nil, familyName: family, bits: bits, fingerprint: nil,
                         comment: "", createdAt: nil, modifiedAt: nil, fileSize: nil)
        }
        collect(keyRecord("mystery", family: "", bits: nil).displayName)

        // The health check over it: as scanned, with a config others could write, with a
        // config ssh refuses to load, and with the agent in its two other states.
        let healthDocument = parser.parse(primaryFile: healthConfig, sshDirectory: sshDirectory, home: env.home)
        let entries = healthDocument.hostEntries(localUser: "me", defaultIdentityFiles: ["~/.ssh/id_ed25519"])
        let knownHosts = KnownHostsParser.parse(text: "web.example.com \(publicKey[0]) \(publicKey[1])\n", file: healthConfig)
        let agentSocketPath = AgentServer.defaultSocketURL(home: environment.homeDirectory).standardizedFileURL.path
        func checkHealth(_ scan: KeyScanResult, config: SSHConfigDocument) {
            let inventory = KeyInventory(scan: scan, defaultIdentityFiles: ["~/.ssh/id_ed25519"], hostEntries: entries, environment: environment)
            let findings = HealthChecker.run(environment: environment, config: config, hostEntries: entries,
                                             inventory: inventory, knownHosts: knownHosts,
                                             vaultLocked: true, agentSocketPath: agentSocketPath)
            for finding in findings {
                collect(finding.title)
                collect(finding.detail)
                said += finding.evidence
                collect(finding.fixCommand)
            }
        }
        for level in HealthFinding.Level.allCases { collect(level.title) }
        checkHealth(scan, config: healthDocument)
        try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: healthConfig.path)
        checkHealth(scan, config: healthDocument)
        checkHealth(scan, config: document)
        var noAgent = scan
        noAgent.agentAvailable = false
        checkHealth(noAgent, config: healthDocument)
        var emptyAgent = scan
        emptyAgent.agentAvailable = true
        emptyAgent.agentIdentities = []
        checkHealth(emptyAgent, config: healthDocument)

        // Key operations. Nothing here touches the real ssh-agent: the two agent calls are
        // refused before any process is started.
        let toolbox = KeyToolbox(environment: environment, askPass: nil)
        func failure(of body: () async throws -> some Any) async -> String? {
            do { _ = try await body(); return nil } catch { return String(describing: error) }
        }
        func mustFail(_ what: String, _ body: () async throws -> some Any) async {
            let message = await failure(of: body)
            #expect(message != nil, Comment(rawValue: "\(what) should have been refused"))
            collect(message)
        }
        let idKey = try keyRecord("id_ed25519")
        let nakedKey = try keyRecord("naked_key")
        let orphanKey = try keyRecord("orphan_key")
        let lonely = try keyRecord("lonely")  // a .pub without a private half is listed under its base name
        let bare = keyRecord("old_rsa", family: "RSA", bits: 2048)
        var fresh = KeyGenerationRequest()
        fresh.fileName = "fresh_key"
        let generated = try await toolbox.generate(fresh)
        #expect(FileManager.default.fileExists(atPath: generated.path))
        await mustFail("generating over an existing key") { try await toolbox.generate(fresh) }
        await mustFail("regenerating an existing .pub") { try await toolbox.regeneratePublicKey(for: idKey) }
        await mustFail("regenerating from a public key") { try await toolbox.regeneratePublicKey(for: lonely) }
        await mustFail("exporting a key without a public half") { try toolbox.exportPublicKey(bare, to: env.root.appendingPathComponent("out.pub")) }
        await mustFail("renaming a public key") { try toolbox.rename(lonely, to: "renamed") }
        await mustFail("renaming onto an existing key") { try toolbox.rename(idKey, to: "orphan_key") }
        await mustFail("changing the passphrase of a public key") { try await toolbox.changePassphrase(for: lonely, old: "", new: "") }
        await mustFail("a passphrase with a newline") { try await toolbox.changePassphrase(for: idKey, old: "a\nb", new: "") }
        await mustFail("the wrong current passphrase") { try await toolbox.changePassphrase(for: orphanKey, old: "wrong", new: "pw2") }
        await mustFail("adding a public key to the agent") { try await toolbox.addToAgent(lonely) }
        await mustFail("removing a key that has no file from the agent") { try await toolbox.removeFromAgent(bare) }
        let outside = env.root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: sshDirectory.appendingPathComponent("orphan_key"), to: outside.appendingPathComponent("orphan_key"))
        try Data("not a key\n".utf8).write(to: outside.appendingPathComponent("notes.txt"))
        await mustFail("importing over an existing key") { try await toolbox.importFiles([outside.appendingPathComponent("orphan_key")]) }
        await mustFail("importing an unrecognised file") { try await toolbox.importFiles([outside.appendingPathComponent("notes.txt")]) }
        collect(PrivateKeyFormat.publicOnly.displayName)
        // A read-only directory makes the move inside rename fail; nothing may be left half-renamed.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: sshDirectory.path)
        let renameFailure = await failure(of: { try toolbox.rename(nakedKey, to: "moved_key") })
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sshDirectory.path)
        #expect(renameFailure != nil)
        #expect(FileManager.default.fileExists(atPath: sshDirectory.appendingPathComponent("naked_key").path))

        // known_hosts: records that cannot be used, and removals that must be refused.
        let knownHostsFile = sshDirectory.appendingPathComponent("known_hosts")
        let unusable = KnownHostsParser.parse(
            text: "@revoked web.example.com\nplain.example.com ssh-ed25519 !!!!\n|1|c2FsdA==|aGFzaA== ssh-ed25519 \(publicKey[1])\n",
            file: knownHostsFile)
        #expect(unusable.count == 3)
        for entry in unusable {
            collect(entry.parseError)
            collect(entry.hostDisplay)
        }
        let text = "web.example.com \(publicKey[0]) \(publicKey[1])\n"
        try Data(text.utf8).write(to: knownHostsFile)
        let shown = KnownHostsParser.parse(text: text, file: knownHostsFile)
        let systemWide = KnownHostsParser.parse(text: text, file: URL(fileURLWithPath: "/etc/ssh/ssh_known_hosts"))
        try Data("changed\n".utf8).write(to: knownHostsFile)
        for entries in [systemWide, shown] {
            do {
                _ = try KnownHostsEditor.remove(entries, backupDirectory: nil)
                Issue.record("removing these entries should have been refused")
            } catch {
                collect(String(describing: error))
            }
        }
        try FileManager.default.removeItem(at: knownHostsFile)
        do {
            _ = try KnownHostsEditor.remove(shown, backupDirectory: nil)
            Issue.record("removing entries of a deleted file should have been refused")
        } catch {
            collect(String(describing: error))
        }

        // Files that cannot be written, and an ssh that cannot answer `ssh -G`.
        do {
            try FileIO.atomicWrite(Data(), to: env.dataDirectory.appendingPathComponent(String(repeating: "a", count: 300)))
            Issue.record("a 300-character file name should not be writable")
        } catch {
            collect(String(describing: error))
        }
        do {
            try FileIO.atomicWrite(Data(), to: env.dataDirectory)
            Issue.record("writing over a directory should fail")
        } catch {
            collect(String(describing: error))
        }
        do {
            _ = try await EffectiveConfigResolver.fetch(ssh: URL(fileURLWithPath: "/usr/bin/false"), configPath: nil, alias: "ok")
            Issue.record("/bin/false should not answer ssh -G")
        } catch {
            collect(String(describing: error))
        }

        // Managed hosts: the form's validation, then the file itself.
        var hostDraft = HostDraft()
        collect(hostDraft.structuralError())
        hostDraft.alias = "-x"
        collect(hostDraft.structuralError())
        hostDraft.alias = "a b"
        collect(hostDraft.structuralError())
        hostDraft.alias = "a*"
        collect(hostDraft.structuralError())
        hostDraft.alias = "."
        collect(hostDraft.structuralError())
        hostDraft.alias = String(repeating: "a", count: 101)
        collect(hostDraft.structuralError())
        hostDraft.alias = "web"
        collect(hostDraft.structuralError())
        hostDraft.hostname = "a b"
        collect(hostDraft.structuralError())
        hostDraft.hostname = "web.example.com"
        hostDraft.port = 0
        collect(hostDraft.structuralError())
        hostDraft.port = 5432
        hostDraft.identity = .disk("a b")
        collect(hostDraft.structuralError())
        hostDraft.identity = .disk("id_key")
        hostDraft.proxyJump = "a\"b"
        collect(hostDraft.structuralError())
        hostDraft.proxyJump = "bastion"
        hostDraft.extraOptions = ["LocalCommand"]
        collect(hostDraft.structuralError())
        hostDraft.extraOptions = ["ServerAliveInterval 30"]
        collect(hostDraft.validationError(existingAliases: ["web"], keyNames: [], jumpAliases: [], excluding: nil))
        hostDraft.identity = .disk("id_key")
        collect(hostDraft.validationError(existingAliases: [], keyNames: ["other_key"], jumpAliases: [], excluding: nil))
        hostDraft.proxyJump = "ghost"
        collect(hostDraft.validationError(existingAliases: [], keyNames: ["id_key"], jumpAliases: [], excluding: nil))
        hostDraft.proxyJump = ""

        let hosts = ManagedHosts(environment: environment)
        try hosts.save(hostDraft, replacing: nil, backupDirectory: env.dataDirectory)
        var second = HostDraft()
        second.alias = "db"
        second.hostname = "db.internal"
        try hosts.save(second, replacing: nil, backupDirectory: nil)
        do {
            try hosts.save(hostDraft, replacing: "nope", backupDirectory: nil)
            Issue.record("editing a host that is not in the file should fail")
        } catch {
            collect(String(describing: error))
        }
        try hosts.remove(alias: "db", backupDirectory: env.dataDirectory)
        do {
            try ManagedHosts(environment: env.environment(configPath: .some(nil)))
                .addInclude(backupDirectory: env.dataDirectory, comment: "x")
            Issue.record("adding an Include line without a config should fail")
        } catch {
            collect(String(describing: error))
        }

        // Vault: setup, wrong password, locked reads, password change, a damaged file.
        let vault = VaultStore(file: env.dataDirectory.appendingPathComponent("probe-vault.bin"), secureItem: nil)
        do {
            try vault.setup(password: "short", modelJSON: Data("{}".utf8), passphrases: [:])
            Issue.record("a short master password should be refused")
        } catch {
            collect(String(describing: error))
        }
        try vault.setup(password: "correct horse", modelJSON: Data("{\"m\":1}".utf8), passphrases: ["fp:x": "pw"])
        try vault.write(modelJSON: Data("{\"m\":2}".utf8), passphrases: ["fp:x": "pw2"], agentKeys: [])
        do { try vault.unlock(password: "nope-nope") } catch { collect(String(describing: error)) }
        try vault.lock()
        do { try vault.read() } catch { collect(String(describing: error)) }
        do { try vault.unlock(password: "nope-nope") } catch { collect(String(describing: error)) }
        try vault.unlock(password: "correct horse")
        #expect(try vault.read().model == Data("{\"m\":2}".utf8))
        try vault.setAutoLock(minutes: 5)
        try vault.changeMasterPassword(current: "correct horse", new: "another pass")
        do { try vault.enableBiometricUnlock() } catch { collect(String(describing: error)) }
        try vault.lock()
        try vault.unlock(password: "another pass")
        try vault.setup(password: "correct horse", modelJSON: Data("{}".utf8), passphrases: [:])
        try vault.lock()
        var corrupt = try Data(contentsOf: vault.file)
        corrupt[corrupt.count - 5] ^= 0xFF
        try Data(corrupt).write(to: vault.file)
        do { try vault.unlock(password: "correct horse") } catch { collect(String(describing: error)) }
        try vault.destroy()
        do {
            try vault.header()
            Issue.record("the header of a destroyed vault should not be readable")
        } catch {
            collect(String(describing: error))
        }

        // A keychain that refuses access is reported as a keychain error.
        let broken = VaultStore(file: env.dataDirectory.appendingPathComponent("broken-vault.bin"),
                                secureItem: BrokenSecureItemStore())
        try broken.setup(password: "correct horse", modelJSON: Data("{}".utf8), passphrases: [:])
        do { try broken.unlockBiometric() } catch { collect(String(describing: error)) }
        do { try broken.enableBiometricUnlock() } catch { collect(String(describing: error)) }
        try broken.destroy()

        // The agent: parser errors, server errors, and a full setup-with-keys round trip.
        do { _ = try SSHPrivateKeyParser.parse(Data("garbage".utf8)) } catch { collect(String(describing: error)) }
        var encryptedContainer = Data("openssh-key-v1\u{0}".utf8)
        encryptedContainer += AgentProtocol.lengthPrefixed(Data("aes256-ctr".utf8))
        encryptedContainer += AgentProtocol.lengthPrefixed(Data("bcrypt".utf8))
        encryptedContainer += AgentProtocol.lengthPrefixed(Data())
        encryptedContainer += Data(AgentProtocol.uint32Bytes(1))
        encryptedContainer += AgentProtocol.lengthPrefixed(Data())
        encryptedContainer += AgentProtocol.lengthPrefixed(Data())
        encryptedContainer += AgentProtocol.lengthPrefixed(Data())
        do { _ = try SSHPrivateKeyParser.parse(encryptedContainer) } catch { collect(String(describing: error)) }
        do { _ = try SSHPrivateKeyParser.parse(Data("openssh-key-v1\u{0}".utf8)) } catch { collect(String(describing: error)) }
        let longSocket = VaultStore(file: env.dataDirectory.appendingPathComponent("vault.bin"), secureItem: nil)
        do {
            let agent = AgentServer(socketURL: URL(fileURLWithPath: "/" + String(repeating: "d/", count: 80) + "agent.sock"))
            try agent.start()
            agent.stop()
            Issue.record("a 160-character socket path should not be bindable")
        } catch {
            collect(String(describing: error))
        }
        let probeKey = try SSHPrivateKeyParser.parse(try ed25519ContainerForProbe().0)
        let record = VaultKeyRecord(name: "probe", privateKeyData: try ed25519ContainerForProbe().0, parsed: probeKey,
                                    originalFileName: "probe", originalPassphrase: nil)
        try vault.setup(password: "correct horse", modelJSON: Data("{}".utf8), passphrases: [:], agentKeys: [record])
        try vault.lock()
        try vault.unlock(password: "correct horse")
        #expect((try vault.read().agentKeys ?? [])?.count == 1)
        collect(AgentKeyError.rsaUnsupported.description)
        collect(AgentKeyError.signingDeclined.description)
        collect(AgentKeyError.rsaImport("reason").description)
        collect(AgentKeyError.malformed.description)
        try vault.destroy()

        do {
            try vault.header()
            Issue.record("the header of a destroyed vault should not be readable")
        } catch {
            collect(String(describing: error))
        }

        // Tunnels whose ssh cannot start, exits at once, and keeps running until stopped.
        var startable = TunnelDefinition()
        startable.name = "t"
        startable.host = "x"
        startable.rules = [ForwardRule(kind: .local, port: TestSupport.freePort())]
        startable.autoReconnect = false
        let missing = TunnelManager(ssh: URL(fileURLWithPath: "/nonexistent/ssh"), askPass: nil, promptHandler: nil)
        missing.configPath = nil
        missing.start(startable)
        #expect(missing.session(for: startable.id).state.isFailure)

        let quick = TunnelManager(ssh: URL(fileURLWithPath: "/usr/bin/false"), askPass: nil, promptHandler: nil)
        quick.configPath = nil
        startable.autoReconnect = true
        quick.start(startable)
        let quickSession = quick.session(for: startable.id)
        for _ in 0..<100 where !quickSession.state.isFailure { try await Task.sleep(nanoseconds: 20_000_000) }
        collect(quickSession.state.failure)
        said += quickSession.log.map(\.text)
        quick.stop(startable.id)
        #expect(quick.activeCount == 0)

        let script = env.root.appendingPathComponent("fake-ssh")
        try Data("#!/bin/sh\nexec sleep 30\n".utf8).write(to: script)
        chmod(script.path, 0o755)
        let slow = TunnelManager(ssh: script, askPass: nil, promptHandler: nil)
        slow.configPath = nil
        startable.autoReconnect = false
        slow.start(startable)
        let slowSession = slow.session(for: startable.id)
        slow.stop(startable.id)
        said += slowSession.log.map(\.text)
        for _ in 0..<150 where slowSession.state != .idle { try await Task.sleep(nanoseconds: 20_000_000) }
        #expect(slowSession.state == .idle)

        // Fixture data is ASCII throughout, so any Chinese character here is untranslated UI text.
        #expect(said.count > 150)
        for text in said where Self.containsChinese(text) {
            Issue.record("Still Chinese with English selected: \(text)")
        }

        // A sentence this exercise never produced proves nothing, so account for every one.
        // The exception list is curated by hand: other tests run in parallel and could produce an
        // excepted sentence mid-run, so "reachable" cannot be decided from the observer alone.
        let core = try Set(Self.coreKeys())
        for key in core.subtracting(lookups.keys).subtracting(Self.unreachableHere.keys).sorted() {
            Issue.record("Never produced in English by this test: \(key)")
        }
        for key in Self.unreachableHere.keys.sorted() {
            if !core.contains(key) { Issue.record("Stale exception, the core no longer says it: \(key)") }
        }
    }
}

/// A probe Ed25519 key in an unencrypted openssh-key-v1 container, for agent scenarios.
private func ed25519ContainerForProbe() throws -> (Data, Curve25519.Signing.PublicKey) {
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
    privateSection += AgentProtocol.lengthPrefixed(Data("probe".utf8))
    privateSection += Data([1, 2, 3, 4])
    container += AgentProtocol.lengthPrefixed(privateSection)
    container += AgentProtocol.lengthPrefixed(Data())
    return (container, key.publicKey)
}

/// A secure item store whose every call fails, like a keychain that refuses access.
private final class BrokenSecureItemStore: SecureItemStore {
    struct Broken: Error {}

    func save(_ data: Data) throws { throw Broken() }
    func read(context: LAContext) throws -> Data { throw Broken() }
    func delete() throws { throw Broken() }
    var hasItem: Bool { false }
}

/// Collects the keys looked up while it is attached to `Localized`.
private final class LookupRecorder {
    private let lock = NSLock()
    private var seen = Set<String>()

    func record(_ key: String) {
        lock.lock()
        defer { lock.unlock() }
        seen.insert(key)
    }

    var keys: Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return seen
    }
}
