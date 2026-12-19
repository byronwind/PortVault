import Foundation

public struct ForwardRule: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case local
        case remote
        case dynamic

        public var flag: String {
            switch self {
            case .local: return "-L"
            case .remote: return "-R"
            case .dynamic: return "-D"
            }
        }

        public var title: String {
            switch self {
            case .local: return Localized.text("本地转发")
            case .remote: return Localized.text("远程转发")
            case .dynamic: return Localized.text("动态 SOCKS")
            }
        }

        public var detail: String {
            switch self {
            case .local: return Localized.text("把远端的端口映射到本机，访问 localhost 即可")
            case .remote: return Localized.text("把本机的端口映射到远端，让服务器反向访问本机")
            case .dynamic: return Localized.text("在本机开一个 SOCKS5 代理，流量经该主机出去")
            }
        }

        /// Short text used in summaries, e.g. "18080 → localhost:8080".
        public func summary(of rule: ForwardRule) -> String {
            let bind = rule.bindAddress.isEmpty ? "" : rule.bindAddress + ":"
            switch self {
            case .local, .remote: return "\(bind)\(rule.port) → \(rule.targetHost):\(rule.targetPort)"
            case .dynamic: return "SOCKS \(bind)\(rule.port)"
            }
        }
    }

    public var id: UUID = UUID()
    public var kind: Kind = .local
    /// Listen address; empty lets ssh choose (loopback).
    public var bindAddress: String = ""
    /// Port that listens for connections.
    public var port: Int = 8080
    /// Where traffic is delivered (local / remote only).
    public var targetHost: String = "localhost"
    public var targetPort: Int = 80

    public init(kind: Kind = .local, bindAddress: String = "", port: Int = 8080, targetHost: String = "localhost", targetPort: Int = 80) {
        self.kind = kind
        self.bindAddress = bindAddress
        self.port = port
        self.targetHost = targetHost
        self.targetPort = targetPort
    }

    /// The argument passed after `-L` / `-R` / `-D`, with IPv6 literals bracketed.
    public var argument: String {
        func bracket(_ text: String) -> String { text.contains(":") && !text.hasPrefix("[") ? "[\(text)]" : text }
        let bind = bindAddress.isEmpty ? "" : bracket(bindAddress) + ":"
        switch kind {
        case .local, .remote: return "\(bind)\(port):\(targetHost):\(targetPort)"
        case .dynamic: return "\(bind)\(port)"
        }
    }

    public var validationError: String? {
        if !(1...65535).contains(port) { return Localized.text("监听端口须在 1–65535 之间") }
        if bindAddress.contains(where: { $0.isWhitespace || $0 == "'" || $0 == "\"" }) { return Localized.text("绑定地址不能包含空格或引号") }
        if kind != .dynamic {
            let host = targetHost.trimmingCharacters(in: .whitespaces)
            if host.isEmpty { return Localized.text("请填写目标主机") }
            if host.contains(where: { $0.isWhitespace || $0 == "'" || $0 == "\"" }) { return Localized.text("目标主机不能包含空格或引号") }
            if !(1...65535).contains(targetPort) { return Localized.text("目标端口须在 1–65535 之间") }
        }
        return nil
    }

    /// Address used to probe whether the listener is up.
    public var probeHost: String {
        let bind = bindAddress.lowercased()
        return (bind.isEmpty || bind == "*" || bind == "0.0.0.0" || bind == "::" || bind == "localhost") ? "127.0.0.1" : bind
    }
}

/// A saved set of port forwards over one ssh connection. Stored in the app's own file;
/// the ssh config is never touched.
public struct TunnelDefinition: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID = UUID()
    public var name: String = Localized.text("新建隧道")
    /// Alias from ssh config (or `user@host`).
    public var host: String = ""
    public var rules: [ForwardRule] = [ForwardRule()]
    public var autoReconnect: Bool = true
    /// Seconds; 0 leaves keepalives to the ssh config.
    public var keepaliveInterval: Int = 30
    public var exitOnForwardFailure: Bool = true
    /// Extra arguments appended verbatim, e.g. `-v` or `-o ConnectTimeout=10`.
    public var extraArguments: String = ""
    public var startAtLaunch: Bool = false
    public var notes: String = ""

    public init() {}

    public var validationError: String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return Localized.text("请填写隧道名称") }
        let target = host.trimmingCharacters(in: .whitespaces)
        if target.isEmpty { return Localized.text("请选择主机") }
        if target.hasPrefix("-") { return Localized.text("主机别名无效") }
        if target.contains(where: { $0.isWhitespace || $0 == "'" || $0 == "\"" }) { return Localized.text("主机别名无效") }
        if rules.isEmpty { return Localized.text("至少需要一条转发规则") }
        for rule in rules {
            if let message = rule.validationError { return Localized.text("\(rule.kind.title)：\(message)") }
        }
        return nil
    }

    public var summary: String {
        rules.map { $0.kind.summary(of: $0) }.joined(separator: "  ·  ")
    }

    /// Arguments for `ssh`. Tunnels never share a ControlMaster socket with interactive
    /// sessions, so each one is an independent connection that can be stopped on its own.
    public func sshArguments(configPath: URL?) -> [String] {
        var arguments = ["-N", "-o", "ControlMaster=no", "-o", "ControlPath=none"]
        if exitOnForwardFailure { arguments += ["-o", "ExitOnForwardFailure=yes"] }
        if keepaliveInterval > 0 {
            arguments += ["-o", "ServerAliveInterval=\(keepaliveInterval)", "-o", "ServerAliveCountMax=3"]
        }
        if let configPath { arguments += ["-F", configPath.path] }
        for rule in rules { arguments += [rule.kind.flag, rule.argument] }
        arguments += shellSplit(extraArguments)
        arguments += ["--", host.trimmingCharacters(in: .whitespaces)]
        return arguments
    }

    public func commandLine(configPath: URL?) -> String {
        (["ssh"] + sshArguments(configPath: configPath)).map(shellQuote).joined(separator: " ")
    }
}
