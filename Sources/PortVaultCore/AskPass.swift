import Foundation

// MARK: - Requests

/// What ssh is asking about, derived from the prompt text.
public enum AskPassKind: String, Sendable, Equatable {
    case passphrase
    case password
    case hostKeyConfirmation
    case userPresence
    case generic
}

public struct AskPassRequest: Sendable, Equatable {
    public let prompt: String
    public let session: String?
    /// PID of the process that asked (the ssh process; prompts raised for jump hosts come from other PIDs).
    public let callerPID: pid_t

    public var kind: AskPassKind {
        let text = prompt.lowercased()
        if text.contains("continue connecting") { return .hostKeyConfirmation }
        if text.contains("user presence") { return .userPresence }
        if text.contains("passphrase") || text.contains("passcode") || text.contains("pin for") { return .passphrase }
        if text.contains("password") || text.contains("verification code") || text.contains("response:") { return .password }
        return .generic
    }
}

public enum AskPassReply: Sendable, Equatable {
    case text(String)
    case cancel
}

public typealias AskPassHandler = @Sendable (AskPassRequest) async -> AskPassReply

struct AskPassWireRequest: Codable {
    let prompt: String
    let session: String?
    let pid: Int32
}

struct AskPassWireReply: Codable {
    let text: String?
    let cancel: Bool
}

/// Answers every passphrase question with a fixed value. Used while generating keys or
/// changing passphrases, where the user already typed the secret into the app.
public func fixedPassphraseHandler(new: String, old: String? = nil) -> AskPassHandler {
    { request in
        let text = request.prompt.lowercased()
        if let old, text.contains("old") { return .text(old) }
        return .text(new)
    }
}

// MARK: - Server

/// Listens on a user-only Unix socket for askpass requests. ssh is started with
/// `SSH_ASKPASS=<helper>` and `SSH_ASKPASS_REQUIRE=force`; the helper forwards each
/// prompt here, the app answers, and the answer travels back. Secrets never touch argv,
/// environment variables or disk.
public final class AskPassServer: @unchecked Sendable {
    public let socketPath: String
    public let helperURL: URL?
    /// False when no helper binary is available; callers must then fall back to non-interactive modes.
    public let isAvailable: Bool

    private let descriptor: Int32
    private let queue = DispatchQueue(label: "portvault.askpass", qos: .userInitiated, attributes: .concurrent)
    private let acceptSource: DispatchSourceRead
    private let lock = NSLock()
    private var handlers: [String: AskPassHandler] = [:]
    private var defaultHandler: AskPassHandler?

    public init(helperURL: URL?) throws {
        self.helperURL = helperURL
        self.isAvailable = helperURL != nil

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("portvault-\(getuid())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let path = directory.appendingPathComponent("ap-\(UUID().uuidString.prefix(8)).sock").path
        socketPath = path

        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw UserFacingError(Localized.text("无法创建 askpass 套接字")) }
        self.descriptor = descriptor

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8CString)
        guard pathBytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            close(descriptor)
            throw UserFacingError(Localized.text("askpass 套接字路径过长"))
        }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in pathBytes.enumerated() { buffer[index] = UInt8(bitPattern: byte) }
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0 else {
            close(descriptor)
            throw UserFacingError(Localized.text("无法绑定 askpass 套接字：\(String(cString: strerror(errno)))"))
        }
        chmod(path, 0o600)
        guard listen(descriptor, 16) == 0 else {
            close(descriptor)
            unlink(path)
            throw UserFacingError(Localized.text("无法监听 askpass 套接字"))
        }

        acceptSource = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        acceptSource.setEventHandler { [weak self] in self?.acceptNext() }
        acceptSource.resume()
    }

    deinit {
        acceptSource.cancel()
        close(descriptor)
        unlink(socketPath)
    }

    /// Environment for the ssh process that should route its prompts through this server.
    public func environment(session: String? = nil) -> [String: String] {
        guard let helperURL else { return [:] }
        var environment = [
            "SSH_ASKPASS": helperURL.path,
            "SSH_ASKPASS_REQUIRE": "force",
            "PORTVAULT_ASKPASS_SOCKET": socketPath,
        ]
        if let session { environment["PORTVAULT_ASKPASS_SESSION"] = session }
        return environment
    }

    public func register(session: String, handler: @escaping AskPassHandler) {
        lock.lock()
        handlers[session] = handler
        lock.unlock()
    }

    public func unregister(session: String) {
        lock.lock()
        handlers.removeValue(forKey: session)
        lock.unlock()
    }

    public func setDefaultHandler(_ handler: AskPassHandler?) {
        lock.lock()
        defaultHandler = handler
        lock.unlock()
    }

    private func handler(for session: String?) -> AskPassHandler? {
        lock.lock()
        defer { lock.unlock() }
        if let session, let handler = handlers[session] { return handler }
        return defaultHandler
    }

    private func acceptNext() {
        while true {
            let client = accept(descriptor, nil, nil)
            guard client >= 0 else { return }
            queue.async { [weak self] in self?.serve(client) }
        }
    }

    private func serve(_ client: Int32) {
        defer { close(client) }
        guard let payload = receiveMessage(client),
              let wire = try? JSONDecoder().decode(AskPassWireRequest.self, from: payload) else { return }
        let request = AskPassRequest(prompt: wire.prompt, session: wire.session, callerPID: wire.pid)
        let reply: AskPassReply
        if let handler = handler(for: wire.session) {
            let done = DispatchSemaphore(value: 0)
            let box = ReplyBox()
            Task {
                box.value = await handler(request)
                done.signal()
            }
            done.wait()
            reply = box.value ?? .cancel
        } else {
            reply = .cancel
        }
        let text: String?
        if case .text(let value) = reply { text = value } else { text = nil }
        guard let data = try? JSONEncoder().encode(AskPassWireReply(text: text, cancel: text == nil)) else { return }
        sendMessage(data, to: client)
    }

    private func sendMessage(_ data: Data, to client: Int32) {
        var length = UInt32(data.count).bigEndian
        let head = Data(bytes: &length, count: 4)
        _ = sendAll(client, head + data)
    }

    private func receiveMessage(_ client: Int32) -> Data? {
        var lengthBytes = [UInt8](repeating: 0, count: 4)
        guard readFully(client, into: &lengthBytes) else { return nil }
        let length = Int(lengthBytes[0]) << 24 | Int(lengthBytes[1]) << 16 | Int(lengthBytes[2]) << 8 | Int(lengthBytes[3])
        guard length > 0, length <= 1 << 20 else { return nil }
        var payload = [UInt8](repeating: 0, count: length)
        guard readFully(client, into: &payload) else { return nil }
        return Data(payload)
    }

    private func readFully(_ client: Int32, into buffer: inout [UInt8]) -> Bool {
        var offset = 0
        while offset < buffer.count {
            let remaining = buffer.count - offset
            let count = buffer.withUnsafeMutableBytes { read(client, $0.baseAddress!.advanced(by: offset), remaining) }
            if count <= 0 { return false }
            offset += count
        }
        return true
    }

    private func sendAll(_ client: Int32, _ data: Data) -> Bool {
        var sent = 0
        let bytes = [UInt8](data)
        while sent < bytes.count {
            let count = bytes.withUnsafeBytes { send(client, $0.baseAddress!.advanced(by: sent), bytes.count - sent, 0) }
            if count <= 0 { return false }
            sent += count
        }
        return true
    }
}

private final class ReplyBox: @unchecked Sendable {
    var value: AskPassReply?
}
