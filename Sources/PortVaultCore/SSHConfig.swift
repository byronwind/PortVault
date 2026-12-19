import Foundation

// MARK: - Pattern matching (ssh semantics)

/// Case-insensitive wildcard match where `*` matches any run of characters and `?` exactly one.
public func sshPatternMatches(_ pattern: String, _ value: String) -> Bool {
    let p = Array(pattern.lowercased())
    let v = Array(value.lowercased())
    var pi = 0
    var vi = 0
    var starIndex = -1
    var starValueIndex = 0
    while vi < v.count {
        if pi < p.count && (p[pi] == "?" || p[pi] == v[vi]) {
            pi += 1
            vi += 1
        } else if pi < p.count && p[pi] == "*" {
            starIndex = pi
            starValueIndex = vi
            pi += 1
        } else if starIndex != -1 {
            pi = starIndex + 1
            starValueIndex += 1
            vi = starValueIndex
        } else {
            return false
        }
    }
    while pi < p.count && p[pi] == "*" { pi += 1 }
    return pi == p.count
}

public enum PatternListResult: Sendable, Equatable {
    case matched
    case notMatched
    case negated
}

/// Evaluates a ssh pattern list: the first pattern that matches decides, `!` negates.
public func sshPatternListMatches(_ patterns: [String], _ value: String) -> PatternListResult {
    for pattern in patterns {
        let trimmed = pattern.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { continue }
        if trimmed.hasPrefix("!") {
            if sshPatternMatches(String(trimmed.dropFirst()), value) { return .negated }
        } else if sshPatternMatches(trimmed, value) {
            return .matched
        }
    }
    return .notMatched
}

/// Host patterns may be separated by whitespace or commas.
public func splitPatternList(_ text: String) -> [String] {
    text.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
}

// MARK: - Model

public struct SSHConfigIssue: Sendable, Equatable, Identifiable {
    public enum Severity: String, Sendable { case info, warning, error }

    public let id: String
    public let severity: Severity
    public let file: String?
    public let line: Int?
    public let message: String
}

public struct SSHConfigHeader: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case host, match }

    public let kind: Kind
    public let patterns: [String]
    public let raw: String
    public let file: String
    public let line: Int
}

public struct SSHConfigOption: Sendable, Equatable, Identifiable {
    public var id: String { "\(file):\(line)" }

    public let keyword: String        // lowercased
    public let arguments: [String]
    public let raw: String
    public let comment: String?       // comment lines directly above this option
    public let file: String
    public let line: Int

    public var value: String { arguments.joined(separator: " ") }
}

public struct SSHConfigComment: Sendable, Equatable {
    public let text: String
    public let file: String
    public let line: Int
}

public struct SSHConfigInclude: Sendable, Equatable {
    public let pattern: String
    public let file: String
    public let line: Int
    public let resolvedFiles: [URL]

    public var isMissing: Bool { resolvedFiles.isEmpty }
}

public enum SSHConfigNode: Sendable, Equatable {
    case header(SSHConfigHeader)
    case option(SSHConfigOption)
    case comment(SSHConfigComment)
    case include(SSHConfigInclude)
}

/// A `Host`/`Match` section (or the implicit section before the first one).
public struct SSHConfigBlock: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable { case global, host, match }

    public let id: Int
    public let kind: Kind
    public let patterns: [String]
    public let leadingComment: String?
    public let file: String
    public let line: Int            // 0 for the global block
    public var options: [SSHConfigOption]
    public var endLine: Int

    public var title: String {
        switch kind {
        case .global: return Localized.text("全局")
        case .host: return "Host " + patterns.joined(separator: " ")
        case .match: return "Match " + patterns.joined(separator: " ")
        }
    }

    /// `Host *` style blocks that apply to every connection.
    public var isCatchAll: Bool {
        kind == .host && patterns.contains { $0.trimmingCharacters(in: .whitespaces) == "*" }
    }
}

public struct SSHConfigDocument: Sendable, Equatable {
    public let primaryFile: URL?
    public let files: [URL]              // every file that was read, in evaluation order
    public let nodes: [SSHConfigNode]    // flattened, Includes expanded, in evaluation order
    public let blocks: [SSHConfigBlock]
    public let issues: [SSHConfigIssue]
    public let loadedAt: Date

    public init(primaryFile: URL?, files: [URL], nodes: [SSHConfigNode], blocks: [SSHConfigBlock], issues: [SSHConfigIssue], loadedAt: Date = Date()) {
        self.primaryFile = primaryFile
        self.files = files
        self.nodes = nodes
        self.blocks = blocks
        self.issues = issues
        self.loadedAt = loadedAt
    }

    public static let empty = SSHConfigDocument(primaryFile: nil, files: [], nodes: [], blocks: [], issues: [], loadedAt: .distantPast)

    public var isEmpty: Bool { blocks.isEmpty && nodes.isEmpty }

    public func block(id: Int) -> SSHConfigBlock? { blocks.first { $0.id == id } }

    /// Includes that point at nothing, which ssh silently ignores but usually means a typo.
    public var missingIncludes: [SSHConfigInclude] {
        nodes.compactMap { if case .include(let info) = $0, info.isMissing { return info } else { return nil } }
    }
}

// MARK: - Resolution

/// The values ssh would derive for an alias from the parsed config alone.
/// `Match exec` cannot be evaluated without running commands, so ``hasUnevaluatedMatch`` flags results that should be confirmed with `ssh -G`.
public struct ResolvedHost: Sendable, Equatable {
    public var alias: String
    public var hostname: String
    public var user: String
    public var port: Int
    public var proxyJump: String?
    public var proxyCommand: String?
    public var explicitIdentityFiles: [String]
    public var certificateFiles: [String]
    public var defaultIdentityFiles: [String]
    public var localForwards: [String]
    public var remoteForwards: [String]
    public var dynamicForwards: [String]
    public var userKnownHostsFiles: [String]
    public var serverAliveInterval: Int?
    public var identitiesOnly: Bool
    /// Every option that matched: keyword -> the raw value of each occurrence, in config order.
    public var values: [String: [String]]
    public var matchedBlockIDs: [Int]
    public var hasUnevaluatedMatch: Bool

    public var identityFiles: [String] { explicitIdentityFiles.isEmpty ? defaultIdentityFiles : explicitIdentityFiles }

    public func first(_ keyword: String) -> String? { values[keyword]?.first }
    public func all(_ keyword: String) -> [String] {
        (values[keyword] ?? []).flatMap { $0.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init) }
    }

    /// Hops ordered from this Mac outwards, ending with the target itself.
    public func hopNames() -> [String] {
        guard let proxyJump, !proxyJump.isEmpty, proxyJump.lowercased() != "none" else { return [alias] }
        let hops = proxyJump.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
        return hops + [alias]
    }
}

public struct HostEntry: Identifiable, Sendable, Equatable {
    public let id: String
    public let alias: String            // connectable alias, or the wildcard patterns for rule entries
    public let isPattern: Bool
    public let blockID: Int             // first block declaring this alias
    public let patterns: [String]       // every pattern of that block
    public let comment: String?
    public let file: String
    public let line: Int
    public let resolved: ResolvedHost

    /// True when this entry configures a key for a code-hosting service (GitHub, GitLab,
    /// Bitbucket…) rather than a machine the user can SSH into for a shell.
    public var isCodeHosting: Bool {
        let host = resolved.hostname.lowercased()
        let user = resolved.user.lowercased()
        let domains: Set<String> = ["github.com", "gitlab.com", "bitbucket.org", "codeberg.org",
                                     "git.sr.ht", "ssh.dev.azure.com", "vs-ssh.visualstudio.com"]
        if domains.contains(host) { return true }
        // Subdomains: ssh.github.com, altssh.gitlab.com, github.example.com…
        let parts = host.split(separator: ".")
        if parts.count >= 2, domains.contains(parts.suffix(2).joined(separator: ".")) { return true }
        if parts.count >= 3, domains.contains(parts.suffix(3).joined(separator: ".")) { return true }
        // The service account user is the strongest signal.
        if user == "git" || user == "gitlab" || user == "hg" { return true }
        return false
    }

    /// A short label for the code-hosting service, or nil for regular hosts.
    public var codeHostingLabel: String? {
        guard isCodeHosting else { return nil }
        let host = resolved.hostname.lowercased()
        if host.contains("github") { return "GitHub" }
        if host.contains("gitlab") { return "GitLab" }
        if host.contains("bitbucket") { return "Bitbucket" }
        if host.contains("codeberg") { return "Codeberg" }
        if host.contains("azure") || host.contains("visualstudio") { return "Azure DevOps" }
        if host.contains("sourceforge") { return "SourceForge" }
        if host.contains("sr.ht") { return "sourcehut" }
        return nil
    }

    /// For wildcard rules: a concrete name that matches, used for `ssh -G` and display.
    public var sampleName: String {
        guard isPattern, let first = patterns.first else { return alias }
        return first.replacingOccurrences(of: "*", with: "x").replacingOccurrences(of: "?", with: "x")
    }
}

private let accumulatingKeywords: Set<String> = [
    "identityfile", "certificatefile", "localforward", "remoteforward", "dynamicforward",
    "sendenv", "setenv", "userknownhostsfile", "globalknownhostsfile", "permitremoteopen", "ignoreunknown",
]

public let defaultKnownHostsFiles = ["~/.ssh/known_hosts", "/etc/ssh/ssh_known_hosts"]

extension SSHConfigDocument {
    public static let defaultIdentityFileNames = ["id_rsa", "id_ecdsa", "id_ecdsa_sk", "id_ed25519", "id_ed25519_sk", "id_xmss", "id_dsa"]

    public func resolve(alias: String, localUser: String, defaultIdentityFiles: [String] = []) -> ResolvedHost {
        var result = ResolvedHost(
            alias: alias, hostname: alias, user: localUser, port: 22, proxyJump: nil, proxyCommand: nil,
            explicitIdentityFiles: [], certificateFiles: [], defaultIdentityFiles: defaultIdentityFiles,
            localForwards: [], remoteForwards: [], dynamicForwards: [], userKnownHostsFiles: defaultKnownHostsFiles,
            serverAliveInterval: nil, identitiesOnly: false, values: [:], matchedBlockIDs: [], hasUnevaluatedMatch: false
        )
        // hostname and user are refined as soon as the first value shows up, because later
        // `Match host` / `Match user` criteria are tested against them.
        var hostname = alias
        var user = localUser
        for block in blocks {
            let matched: Bool
            switch block.kind {
            case .global:
                matched = true
            case .host:
                matched = sshPatternListMatches(block.patterns, alias) == .matched
            case .match:
                var unevaluated = false
                matched = evaluateMatch(block.patterns, alias: alias, hostname: hostname,
                                        userSoFar: user, localUser: localUser, unevaluated: &unevaluated)
                if unevaluated { result.hasUnevaluatedMatch = true }
            }
            guard matched else { continue }
            result.matchedBlockIDs.append(block.id)
            for option in block.options {
                var occurrences = result.values[option.keyword] ?? []
                if occurrences.isEmpty || accumulatingKeywords.contains(option.keyword) {
                    occurrences.append(option.value)
                    result.values[option.keyword] = occurrences
                }
            }
            if hostname == alias, let value = result.first("hostname"), !value.isEmpty { hostname = value }
            if user == localUser, let value = result.first("user"), !value.isEmpty { user = value }
        }
        result.hostname = hostname
        result.user = user
        if let port = result.first("port"), let number = Int(port) { result.port = number }
        result.proxyJump = result.first("proxyjump")
        result.proxyCommand = result.first("proxycommand")
        result.explicitIdentityFiles = result.values["identityfile"] ?? []
        result.certificateFiles = result.values["certificatefile"] ?? []
        result.localForwards = result.values["localforward"] ?? []
        result.remoteForwards = result.values["remoteforward"] ?? []
        result.dynamicForwards = result.values["dynamicforward"] ?? []
        result.serverAliveInterval = result.first("serveraliveinterval").flatMap { Int($0) }
        result.identitiesOnly = ["yes", "true", "1"].contains(result.first("identitiesonly")?.lowercased() ?? "")
        let known = result.all("userknownhostsfile")
        if !known.isEmpty { result.userKnownHostsFiles = known }
        return result
    }

    /// `Match` criteria: everything ssh can decide without forking a command is honoured,
    /// `exec` is reported as unevaluated (and the block treated as not matching).
    private func evaluateMatch(_ criteria: [String], alias: String, hostname: String, userSoFar: String,
                               localUser: String, unevaluated: inout Bool) -> Bool {
        var index = 0
        var satisfied = false
        while index < criteria.count {
            let name = criteria[index].lowercased()
            index += 1
            var arguments: [String] = []
            while index < criteria.count, !isMatchCriterion(criteria[index]) {
                arguments.append(criteria[index])
                index += 1
            }
            switch name {
            case "all":
                satisfied = true
            case "final", "canonical":
                continue
            case "host":
                let list = splitPatternList(arguments.joined(separator: " "))
                if list.isEmpty { return false }
                satisfied = sshPatternListMatches(list, hostname) == .matched
            case "originalhost":
                let list = splitPatternList(arguments.joined(separator: " "))
                if list.isEmpty { return false }
                satisfied = sshPatternListMatches(list, alias) == .matched
            case "user":
                let list = splitPatternList(arguments.joined(separator: " "))
                if list.isEmpty { return false }
                satisfied = sshPatternListMatches(list, userSoFar) == .matched
            case "localuser":
                let list = splitPatternList(arguments.joined(separator: " "))
                if list.isEmpty { return false }
                satisfied = sshPatternListMatches(list, localUser) == .matched
            case "exec":
                unevaluated = true
                satisfied = false
            default:
                // Unknown criterion: ssh refuses to run at all, so nothing here can match.
                unevaluated = true
                satisfied = false
            }
            if !satisfied { return false }
        }
        return satisfied
    }

    private func isMatchCriterion(_ token: String) -> Bool {
        ["all", "host", "originalhost", "user", "localuser", "final", "canonical", "exec"].contains(token.lowercased())
    }

    /// One entry per connectable alias, plus one entry per block for wildcard patterns.
    public func hostEntries(localUser: String, defaultIdentityFiles: [String] = []) -> [HostEntry] {
        var entries: [HostEntry] = []
        var seen = Set<String>()
        for block in blocks where block.kind == .host {
            let concrete = block.patterns.filter { !$0.hasPrefix("!") && !$0.isEmpty && !$0.contains("*") && !$0.contains("?") }
            let wildcards = block.patterns.filter { !$0.hasPrefix("!") && ($0.contains("*") || $0.contains("?")) }
            for alias in concrete {
                let key = alias.lowercased()
                guard !seen.contains(key) else { continue }
                seen.insert(key)
                entries.append(HostEntry(
                    id: "host:\(key)", alias: alias, isPattern: false, blockID: block.id, patterns: block.patterns,
                    comment: block.leadingComment, file: block.file, line: block.line,
                    resolved: resolve(alias: alias, localUser: localUser, defaultIdentityFiles: defaultIdentityFiles)
                ))
            }
            if !wildcards.isEmpty {
                let first = wildcards[0]
                let sample = first.replacingOccurrences(of: "*", with: "x").replacingOccurrences(of: "?", with: "x")
                entries.append(HostEntry(
                    id: "pattern:\(block.id)", alias: wildcards.joined(separator: " "), isPattern: true, blockID: block.id,
                    patterns: wildcards, comment: block.leadingComment, file: block.file, line: block.line,
                    resolved: resolve(alias: sample, localUser: localUser, defaultIdentityFiles: defaultIdentityFiles)
                ))
            }
        }
        return entries
    }

    /// The full jump route for an alias: each hop may declare its own ProxyJump.
    public func jumpChain(for alias: String, localUser: String, defaultIdentityFiles: [String] = []) -> [String] {
        var chain: [String] = []
        var visited = Set<String>()

        func prepend(_ name: String) {
            let key = name.lowercased()
            guard !visited.contains(key) else { return }
            visited.insert(key)
            let resolved = resolve(alias: name, localUser: localUser, defaultIdentityFiles: defaultIdentityFiles)
            if resolved.proxyJump.map({ !$0.isEmpty && $0.lowercased() != "none" }) == true {
                for hop in resolved.hopNames().dropLast() { prepend(hop) }
            }
            chain.append(name)
        }
        prepend(alias)
        return chain
    }
}

// MARK: - Parser

/// Reads ssh_config files. This parser never writes anything back.
public struct SSHConfigParser: Sendable {
    public init() {}

    public func parse(primaryFile: URL?, sshDirectory: URL, home: URL) -> SSHConfigDocument {
        let collector = Collector(sshDirectory: sshDirectory, home: home)
        if let primaryFile {
            collector.parseFile(primaryFile, depth: 0, ancestors: [])
        }
        return collector.finish(primaryFile: primaryFile)
    }

    /// Splits one configuration line into tokens, honouring double quotes and backslash escapes.
    static func tokenize(_ line: String) -> [String] {
        var tokens: [String] = []
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == " " || c == "\t" || c == "\r" {
                i += 1
                continue
            }
            if c == "#" { break }
            if c == "\"" {
                i += 1
                var token = ""
                while i < chars.count {
                    let ch = chars[i]
                    if ch == "\\" && i + 1 < chars.count {
                        token.append(chars[i + 1])
                        i += 2
                        continue
                    }
                    if ch == "\"" {
                        i += 1
                        break
                    }
                    token.append(ch)
                    i += 1
                }
                tokens.append(token)
            } else {
                var j = i
                while j < chars.count, chars[j] != " ", chars[j] != "\t", chars[j] != "\r" { j += 1 }
                tokens.append(String(chars[i..<j]))
                i = j
            }
        }
        return normalizeEqualsSign(tokens)
    }

    /// `Port=22`, `Port= 22` and `Port = 22` all mean `Port 22`; `SetEnv FOO=bar` stays intact.
    private static func normalizeEqualsSign(_ tokens: [String]) -> [String] {
        guard let first = tokens.first else { return tokens }
        if tokens.count >= 2, tokens[1] == "=" {
            var spaced = tokens
            spaced.remove(at: 1)
            return spaced
        }
        guard let equals = first.firstIndex(of: "=") else { return tokens }
        var result = tokens
        var remainder = String(first[first.index(after: equals)...])
        if remainder.isEmpty, result.count >= 2, result[1].hasPrefix("=") {
            remainder = String(result[1].dropFirst())
            result.remove(at: 1)
        }
        result[0] = String(first[..<equals])
        if !remainder.isEmpty { result.insert(remainder, at: 1) }
        return result
    }
}

private final class Collector {
    let sshDirectory: URL
    let home: URL
    var nodes: [SSHConfigNode] = []
    var blocks: [SSHConfigBlock] = []
    var issues: [SSHConfigIssue] = []
    var files: [URL] = []
    private var pendingComment: [String] = []
    private var currentBlockIndex: Int?
    private var issueCount = 0

    init(sshDirectory: URL, home: URL) {
        self.sshDirectory = sshDirectory
        self.home = home
    }

    func parseFile(_ url: URL, depth: Int, ancestors: Set<String>) {
        let key = url.standardizedFileURL.path
        if depth > 16 {
            addIssue(.error, file: url.path, Localized.text("Include 嵌套超过 16 层，已停止解析"))
            return
        }
        if ancestors.contains(key) {
            addIssue(.error, file: url.path, Localized.text("循环 Include，已跳过"))
            return
        }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            addIssue(.error, file: url.path, Localized.text("无法读取配置文件"))
            return
        }
        files.append(url)
        let chain = ancestors.union([key])
        for (index, rawLine) in text.components(separatedBy: "\n").enumerated() {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            consume(line, number: index + 1, file: url, depth: depth, ancestors: chain)
        }
    }

    private func consume(_ line: String, number: Int, file: URL, depth: Int, ancestors: Set<String>) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            pendingComment = []
            return
        }
        if trimmed.hasPrefix("#") {
            pendingComment.append(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces))
            return
        }
        var tokens = SSHConfigParser.tokenize(line)
        guard let first = tokens.first, !first.isEmpty else { return }
        tokens = [first.lowercased()] + Array(tokens.dropFirst())
        guard tokens.count >= 2 else {
            addIssue(.error, file: file.path, line: number, Localized.text("\(first) 缺少参数"))
            return
        }
        let keyword = tokens[0]
        let arguments = Array(tokens.dropFirst())
        let comment = pendingComment.isEmpty ? nil : pendingComment.joined(separator: "\n")
        pendingComment = []

        switch keyword {
        case "include":
            let pattern = arguments.joined(separator: " ")
            let resolved = resolveInclude(pattern)
            nodes.append(.include(SSHConfigInclude(pattern: pattern, file: file.path, line: number, resolvedFiles: resolved)))
            for included in resolved {
                parseFile(included, depth: depth + 1, ancestors: ancestors)
            }
        case "host", "match":
            let patterns = keyword == "host" ? splitPatternList(arguments.joined(separator: " ")) : arguments
            if patterns.isEmpty {
                addIssue(.error, file: file.path, line: number, Localized.text("\(first) 缺少参数"))
                return
            }
            let kind: SSHConfigHeader.Kind = keyword == "host" ? .host : .match
            nodes.append(.header(SSHConfigHeader(kind: kind, patterns: patterns, raw: trimmed, file: file.path, line: number)))
            let block = SSHConfigBlock(
                id: blocks.count, kind: keyword == "host" ? .host : .match, patterns: patterns, leadingComment: comment,
                file: file.path, line: number, options: [], endLine: number
            )
            blocks.append(block)
            currentBlockIndex = block.id
        default:
            let option = SSHConfigOption(keyword: keyword, arguments: arguments, raw: trimmed, comment: comment, file: file.path, line: number)
            nodes.append(.option(option))
            let index = ensureBlock(file: file)
            blocks[index].options.append(option)
            if number > blocks[index].endLine { blocks[index].endLine = number }
        }
    }

    private func ensureBlock(file: URL) -> Int {
        if let currentBlockIndex { return currentBlockIndex }
        blocks.append(SSHConfigBlock(id: 0, kind: .global, patterns: [], leadingComment: nil, file: file.path, line: 0, options: [], endLine: 0))
        currentBlockIndex = 0
        return 0
    }

    /// ssh resolves relative includes against ~/.ssh for user configuration files.
    private func resolveInclude(_ pattern: String) -> [URL] {
        var expanded = pattern.trimmingCharacters(in: .whitespaces)
        guard !expanded.isEmpty else { return [] }
        if expanded == "~" || expanded.hasPrefix("~/") {
            expanded = home.path + expanded.dropFirst(1)
        } else if expanded.hasPrefix("%d") {
            expanded = home.path + expanded.dropFirst(2)
        } else if !expanded.hasPrefix("/") {
            expanded = sshDirectory.appendingPathComponent(expanded).path
        }
        expanded = expanded.replacingOccurrences(of: "%h", with: localHostName())
        if expanded.contains("*") || expanded.contains("?") {
            return globExpand(expanded)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory), !isDirectory.boolValue else { return [] }
        return [URL(fileURLWithPath: expanded)]
    }

    private func globExpand(_ pattern: String) -> [URL] {
        var result = glob_t()
        defer { globfree(&result) }
        let status = pattern.withCString { glob($0, GLOB_TILDE, nil, &result) }
        guard status == 0 else { return [] }
        var paths: [String] = []
        for index in 0..<Int(result.gl_pathc) {
            if let pointer = result.gl_pathv[index] { paths.append(String(cString: pointer)) }
        }
        var isDirectory: ObjCBool = false
        return paths.sorted().filter {
            FileManager.default.fileExists(atPath: $0, isDirectory: &isDirectory) && !isDirectory.boolValue
        }.map { URL(fileURLWithPath: $0) }
    }

    private func addIssue(_ severity: SSHConfigIssue.Severity, file: String?, line: Int? = nil, _ message: String) {
        issueCount += 1
        issues.append(SSHConfigIssue(id: "issue-\(issueCount)", severity: severity, file: file, line: line, message: message))
    }

    func finish(primaryFile: URL?) -> SSHConfigDocument {
        SSHConfigDocument(primaryFile: primaryFile, files: files, nodes: nodes, blocks: blocks, issues: issues)
    }
}
