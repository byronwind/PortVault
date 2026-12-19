import CryptoKit
import Foundation
import Security

/// Errors while handling agent key material. Messages are user-facing.
public enum AgentKeyError: Error, Equatable, CustomStringConvertible {
    case notAnOpenSSHContainer
    case encryptedContainer
    case malformed
    case rsaImport(String)
    case rsaUnsupported
    case signingDeclined

    public var description: String {
        switch self {
        case .notAnOpenSSHContainer: return Localized.text("不是 OpenSSH 格式的私钥")
        case .encryptedContainer: return Localized.text("私钥仍带口令，导入时需要先解密")
        case .malformed: return Localized.text("私钥数据不完整，无法解析")
        case .rsaImport(let reason): return Localized.text("RSA 私钥无法导入系统密钥链：\(reason)")
        case .rsaUnsupported: return Localized.text("RSA 密钥暂不支持存入保险库，仍留在 ~/.ssh 由 ssh 直接使用")
        case .signingDeclined: return Localized.text("签名确认已取消")
        }
    }
}

/// A parsed, unencrypted OpenSSH private key with everything needed to sign.
public struct ParsedPrivateKey: Sendable {
    public enum Material: Sendable {
        case ed25519(Curve25519.Signing.PrivateKey)
        case ecdsa256(P256.Signing.PrivateKey)
        case ecdsa384(P384.Signing.PrivateKey)
        case ecdsa521(P521.Signing.PrivateKey)
        case rsa(SecKey)
    }

    public let keyType: String            // "ssh-ed25519", "ssh-rsa", "ecdsa-sha2-nistp256"…
    public let publicKeyBlob: Data        // the wire blob the agent lists
    public let comment: String
    public let material: Material

    /// SHA-256 of the public blob, hex encoded: stable identifier for the vault.
    public var fingerprintID: String {
        "fp:" + SHA256.hash(data: publicKeyBlob).map { String(format: "%02x", $0) }.joined()
    }
}

/// Parses the OpenSSH private-key container ("openssh-key-v1") when it is not encrypted.
/// Encrypted containers are refused: the import flow decrypts them with ssh-keygen first,
/// so the agent never needs bcrypt_pbkdf.
public enum SSHPrivateKeyParser {
    public static func parse(_ data: Data) throws -> ParsedPrivateKey {
        var reader = WireReader(binaryContainer(data))
        let magic = Data("openssh-key-v1\u{0}".utf8)
        // Real key files are PEM-armored; strip that first. An unencrypted container then
        // says cipher "none", kdf "none", empty kdf options; anything else with a cipher is
        // an encrypted container, which the import flow decrypts with ssh-keygen instead.
        guard reader.take(magic), let cipher = reader.string() else {
            throw AgentKeyError.notAnOpenSSHContainer
        }
        guard cipher == Data("none".utf8) else { throw AgentKeyError.encryptedContainer }
        guard reader.string() == Data("none".utf8), reader.string()?.isEmpty == true else {
            throw AgentKeyError.notAnOpenSSHContainer
        }
        guard let count = reader.uint32(), count == 1,
              let publicKeyBlob = reader.string(), let privateSection = reader.string() else {
            throw AgentKeyError.malformed
        }
        if reader.string()?.isEmpty == false { throw AgentKeyError.encryptedContainer }

        var body = WireReader(privateSection)
        guard let check1 = body.uint32(), let check2 = body.uint32(), check1 == check2,
              let keyTypeData = body.string(), let keyType = String(data: keyTypeData, encoding: .utf8) else {
            throw AgentKeyError.malformed
        }
        let material: ParsedPrivateKey.Material
        switch keyType {
        case "ssh-ed25519":
            guard let publicPart = body.string(), let privatePart = body.string(), privatePart.count == 64 else {
                throw AgentKeyError.malformed
            }
            material = .ed25519(try Curve25519.Signing.PrivateKey(rawRepresentation: privatePart.prefix(32)))
        case "ssh-rsa":
            guard let n = body.string(), let e = body.string(), let d = body.string(),
                  let iqmp = body.string(), let p = body.string(), let q = body.string(),
                  let key = try? Self.rsaSecKey(n: n, e: e, d: d, p: p, q: q, iqmp: iqmp) else {
                throw AgentKeyError.malformed
            }
            material = .rsa(key)
        case "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521":
            guard let curve = body.string(), body.string() != nil, let scalar = body.string() else {
                throw AgentKeyError.malformed
            }
            // The scalar may have lost its leading zero in the mpint; pad it back to the curve size.
            let padded: (Int) -> Data = { size in
                var bytes = [UInt8](scalar)
                while bytes.count > size, bytes.first == 0 { bytes.removeFirst() }
                while bytes.count < size { bytes.insert(0, at: 0) }
                return Data(bytes.suffix(size))
            }
            switch String(data: curve, encoding: .utf8) {
            case "nistp256": material = .ecdsa256(try P256.Signing.PrivateKey(rawRepresentation: padded(32)))
            case "nistp384": material = .ecdsa384(try P384.Signing.PrivateKey(rawRepresentation: padded(48)))
            case "nistp521": material = .ecdsa521(try P521.Signing.PrivateKey(rawRepresentation: padded(66)))
            default: throw AgentKeyError.malformed
            }
        default:
            throw AgentKeyError.malformed
        }
        let comment = String(data: body.string() ?? Data(), encoding: .utf8) ?? ""
        return ParsedPrivateKey(keyType: keyType, publicKeyBlob: publicKeyBlob, comment: comment, material: material)
    }

    /// `-----BEGIN OPENSSH PRIVATE KEY-----` armor → the binary container; binary passes through.
    private static func binaryContainer(_ data: Data) -> Data {
        let text = String(decoding: data, as: UTF8.self)
        let begin = "-----BEGIN OPENSSH PRIVATE KEY-----"
        let end = "-----END OPENSSH PRIVATE KEY-----"
        guard text.hasPrefix(begin), let endRange = text.range(of: end) else { return data }
        let body = text[text.index(text.startIndex, offsetBy: begin.count)..<endRange.lowerBound]
            .replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "")
        return Data(base64Encoded: body) ?? data
    }

    /// Builds PKCS#1 `RSAPrivateKey` DER from the container's fields and imports it into
    /// the Security framework, which does the actual RSA signing.
    private static func rsaSecKey(n: Data, e: Data, d: Data, p: Data, q: Data, iqmp: Data) throws -> SecKey {
        func integer(_ value: Data) -> Data {
            var bytes = [UInt8](value)
            while bytes.count > 1, bytes[0] == 0, bytes[1] & 0x80 == 0 { bytes.removeFirst() }
            if bytes.isEmpty || bytes[0] & 0x80 != 0 { bytes.insert(0, at: 0) }
            return Data([0x02]) + AgentProtocol.lengthPrefixed(Data(bytes))  // ASN.1 INTEGER
        }
        let content = integer(Data([0])) + integer(n) + integer(e) + integer(d) + integer(p) + integer(q) + integer(iqmp)
        let der = Data([0x30]) + AgentProtocol.derLength(content.count) + content
        let bits = (n.count * 8) - (n.first == 0 ? 8 : 0)
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits as String: bits,
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(der as CFData, attributes as CFDictionary, &error) else {
            throw AgentKeyError.rsaImport(error?.takeRetainedValue().localizedDescription ?? "unknown")
        }
        return key
    }
}

/// Turns key material into ssh-agent signatures.
extension ParsedPrivateKey {
    /// Signs `data`. `flags` selects the RSA hash (2 = SHA-256, 4 = SHA-512, other = SHA-1).
    /// Returns the algorithm name and the signature blob, or nil for an unsupported flag.
    public func sign(data: Data, flags: UInt32) throws -> (algorithm: String, signature: Data)? {
        switch material {
        case .ed25519(let key):
            return ("ssh-ed25519", try key.signature(for: data))
        case .ecdsa256(let key):
            let signature = try key.signature(for: SHA256.hash(data: data))
            return ("ecdsa-sha2-nistp256", Self.ecdsaBlob(signature.rawRepresentation, size: 32))
        case .ecdsa384(let key):
            let signature = try key.signature(for: SHA512.hash(data: data))
            return ("ecdsa-sha2-nistp384", Self.ecdsaBlob(signature.rawRepresentation, size: 48))
        case .ecdsa521(let key):
            let signature = try key.signature(for: SHA512.hash(data: data))
            return ("ecdsa-sha2-nistp521", Self.ecdsaBlob(signature.rawRepresentation, size: 66))
        case .rsa(let key):
            var failure: Unmanaged<CFError>?
            let algorithm: SecKeyAlgorithm
            let name: String
            switch flags {
            case 2: algorithm = .rsaSignatureMessagePKCS1v15SHA256; name = "rsa-sha2-256"
            case 4: algorithm = .rsaSignatureMessagePKCS1v15SHA512; name = "rsa-sha2-512"
            default: algorithm = .rsaSignatureMessagePKCS1v15SHA1; name = "ssh-rsa"
            }
            guard let signature = SecKeyCreateSignature(key, algorithm, data as CFData, &failure) else { return nil }
            return (name, signature as Data)
        }
    }

    /// ECDSA signatures are two integers, each as an ssh string of minimal width.
    private static func ecdsaBlob(_ raw: Data, size: Int) -> Data {
        let r = minimalMPI(Data(raw.prefix(size)))
        let s = minimalMPI(Data(raw.suffix(size)))
        return AgentProtocol.lengthPrefixed(r) + AgentProtocol.lengthPrefixed(s)
    }

    static func minimalMPI(_ value: Data) -> Data {
        var bytes = [UInt8](value)
        while bytes.count > 1, bytes[0] == 0 { bytes.removeFirst() }
        if bytes.isEmpty || bytes[0] & 0x80 != 0 { bytes.insert(0, at: 0) }
        return Data(bytes)
    }
}
