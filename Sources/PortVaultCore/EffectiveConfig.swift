import Foundation

/// One `keyword value` line as printed by `ssh -G`, i.e. what ssh will really use.
public struct EffectiveEntry: Sendable, Equatable, Identifiable {
    public let id: Int
    public let keyword: String
    public let value: String
}

public enum EffectiveConfigResolver {
    public static func arguments(configPath: URL?, alias: String) -> [String] {
        var arguments = ["-G"]
        if let configPath { arguments += ["-F", configPath.path] }
        arguments += ["--", alias]
        return arguments
    }

    public static func parse(_ text: String) -> [EffectiveEntry] {
        var entries: [EffectiveEntry] = []
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
            guard let keyword = parts.first, !keyword.isEmpty else { continue }
            let value = parts.count > 1 ? String(parts[1]) : ""
            entries.append(EffectiveEntry(id: entries.count, keyword: String(keyword), value: value.trimmingCharacters(in: .whitespaces)))
        }
        return entries
    }

    /// Runs `ssh -G`, which only prints the effective configuration and never connects anywhere.
    public static func fetch(ssh: URL, configPath: URL?, alias: String, timeout: TimeInterval = 8) async throws -> [EffectiveEntry] {
        let output = try await runProcess(ssh, arguments: arguments(configPath: configPath, alias: alias), timeout: timeout)
        guard output.isSuccess else {
            let reason = output.firstErrorLine
            throw UserFacingError(reason.isEmpty ? Localized.text("ssh -G 失败（退出码 \(output.status)）") : reason)
        }
        return parse(output.stdout)
    }

    /// The identity files ssh tries when no `IdentityFile` is configured (no config file is read).
    public static func fetchDefaultIdentityFiles(ssh: URL) async -> [String] {
        guard let output = try? await runProcess(ssh, arguments: ["-F", "/dev/null", "-G", "hm-baseline"], timeout: 8),
              output.isSuccess else {
            return SSHConfigDocument.defaultIdentityFileNames.map { "~/.ssh/" + $0 }
        }
        return parse(output.stdout).filter { $0.keyword == "identityfile" }.map { $0.value }
    }
}
