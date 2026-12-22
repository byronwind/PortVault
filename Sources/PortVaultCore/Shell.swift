import Foundation

// MARK: - Errors

/// An error whose message is meant to be shown to the user as-is.
public struct UserFacingError: Error, CustomStringConvertible, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }
}

// MARK: - Process output

public struct ProcessOutput: Sendable, Equatable {
    public let status: Int32
    public let stdout: String
    public let stderr: String

    public init(status: Int32, stdout: String, stderr: String) {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
    }

    public var isSuccess: Bool { status == 0 }

    /// First non-empty stderr line, without the usual "<binary>: " prefix.
    public var firstErrorLine: String {
        for line in stderr.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { return trimmed }
        }
        return ""
    }
}

public enum ProcessFailure: Error, CustomStringConvertible, Sendable {
    case launchFailed(command: String, reason: String)
    case timedOut(command: String, seconds: TimeInterval)
    case failed(command: String, status: Int32, stderr: String)

    public var command: String {
        switch self {
        case .launchFailed(let command, _): return command
        case .timedOut(let command, _): return command
        case .failed(let command, _, _): return command
        }
    }

    public var description: String {
        switch self {
        case .launchFailed(let command, let reason):
            return Localized.text("无法启动 \((command as NSString).lastPathComponent)：\(reason)")
        case .timedOut(_, let seconds):
            return Localized.text("命令超时（\(Int(seconds)) 秒）：\((command as NSString).lastPathComponent)")
        case .failed(_, let status, let stderr):
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if detail.isEmpty { return Localized.text("命令失败（退出码 \(status)）") }
            return detail
        }
    }
}

// MARK: - Environment

/// Environment variables for child processes, with a fallback for GUI launchers
/// that do not inherit ``SSH_AUTH_SOCK`` from the launchd user session.
public func processEnvironment(extra: [String: String] = [:], removing: [String] = []) -> [String: String] {
    var env = ProcessInfo.processInfo.environment
    for key in removing { env.removeValue(forKey: key) }
    if env["SSH_AUTH_SOCK"] == nil, let socket = launchdSSHAuthSocket() {
        env["SSH_AUTH_SOCK"] = socket
    }
    for (key, value) in extra { env[key] = value }
    return env
}

/// Environment variables that would make ssh/ssh-keygen talk to an askpass program.
/// They are stripped for non-interactive commands so those fail fast instead of hanging.
public let askPassEnvironmentKeys = ["SSH_ASKPASS", "SSH_ASKPASS_REQUIRE", "SSH_ASKPASS_PROMPT", "PORTVAULT_ASKPASS_SOCKET", "PORTVAULT_ASKPASS_SESSION"]

private enum LaunchdSocketCache {
    static let lock = NSLock()
    static var value: String?? = nil
}

public func launchdSSHAuthSocket() -> String? {
    LaunchdSocketCache.lock.lock()
    defer { LaunchdSocketCache.lock.unlock() }
    if let cached = LaunchdSocketCache.value { return cached }
    var result: String? = nil
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    process.arguments = ["getenv", "SSH_AUTH_SOCK"]
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    if (try? process.run()) != nil {
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus == 0 {
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { result = text }
        }
    }
    LaunchdSocketCache.value = .some(result)
    return result
}

// MARK: - Running processes

/// Runs an executable to completion, capturing stdout and stderr.
public func runProcess(
    _ executable: URL,
    arguments: [String],
    environment extra: [String: String] = [:],
    removingEnvironment: [String] = askPassEnvironmentKeys,
    timeout: TimeInterval = 15
) async throws -> ProcessOutput {
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    process.environment = processEnvironment(extra: extra, removing: removingEnvironment)
    let stdoutPipe = Pipe()
    let stderrPipe = Pipe()
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe
    process.standardInput = FileHandle.nullDevice

    do {
        try process.run()
    } catch {
        throw ProcessFailure.launchFailed(command: executable.path, reason: error.localizedDescription)
    }

    // Drain both pipes concurrently so a chatty child cannot deadlock on a full pipe.
    async let stdoutData = drain(stdoutPipe)
    async let stderrData = drain(stderrPipe)

    let watcher = ExitWatcher(process)
    let timedOut = await watcher.wait(timeout: timeout)
    let out = await stdoutData
    let err = await stderrData

    if timedOut {
        throw ProcessFailure.timedOut(command: executable.lastPathComponent, seconds: timeout)
    }
    return ProcessOutput(
        status: process.terminationStatus,
        stdout: String(decoding: out, as: UTF8.self),
        stderr: String(decoding: err, as: UTF8.self)
    )
}

private func drain(_ pipe: Pipe) async -> Data {
    // readToEnd() blocks until EOF, so keep it off the cooperative thread pool.
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .utility).async {
            continuation.resume(returning: (try? pipe.fileHandleForReading.readToEnd()) ?? Data())
        }
    }
}

private final class ExitWatcher: @unchecked Sendable {
    private let process: Process
    private let semaphore = DispatchSemaphore(value: 0)

    init(_ process: Process) {
        self.process = process
        process.terminationHandler = { [semaphore] _ in semaphore.signal() }
        // The process may have exited between run() and the handler assignment.
        if !process.isRunning { semaphore.signal() }
    }

    /// Returns true if the process had to be killed after exceeding the timeout.
    func wait(timeout: TimeInterval) async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                var timedOut = false
                if semaphore.wait(timeout: .now() + timeout) == .timedOut {
                    timedOut = true
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                    _ = semaphore.wait(timeout: .now() + 5)
                }
                continuation.resume(returning: timedOut)
            }
        }
    }
}

/// A long-running child process whose output lines are streamed to callbacks.
public final class StreamingProcess: @unchecked Sendable {
    public enum Stream: Int, Sendable { case stdout = 1, stderr = 2 }

    private let process = Process()
    private var pipes: [Stream: Pipe] = [:]
    private let lock = NSLock()
    private var buffers: [Stream: [UInt8]] = [.stdout: [], .stderr: []]

    /// Called on a background queue for every complete output line.
    public var onLine: ((_ stream: Stream, _ line: String) -> Void)?
    /// Called once on a background queue after all output has been drained.
    public var onExit: ((_ status: Int32) -> Void)?

    public init() {}

    public var isRunning: Bool { process.isRunning }
    public var pid: pid_t? { process.isRunning ? process.processIdentifier : nil }

    public func start(executable: URL, arguments: [String], environment extra: [String: String] = [:]) throws {
        process.executableURL = executable
        process.arguments = arguments
        process.environment = processEnvironment(extra: extra, removing: [])
        process.standardInput = FileHandle.nullDevice

        for stream in [Stream.stdout, .stderr] {
            let pipe = Pipe()
            pipes[stream] = pipe
            if stream == .stdout { process.standardOutput = pipe } else { process.standardError = pipe }
            pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                self?.drain(handle, stream: stream)
            }
        }
        process.terminationHandler = { [weak self] process in
            guard let self else { return }
            for pipe in self.pipes.values { pipe.fileHandleForReading.readabilityHandler = nil }
            self.flushAll()
            self.onExit?(process.terminationStatus)
        }
        try process.run()
    }

    /// Sends SIGTERM; the caller is responsible for escalating to ``kill()``.
    public func terminate() {
        guard process.isRunning else { return }
        process.terminate()
    }

    public func kill() {
        guard process.isRunning else { return }
        Darwin.kill(process.processIdentifier, SIGKILL)
    }

    /// Whether the EOF monitor for `stream` is still attached. The monitor must detach at
    /// EOF (see ``drain``); tests assert on this so the detach cannot silently regress.
    func isMonitoring(_ stream: Stream) -> Bool {
        pipes[stream]?.fileHandleForReading.readabilityHandler != nil
    }

    private func drain(_ handle: FileHandle, stream: Stream) {
        let data = handle.availableData
        if data.isEmpty {
            // EOF: this stream can never deliver more data. Foundation keeps calling the
            // readabilityHandler for an EOF'd descriptor without end, which burns a whole
            // core — a child that closes its own stdout (as ssh does for `ssh -N`) puts
            // every tunnel in this state within seconds. Detach the monitor on EOF.
            handle.readabilityHandler = nil
            // Emit whatever trailing text was not newline-terminated.
            lock.lock()
            let pending = buffers[stream] ?? []
            buffers[stream] = []
            lock.unlock()
            if !pending.isEmpty, let line = String(bytes: pending, encoding: .utf8) { onLine?(stream, line) }
            return
        }
        ingest(data, stream: stream)
    }

    private func ingest(_ data: Data, stream: Stream) {
        lock.lock()
        buffers[stream]?.append(contentsOf: data)
        var lines: [String] = []
        var buffer = buffers[stream] ?? []
        while let index = buffer.firstIndex(of: 0x0A) {
            var slice = Array(buffer[..<index])
            if slice.last == 0x0D { slice.removeLast() }
            if let line = String(bytes: slice, encoding: .utf8) { lines.append(line) }
            buffer.removeSubrange(...index)
        }
        buffers[stream] = buffer
        lock.unlock()
        for line in lines { onLine?(stream, line) }
    }

    /// Called after the child exited: picks up output that was still sitting in the pipes.
    private func flushAll() {
        for stream in [Stream.stdout, .stderr] {
            guard let handle = pipes[stream]?.fileHandleForReading else { continue }
            if let rest = try? handle.readToEnd(), !rest.isEmpty { ingest(rest, stream: stream) }
            lock.lock()
            let pending = buffers[stream] ?? []
            buffers[stream] = []
            lock.unlock()
            if !pending.isEmpty, let line = String(bytes: pending, encoding: .utf8) { onLine?(stream, line) }
        }
    }
}

// MARK: - Shell helpers

/// Quotes a string for safe pasting into a shell command line.
public func shellQuote(_ text: String) -> String {
    if text.isEmpty { return "''" }
    let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_@%+=:,./-")
    if text.unicodeScalars.allSatisfy({ safe.contains($0) }) { return text }
    return "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

/// Splits a command line into arguments, honouring single and double quotes.
public func shellSplit(_ text: String) -> [String] {
    var tokens: [String] = []
    var current = ""
    var quote: Character? = nil
    var hasToken = false
    let chars = Array(text)
    var i = 0
    while i < chars.count {
        let c = chars[i]
        if let q = quote {
            if c == "\\" && q == "\"" && i + 1 < chars.count {
                current.append(chars[i + 1]); i += 2; continue
            }
            if c == q { quote = nil } else { current.append(c) }
        } else if c == "'" || c == "\"" {
            quote = c; hasToken = true
        } else if c == "\\" && i + 1 < chars.count {
            current.append(chars[i + 1]); i += 2; continue
        } else if c.isWhitespace {
            if hasToken { tokens.append(current); current = ""; hasToken = false }
        } else {
            current.append(c); hasToken = true
        }
        i += 1
    }
    if hasToken { tokens.append(current) }
    return tokens
}

/// Expands a leading `~` and `%d` the way ssh does for config paths.
public func expandHomeTokens(_ raw: String, home: URL) -> String {
    var path = raw
    if path == "~" || path.hasPrefix("~/") {
        path = home.path + path.dropFirst(1)
    }
    path = path.replacingOccurrences(of: "%d", with: home.path)
    return (path as NSString).expandingTildeInPath
}

/// The local hostname as `gethostname()` reports it (what ssh-keygen uses for default comments).
public func localHostName() -> String {
    var buffer = [CChar](repeating: 0, count: 256)
    gethostname(&buffer, buffer.count)
    return String(cString: buffer)
}

// MARK: - File helpers

public enum FileIO {
    /// Writes data to a temporary file in the same directory, applies `permissions`, then renames over the target.
    public static func atomicWrite(_ data: Data, to url: URL, permissions: Int = 0o600) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).tmp-\(UUID().uuidString.prefix(8))")
        guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: permissions]) else {
            throw UserFacingError(Localized.text("无法写入 \(directory.path)"))
        }
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard rename(temporary.path, url.path) == 0 else {
            throw UserFacingError(Localized.text("无法保存 \(url.lastPathComponent)：\(String(cString: strerror(errno)))"))
        }
        chmod(url.path, mode_t(permissions))
    }

    public static func readPrefix(of url: URL, count: Int) -> Data {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return Data() }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: count)) ?? Data()
    }

    public static func permissions(of url: URL) -> Int? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let value = attributes[.posixPermissions] as? NSNumber else { return nil }
        return value.intValue
    }
}

// MARK: - TCP probe

public enum PortProbe {
    /// True when something accepts TCP connections on host:port. Never blocks longer than `timeout`.
    public static func canConnect(host: String, port: UInt16, timeout: TimeInterval = 0.3) -> Bool {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        hints.ai_family = AF_UNSPEC
        var info: UnsafeMutablePointer<addrinfo>? = nil
        guard getaddrinfo(host, String(port), &hints, &info) == 0, let first = info else { return false }
        defer { freeaddrinfo(info) }
        var current: UnsafeMutablePointer<addrinfo>? = first
        while let entry = current {
            let addr = entry.pointee
            if tryConnect(address: addr.ai_addr, length: addr.ai_addrlen, family: addr.ai_family,
                          type: addr.ai_socktype, protocol: addr.ai_protocol, timeout: timeout) {
                return true
            }
            current = addr.ai_next
        }
        return false
    }

    private static func tryConnect(address: UnsafePointer<sockaddr>?, length: socklen_t, family: Int32,
                                   type: Int32, protocol proto: Int32, timeout: TimeInterval) -> Bool {
        guard let address else { return false }
        let fd = socket(family, type, proto)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        if connect(fd, address, length) == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var poller = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&poller, 1, Int32(timeout * 1000)) > 0 else { return false }
        var error: Int32 = 0
        var size = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &size)
        return error == 0
    }
}
