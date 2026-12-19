import CryptoKit
import Foundation

/// A local ssh-agent that PortVault runs inside its own process: it listens on a Unix socket
/// and answers identity/sign requests for the keys currently unlocked in the vault. When the
/// app is closed (or the vault is locked) the socket is gone or answers with nothing, and
/// ssh falls back to its other authentication methods.
public final class AgentServer: @unchecked Sendable {
    public struct Key: Sendable {
        public let blob: Data
        public let comment: String
        public let sign: @Sendable (Data, UInt32) throws -> (algorithm: String, signature: Data)

        public init(blob: Data, comment: String,
                    sign: @escaping @Sendable (Data, UInt32) throws -> (algorithm: String, signature: Data)) {
            self.blob = blob
            self.comment = comment
            self.sign = sign
        }
    }

    public enum ServerError: Error, Equatable, CustomStringConvertible {
        case socket(String)
        case listen(String)
        case pathTooLong

        public var description: String {
            switch self {
            case .socket(let reason): return Localized.text("agent 套接字创建失败：\(reason)")
            case .listen(let reason): return Localized.text("agent 套接字监听失败：\(reason)")
            case .pathTooLong: return Localized.text("agent 套接字路径过长")
            }
        }
    }

    public static func defaultSocketURL(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/PortVault/agent.sock")
    }

    private let socketURL: URL
    private let stateLock = NSLock()
    private var keys: [Key] = []
    private var listenDescriptor: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private let listenQueue = DispatchQueue(label: "portvault.agent", qos: .userInitiated)

    public init(socketURL: URL) {
        self.socketURL = socketURL
    }

    public var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return acceptSource != nil
    }

    /// Replaces the offered keys; safe to call while running.
    public func setKeys(_ keys: [Key]) {
        stateLock.lock()
        self.keys = keys
        stateLock.unlock()
    }

    public func start() throws {
        closeSocket()  // unlinks a stale socket; the keys set before start() are kept
        let path = socketURL.path
        try? FileManager.default.createDirectory(at: socketURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        try? FileManager.default.removeItem(atPath: path)  // a stale socket from a crashed run
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw ServerError.socket(String(cString: strerror(errno))) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8CString)
        guard pathBytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            close(descriptor)
            throw ServerError.pathTooLong
        }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in pathBytes.enumerated() { buffer[index] = UInt8(bitPattern: byte) }
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            let reason = String(cString: strerror(errno))
            close(descriptor)
            throw ServerError.listen(reason)
        }
        chmod(path, 0o600)
        guard listen(descriptor, 16) == 0 else {
            let reason = String(cString: strerror(errno))
            close(descriptor)
            try? FileManager.default.removeItem(atPath: path)
            throw ServerError.listen(reason)
        }
        listenDescriptor = descriptor
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: listenQueue)
        source.setEventHandler { [weak self] in self?.acceptConnection() }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        acceptSource = source
    }

    /// Stops listening and forgets the keys: the ssh side then sees no agent at all.
    public func stop() {
        closeSocket()
        stateLock.lock()
        keys = []
        stateLock.unlock()
    }

    private func closeSocket() {
        acceptSource?.cancel()
        acceptSource = nil
        listenDescriptor = -1
        try? FileManager.default.removeItem(atPath: socketURL.path)
    }

    private func acceptConnection() {
        var accepted = sockaddr()
        var length = socklen_t(MemoryLayout<sockaddr>.size)
        let descriptor = accept(listenDescriptor, &accepted, &length)
        guard descriptor >= 0 else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.serve(fd: descriptor)
        }
    }

    /// Answers requests on one connection until the client hangs up.
    private func serve(fd: Int32) {
        defer { close(fd) }
        while true {
            guard let length = Self.readUInt32(fd), length > 0, length <= 1_048_576,
                  let request = Self.readExactly(fd, Int(length)) else { return }
            stateLock.lock()
            let currentKeys = keys
            stateLock.unlock()
            let reply = AgentProtocol.handle(request: request, keys: currentKeys)
            // Every agent message, replies included, is length-prefixed.
            guard Self.writeAll(fd, Data(AgentProtocol.uint32Bytes(UInt32(reply.count))) + reply) else { return }
        }
    }

    private static func readUInt32(_ fd: Int32) -> UInt32? {
        guard let bytes = readExactly(fd, 4) else { return nil }
        return bytes.withUnsafeBytes { UInt32(bigEndian: $0.load(as: UInt32.self)) }
    }

    private static func readExactly(_ fd: Int32, _ count: Int) -> Data? {
        var data = Data(count: count)
        var received = 0
        while received < count {
            let n = data.withUnsafeMutableBytes {
                recv(fd, $0.baseAddress!.advanced(by: received), count - received, 0)
            }
            guard n > 0 else { return nil }
            received += n
        }
        return data
    }

    private static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        var sent = 0
        while sent < data.count {
            let n = data.withUnsafeBytes {
                send(fd, $0.baseAddress!.advanced(by: sent), data.count - sent, 0)
            }
            guard n > 0 else { return false }
            sent += n
        }
        return true
    }
}

/// A private key stored inside the vault. `privateKeyData` is a normalized, unencrypted
/// OpenSSH container; the vault's own encryption is what protects it on disk.
public struct VaultKeyRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: String                // "fp:" + SHA-256 hex of the public blob
    public var name: String              // display name (originally the file's base name)
    public var keyType: String
    public var publicKeyBlob: Data
    public var privateKeyData: Data
    public var originalFileName: String
    public var originalPassphrase: String?
    public var importedAt: Date

    public init(name: String, privateKeyData: Data, parsed: ParsedPrivateKey,
                originalFileName: String, originalPassphrase: String?) {
        id = parsed.fingerprintID
        self.name = name
        keyType = parsed.keyType
        publicKeyBlob = parsed.publicKeyBlob
        self.privateKeyData = privateKeyData
        self.originalFileName = originalFileName
        self.originalPassphrase = originalPassphrase
        importedAt = Date()
    }

    public var fingerprintDisplay: String {
        let digest = Data(SHA256.hash(data: publicKeyBlob)).base64EncodedString()
            .trimmingCharacters(in: CharacterSet(charactersIn: "="))
        return "SHA256:" + digest
    }
}
