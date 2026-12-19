import Foundation

public enum KeyAlgorithm: String, CaseIterable, Sendable, Codable {
    case ed25519
    case rsa
    case ecdsa

    public var title: String {
        switch self {
        case .ed25519: return "Ed25519"
        case .rsa: return "RSA"
        case .ecdsa: return "ECDSA"
        }
    }

    public var detail: String {
        switch self {
        case .ed25519: return Localized.text("推荐 · 密钥短、速度快、安全裕度高")
        case .rsa: return Localized.text("兼容老旧系统，建议 4096 位")
        case .ecdsa: return Localized.text("NIST P 曲线，长度介于两者之间")
        }
    }

    public var bitChoices: [Int] {
        switch self {
        case .ed25519: return []
        case .rsa: return [3072, 4096]
        case .ecdsa: return [256, 384, 521]
        }
    }

    public var defaultBits: Int {
        switch self {
        case .ed25519: return 0
        case .rsa: return 4096
        case .ecdsa: return 256
        }
    }

    public var defaultFileName: String {
        switch self {
        case .ed25519: return "id_ed25519"
        case .rsa: return "id_rsa"
        case .ecdsa: return "id_ecdsa"
        }
    }
}

public struct KeyGenerationRequest: Sendable, Equatable {
    public var algorithm: KeyAlgorithm = .ed25519
    public var bits: Int = KeyAlgorithm.ed25519.defaultBits
    public var fileName: String = KeyAlgorithm.ed25519.defaultFileName
    public var comment: String = ""
    public var passphrase: String = ""
    public var confirmation: String = ""

    public init() {}

    public init(algorithm: KeyAlgorithm, bits: Int, fileName: String, comment: String, passphrase: String, confirmation: String) {
        self.algorithm = algorithm
        self.bits = bits
        self.fileName = fileName
        self.comment = comment
        self.passphrase = passphrase
        self.confirmation = confirmation
    }

    public var effectiveBits: Int? { algorithm == .ed25519 ? nil : bits }

    public var validationError: String? {
        if let message = KeyNaming.validate(fileName) { return message }
        if let bits = effectiveBits, !algorithm.bitChoices.contains(bits) { return Localized.text("\(algorithm.title) 不支持 \(bits) 位") }
        if passphrase.contains("\n") { return Localized.text("口令不能包含换行符") }
        if passphrase != confirmation { return Localized.text("两次输入的口令不一致") }
        return nil
    }

    /// Whether `name.pub`, `name` or `name-cert.pub` already exist in `directory`.
    public static func existingConflict(fileName: String, in directory: URL) -> String? {
        for suffix in ["", ".pub", "-cert.pub"] {
            if FileManager.default.fileExists(atPath: directory.appendingPathComponent(fileName + suffix).path) {
                return fileName + suffix
            }
        }
        return nil
    }
}

public enum KeyNaming {
    /// Accepts the file base name for a key: letters, digits and `._-+@`. Returns an error message, or nil when valid.
    public static func validate(_ name: String) -> String? {
        if name.isEmpty { return Localized.text("请填写密钥文件名") }
        if name.count > 200 { return Localized.text("文件名过长") }
        if name == "." || name == ".." { return Localized.text("文件名无效") }
        if name.hasPrefix(".") { return Localized.text("文件名不能以句点开头") }
        if name.hasPrefix("-") { return Localized.text("文件名不能以减号开头") }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-+@")
        guard name.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return Localized.text("文件名只能包含字母、数字和 . _ - + @") }
        return nil
    }
}

/// Everything the app can do to keys. Every mutating method is only called after the
/// user confirmed it in the UI.
public struct KeyToolbox: Sendable {
    public var environment: SSHEnvironment
    public var askPass: AskPassServer?
    /// Answers prompts typed by the user into the app's dialog (encrypted keys, agent).
    public var interactiveHandler: AskPassHandler?

    public init(environment: SSHEnvironment, askPass: AskPassServer?, interactiveHandler: AskPassHandler? = nil) {
        self.environment = environment
        self.askPass = askPass
        self.interactiveHandler = interactiveHandler
    }

    public static func defaultComment(environment: SSHEnvironment) -> String {
        "\(NSUserName())@\(localHostName())"
    }

    // MARK: Generate

    public func generate(_ request: KeyGenerationRequest) async throws -> URL {
        if let message = request.validationError { throw UserFacingError(message) }
        let destination = environment.sshDirectory.appendingPathComponent(request.fileName)
        if let existing = KeyGenerationRequest.existingConflict(fileName: request.fileName, in: environment.sshDirectory) {
            throw UserFacingError(Localized.text("“\(existing)” 已存在，请换一个文件名"))
        }
        var arguments = ["-q", "-t", request.algorithm.rawValue]
        if let bits = request.effectiveBits { arguments += ["-b", String(bits)] }
        let comment = request.comment.trimmingCharacters(in: .whitespaces)
        arguments += ["-f", destination.path, "-C", comment.isEmpty ? Self.defaultComment(environment: environment) : comment]

        var extra: [String: String] = [:]
        var session: String?
        if request.passphrase.isEmpty {
            arguments += ["-N", ""]
        } else if let askPass, askPass.isAvailable {
            // The passphrase is handed over through the askpass socket, never on the command line.
            let token = "keygen-\(UUID().uuidString)"
            askPass.register(session: token, handler: fixedPassphraseHandler(new: request.passphrase))
            session = token
            extra = askPass.environment(session: token)
        } else {
            arguments += ["-N", request.passphrase]
        }
        defer { if let session { askPass?.unregister(session: session) } }

        let output = try await runProcess(environment.sshKeygen, arguments: arguments, environment: extra,
                                          removingEnvironment: [], timeout: 120)
        guard output.isSuccess else {
            throw ProcessFailure.failed(command: "ssh-keygen", status: output.status, stderr: output.stderr)
        }
        return destination
    }

    // MARK: Passphrase

    /// `new` may be empty to remove the passphrase. `outputFormat` ("-m") can rewrite the
    /// key file as PKCS8, which is how RSA keys are prepared for the vault's agent.
    public func changePassphrase(for key: SSHKeyRecord, old: String, new: String,
                                 outputFormat: String? = nil) async throws {
        guard let url = key.privateKeyURL else { throw UserFacingError(Localized.text("只有私钥可以设置口令")) }
        if new.contains("\n") || old.contains("\n") { throw UserFacingError(Localized.text("口令不能包含换行符")) }
        var arguments = ["-q", "-p", "-f", url.path]
        if let outputFormat { arguments += ["-m", outputFormat] }
        var extra: [String: String] = [:]
        var session: String?
        if let askPass, askPass.isAvailable {
            let token = "passphrase-\(UUID().uuidString)"
            askPass.register(session: token, handler: fixedPassphraseHandler(new: new, old: old))
            session = token
            extra = askPass.environment(session: token)
        } else {
            arguments += ["-P", old, "-N", new]
        }
        defer { if let session { askPass?.unregister(session: session) } }
        let output = try await runProcess(environment.sshKeygen, arguments: arguments, environment: extra,
                                          removingEnvironment: [], timeout: 120)
        guard output.isSuccess else {
            let message = output.firstErrorLine
            if message.lowercased().contains("incorrect passphrase") { throw UserFacingError(Localized.text("当前口令不正确")) }
            throw ProcessFailure.failed(command: "ssh-keygen", status: output.status, stderr: output.stderr)
        }
    }

    // MARK: Public key

    /// Recreates `<name>.pub` from the private key (asks for the passphrase if the key is encrypted).
    public func regeneratePublicKey(for key: SSHKeyRecord, comment: String? = nil) async throws -> URL {
        guard let privateURL = key.privateKeyURL else { throw UserFacingError(Localized.text("只有私钥可以生成公钥")) }
        let target = privateURL.path + ".pub"
        if FileManager.default.fileExists(atPath: target) { throw UserFacingError(Localized.text(".pub 文件已存在")) }

        var extra: [String: String] = [:]
        var session: String?
        if let askPass, askPass.isAvailable, let interactiveHandler {
            let token = "pub-\(UUID().uuidString)"
            askPass.register(session: token, handler: interactiveHandler)
            session = token
            extra = askPass.environment(session: token)
        }
        defer { if let session { askPass?.unregister(session: session) } }
        let output = try await runProcess(environment.sshKeygen, arguments: ["-y", "-f", privateURL.path],
                                          environment: extra, removingEnvironment: [], timeout: 600)
        guard output.isSuccess else {
            let message = output.firstErrorLine
            if message.lowercased().contains("incorrect passphrase") || message.lowercased().contains("load key") {
                throw UserFacingError(Localized.text("需要正确的口令才能导出公钥"))
            }
            throw ProcessFailure.failed(command: "ssh-keygen", status: output.status, stderr: output.stderr)
        }
        let line = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        // Recent ssh-keygen already prints the comment stored in the private key; older ones do not.
        guard var info = try? PublicKeyParser.parse(line: line) else { throw UserFacingError(Localized.text("ssh-keygen 没有返回有效公钥")) }
        if let comment, !comment.isEmpty {
            info = try PublicKeyParser.parse(blob: info.blob, comment: comment)
        } else if info.comment.isEmpty, !key.comment.isEmpty {
            info = try PublicKeyParser.parse(blob: info.blob, comment: key.comment)
        }
        try FileIO.atomicWrite(Data((info.line + "\n").utf8), to: URL(fileURLWithPath: target), permissions: 0o644)
        return URL(fileURLWithPath: target)
    }

    public func exportPublicKey(_ key: SSHKeyRecord, to url: URL) throws {
        guard let publicKey = key.publicKey else { throw UserFacingError(Localized.text("这把密钥没有可导出的公钥")) }
        try FileIO.atomicWrite(Data((publicKey.line + "\n").utf8), to: url, permissions: 0o644)
    }

    // MARK: Files

    /// Renames the private key together with its `.pub` and `-cert.pub` companions.
    public func rename(_ key: SSHKeyRecord, to newName: String) throws {
        if let message = KeyNaming.validate(newName) { throw UserFacingError(message) }
        guard let privateURL = key.privateKeyURL else { throw UserFacingError(Localized.text("仅公钥条目不能重命名")) }
        guard newName != key.name else { return }
        let directory = privateURL.deletingLastPathComponent()
        var moves: [(from: URL, to: URL)] = []
        for suffix in ["", ".pub", "-cert.pub"] {
            let from = directory.appendingPathComponent(key.name + suffix)
            guard FileManager.default.fileExists(atPath: from.path) else { continue }
            let to = directory.appendingPathComponent(newName + suffix)
            if FileManager.default.fileExists(atPath: to.path) { throw UserFacingError(Localized.text("“\(newName)\(suffix)” 已存在")) }
            moves.append((from, to))
        }
        var done: [(from: URL, to: URL)] = []
        do {
            for move in moves {
                try FileManager.default.moveItem(at: move.from, to: move.to)
                done.append(move)
            }
        } catch {
            for move in done.reversed() { try? FileManager.default.moveItem(at: move.to, to: move.from) }
            throw UserFacingError(Localized.text("重命名失败：\(error.localizedDescription)"))
        }
    }

    /// Moves the key pair to the Trash so the action can be undone in Finder.
    public func moveToTrash(_ key: SSHKeyRecord) throws {
        for url in [key.privateKeyURL, key.publicKeyURL, key.certificateURL].compactMap({ $0 }) {
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            var destination: NSURL?
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: &destination)
            } catch {
                throw UserFacingError(Localized.text("无法移到废纸篓：\(error.localizedDescription)"))
            }
        }
    }

    public func fixPermissions(_ key: SSHKeyRecord) throws {
        guard let url = key.privateKeyURL else { return }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public func fixDirectoryPermissions() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: environment.sshDirectory.path)
    }

    /// Copies key files into ~/.ssh with safe permissions, creating a missing .pub where possible.
    /// Returns the private keys (or public-only entries) that were created.
    public func importFiles(_ urls: [URL]) async throws -> [URL] {
        var imported: [URL] = []
        for source in urls {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDirectory), !isDirectory.boolValue else { continue }
            let name = source.lastPathComponent
            let head = FileIO.readPrefix(of: source, count: 8192)
            let destination = environment.sshDirectory.appendingPathComponent(name)

            if name.hasSuffix(".pub") {
                let base = String(name.dropLast(4))
                if let existing = KeyGenerationRequest.existingConflict(fileName: base, in: environment.sshDirectory),
                   existing == name {
                    throw UserFacingError(Localized.text("“\(name)” 已存在于 ~/.ssh"))
                }
                try FileIO.atomicWrite(try Data(contentsOf: source), to: destination, permissions: 0o644)
                continue
            }

            switch KeyScanner.sniff(head) {
            case .privateKey:
                if let existing = KeyGenerationRequest.existingConflict(fileName: name, in: environment.sshDirectory) {
                    throw UserFacingError(Localized.text("“\(existing)” 已存在于 ~/.ssh"))
                }
                let data = try Data(contentsOf: source)
                try FileIO.atomicWrite(data, to: destination, permissions: 0o600)
                imported.append(destination)
                let sidecar = URL(fileURLWithPath: source.path + ".pub")
                let targetPublic = environment.sshDirectory.appendingPathComponent(name + ".pub")
                if FileManager.default.fileExists(atPath: sidecar.path) {
                    try FileIO.atomicWrite(try Data(contentsOf: sidecar), to: targetPublic, permissions: 0o644)
                } else if !FileManager.default.fileExists(atPath: targetPublic.path) {
                    // Best effort: an encrypted key cannot be exported without the user typing its passphrase here.
                    let record = SSHKeyRecord(id: destination.path, name: name, privateKeyURL: destination, publicKeyURL: nil,
                                             certificateURL: nil, format: .openSSH, isEncrypted: nil, permissions: 0o600,
                                             publicKey: nil, familyName: "", bits: nil, fingerprint: nil, comment: "",
                                             createdAt: nil, modifiedAt: nil, fileSize: nil)
                    _ = try? await regeneratePublicKey(for: record)
                }
            case .publicKey(let info):
                let base = name.hasSuffix(".pub") ? name : name + ".pub"
                let target = environment.sshDirectory.appendingPathComponent(base)
                if FileManager.default.fileExists(atPath: target.path) { throw UserFacingError(Localized.text("“\(base)” 已存在于 ~/.ssh")) }
                try FileIO.atomicWrite(Data((info.line + "\n").utf8), to: target, permissions: 0o644)
            case .unknown:
                throw UserFacingError(Localized.text("无法识别 \(name) 的密钥格式"))
            }
        }
        return imported
    }

    // MARK: ssh-agent

    /// `ssh-add --apple-use-keychain`: loads the key and stores its passphrase in the login keychain.
    public func addToAgent(_ key: SSHKeyRecord) async throws {
        guard let privateURL = key.privateKeyURL else { throw UserFacingError(Localized.text("只有私钥可以加入 ssh-agent")) }
        var output = try await runAgentAdd(path: privateURL.path, useKeychain: true)
        let text = output.stderr.lowercased()
        if !output.isSuccess, text.contains("usage") || text.contains("illegal option") || text.contains("unknown option") {
            output = try await runAgentAdd(path: privateURL.path, useKeychain: false)
        }
        guard output.isSuccess else {
            throw UserFacingError(output.firstErrorLine.isEmpty ? Localized.text("ssh-add 失败（退出码 \(output.status)）") : output.firstErrorLine)
        }
    }

    private func runAgentAdd(path: String, useKeychain: Bool) async throws -> ProcessOutput {
        var extra: [String: String] = [:]
        var session: String?
        if let askPass, askPass.isAvailable, let interactiveHandler {
            let token = "agent-\(UUID().uuidString)"
            askPass.register(session: token, handler: interactiveHandler)
            session = token
            extra = askPass.environment(session: token)
        }
        defer { if let session { askPass?.unregister(session: session) } }
        return try await runProcess(environment.sshAdd, arguments: useKeychain ? ["--apple-use-keychain", path] : [path],
                                    environment: extra, removingEnvironment: [], timeout: 600)
    }

    public func removeFromAgent(_ key: SSHKeyRecord) async throws {
        guard let path = key.publicKeyURL?.path ?? key.privateKeyURL?.path else { throw UserFacingError(Localized.text("没有可移除的文件")) }
        let output = try await runProcess(environment.sshAdd, arguments: ["-d", path], timeout: 120)
        guard output.isSuccess else {
            throw UserFacingError(output.firstErrorLine.isEmpty ? Localized.text("ssh-add 失败（退出码 \(output.status)）") : output.firstErrorLine)
        }
    }
}
