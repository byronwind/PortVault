import CryptoKit
import Foundation

/// An OpenSSH public key: everything shown about a key derives from this public blob,
/// so the private key material never has to be decrypted or displayed.
public struct PublicKeyInfo: Sendable, Equatable, Hashable {
    public let keyType: String      // wire name, e.g. "ssh-ed25519"
    public let familyName: String   // ssh-keygen style, e.g. "ED25519", "RSA"
    public let bits: Int
    public let comment: String
    public let blob: Data
    public let sha256Fingerprint: String
    public let md5Fingerprint: String

    public var base64: String { blob.base64EncodedString() }

    /// "RSA 4096", "ED25519", "ECDSA 256"
    public var displayName: String {
        ["RSA", "ECDSA", "DSA"].contains(familyName) && bits > 0 ? "\(familyName) \(bits)" : familyName
    }

    /// The exact text that belongs in authorized_keys.
    public var line: String {
        keyType + " " + base64 + (comment.isEmpty ? "" : " " + comment)
    }

    init(keyType: String, familyName: String, bits: Int, comment: String, blob: Data) {
        self.keyType = keyType
        self.familyName = familyName
        self.bits = bits
        self.comment = comment
        self.blob = blob
        let sha = Data(SHA256.hash(data: blob)).base64EncodedString()
        self.sha256Fingerprint = "SHA256:" + sha.replacingOccurrences(of: "=", with: "")
        self.md5Fingerprint = "MD5:" + Insecure.MD5.hash(data: blob).map { String(format: "%02x", $0) }.joined(separator: ":")
    }
}

public enum PublicKeyError: Error, Equatable, CustomStringConvertible {
    case empty
    case malformed
    case wrongType(String)

    public var description: String {
        switch self {
        case .empty: return Localized.text("空内容")
        case .malformed: return Localized.text("不是有效的 OpenSSH 公钥")
        case .wrongType(let type): return Localized.text("公钥类型不匹配：\(type)")
        }
    }
}

public enum PublicKeyParser {
    /// Parses the contents of a `.pub` file (or an authorized_keys line, options included).
    public static func parse(line: String) throws -> PublicKeyInfo {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { throw PublicKeyError.empty }
        let parts = trimmed.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        // authorized_keys lines may carry quoted options (which can contain spaces) before the key type.
        guard let offset = parts.firstIndex(where: looksLikeKeyType), parts.count >= offset + 2 else {
            throw PublicKeyError.malformed
        }
        guard let blob = Data(base64Encoded: parts[offset + 1], options: []) else { throw PublicKeyError.malformed }
        let comment = parts.dropFirst(offset + 2).joined(separator: " ")
        return try parse(blob: blob, comment: comment, expectedType: parts[offset])
    }

    /// Parses the SSH wire-format public key blob.
    public static func parse(blob: Data, comment: String = "", expectedType: String? = nil) throws -> PublicKeyInfo {
        var buffer = SSHWireBuffer(blob)
        let type = String(decoding: try buffer.readString(), as: UTF8.self)
        if let expectedType, expectedType != type { throw PublicKeyError.wrongType(type) }

        let family: String
        var bits = 0
        switch type {
        case "ssh-ed25519":
            _ = try buffer.readString()
            family = "ED25519"
            bits = 256
        case "ssh-rsa":
            _ = try buffer.readMPInt()
            let modulus = try buffer.readMPInt()
            family = "RSA"
            bits = SSHWireBuffer.bitLength(of: modulus)
        case "ssh-dss":
            let prime = try buffer.readMPInt()
            _ = try buffer.readMPInt()
            _ = try buffer.readMPInt()
            _ = try buffer.readMPInt()
            family = "DSA"
            bits = SSHWireBuffer.bitLength(of: prime)
        case "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521":
            _ = try buffer.readString()
            _ = try buffer.readString()
            family = "ECDSA"
            bits = type.hasSuffix("256") ? 256 : type.hasSuffix("384") ? 384 : 521
        case "sk-ed25519@openssh.com", "sk-ssh-ed25519@openssh.com":
            _ = try buffer.readString()
            _ = try buffer.readString()
            family = "ED25519-SK"
            bits = 256
        case "sk-ecdsa-sha2-nistp256@openssh.com":
            _ = try buffer.readString()
            _ = try buffer.readString()
            _ = try buffer.readString()
            family = "ECDSA-SK"
            bits = 256
        default:
            family = type.uppercased()
        }
        return PublicKeyInfo(keyType: type, familyName: family, bits: bits, comment: comment, blob: blob)
    }

    private static func looksLikeKeyType(_ token: String) -> Bool {
        token.hasPrefix("ssh-") || token.hasPrefix("ecdsa-") || token.hasPrefix("sk-")
    }
}

/// Minimal reader for the SSH binary wire format.
struct SSHWireBuffer {
    private let bytes: [UInt8]
    private var offset = 0

    init(_ data: Data) {
        bytes = Array(data)
    }

    var remaining: Int { bytes.count - offset }

    mutating func readUInt32() throws -> UInt32 {
        guard remaining >= 4 else { throw PublicKeyError.malformed }
        let value = UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16
            | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
        offset += 4
        return value
    }

    mutating func readUInt8() throws -> UInt8 {
        guard remaining >= 1 else { throw PublicKeyError.malformed }
        defer { offset += 1 }
        return bytes[offset]
    }

    mutating func readData(_ count: Int) throws -> Data {
        guard count >= 0, remaining >= count else { throw PublicKeyError.malformed }
        defer { offset += count }
        return Data(bytes[offset..<offset + count])
    }

    mutating func readString() throws -> Data {
        let length = try readUInt32()
        return try readData(Int(length))
    }

    mutating func readMPInt() throws -> Data {
        try readString()
    }

    mutating func readCString() throws -> String {
        guard let end = bytes[offset...].firstIndex(of: 0) else { throw PublicKeyError.malformed }
        defer { offset = end + 1 }
        return String(decoding: bytes[offset..<end], as: UTF8.self)
    }

    static func bitLength(of mpint: Data) -> Int {
        var bytes = Array(mpint)
        while let first = bytes.first, first == 0 { bytes.removeFirst() }
        guard let first = bytes.first else { return 0 }
        return (bytes.count - 1) * 8 + (8 - first.leadingZeroBitCount)
    }
}
