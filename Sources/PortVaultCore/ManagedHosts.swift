import Foundation

/// Hosts added in the app live in one config file that PortVault owns:
/// `~/.ssh/config.d/portvault.conf`. OpenSSH only reads it through a single `Include` line in
/// `~/.ssh/config`; the app adds that line once, after the user confirms, and keeps a backup.
/// Everything else in `~/.ssh/config` is never touched.
public struct ManagedHosts: Sendable {
    public static let directoryName = "config.d"
    public static let fileName = "portvault.conf"

    public let file: URL
    public let primaryConfig: URL?
    public let home: URL
    public let sshDirectory: URL

    public init(environment: SSHEnvironment) {
        sshDirectory = environment.sshDirectory
        home = environment.homeDirectory
        primaryConfig = environment.configPath
        file = environment.sshDirectory
            .appendingPathComponent(Self.directoryName, isDirectory: true)
            .appendingPathComponent(Self.fileName)
    }

    /// The `Include` line for the main config: `~`-relative when the file lives in the home
    /// directory (the usual case), absolute otherwise (a custom `--ssh-dir`).
    public var includeLine: String {
        "Include " + Self.displayPath(file.standardizedFileURL.path, home: home.standardizedFileURL.path)
    }

    /// True when ssh would already read the file: an `Include` in the main config resolves to
    /// it — either because the file exists and was parsed, or because a glob would match it.
    public func isIncluded(in document: SSHConfigDocument) -> Bool {
        let target = file.standardizedFileURL.path
        if document.files.contains(where: { $0.standardizedFileURL.path == target }) { return true }
        for node in document.nodes {
            if case .include(let info) = node, patternCovers(info.pattern, target: target) { return true }
        }
        return false
    }

    /// Prepends the `Include` line to the main config. No-op when it is already there. The
    /// previous content is copied into `backupDirectory` first, and a symlinked `~/.ssh/config`
    /// (as dotfile managers set it up) is written through to its target.
    public func addInclude(backupDirectory: URL, comment: String) throws {
        guard let primary = primaryConfig else { throw UserFacingError(Localized.text("没有可用的 ssh config 文件")) }
        let url = primary.resolvingSymlinksInPath()
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let alreadyListed = text.split(separator: "\n", omittingEmptySubsequences: false).contains { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.lowercased().hasPrefix("include") else { return false }
            return SSHConfigParser.tokenize(trimmed).dropFirst()
                .contains { patternCovers(String($0), target: file.standardizedFileURL.path) }
        }
        guard !alreadyListed else { return }
        let permissions = FileIO.permissions(of: url) ?? 0o600
        if let previous = try? Data(contentsOf: url) {
            try FileIO.atomicWrite(previous, to: backupDirectory.appendingPathComponent("config.\(Self.stamp())"), permissions: 0o600)
        }
        let updated = text.isEmpty ? comment + "\n" + includeLine + "\n"
                                   : comment + "\n" + includeLine + "\n\n" + text
        try FileIO.atomicWrite(Data(updated.utf8), to: url, permissions: permissions)
    }

    /// Appends the draft as a new block, or rewrites the block that defined `original`. The
    /// managed file is parsed fresh for each change, so blocks edited outside the app are
    /// preserved; only the touched block changes.
    public func save(_ draft: HostDraft, replacing original: String?, backupDirectory: URL?) throws {
        if let message = draft.structuralError() { throw UserFacingError(message) }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let exists = FileManager.default.fileExists(atPath: file.path)
        var lines: [String]
        if let original {
            let block = try managedBlock(alias: original)
            let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            lines = text.components(separatedBy: "\n")
            guard block.line >= 1, block.endLine >= block.line, block.endLine <= lines.count else {
                throw UserFacingError(Localized.text("\(Self.fileName) 的内容和读取到的不一致，请重新扫描后再试"))
            }
            lines.replaceSubrange(block.line - 1..<block.endLine, with: draft.render(agentSocket: agentSocketOption).split(separator: "\n").map(String.init))
        } else {
            let text = exists ? (try String(contentsOf: file, encoding: .utf8)) : Self.header
            lines = text.components(separatedBy: "\n")
            while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
            if !lines.isEmpty { lines.append("") }
            lines += draft.render(agentSocket: agentSocketOption).split(separator: "\n").map(String.init)
        }
        try write(lines.joined(separator: "\n") + "\n", backupDirectory: backupDirectory, hadFile: exists)
    }

    /// The vault agent's socket in config form: `"~/Library/…"` when under the home directory.
    var agentSocketOption: String {
        let display = Self.displayPath(AgentServer.defaultSocketURL(home: home).standardizedFileURL.path,
                                       home: home.standardizedFileURL.path)
        return "\"\(display)\""
    }

    /// Removes the block that defined `alias`. The file is backed up first.
    public func remove(alias: String, backupDirectory: URL?) throws {
        let block = try managedBlock(alias: alias)
        let text = try String(contentsOf: file, encoding: .utf8)
        var lines = text.components(separatedBy: "\n")
        guard block.line >= 1, block.endLine >= block.line, block.endLine <= lines.count else {
            throw UserFacingError(Localized.text("\(Self.fileName) 的内容和读取到的不一致，请重新扫描后再试"))
        }
        lines.removeSubrange(block.line - 1..<block.endLine)
        var cleaned: [String] = []
        for line in lines {
            if line.trimmingCharacters(in: .whitespaces).isEmpty, cleaned.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { continue }
            cleaned.append(line)
        }
        try write(cleaned.joined(separator: "\n") + "\n", backupDirectory: backupDirectory, hadFile: true)
    }

    /// Reads a simple `Host` block back into the form: one pattern, no wildcards. Blocks the
    /// form cannot represent return nil (they can still be removed or edited by hand).
    public func draft(for block: SSHConfigBlock) -> HostDraft? {
        guard block.kind == .host, block.patterns.count == 1 else { return nil }
        let pattern = block.patterns[0]
        guard !pattern.contains("*") && !pattern.contains("?") && !pattern.contains("!") else { return nil }
        var draft = HostDraft()
        draft.alias = pattern
        var extras: [String] = []
        var hasIdentity = false
        for option in block.options {
            switch option.keyword {
            case "hostname": draft.hostname = option.value
            case "user": draft.user = option.value
            case "port": draft.port = Int(option.value)
            case "proxyjump": draft.proxyJump = option.value.lowercased() == "none" ? "" : option.value
            case "identityfile":
                if !hasIdentity, let name = keyName(in: option.value) {
                    draft.identity = .disk(name)
                    hasIdentity = true
                } else {
                    extras.append(option.raw)
                }
            case "identityagent":
                if !hasIdentity {
                    draft.identity = .agent
                    hasIdentity = true
                } else {
                    extras.append(option.raw)
                }
            case "identitiesonly":
                if !(option.value.lowercased() == "yes" && hasIdentity) { extras.append(option.raw) }
            default:
                extras.append(option.raw)
            }
        }
        draft.extraOptions = extras
        return draft
    }

    // MARK: - Details

    private func managedBlock(alias: String) throws -> SSHConfigBlock {
        let document = SSHConfigParser().parse(primaryFile: file, sshDirectory: sshDirectory, home: home)
        guard let block = document.blocks.first(where: {
            $0.kind == .host && $0.patterns.contains { $0.caseInsensitiveCompare(alias) == .orderedSame }
        }) else {
            throw UserFacingError(Localized.text("\(Self.fileName) 里没有主机 \(alias)，可能被其他程序改过了"))
        }
        return block
    }

    private func write(_ text: String, backupDirectory: URL?, hadFile: Bool) throws {
        if hadFile, let backupDirectory, let previous = try? Data(contentsOf: file) {
            try FileIO.atomicWrite(previous, to: backupDirectory.appendingPathComponent("\(Self.fileName).\(Self.stamp())"), permissions: 0o600)
        }
        try FileIO.atomicWrite(Data(text.utf8), to: file, permissions: 0o600)
    }

    /// The name inside `~/.ssh` when the value points there; anything else stays an extra line.
    private func keyName(in value: String) -> String? {
        var path = value.trimmingCharacters(in: .whitespaces)
        if path.hasPrefix("~/") {
            path = home.path + path.dropFirst(1)
        } else if !path.hasPrefix("/") {
            path = sshDirectory.appendingPathComponent(path).path
        }
        let directory = (path as NSString).deletingLastPathComponent
        guard directory == sshDirectory.standardizedFileURL.path else { return nil }
        return (path as NSString).lastPathComponent
    }

    /// Whether an `Include` pattern would load the file, with the same tilde / relative rules
    /// the parser applies; globs are tested with fnmatch, so it also works for files that do
    /// not exist yet.
    private func patternCovers(_ raw: String, target: String) -> Bool {
        var pattern = raw.trimmingCharacters(in: .whitespaces)
        guard !pattern.isEmpty else { return false }
        if pattern == "~" || pattern.hasPrefix("~/") || pattern.hasPrefix("%d") {
            pattern = home.path + pattern.dropFirst(pattern.hasPrefix("~") ? 1 : 2)
        } else if !pattern.hasPrefix("/") {
            pattern = sshDirectory.appendingPathComponent(pattern).path
        }
        pattern = pattern.replacingOccurrences(of: "%h", with: localHostName())
        if !pattern.contains("*") && !pattern.contains("?") && !pattern.contains("[") {
            return URL(fileURLWithPath: pattern).standardizedFileURL.path == target
        }
        return fnmatch(pattern, target, FNM_PATHNAME) == 0
    }

    static func displayPath(_ path: String, home: String) -> String {
        let homePrefix = home + "/"
        return path.hasPrefix(homePrefix) ? "~/" + String(path.dropFirst(homePrefix.count)) : path
    }

    static func quotedValue(_ value: String) -> String {
        value.contains(where: { $0.isWhitespace || $0 == "#" || $0 == "\"" }) ? "\"\(value)\"" : value
    }

    private static func stamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return formatter.string(from: Date())
    }

    static var header: String {
        [
            Localized.text("# 由 PortVault 管理：在应用里新建的主机都写在这个文件里。"),
            Localized.text("# ssh 通过 ~/.ssh/config 里的一行 Include 读取它；删掉那一行即可停用。"),
            Localized.text("# 手动编辑完全可以，PortVault 会按文件里的最新内容显示。"),
            "",
        ].joined(separator: "\n")
    }
}

/// Where a host gets its key: ssh's default identities, a key file in ~/.ssh, or the vault
/// agent (an `IdentityAgent` line pointing at PortVault's socket).
public enum HostKeyReference: Sendable, Equatable, Hashable {
    case none
    case disk(String)   // a private key's file name inside ~/.ssh
    case agent          // whatever the vault's agent currently offers
}

/// What the new / edit host form collects. Rendering and validation live here so that a saved
/// block and a read-back block agree.
public struct HostDraft: Sendable, Equatable {
    public var alias: String = ""
    public var hostname: String = ""
    public var user: String = ""
    public var port: Int?
    public var identity: HostKeyReference = .none
    public var proxyJump: String = ""
    /// Written verbatim, one `keyword value` per line: everything the form does not model.
    public var extraOptions: [String] = []
    /// PortVault metadata (tags in its own store), never written to the config.
    public var tags: [String] = []

    public init() {}

    /// Turns `user@host` typed into the hostname field into separate user and hostname.
    public mutating func splitUserFromHostname() {
        let host = hostname.trimmingCharacters(in: .whitespaces)
        guard let at = host.firstIndex(of: "@"), host.count > 1 else { return }
        let candidate = String(host[..<at])
        let rest = String(host[host.index(after: at)...])
        guard !candidate.isEmpty, !rest.isEmpty else { return }
        if user.isEmpty { user = candidate }
        hostname = rest
    }

    /// Problems with the values themselves, independent of what is on disk.
    public func structuralError() -> String? {
        let alias = alias.trimmingCharacters(in: .whitespaces)
        if alias.isEmpty { return Localized.text("请填写主机别名") }
        if alias.count > 100 { return Localized.text("别名过长") }
        if alias.contains(where: { $0.isWhitespace || $0 == "\"" || $0 == "'" || $0 == "#" || $0 == "\\" }) {
            return Localized.text("别名不能包含空格或引号")
        }
        if alias.hasPrefix("-") { return Localized.text("别名不能以减号开头") }
        if alias == "." || alias == ".." { return Localized.text("别名无效") }
        if alias.contains("*") || alias.contains("?") { return Localized.text("别名里不能用通配符，那是一条规则而不是一台主机") }
        let host = hostname.trimmingCharacters(in: .whitespaces)
        if host.isEmpty { return Localized.text("请填写主机名") }
        if host.contains(where: { $0.isWhitespace || $0 == "\"" || $0 == "'" || $0 == "\\" }) {
            return Localized.text("主机名不能包含空格或引号")
        }
        if let port, !(1...65535).contains(port) { return Localized.text("端口须在 1–65535 之间") }
        if case .disk(let key) = identity, key.contains(where: { $0.isWhitespace }) {
            return Localized.text("密钥文件名不能包含空格")
        }
        if !proxyJump.isEmpty && proxyJump.contains(where: { $0 == "\"" || $0 == "'" }) {
            return Localized.text("跳板机不能包含引号")
        }
        for extra in extraOptions {
            let trimmed = extra.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            let tokens = trimmed.split(maxSplits: 1, omittingEmptySubsequences: false, whereSeparator: { $0 == " " || $0 == "\t" })
            guard let keyword = tokens.first, !keyword.isEmpty, keyword.allSatisfy({ $0.isLetter }),
                  tokens.count == 2, !tokens[1].trimmingCharacters(in: .whitespaces).isEmpty else {
                return Localized.text("额外选项须写成“选项 值”两列：\(trimmed)")
            }
        }
        return nil
    }

    /// Also checks the draft against the parsed config and the key inventory. `excluding` is
    /// the alias being edited, so a host does not collide with itself.
    public func validationError(existingAliases: Set<String>, keyNames: Set<String>, jumpAliases: Set<String>, excluding: String?) -> String? {
        if let structural = structuralError() { return structural }
        let key = alias.trimmingCharacters(in: .whitespaces).lowercased()
        if key != excluding?.lowercased(), existingAliases.contains(key) {
            return Localized.text("已有同名主机 \(alias)")
        }
        if case .disk(let key) = identity, !keyNames.contains(key) {
            return Localized.text("~/.ssh 里没有密钥 \(key)")
        }
        if !proxyJump.isEmpty {
            let hops = proxyJump.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map { hop -> String in
                let withoutUser = hop.contains("@") ? String(hop.split(separator: "@").last ?? "") : String(hop)
                return withoutUser.lowercased()
            }
            if hops.contains(where: { !$0.isEmpty && $0.lowercased() != "none" && !jumpAliases.contains($0) }) {
                return Localized.text("跳板机 \(proxyJump) 不在 ssh config 里")
            }
        }
        return nil
    }

    /// The block's config text. Port 22 is ssh's default and left out. `agentSocket` is the
    /// display form of the vault agent's socket (quoted), needed for the `.agent` reference.
    public func render(agentSocket: String? = nil) -> String {
        var lines = ["Host \(alias.trimmingCharacters(in: .whitespaces))"]
        func add(_ keyword: String, _ value: String) { lines.append("    \(keyword) \(value)") }
        add("HostName", hostname.trimmingCharacters(in: .whitespaces))
        let user = user.trimmingCharacters(in: .whitespaces)
        if !user.isEmpty { add("User", user) }
        if let port, port != 22 { add("Port", String(port)) }
        switch identity {
        case .none:
            break
        case .disk(let key):
            add("IdentityFile", ManagedHosts.quotedValue("~/.ssh/" + key))
            add("IdentitiesOnly", "yes")
        case .agent:
            // No IdentitiesOnly here: it would filter agent keys that don't match an
            // IdentityFile, and with only IdentityAgent configured that drops them all.
            if let socket = agentSocket {
                add("IdentityAgent", "\"\(socket)\"")
            }
        }
        let jump = proxyJump.trimmingCharacters(in: .whitespaces)
        if !jump.isEmpty { add("ProxyJump", jump) }
        for extra in extraOptions {
            let trimmed = extra.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { lines.append("    " + trimmed) }
        }
        return lines.joined(separator: "\n")
    }
}
