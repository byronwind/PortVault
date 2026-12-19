import Foundation

public struct HealthFinding: Identifiable, Sendable, Equatable {
    public enum Level: Int, Sendable, Comparable, CaseIterable {
        case high = 0
        case medium = 1
        case low = 2
        case info = 3

        public static func < (lhs: Level, rhs: Level) -> Bool { lhs.rawValue < rhs.rawValue }

        public var title: String {
            switch self {
            case .high: return Localized.text("高风险")
            case .medium: return Localized.text("中风险")
            case .low: return Localized.text("低风险")
            case .info: return Localized.text("提示")
            }
        }
    }

    public let id: String
    public let level: Level
    public let title: String
    public let detail: String
    public let evidence: [String]
    /// A command for the user to review and paste into a terminal. Nothing runs by itself.
    public let fixCommand: String?
    public let keyID: String?
    public let hostID: String?

    public init(id: String, level: Level, title: String, detail: String, evidence: [String],
                fixCommand: String? = nil, keyID: String? = nil, hostID: String? = nil) {
        self.id = id
        self.level = level
        self.title = title
        self.detail = detail
        self.evidence = evidence
        self.fixCommand = fixCommand
        self.keyID = keyID
        self.hostID = hostID
    }
}

public struct HealthSummary: Sendable, Equatable {
    public var counts: [HealthFinding.Level: Int] = [:]

    public init(findings: [HealthFinding]) {
        for finding in findings { counts[finding.level, default: 0] += 1 }
    }

    public func count(_ level: HealthFinding.Level) -> Int { counts[level] ?? 0 }
    public var total: Int { counts.values.reduce(0, +) }
}

/// Read-only checks over what the scanners found. Every rule maps to something the user
/// can act on, either in this app or by pasting the suggested command.
public enum HealthChecker {
    /// `vaultLocked` + `agentSocketPath` produce the "vault is locked" finding for hosts that
    /// reach ssh through the vault's agent.
    public static func run(environment: SSHEnvironment, config: SSHConfigDocument, hostEntries: [HostEntry],
                           inventory: KeyInventory, knownHosts: [KnownHostsEntry],
                           vaultLocked: Bool = false, agentSocketPath: String? = nil) -> [HealthFinding] {
        var findings: [HealthFinding] = []
        func add(_ level: HealthFinding.Level, _ id: String, _ title: String, _ detail: String,
                 _ evidence: [String], fix: String? = nil) {
            guard !evidence.isEmpty else { return }
            findings.append(HealthFinding(id: id, level: level, title: title, detail: detail, evidence: evidence, fixCommand: fix))
        }
        func octal(_ value: Int?) -> String { value.map { String(format: "%03o", $0 & 0o777) } ?? "???" }
        func exists(_ raw: String) -> Bool { FileManager.default.fileExists(atPath: environment.absolutePath(raw)) }

        let privateKeys = inventory.records.filter { !$0.isPublicOnly }

        add(.medium, "key-unreadable", Localized.text("有文件无法读取"), Localized.text("~/.ssh 中存在当前用户读不了的文件，未纳入统计。"),
            inventory.scan.unreadable)
        add(.high, "key-no-passphrase", Localized.text("私钥没有口令保护"), Localized.text("文件一旦被复制就能直接登录。建议在“密钥”页为这些私钥设置口令。"),
            privateKeys.filter { $0.isEncrypted == false }.map { "\($0.name) · \($0.displayName)" },
            fix: Localized.text("ssh-keygen -p -f ~/.ssh/<私钥>"))
        add(.high, "key-perm-writable", Localized.text("私钥权限过宽（他人可写）"), Localized.text("ssh 会拒绝这类密钥。可在“密钥”页一键修复为 600。"),
            privateKeys.filter { ($0.permissions ?? 0) & 0o022 != 0 }.map { "\($0.name) · \(octal($0.permissions))" },
            fix: Localized.text("chmod 600 ~/.ssh/<私钥>"))
        add(.medium, "key-perm-readable", Localized.text("私钥权限过宽（他人可读）"), Localized.text("同组或其他用户可以读取私钥。可在“密钥”页一键修复为 600。"),
            privateKeys.filter { ($0.permissions ?? 0) & 0o022 == 0 && ($0.permissions ?? 0) & 0o044 != 0 }
                .map { "\($0.name) · \(octal($0.permissions))" },
            fix: Localized.text("chmod 600 ~/.ssh/<私钥>"))
        add(.high, "key-weak", Localized.text("使用了弱密钥"), Localized.text("DSA 已被 OpenSSH 禁用，RSA 低于 2048 位不再安全。请改用 Ed25519 重新生成并替换。"),
            privateKeys.filter { $0.familyName == "DSA" || ($0.familyName == "RSA" && ($0.bits ?? 0) < 2048) }
                .map { "\($0.name) · \($0.displayName)" },
            fix: Localized.text("ssh-keygen -t ed25519 -a 100 -f ~/.ssh/<新文件名>"))
        add(.medium, "key-rsa-2048", Localized.text("RSA 密钥位数偏低"), Localized.text("2048 位 RSA 仍然可用，但更稳妥的做法是迁移到 Ed25519 或 4096 位。"),
            privateKeys.filter { $0.familyName == "RSA" && ($0.bits ?? 0) >= 2048 && ($0.bits ?? 0) < 3072 }
                .map { "\($0.name) · \($0.displayName)" })
        add(.medium, "key-missing-pub", Localized.text("私钥缺少 .pub 公钥文件"), Localized.text("分发公钥会很不方便。可在“密钥”页重新生成公钥文件。"),
            privateKeys.filter { !$0.hasPublicKeyFile }.map(\.name),
            fix: Localized.text("ssh-keygen -y -f ~/.ssh/<私钥> > ~/.ssh/<私钥>.pub"))
        add(.info, "key-age", Localized.text("密钥超过一年未更换"), Localized.text("按惯例定期轮换可以缩小泄露后的影响范围。"),
            privateKeys.filter { ($0.ageInDays ?? 0) >= 365 }.map { Localized.text("\($0.name) · \($0.ageInDays ?? 0, plural: true) 天") })
        add(.info, "key-unused", Localized.text("未被任何主机使用的私钥"), Localized.text("这些私钥既没有被 IdentityFile 引用，也不是 ssh 默认会尝试的身份。"),
            privateKeys.filter { inventory.isUnused($0) }.map(\.name))

        // IdentityFile values that point at nothing.
        var missingIdentity: [String] = []
        for block in config.blocks {
            for option in block.options where option.keyword == "identityfile" {
                if !exists(option.value) {
                    missingIdentity.append(Localized.text("\(block.title) → \(option.value)（\(URL(fileURLWithPath: option.file).lastPathComponent):\(option.line)）"))
                }
            }
        }
        add(.high, "identityfile-missing", Localized.text("IdentityFile 指向不存在的文件"), Localized.text("使用这些主机时 ssh 不会报配置错误，只会静默跳过该密钥，通常表现为“Permission denied”。"),
            missingIdentity)

        let onDefaults = hostEntries.filter { entry in
            !entry.isPattern && entry.resolved.explicitIdentityFiles.isEmpty && entry.resolved.identityFiles.contains { exists($0) }
        }
        add(.medium, "host-default-identities", Localized.text("主机没有指定专用密钥"), Localized.text("这些主机会依次尝试所有默认身份，可能触发服务器的 MaxAuthTries 限制，也可能用错密钥。由于本应用不修改 ssh config，请手动添加下面的片段。"),
            onDefaults.map(\.alias),
            fix: Localized.text("Host <别名>\n    IdentityFile ~/.ssh/<私钥>\n    IdentitiesOnly yes"))

        if let directory = inventory.scan.directoryPermissions, directory & 0o022 != 0 {
            add(.medium, "ssh-dir-perm", Localized.text("~/.ssh 权限过宽"), Localized.text("~/.ssh 不应被其他用户写入。可在“设置”中一键修复为 700。"),
                ["~/.ssh · \(octal(directory))"], fix: "chmod 700 ~/.ssh")
        }
        if let configPath = config.primaryFile, let permissions = FileIO.permissions(of: configPath) {
            if permissions & 0o022 != 0 {
                add(.medium, "config-perm-writable", Localized.text("ssh config 他人可写"), Localized.text("任何本机用户都能改写你的 ssh 配置。"),
                    ["\(configPath.lastPathComponent) · \(octal(permissions))"], fix: "chmod 600 ~/.ssh/config")
            } else if permissions & 0o044 != 0 {
                add(.low, "config-perm-readable", Localized.text("ssh config 他人可读"), Localized.text("配置里的主机名、跳板路径对其他用户可见。"),
                    ["\(configPath.lastPathComponent) · \(octal(permissions))"], fix: "chmod 600 ~/.ssh/config")
            }
        }
        add(.low, "residue-files", Localized.text("~/.ssh 中有备份残留"), Localized.text("备份文件里往往带有旧的主机列表甚至密钥。确认无用后请删除。"),
            inventory.scan.residueFiles)

        let errors = config.issues.filter { $0.severity == .error }
        add(.medium, "config-parse-error", Localized.text("ssh config 存在无法解析的内容"), Localized.text("ssh 遇到这些行会直接报错退出。"),
            errors.map { issue in
                var text = issue.message
                if let file = issue.file { text = "\(URL(fileURLWithPath: file).lastPathComponent):\(issue.line ?? 0) · \(issue.message)" }
                return text
            })
        add(.low, "config-include-missing", Localized.text("Include 指向不存在的文件"), Localized.text("ssh 会忽略找不到的 Include，但这通常意味着路径写错了。"),
            config.missingIncludes.map { Localized.text("\($0.pattern)（\(URL(fileURLWithPath: $0.file).lastPathComponent):\($0.line)）") })

        let plainKnownHosts = knownHosts.filter { $0.isPlainText && $0.isValid }
        add(.info, "knownhosts-plain", Localized.text("known_hosts 含明文主机名"), Localized.text("明文记录会暴露你连接过的主机。`ssh-keygen -H` 可以就地哈希。"),
            plainKnownHosts.isEmpty ? [] : [Localized.text("\(plainKnownHosts.count, plural: true) 条明文记录")],
            fix: "ssh-keygen -H -f ~/.ssh/known_hosts")

        let unknownHosts = hostEntries.filter { entry in
            guard !entry.isPattern else { return false }
            let host = entry.resolved.hostname
            return !host.isEmpty && !knownHosts.contains { $0.isValid && $0.matches(host: host, port: entry.resolved.port) }
        }
        add(.info, "host-key-unknown", Localized.text("尚未记录 host key 的主机"), Localized.text("首次连接时 ssh 会要求确认指纹。请通过带外渠道核对后再接受，也可以在“Known Hosts”页查看已有记录。"),
            unknownHosts.map(\.alias))

        if vaultLocked, let agentSocketPath {
            let agentHosts = hostEntries.filter { !$0.isPattern && !($0.resolved.first("identityagent") ?? "").isEmpty }
                .filter { entry in
                    // first(), not all(): the socket path contains spaces, and all() splits on whitespace.
                    guard let value = entry.resolved.first("identityagent") else { return false }
                    return environment.absolutePath(value.trimmingCharacters(in: .whitespaces)) == agentSocketPath
                }
            if !agentHosts.isEmpty {
                add(.info, "vault-locked-agent", Localized.text("保险库已锁定"), Localized.text("这些主机通过 PortVault 的 agent 认证，解锁 PortVault 后才能连接。"),
                    agentHosts.map(\.alias))
            }
        }
        if !inventory.scan.agentAvailable {
            add(.info, "agent-unavailable", Localized.text("ssh-agent 不可用"), Localized.text("带口令的私钥每次连接都需要手动输入。macOS 自带 ssh-agent，可检查 SSH_AUTH_SOCK 或重新登录。"),
                [Localized.text("当前环境变量：\(ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"] ?? Localized.text("未设置"))")],
                fix: Localized.text("ssh-add --apple-use-keychain ~/.ssh/<私钥>"))
        } else if inventory.scan.agentIdentities.isEmpty {
            add(.info, "agent-empty", Localized.text("ssh-agent 中没有已加载的身份"), Localized.text("把常用私钥加入 agent 并存入钥匙串后，带口令的密钥也能免输连接。"),
                [Localized.text("ssh-add -l 没有返回任何身份")],
                fix: Localized.text("ssh-add --apple-use-keychain ~/.ssh/<私钥>"))
        }

        return findings.sorted { lhs, rhs in
            lhs.level != rhs.level ? lhs.level < rhs.level : lhs.id < rhs.id
        }
    }
}
