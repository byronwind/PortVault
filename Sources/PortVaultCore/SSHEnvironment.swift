import Foundation

/// Locations of the OpenSSH files and binaries the app works with.
///
/// `~/.ssh/config` is only ever read. Keys and known_hosts are modified only after an explicit user action.
public struct SSHEnvironment: Sendable, Equatable {
    public var homeDirectory: URL
    public var sshDirectory: URL
    /// The user configuration file to parse; nil disables host parsing.
    public var configPath: URL?
    public var ssh: URL
    public var sshKeygen: URL
    public var sshAdd: URL
    public var askPassHelper: URL?

    public init(
        homeDirectory: URL,
        sshDirectory: URL,
        configPath: URL?? = nil,
        ssh: URL = URL(fileURLWithPath: "/usr/bin/ssh"),
        sshKeygen: URL = URL(fileURLWithPath: "/usr/bin/ssh-keygen"),
        sshAdd: URL = URL(fileURLWithPath: "/usr/bin/ssh-add"),
        askPassHelper: URL? = nil
    ) {
        self.homeDirectory = homeDirectory
        self.sshDirectory = sshDirectory
        // configPath: .some(nil) = no config, nil = default <sshDirectory>/config
        self.configPath = configPath ?? sshDirectory.appendingPathComponent("config")
        self.ssh = ssh
        self.sshKeygen = sshKeygen
        self.sshAdd = sshAdd
        self.askPassHelper = askPassHelper ?? SSHEnvironment.locateAskPassHelper()
    }

    /// Resolves the current user's paths the same way ssh does (password database, not `$HOME`).
    /// `PORTVAULT_SSH_DIR` overrides the directory, which keeps tests and fixtures away from the real `~/.ssh`.
    public static func current(sshDirectoryOverride: String? = nil, configPathOverride: String? = nil) -> SSHEnvironment {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let override = sshDirectoryOverride ?? ProcessInfo.processInfo.environment["PORTVAULT_SSH_DIR"]
        let directory = (override?.isEmpty == false) ? URL(fileURLWithPath: (override! as NSString).expandingTildeInPath) : home.appendingPathComponent(".ssh", isDirectory: true)
        var config: URL??
        if let configPathOverride, !configPathOverride.isEmpty {
            config = .some(URL(fileURLWithPath: (configPathOverride as NSString).expandingTildeInPath))
        } else {
            config = nil
        }
        return SSHEnvironment(homeDirectory: home, sshDirectory: directory, configPath: config)
    }

    /// known_hosts files in lookup order; only those that exist are returned.
    public var knownHostsPaths: [URL] {
        [sshDirectory.appendingPathComponent("known_hosts"), URL(fileURLWithPath: "/etc/ssh/ssh_known_hosts")]
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    public var isDefaultDirectory: Bool {
        sshDirectory.standardizedFileURL.path == homeDirectory.appendingPathComponent(".ssh").standardizedFileURL.path
    }

    /// Expands `~` and `%d` in a config value into an absolute path.
    public func absolutePath(_ raw: String) -> String {
        var path = raw
        if path == "~" || path.hasPrefix("~/") { path = homeDirectory.path + path.dropFirst(1) }
        path = path.replacingOccurrences(of: "%d", with: homeDirectory.path)
        return (path as NSString).expandingTildeInPath
    }

    private static func locateAskPassHelper() -> URL? {
        var candidates: [URL] = []
        if let custom = ProcessInfo.processInfo.environment["PORTVAULT_ASKPASS_HELPER"], !custom.isEmpty {
            candidates.append(URL(fileURLWithPath: custom))
        }
        if let executable = Bundle.main.executableURL {
            candidates.append(executable.deletingLastPathComponent().appendingPathComponent("portvault-askpass"))
        }
        let bundle = Bundle.main.bundleURL
        candidates.append(bundle.appendingPathComponent("Contents/MacOS/portvault-askpass"))
        candidates.append(bundle.appendingPathComponent("Contents/Helpers/portvault-askpass"))
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
}
