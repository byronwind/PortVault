import CryptoKit
import Foundation

// MARK: - Model

public enum KnownHostsHostField: Sendable, Equatable, Hashable {
    case plain(String)
    case hashed(salt: String, hash: String)
}

/// One line of a known_hosts file.
public struct KnownHostsEntry: Identifiable, Sendable, Equatable, Hashable {
    public let id: String              // "<file>#<line>"
    public let file: URL
    public let lineNumber: Int
    public let raw: String
    public let markers: [String]       // "@cert-authority", "@revoked"
    public let hosts: [KnownHostsHostField]
    public let keyType: String
    public let keyData: String
    public let comment: String
    public let publicKey: PublicKeyInfo?
    public let parseError: String?

    public var isHashed: Bool { hosts.contains { if case .hashed = $0 { return true } else { return false } } }
    public var isPlainText: Bool { !isHashed }
    public var isCertAuthority: Bool { markers.contains("@cert-authority") }
    public var isRevoked: Bool { markers.contains("@revoked") }
    public var fingerprint: String? { publicKey?.sha256Fingerprint }
    public var bits: Int? { publicKey?.bits }
    public var isValid: Bool { parseError == nil }

    /// System-wide files need root to change; the app only displays them.
    public var isReadOnlyFile: Bool { file.path.hasPrefix("/etc/") || file.path.hasPrefix("/private/etc/") }

    /// "host1, *.example.com"; hashed names cannot be shown, so the salt prefix identifies them.
    public var hostDisplay: String {
        hosts.map { field in
            switch field {
            case .plain(let pattern): return pattern
            case .hashed(let salt, _): return Localized.text("已哈希 · ") + salt.prefix(6) + "…"
            }
        }.joined(separator: ", ")
    }

    /// ssh looks names up lowercase, and as `[host]:port` when the port is not 22.
    public func matches(host: String, port: Int) -> Bool {
        let name = (port == 0 || port == 22) ? host.lowercased() : "[\(host.lowercased())]:\(port)"
        for field in hosts {
            switch field {
            case .plain(let pattern):
                if sshPatternMatches(pattern, name) { return true }
            case .hashed(let salt, let hash):
                guard let saltData = Data(base64Encoded: salt), let hashData = Data(base64Encoded: hash) else { continue }
                let mac = HMAC<Insecure.SHA1>.authenticationCode(for: Data(name.utf8), using: SymmetricKey(data: saltData))
                if Data(mac) == hashData { return true }
            }
        }
        return false
    }

    /// Builds the hashed form ssh-keygen -H writes, for tests.
    public static func hash(host: String) -> KnownHostsHostField {
        let salt = Data((0..<20).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
        let mac = HMAC<Insecure.SHA1>.authenticationCode(for: Data(host.utf8), using: SymmetricKey(data: Data(base64Encoded: salt)!))
        return .hashed(salt: salt, hash: Data(mac).base64EncodedString())
    }
}

// MARK: - Parsing

public enum KnownHostsParser {
    public static func parse(text: String, file: URL) -> [KnownHostsEntry] {
        var entries: [KnownHostsEntry] = []
        for (index, rawLine) in text.components(separatedBy: "\n").enumerated() {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            if line.trimmingCharacters(in: .whitespaces).isEmpty || line.hasPrefix("#") { continue }
            let number = index + 1
            var tokens = line.split(separator: " ").map(String.init)
            var markers: [String] = []
            while let first = tokens.first, first.hasPrefix("@") {
                markers.append(first)
                tokens.removeFirst()
            }
            guard tokens.count >= 3 else {
                entries.append(KnownHostsEntry(id: "\(file.path)#\(number)", file: file, lineNumber: number, raw: line,
                                               markers: markers, hosts: [], keyType: "", keyData: "", comment: "",
                                               publicKey: nil, parseError: Localized.text("格式无法识别")))
                continue
            }
            let hostField = tokens[0]
            let keyType = tokens[1]
            let keyData = tokens[2]
            let comment = tokens.dropFirst(3).joined(separator: " ")
            let fields = parseHostField(hostField)
            var publicKey: PublicKeyInfo?
            var problem: String?
            do {
                guard let blob = Data(base64Encoded: keyData, options: []) else { throw PublicKeyError.malformed }
                publicKey = try PublicKeyParser.parse(blob: blob, comment: comment, expectedType: keyType)
            } catch {
                problem = Localized.text("无法解析公钥数据")
            }
            entries.append(KnownHostsEntry(
                id: "\(file.path)#\(number)", file: file, lineNumber: number, raw: line, markers: markers, hosts: fields,
                keyType: keyType, keyData: keyData, comment: comment, publicKey: publicKey, parseError: problem
            ))
        }
        return entries
    }

    /// Hosts are comma separated; each may be a pattern or a `|1|salt|hash` hash (hashes never contain commas).
    static func parseHostField(_ field: String) -> [KnownHostsHostField] {
        field.split(separator: ",").map { substring in
            let text = String(substring)
            if text.hasPrefix("|1|") {
                let parts = text.dropFirst(1).split(separator: "|", maxSplits: 2).map(String.init)
                if parts.count == 3, parts[0] == "1", !parts[1].isEmpty, !parts[2].isEmpty {
                    return .hashed(salt: parts[1], hash: parts[2])
                }
            }
            return .plain(text)
        }
    }
}

// MARK: - Loading and editing

/// A file as it was before entries were removed, kept so the removal can be undone.
public struct KnownHostsRewrite: Sendable, Equatable {
    public let file: URL
    public let previousContent: Data
    public let removedCount: Int
    public let backupURL: URL?
}

public enum KnownHostsEditor {
    public static func load(files: [URL]) -> [KnownHostsEntry] {
        var entries: [KnownHostsEntry] = []
        for file in files {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            entries += KnownHostsParser.parse(text: text, file: file)
        }
        return entries
    }

    /// Removes entries from their files. Every file is rewritten atomically with its original
    /// permissions, and a copy of the previous content is saved next to `backupDirectory`.
    public static func remove(_ entries: [KnownHostsEntry], backupDirectory: URL?) throws -> [KnownHostsRewrite] {
        let writable = entries.filter { !$0.isReadOnlyFile }
        guard !writable.isEmpty else {
            throw UserFacingError(Localized.text("系统级 known_hosts 文件需要管理员权限，本应用只读显示"))
        }
        let byFile = Dictionary(grouping: writable, by: { $0.file.standardizedFileURL.path })
        var rewrites: [KnownHostsRewrite] = []
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let stamp = formatter.string(from: Date())
        for (path, group) in byFile.sorted(by: { $0.key < $1.key }) {
            let file = URL(fileURLWithPath: path)
            guard let previous = try? Data(contentsOf: file), let text = String(data: previous, encoding: .utf8) else {
                throw UserFacingError(Localized.text("无法读取 \(file.lastPathComponent)"))
            }
            var lines = text.components(separatedBy: "\n")
            let removed = Set(group.map(\.lineNumber))
            // Refuse if the file changed since it was displayed: line numbers would no longer line up.
            for entry in group {
                let index = entry.lineNumber - 1
                guard index < lines.count, lines[index] == entry.raw else {
                    throw UserFacingError(Localized.text("\(file.lastPathComponent) 已被其他程序修改，请刷新后重试"))
                }
            }
            lines = lines.enumerated().filter { !removed.contains($0.offset + 1) }.map(\.element)
            let updated = lines.joined(separator: "\n")
            let permissions = FileIO.permissions(of: file) ?? 0o600
            if let backupDirectory {
                let backup = backupDirectory.appendingPathComponent("\(file.lastPathComponent).\(stamp)")
                try FileIO.atomicWrite(previous, to: backup, permissions: 0o600)
                rewrites.append(KnownHostsRewrite(file: file, previousContent: previous, removedCount: group.count, backupURL: backup))
            } else {
                rewrites.append(KnownHostsRewrite(file: file, previousContent: previous, removedCount: group.count, backupURL: nil))
            }
            try FileIO.atomicWrite(Data(updated.utf8), to: file, permissions: permissions)
        }
        return rewrites
    }

    /// Puts a file back exactly as it was before ``remove(_:backupDirectory:)``.
    public static func restore(_ rewrite: KnownHostsRewrite) throws {
        let permissions = FileIO.permissions(of: rewrite.file) ?? 0o600
        try FileIO.atomicWrite(rewrite.previousContent, to: rewrite.file, permissions: permissions)
    }

    /// Writes the full public key line, ready for authorized_keys or known_hosts.
    public static func authorizedKeysLine(_ entry: KnownHostsEntry) -> String {
        entry.keyType + " " + entry.keyData
    }
}
