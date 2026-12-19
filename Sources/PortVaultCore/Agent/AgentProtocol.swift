import Foundation

/// The subset of the ssh-agent protocol (draft-miller-ssh-agent) that PortVault speaks:
/// listing identities and signing. Every modifying request is refused — the agent is
/// read-only, keys are managed in the app.
public enum AgentProtocol {
    public static let failure: UInt8 = 5
    public static let success: UInt8 = 6
    public static let requestIdentities: UInt8 = 11
    public static let answerIdentities: UInt8 = 12
    public static let signRequest: UInt8 = 13
    public static let extensionRequest: UInt8 = 27
    public static let answerSign: UInt8 = 14

    // MARK: Wire primitives

    /// `string`: uint32 length + bytes.
    public static func lengthPrefixed(_ data: Data) -> Data {
        Data(uint32Bytes(UInt32(data.count))) + data
    }

    public static func derLength(_ count: Int) -> [UInt8] {
        if count < 0x80 { return [UInt8(count)] }
        var bytes = [UInt8]()
        var value = count
        while value > 0 { bytes.insert(UInt8(value & 0xFF), at: 0); value >>= 8 }
        return [UInt8(0x80 | bytes.count)] + bytes
    }

    static func uint32Bytes(_ value: UInt32) -> [UInt8] {
        // ssh wire integers are big-endian.
        [UInt8(truncatingIfNeeded: value >> 24), UInt8(truncatingIfNeeded: value >> 16),
         UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)]
    }

    // MARK: Messages

    /// `ANSWER_IDENTITIES` for the given keys: uint32 count, then (blob, comment) pairs.
    public static func identitiesAnswer(_ keys: [(blob: Data, comment: String)]) -> Data {
        var out: [UInt8] = [answerIdentities]
        out += uint32Bytes(UInt32(keys.count))
        for key in keys {
            out += lengthPrefixed(key.blob)
            out += lengthPrefixed(Data(key.comment.utf8))
        }
        return Data(out)
    }

    /// `SIGN_RESPONSE`: string( string algorithm, string signature ).
    public static func signAnswer(algorithm: String, signature: Data) -> Data {
        let inner = lengthPrefixed(Data(algorithm.utf8)) + lengthPrefixed(signature)
        return Data([answerSign]) + lengthPrefixed(inner)
    }

    public static func failureAnswer() -> Data {
        Data([failure])
    }

    /// Handles one decoded request against the current keys.
    public static func handle(request: Data, keys: [AgentServer.Key]) -> Data {
        guard let kind = request.first else { return failureAnswer() }
        var reader = WireReader(request.dropFirst())
        switch kind {
        case requestIdentities:
            return identitiesAnswer(keys.map { ($0.blob, $0.comment) })
        case signRequest:
            guard let blob = reader.string(), let data = reader.string(), let flags = reader.uint32(),
                  let key = keys.first(where: { $0.blob == blob }),
                  let signed = try? key.sign(data, flags) else {
                return failureAnswer()
            }
            return signAnswer(algorithm: signed.algorithm, signature: signed.signature)
        case extensionRequest:
            // OpenSSH binds every agent connection to the session before using it
            // (session-bind@openssh.com); replying success is what makes it actually use
            // the identities. We accept the binding without enforcing it.
            guard let name = reader.string(),
                  String(data: name, encoding: .utf8) == "session-bind@openssh.com" else {
                return failureAnswer()
            }
            return Data([success])
        default:
            // ADD/REMOVE_IDENTITY, LOCK/UNLOCK and unknown extensions: the agent is read-only.
            return failureAnswer()
        }
    }
}

/// A cursor over length-prefixed ssh wire data.
struct WireReader {
    let bytes: [UInt8]
    var offset = 0

    init(_ data: Data) {
        bytes = [UInt8](data)
    }

    /// Consumes exactly `magic` or returns false without moving.
    mutating func take(_ magic: Data) -> Bool {
        let expected = [UInt8](magic)
        guard offset + expected.count <= bytes.count, Array(bytes[offset..<offset + expected.count]) == expected else {
            return false
        }
        offset += expected.count
        return true
    }

    mutating func uint32() -> UInt32? {
        guard offset + 4 <= bytes.count else { return nil }
        let value = UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16
            | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
        offset += 4
        return value
    }

    mutating func string() -> Data? {
        guard let length = uint32(), offset + Int(length) <= bytes.count else { return nil }
        let value = Data(bytes[offset..<offset + Int(length)])
        offset += Int(length)
        return value
    }

    /// Consumes a DER TLV with the exact tag and returns the content.
    mutating func takeTLV(_ tag: UInt8) -> Data? {
        guard offset < bytes.count, bytes[offset] == tag else { return nil }
        offset += 1
        guard let length = derLength(), offset + length <= bytes.count else { return nil }
        let value = Data(bytes[offset..<offset + length])
        offset += length
        return value
    }

    /// DER long-form length after a tag; consumed fully.
    mutating func derLength() -> Int? {
        guard offset < bytes.count else { return nil }
        let first = bytes[offset]
        offset += 1
        if first < 0x80 { return Int(first) }
        let count = Int(first & 0x7F)
        guard count > 0, count <= 4, offset + count <= bytes.count else { return nil }
        var value = 0
        for _ in 0..<count { value = value << 8 | Int(bytes[offset]); offset += 1 }
        return value
    }

    var isAtEnd: Bool { offset >= bytes.count }
}
