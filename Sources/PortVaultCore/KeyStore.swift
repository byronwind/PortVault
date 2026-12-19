import Foundation

// MARK: - Model

public enum PrivateKeyFormat: String, Sendable, Equatable {
    case openSSH
    case pemRSA
    case pemEC
    case pemDSA
    case pkcs8
    case putty
    case secSH
    case publicOnly

    public var displayName: String {
        switch self {
        case .openSSH: return "OpenSSH"
        case .pemRSA: return "PEM · RSA"
        case .pemEC: return "PEM · EC"
        case .pemDSA: return "PEM · DSA"
        case .pkcs8: return "PKCS#8"
        case .putty: return "PuTTY PPK"
        case .secSH: return "ssh.com"
        case .publicOnly: return Localized.text("仅公钥")
        }
    }
}

/// A key file (or a public key on its own). Everything here comes from the public half:
/// the private key file is only sniffed for its header and permissions.
public struct SSHKeyRecord: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let privateKeyURL: URL?
    public let publicKeyURL: URL?
    public let certificateURL: URL?
    public let format: PrivateKeyFormat
    /// nil when it cannot be told without the passphrase (legacy PEM formats).
    public let isEncrypted: Bool?
    public let permissions: Int?
    public let publicKey: PublicKeyInfo?
    public let familyName: String
    public let bits: Int?
    public let fingerprint: String?
    public let comment: String
    public let createdAt: Date?
    public let modifiedAt: Date?
    public let fileSize: Int?

    public init(id: String, name: String, privateKeyURL: URL?, publicKeyURL: URL?, certificateURL: URL?,
                format: PrivateKeyFormat, isEncrypted: Bool?, permissions: Int?, publicKey: PublicKeyInfo?,
                familyName: String, bits: Int?, fingerprint: String?, comment: String,
                createdAt: Date?, modifiedAt: Date?, fileSize: Int?) {
        self.id = id
        self.name = name
        self.privateKeyURL = privateKeyURL
        self.publicKeyURL = publicKeyURL
        self.certificateURL = certificateURL
        self.format = format
        self.isEncrypted = isEncrypted
        self.permissions = permissions
        self.publicKey = publicKey
        self.familyName = familyName
        self.bits = bits
        self.fingerprint = fingerprint
        self.comment = comment
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.fileSize = fileSize
    }

    public var isPublicOnly: Bool { privateKeyURL == nil }
    public var hasPublicKeyFile: Bool { publicKeyURL != nil }
    public var hasCertificate: Bool { certificateURL != nil }

    /// ssh refuses private keys that group or others can read or write.
    public var hasSafePermissions: Bool { permissions.map { $0 & 0o077 == 0 } ?? true }

    public var displayName: String {
        guard bits ?? 0 > 0 else { return familyName.isEmpty ? Localized.text("未知类型") : familyName }
        return ["RSA", "ECDSA", "DSA"].contains(familyName) ? "\(familyName) \(bits!)" : familyName
    }

    public var octalPermissions: String? {
        permissions.map { String(format: "%03o", $0 & 0o777) }
    }

    public var ageInDays: Int? {
        guard let modifiedAt else { return nil }
        return max(0, Int(Date().timeIntervalSince(modifiedAt) / 86400))
    }

    /// `~/.ssh/name`, as a user would type it.
    public var displayPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = (privateKeyURL ?? publicKeyURL)?.path ?? ""
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}

public struct AgentIdentity: Identifiable, Sendable, Equatable, Hashable {
    public let id: String            // SHA256 fingerprint
    public let bits: Int
    public let fingerprint: String
    public let comment: String
    public let familyName: String
}

public struct KeyScanResult: Sendable, Equatable {
    public var records: [SSHKeyRecord] = []
    public var agentIdentities: [AgentIdentity] = []
    public var agentAvailable: Bool = false
    public var agentMessage: String = ""
    /// Files that look like they hold a key but cannot be read.
    public var unreadable: [String] = []
    /// `*.bak` / `*.old` leftovers that should not sit in ~/.ssh.
    public var residueFiles: [String] = []
    public var directoryPermissions: Int?
    public var scannedAt: Date = Date()

    public init() {}
}

/// Keys plus the context needed to explain how they are used.
public struct KeyInventory: Sendable, Equatable {
    public var scan: KeyScanResult
    public var defaultIdentityFiles: [String]
    /// Host aliases that reference the key through IdentityFile / that would try it as a default identity.
    public var explicitUsers: [String: [String]]
    public var defaultUsers: [String: [String]]

    public init(scan: KeyScanResult, defaultIdentityFiles: [String], hostEntries: [HostEntry], environment: SSHEnvironment) {
        self.scan = scan
        self.defaultIdentityFiles = defaultIdentityFiles

        var byPath: [String: String] = [:]      // normalized private key path -> key id
        for record in scan.records {
            guard let url = record.privateKeyURL else { continue }
            byPath[url.standardizedFileURL.path] = record.id
        }
        func key(at path: String) -> String? {
            let expanded = environment.absolutePath(path)
            return byPath[URL(fileURLWithPath: expanded).standardizedFileURL.path]
        }

        var explicit: [String: [String]] = [:]
        var defaults: [String: [String]] = [:]
        for entry in hostEntries where !entry.isPattern {
            let resolved = entry.resolved
            if resolved.explicitIdentityFiles.isEmpty {
                let candidates = resolved.defaultIdentityFiles.isEmpty ? defaultIdentityFiles : resolved.defaultIdentityFiles
                for path in candidates {
                    if let id = key(at: path) { defaults[id, default: []].append(entry.alias) }
                }
            } else {
                for path in resolved.explicitIdentityFiles {
                    if let id = key(at: path) { explicit[id, default: []].append(entry.alias) }
                }
            }
        }
        explicitUsers = explicit
        defaultUsers = defaults
    }

    public var records: [SSHKeyRecord] { scan.records }
    public var fingerprintsInAgent: Set<String> { Set(scan.agentIdentities.map(\.fingerprint)) }

    public func record(id: String) -> SSHKeyRecord? { scan.records.first { $0.id == id } }

    public func isInAgent(_ record: SSHKeyRecord) -> Bool {
        guard let fingerprint = record.fingerprint else { return false }
        return fingerprintsInAgent.contains(fingerprint)
    }

    public func explicitHosts(for record: SSHKeyRecord) -> [String] { explicitUsers[record.id] ?? [] }
    public func defaultHosts(for record: SSHKeyRecord) -> [String] { defaultUsers[record.id] ?? [] }

    /// Not referenced by any host, and not one of the identities ssh tries by default.
    public func isUnused(_ record: SSHKeyRecord) -> Bool {
        explicitHosts(for: record).isEmpty && defaultHosts(for: record).isEmpty
    }
}

// MARK: - Scanning

public struct KeyScanner: Sendable {
    public var environment: SSHEnvironment

    public init(environment: SSHEnvironment) {
        self.environment = environment
    }

    private struct FileFacts {
        let permissions: Int
        let created: Date?
        let modified: Date?
        let size: Int
    }

    public func scan() async -> KeyScanResult {
        var result = KeyScanResult()
        let manager = FileManager.default
        let directory = environment.sshDirectory
        result.directoryPermissions = FileIO.permissions(of: directory)
        guard let names = try? manager.contentsOfDirectory(atPath: directory.path) else {
            return result
        }

        var privateHeaders: [String: (format: PrivateKeyFormat, encrypted: Bool?, embedded: PublicKeyInfo?, family: String)] = [:]
        var publicKeys: [String: PublicKeyInfo] = [:]
        var certificates: Set<String> = []
        var facts: [String: FileFacts] = [:]

        for name in names.sorted() {
            if name.hasPrefix(".") { continue }
            let url = directory.appendingPathComponent(name)
            let isReserved = KeyScanner.isReservedName(name)
            if isReserved {
                if KeyScanner.isResidueName(name) { result.residueFiles.append(name) }
                continue
            }
            guard let values = try? manager.attributesOfItem(atPath: url.path),
                  let type = values[.type] as? FileAttributeType, type == .typeRegular,
                  let permissions = (values[.posixPermissions] as? NSNumber)?.intValue,
                  let size = (values[.size] as? NSNumber)?.intValue else { continue }
            if name.hasSuffix("-cert.pub") {
                certificates.insert(String(name.dropLast("-cert.pub".count)))
                continue
            }
            if name.hasSuffix(".pub") {
                guard let text = try? String(contentsOf: url, encoding: .utf8) else {
                    result.unreadable.append(name)
                    continue
                }
                if let info = try? PublicKeyParser.parse(line: text) {
                    publicKeys[String(name.dropLast(4))] = info
                }
                continue
            }

            let head = FileIO.readPrefix(of: url, count: 8192)
            if head.isEmpty {
                if !manager.isReadableFile(atPath: url.path) { result.unreadable.append(name) }
                continue
            }
            facts[name] = FileFacts(permissions: permissions, created: values[.creationDate] as? Date,
                                    modified: values[.modificationDate] as? Date, size: size)
            switch KeyScanner.sniff(head) {
            case .privateKey(let format, let encrypted, let embedded, let family):
                privateHeaders[name] = (format, encrypted, embedded, family)
            case .publicKey(let info):
                publicKeys[name] = info
            case .unknown:
                break
            }
        }

        for (name, header) in privateHeaders {
            let url = directory.appendingPathComponent(name)
            let publicKeyURL = publicKeys[name] != nil ? directory.appendingPathComponent(name + ".pub") : nil
            let certificateURL = certificates.contains(name) ? directory.appendingPathComponent(name + "-cert.pub") : nil
            let file = facts[name] ?? FileFacts(permissions: 0o600, created: nil, modified: nil, size: 0)

            // Prefer the .pub file, then the public half embedded in OpenSSH-format keys,
            // and only then ask ssh-keygen (which also understands PKCS#8 and PPK).
            let info = publicKeys[name] ?? header.embedded
            let encrypted = header.encrypted
            var summary: PublicKeySummary?
            if info == nil { summary = await describeWithSSHKeygen(url) }
            result.records.append(SSHKeyRecord(
                id: url.path, name: name,
                privateKeyURL: url, publicKeyURL: publicKeyURL, certificateURL: certificateURL,
                format: header.format, isEncrypted: encrypted, permissions: file.permissions,
                publicKey: info, familyName: info?.familyName ?? summary?.family ?? header.family,
                bits: info?.bits ?? summary?.bits, fingerprint: info?.sha256Fingerprint ?? summary?.fingerprint,
                comment: info?.comment ?? summary?.comment ?? "",
                createdAt: file.created, modifiedAt: file.modified, fileSize: file.size
            ))
        }

        for (name, info) in publicKeys where privateHeaders[name] == nil {
            let url = directory.appendingPathComponent(name + ".pub")
            let values = try? manager.attributesOfItem(atPath: url.path)
            result.records.append(SSHKeyRecord(
                id: url.path, name: name, privateKeyURL: nil, publicKeyURL: url, certificateURL: nil,
                format: .publicOnly, isEncrypted: nil,
                permissions: (values?[.posixPermissions] as? NSNumber)?.intValue,
                publicKey: info, familyName: info.familyName, bits: info.bits, fingerprint: info.sha256Fingerprint,
                comment: info.comment, createdAt: values?[.creationDate] as? Date,
                modifiedAt: values?[.modificationDate] as? Date, fileSize: (values?[.size] as? NSNumber)?.intValue
            ))
        }

        result.records.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let agent = await agentIdentities()
        result.agentAvailable = agent.available
        result.agentIdentities = agent.identities
        return result
    }

    /// `ssh-add -l`: fingerprints of every identity the agent currently offers.
    public func agentIdentities() async -> (available: Bool, identities: [AgentIdentity]) {
        guard let output = try? await runProcess(environment.sshAdd, arguments: ["-l"], timeout: 8) else {
            return (false, [])
        }
        if output.isSuccess { return (true, Self.parseAgentList(output.stdout)) }
        if output.status == 1, output.stderr.lowercased().contains("no identities") { return (true, []) }
        return (false, [])
    }

    public static func parseAgentList(_ text: String) -> [AgentIdentity] {
        var identities: [AgentIdentity] = []
        for line in text.split(separator: "\n") {
            guard let described = parseFingerprintLine(String(line)) else { continue }
            identities.append(AgentIdentity(id: described.fingerprint, bits: described.bits, fingerprint: described.fingerprint,
                                            comment: described.comment, familyName: described.family))
        }
        return identities
    }

    private func describeWithSSHKeygen(_ url: URL) async -> PublicKeySummary? {
        guard let output = try? await runProcess(environment.sshKeygen, arguments: ["-l", "-f", url.path], timeout: 10),
              output.isSuccess else { return nil }
        return Self.parseFingerprintLine(output.stdout)
    }

    public struct PublicKeySummary: Sendable, Equatable {
        public let bits: Int
        public let fingerprint: String
        public let comment: String
        public let family: String
    }

    /// Parses `<bits> SHA256:… <comment> (FAMILY)` as printed by ssh-keygen -l and ssh-add -l.
    public static func parseFingerprintLine(_ text: String) -> PublicKeySummary? {
        let pattern = #"^\s*(\d+)\s+(SHA256:[A-Za-z0-9+/=]+|MD5:[0-9a-fA-F:]+)\s+(.*?)\s*\(([A-Za-z0-9@._-]+)\)\s*$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        let nsText = text as NSString
        guard let bits = Int(nsText.substring(with: match.range(at: 1))) else { return nil }
        var comment = nsText.substring(with: match.range(at: 3))
        if comment == "no comment" { comment = "" }
        return PublicKeySummary(bits: bits, fingerprint: nsText.substring(with: match.range(at: 2)),
                                comment: comment, family: nsText.substring(with: match.range(at: 4)))
    }

    // MARK: File classification

    private static let reservedNames: Set<String> = ["config", "authorized_keys", "authorized_keys2", "environment", "rc"]

    /// Files in ~/.ssh that are configuration or authorization data, never keys.
    public static func isReservedName(_ name: String) -> Bool {
        if reservedNames.contains(name) { return true }
        if name.hasPrefix("known_hosts") || name.hasPrefix("config.") || name.hasPrefix("config.bak") { return true }
        return false
    }

    public static func isResidueName(_ name: String) -> Bool {
        name.hasSuffix(".bak") || name.hasSuffix(".old") || name.contains(".bak-") || name.contains(".old-")
    }

    enum Sniff {
        case privateKey(format: PrivateKeyFormat, encrypted: Bool?, embedded: PublicKeyInfo?, family: String)
        case publicKey(PublicKeyInfo)
        case unknown
    }

    /// Looks at the first bytes of a file to tell what kind of key it holds.
    static func sniff(_ data: Data) -> Sniff {
        guard let head = String(data: data.prefix(4000), encoding: .utf8) else { return .unknown }
        if head.hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----") {
            let header = openSSHHeader(data)
            return .privateKey(format: .openSSH, encrypted: header?.encrypted, embedded: header?.publicKey, family: "OpenSSH")
        }
        if head.hasPrefix("-----BEGIN RSA PRIVATE KEY-----") {
            return .privateKey(format: .pemRSA, encrypted: head.contains("ENCRYPTED"), embedded: nil, family: "RSA")
        }
        if head.hasPrefix("-----BEGIN EC PRIVATE KEY-----") {
            return .privateKey(format: .pemEC, encrypted: head.contains("ENCRYPTED"), embedded: nil, family: "ECDSA")
        }
        if head.hasPrefix("-----BEGIN DSA PRIVATE KEY-----") {
            return .privateKey(format: .pemDSA, encrypted: head.contains("ENCRYPTED"), embedded: nil, family: "DSA")
        }
        if head.hasPrefix("-----BEGIN ENCRYPTED PRIVATE KEY-----") {
            return .privateKey(format: .pkcs8, encrypted: true, embedded: nil, family: "PKCS#8")
        }
        if head.hasPrefix("-----BEGIN PRIVATE KEY-----") {
            return .privateKey(format: .pkcs8, encrypted: false, embedded: nil, family: "PKCS#8")
        }
        if head.hasPrefix("PuTTY-User-Key-File") {
            return .privateKey(format: .putty, encrypted: !head.contains("Encryption: none"), embedded: puttyPublicKey(head), family: "PuTTY")
        }
        if head.hasPrefix("---- BEGIN SSH2 ENCRYPTED PRIVATE KEY ----") {
            return .privateKey(format: .secSH, encrypted: nil, embedded: nil, family: "ssh.com")
        }
        if let info = try? PublicKeyParser.parse(line: head) { return .publicKey(info) }
        return .unknown
    }

    /// Reads only the plaintext header of an OpenSSH private key: cipher name (tells whether a
    /// passphrase is set) and the embedded public key. The secret section is never interpreted.
    static func openSSHHeader(_ data: Data) -> (encrypted: Bool, publicKey: PublicKeyInfo?)? {
        guard let text = String(data: data, encoding: .utf8), let firstNewline = text.firstIndex(of: "\n") else { return nil }
        var base64 = ""
        for character in text[text.index(after: firstNewline)...] {
            if character == "\n" || character == "\r" { continue }
            if character == "-" { break }
            base64.append(character)
            if base64.count >= 8192 { break }
        }
        let usable = String(base64.prefix((base64.count / 4) * 4))
        guard let decoded = Data(base64Encoded: usable), !decoded.isEmpty else { return nil }
        var buffer = SSHWireBuffer(decoded)
        guard let magic = try? buffer.readCString(), magic == "openssh-key-v1",
              let cipherData = try? buffer.readString(),
              let _ = try? buffer.readString(),
              let _ = try? buffer.readString(),
              let keyCount = try? buffer.readUInt32(), keyCount >= 1 else { return nil }
        let encrypted = String(decoding: cipherData, as: UTF8.self) != "none"
        var publicKey: PublicKeyInfo?
        if let blob = try? buffer.readString() { publicKey = try? PublicKeyParser.parse(blob: blob) }
        return (encrypted, publicKey)
    }

    static func puttyPublicKey(_ head: String) -> PublicKeyInfo? {
        guard let marker = head.range(of: "Public-Lines: ") else { return nil }
        let rest = head[marker.upperBound...]
        guard let lineEnd = rest.firstIndex(of: "\n"), let count = Int(rest[..<lineEnd].trimmingCharacters(in: .whitespaces)), count > 0 else { return nil }
        let lines = rest[rest.index(after: lineEnd)...].split(separator: "\n", omittingEmptySubsequences: true)
        guard lines.count >= count else { return nil }
        let blob = Data(base64Encoded: lines.prefix(count).joined())
        guard let blob else { return nil }
        return try? PublicKeyParser.parse(blob: blob)
    }
}
