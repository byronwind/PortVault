import CryptoKit
import Foundation
import Security

/// Helpers around PKCS#8 containers, which is how RSA keys are kept in the vault:
/// `ssh-keygen -p -m PKCS8` produces the PEM, the agent imports the inner PKCS#1 into the
/// Security framework for signing (Apple's importer requires the CRT parameters that
/// ssh-keygen includes in PKCS#8 but omits from its OpenSSH containers).
public enum PKCS8Support {
    /// True when the data looks like a PKCS#8 private key (PEM or DER).
    public static func isPKCS8(_ data: Data) -> Bool {
        data.starts(with: Data("-----BEGIN PRIVATE KEY-----".utf8)) || data.starts(with: Data([0x30, 0x82]))
    }

    /// Strips the PEM armor and returns the PKCS#8 DER.
    static func binaryContainer(_ data: Data) -> Data {
        if !data.starts(with: Data("-----BEGIN".utf8)) { return data }
        let text = String(decoding: data, as: UTF8.self)
        let body = text.components(separatedBy: "\n")
            .filter { !$0.hasPrefix("-----") }
            .joined()
        return Data(base64Encoded: body) ?? data
    }

    /// Imports an unencrypted PKCS#8 private key (PEM or DER) as a Security framework key.
    public static func secKey(fromPKCS8 data: Data) throws -> SecKey {
        let der = binaryContainer(data)
        var reader = WireReader(der)
        // SEQUENCE { INTEGER 0, AlgorithmIdentifier, OCTET STRING privateKey }. Depending
        // on the encoder, the AlgorithmIdentifier is either a plain SEQUENCE or wrapped in [0].
        guard reader.take(Data([0x30])), reader.derLength() != nil,
              reader.takeTLV(0x02) == Data([0]),
              reader.takeTLV(0xA0) != nil || reader.takeTLV(0x30) != nil,
              let inner = reader.takeTLV(0x04) else {
            throw AgentKeyError.malformed
        }
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits as String: (inner.count * 8) - (inner.first == 0 ? 8 : 0),
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(inner as CFData, attributes as CFDictionary, &error) else {
            throw AgentKeyError.rsaImport(error?.takeRetainedValue().localizedDescription ?? "unknown")
        }
        return key
    }

    /// Builds a parsed key for a vault-stored RSA key: the PKCS#8 container is imported into
    /// the Security framework; the public blob comes from the scan.
    public static func parsedRSAPrivateKey(pkcs8PEM: Data, publicKeyBlob: Data, comment: String) throws -> ParsedPrivateKey {
        let key = try secKey(fromPKCS8: pkcs8PEM)
        return ParsedPrivateKey(keyType: "ssh-rsa", publicKeyBlob: publicKeyBlob, comment: comment, material: .rsa(key))
    }
}
