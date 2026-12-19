import Foundation
import Observation

public enum TunnelState: Sendable, Equatable {
    case idle
    case starting
    case running
    case stopping
    case failed(String)

    public var isActive: Bool { self == .starting || self == .running }

    public var label: String {
        switch self {
        case .idle: return Localized.text("未运行")
        case .starting: return Localized.text("连接中")
        case .running: return Localized.text("运行中")
        case .stopping: return Localized.text("停止中")
        case .failed: return Localized.text("出错")
        }
    }

    public var failure: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
}

public struct TunnelLogLine: Identifiable, Sendable, Equatable {
    public let id: Int
    public let date: Date
    public let text: String
    public let isError: Bool
}

/// Runtime state of one tunnel: the ssh process, its log and listening ports.
@MainActor @Observable
public final class TunnelSession {
    public let id: UUID
    public internal(set) var state: TunnelState = .idle
    public internal(set) var pid: Int32?
    public internal(set) var startedAt: Date?
    public internal(set) var lastExitStatus: Int32?
    public internal(set) var lastExitAt: Date?
    public internal(set) var log: [TunnelLogLine] = []
    /// Local ports confirmed to accept connections.
    public internal(set) var listeningPorts: Set<Int> = []
    public internal(set) var restartCount: Int = 0
    public internal(set) var nextRetryAt: Date?
    public internal(set) var lastCommand: String = ""
    /// The definition used for the current or most recent run.
    public internal(set) var definition: TunnelDefinition?

    var process: StreamingProcess?
    var retryTask: Task<Void, Never>?
    var probeTask: Task<Void, Never>?
    var askPassSession: String?
    var logSequence = 0

    init(id: UUID) {
        self.id = id
    }

    func transition(to newState: TunnelState) {
        state = newState
    }

    func append(_ text: String, isError: Bool) {
        guard !text.isEmpty else { return }
        logSequence += 1
        log.append(TunnelLogLine(id: logSequence, date: Date(), text: text, isError: isError))
        if log.count > TunnelManager.logLimit { log.removeFirst(log.count - TunnelManager.logLimit) }
    }

    public func clearLog() { log = [] }
}

/// Starts, watches and stops `ssh -N` tunnel processes. Everything goes through the
/// system ssh binary, so the user's ssh config, agent and jump hosts apply exactly as
/// they would on the command line.
@MainActor @Observable
public final class TunnelManager {
    public static let logLimit = 2000

    public let ssh: URL
    // Strong on purpose: without the server alive, ssh would have no way to ask for a passphrase.
    private let askPass: AskPassServer?
    /// Shows the app's dialog when ssh asks for a passphrase / password / host key confirmation.
    public var promptHandler: AskPassHandler?
    /// `-F` for ssh when the user does not parse the default config.
    public var configPath: URL?
    public private(set) var sessions: [UUID: TunnelSession] = [:]
    /// askpass token -> tunnel, so a prompt can be attributed to the tunnel that raised it.
    public private(set) var tokenOwners: [String: UUID] = [:]

    public init(ssh: URL, askPass: AskPassServer?, promptHandler: AskPassHandler?) {
        self.ssh = ssh
        self.askPass = askPass
        self.promptHandler = promptHandler
    }

    public func session(for id: UUID) -> TunnelSession {
        if let existing = sessions[id] { return existing }
        let session = TunnelSession(id: id)
        sessions[id] = session
        return session
    }

    public func forget(id: UUID) {
        guard sessions[id]?.state.isActive != true else { return }
        sessions.removeValue(forKey: id)
        tokenOwners = tokenOwners.filter { $0.value != id }
    }

    public func tunnelID(forAskPassToken token: String) -> UUID? { tokenOwners[token] }

    public var runningCount: Int {
        sessions.values.filter { $0.state == .running }.count
    }

    public var activeCount: Int {
        sessions.values.filter { $0.state.isActive }.count
    }

    // MARK: Start / stop

    public func start(_ definition: TunnelDefinition) {
        let session = session(for: definition.id)
        session.retryTask?.cancel()
        session.retryTask = nil
        session.nextRetryAt = nil
        if let message = definition.validationError {
            session.transition(to: .failed(message))
            return
        }
        guard !session.state.isActive else { return }
        session.definition = definition

        let arguments = definition.sshArguments(configPath: configPath)
        let command = definition.commandLine(configPath: configPath)
        var extra: [String: String] = [:]
        if let askPass, askPass.isAvailable, let promptHandler {
            let token = "tunnel-\(UUID().uuidString)"
            let sessionID = session.id
            askPass.register(session: token) { [weak self] request in
                let reply = await promptHandler(request)
                if case .cancel = reply { await self?.noteUserCancelled(sessionID: sessionID) }
                return reply
            }
            session.askPassSession = token
            tokenOwners[token] = session.id
            extra = askPass.environment(session: token)
        }

        let process = StreamingProcess()
        process.onLine = { stream, line in
            Task { @MainActor in session.append(line, isError: stream == .stderr) }
        }
        process.onExit = { status in
            Task { @MainActor in self.didExit(session, status: status) }
        }
        do {
            try process.start(executable: ssh, arguments: arguments, environment: extra)
        } catch {
            session.transition(to: .failed(Localized.text("无法启动 ssh：\(error.localizedDescription)")))
            return
        }
        session.process = process
        session.pid = process.pid
        session.startedAt = Date()
        session.lastExitStatus = nil
        session.listeningPorts = []
        session.transition(to: .starting)
        session.append("$ " + command, isError: false)
        beginProbe(session, definition: definition)
    }

    public func stop(_ id: UUID) {
        guard let session = sessions[id] else { return }
        session.retryTask?.cancel()
        session.retryTask = nil
        session.nextRetryAt = nil
        guard let process = session.process, process.isRunning else {
            session.transition(to: .idle)
            return
        }
        session.transition(to: .stopping)
        session.append(Localized.text("正在停止…"), isError: false)
        process.terminate()
        Task { @MainActor [weak process] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard process?.isRunning == true else { return }
            process?.kill()
        }
    }

    public func restart(_ definition: TunnelDefinition) {
        stop(definition.id)
        let session = session(for: definition.id)
        Task { @MainActor in
            // Give the old process a moment to release its ports.
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard session.state != .starting else { return }
            self.start(definition)
        }
    }

    public func stopAll() {
        for sessionID in Array(sessions.keys) { stop(sessionID) }
    }

    public func commandLine(for definition: TunnelDefinition) -> String {
        definition.commandLine(configPath: configPath)
    }

    private func noteUserCancelled(sessionID: UUID) {
        // Treat a cancelled prompt like "stop": ssh would otherwise keep re-asking.
        stop(sessionID)
    }

    private func didExit(_ session: TunnelSession, status: Int32) {
        session.probeTask?.cancel()
        if let token = session.askPassSession {
            askPass?.unregister(session: token)
            tokenOwners.removeValue(forKey: token)
            session.askPassSession = nil
        }
        session.pid = nil
        session.process = nil
        session.listeningPorts = []
        session.lastExitStatus = status
        session.lastExitAt = Date()

        switch session.state {
        case .stopping, .idle:
            session.transition(to: .idle)
        case .starting, .running, .failed:
            let reason = Self.failureReason(log: session.log, status: status)
            session.transition(to: .failed(reason))
            if let definition = session.definition, definition.autoReconnect {
                scheduleRetry(session, definition: definition)
            }
        }
    }

    private func scheduleRetry(_ session: TunnelSession, definition: TunnelDefinition) {
        session.retryTask?.cancel()
        session.restartCount += 1
        let delay = min(60.0, pow(2.0, Double(min(session.restartCount, 6))))
        session.nextRetryAt = Date().addingTimeInterval(delay)
        session.append(String(format: Localized.text("%.0f 秒后重连（第 %d 次）"), delay, session.restartCount), isError: false)
        session.retryTask = Task { @MainActor [weak self, weak session] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self, let session, session.state.isFailure else { return }
            session.nextRetryAt = nil
            self.start(definition)
        }
    }

    /// Marks the tunnel so auto-reconnect does not fight the user's decision to give up.
    public func disableAutoReconnect(_ id: UUID) {
        guard var definition = sessions[id]?.definition else { return }
        definition.autoReconnect = false
        sessions[id]?.definition = definition
    }

    // MARK: Listening detection

    private func beginProbe(_ session: TunnelSession, definition: TunnelDefinition) {
        session.probeTask?.cancel()
        let targets = definition.rules.filter { $0.kind != .remote }
            .map { ($0.probeHost, UInt16(clamping: $0.port)) }
        session.probeTask = Task { @MainActor [weak session] in
            let deadline = Date().addingTimeInterval(20)
            var open: Set<Int> = []
            // Authentication needs a moment; probing immediately would only find other processes.
            try? await Task.sleep(nanoseconds: 500_000_000)
            while !Task.isCancelled, Date() < deadline {
                guard let session, session.state == .starting else { return }
                for (address, port) in targets where !open.contains(Int(port)) {
                    let reachable = await Task.detached(priority: .utility) {
                        PortProbe.canConnect(host: address, port: port, timeout: 0.3)
                    }.value
                    if reachable { open.insert(Int(port)) }
                }
                session.listeningPorts = open
                if open.count == targets.count {
                    session.transition(to: .running)
                    return
                }
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
            // Still alive with no reachable listener: remote-only forwards, or a bind address
            // this probe cannot reach. The ssh process being alive is the best signal we have.
            if let session, session.state == .starting { session.transition(to: .running) }
        }
    }

    // MARK: Diagnostics

    /// Turns the tail of the log into one readable reason.
    public nonisolated static func failureReason(log: [TunnelLogLine], status: Int32) -> String {
        let patterns: [(String, String)] = [
            ("permission denied", Localized.text("认证被拒绝（Permission denied）")),
            ("too many authentication failures", Localized.text("认证尝试次数过多")),
            ("could not resolve hostname", Localized.text("无法解析主机名")),
            ("connection refused", Localized.text("连接被拒绝")),
            ("no route to host", Localized.text("网络不可达")),
            ("network is unreachable", Localized.text("网络不可达")),
            ("connection timed out", Localized.text("连接超时")),
            ("operation timed out", Localized.text("连接超时")),
            ("host key verification failed", Localized.text("Host key 校验失败")),
            ("remote port forwarding failed", Localized.text("远程端口转发被服务器拒绝")),
            ("address already in use", Localized.text("本地端口已被占用")),
            ("cannot listen to port", Localized.text("本地端口已被占用")),
            ("cannot bind", Localized.text("无法绑定监听地址")),
            ("timeout, server", Localized.text("连接超时（服务器没有响应）")),
            ("closed by remote host", Localized.text("连接被远端关闭")),
            ("connection closed", Localized.text("连接已断开")),
            ("connection to", Localized.text("连接已断开")),
            ("connection reset", Localized.text("连接被重置")),
            ("broken pipe", Localized.text("连接已断开")),
            ("connection refused", Localized.text("连接被拒绝")),
            ("command-line line 0", Localized.text("ssh 参数有误")),
            ("not found in", Localized.text("主机别名在 ssh config 中不存在")),
        ]
        for line in log.suffix(60).reversed() where line.isError {
            let text = line.text.lowercased()
            for (needle, reason) in patterns where text.contains(needle) { return reason }
        }
        if status == 0 { return Localized.text("ssh 已正常退出") }
        let lastError = log.last(where: \.isError)?.text ?? ""
        return lastError.isEmpty ? Localized.text("ssh 已退出（状态 \(status)）") : lastError
    }
}

extension TunnelState {
    public var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }
}
