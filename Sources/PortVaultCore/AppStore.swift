import Foundation

public struct AppSettings: Codable, Sendable, Equatable {
    /// `system` follows whatever language macOS picked for the app.
    public enum Language: String, Codable, CaseIterable, Sendable {
        case system
        case english = "en"
        case chinese = "zh-Hans"

        /// The `.lproj` to resolve strings in; nil means the app bundle's own choice.
        public var localization: String? {
            self == .system ? nil : rawValue
        }
    }

    public enum Appearance: String, Codable, CaseIterable, Sendable {
        case system, light, dark
    }

    /// Empty means the default: ~/.ssh and ~/.ssh/config.
    public var sshDirectory: String = ""
    public var configPath: String = ""
    /// Bundle identifier of the terminal that "Connect in Terminal" hands the command to.
    public var terminalID: String = TerminalApps.terminal.identifier
    public var language: Language = .system
    public var appearance: Appearance = .system
    public var stopTunnelsOnQuit: Bool = true
    public var autoStartMarkedTunnels: Bool = true
    public var confirmKnownHostsRemoval: Bool = true
    public var confirmKeyTrash: Bool = true
    /// The vault agent asks before every signature (the confirm dialog belongs to the app).
    public var vaultConfirmSignatures: Bool = false

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case sshDirectory, configPath, terminalID, language, appearance
        case stopTunnelsOnQuit, autoStartMarkedTunnels, confirmKnownHostsRemoval, confirmKeyTrash
        case vaultConfirmSignatures
        /// Written by versions that knew only two terminals.
        case terminal
    }

    /// `"terminal"` / `"iTerm"` from older settings files.
    private static let legacyTerminals = ["terminal": TerminalApps.terminal.identifier, "iTerm": TerminalApps.iTerm2.identifier]

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        sshDirectory = try values.decodeIfPresent(String.self, forKey: .sshDirectory) ?? ""
        configPath = try values.decodeIfPresent(String.self, forKey: .configPath) ?? ""
        terminalID = try values.decodeIfPresent(String.self, forKey: .terminalID) ?? TerminalApps.terminal.identifier
        if let legacy = try values.decodeIfPresent(String.self, forKey: .terminal), let mapped = Self.legacyTerminals[legacy] {
            terminalID = mapped
        }
        // Unknown raw values fall back to the defaults instead of making the whole file unreadable.
        language = (try values.decodeIfPresent(String.self, forKey: .language)).flatMap(Language.init(rawValue:)) ?? .system
        appearance = (try values.decodeIfPresent(String.self, forKey: .appearance)).flatMap(Appearance.init(rawValue:)) ?? .system
        stopTunnelsOnQuit = try values.decodeIfPresent(Bool.self, forKey: .stopTunnelsOnQuit) ?? true
        autoStartMarkedTunnels = try values.decodeIfPresent(Bool.self, forKey: .autoStartMarkedTunnels) ?? true
        confirmKnownHostsRemoval = try values.decodeIfPresent(Bool.self, forKey: .confirmKnownHostsRemoval) ?? true
        confirmKeyTrash = try values.decodeIfPresent(Bool.self, forKey: .confirmKeyTrash) ?? true
        vaultConfirmSignatures = try values.decodeIfPresent(Bool.self, forKey: .vaultConfirmSignatures) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(sshDirectory, forKey: .sshDirectory)
        try values.encode(configPath, forKey: .configPath)
        try values.encode(terminalID, forKey: .terminalID)
        try values.encode(language, forKey: .language)
        try values.encode(appearance, forKey: .appearance)
        try values.encode(stopTunnelsOnQuit, forKey: .stopTunnelsOnQuit)
        try values.encode(autoStartMarkedTunnels, forKey: .autoStartMarkedTunnels)
        try values.encode(confirmKnownHostsRemoval, forKey: .confirmKnownHostsRemoval)
        try values.encode(confirmKeyTrash, forKey: .confirmKeyTrash)
        try values.encode(vaultConfirmSignatures, forKey: .vaultConfirmSignatures)
    }
}

/// Tags / favourite / notes for a host alias. Lives in the app's own store because
/// the ssh config itself is never written.
public struct HostMeta: Codable, Sendable, Equatable {
    public var tags: [String] = []
    public var isFavorite: Bool = false
    public var notes: String = ""

    public init(tags: [String] = [], isFavorite: Bool = false, notes: String = "") {
        self.tags = tags
        self.isFavorite = isFavorite
        self.notes = notes
    }

    public var isEmpty: Bool { tags.isEmpty && !isFavorite && notes.isEmpty }

    /// `#tag` form for display.
    public var tagLabels: [String] { tags.map { "#" + $0 } }

    /// Parses free text such as "prod, db #web" into normalised tag names.
    public static func parseTags(_ text: String) -> [String] {
        var seen = Set<String>()
        var tags: [String] = []
        for token in text.split(whereSeparator: { $0 == "," || $0.isWhitespace || $0 == ";" }) {
            let tag = token.trimmingCharacters(in: CharacterSet(charactersIn: "#")).trimmingCharacters(in: .whitespaces)
            guard !tag.isEmpty, seen.insert(tag.lowercased()).inserted else { continue }
            tags.append(tag)
        }
        return tags
    }
}

public struct StoredModel: Codable, Sendable, Equatable {
    public var version: Int = 1
    public var settings: AppSettings = AppSettings()
    public var tunnels: [TunnelDefinition] = []
    public var hostMeta: [String: HostMeta] = [:]

    public init() {}

    public func meta(for alias: String) -> HostMeta {
        hostMeta[alias.lowercased()] ?? HostMeta()
    }

    public mutating func setMeta(_ meta: HostMeta, for alias: String) {
        let key = alias.lowercased()
        if meta.isEmpty { hostMeta.removeValue(forKey: key) } else { hostMeta[key] = meta }
    }
}

/// The app's own data: one JSON file on this machine, nothing else. No secrets are kept here
/// (passphrases only ever exist in memory while an ssh process needs them).
public final class AppStore: @unchecked Sendable {
    public static let environmentOverride = "PORTVAULT_DATA_DIR"

    public let directory: URL
    private let lock = NSLock()

    public init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
    }

    /// The pre-rename data directory (kept for migration detection).
    private static let legacyDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/SSHVault", isDirectory: true)

    public static func defaultDirectory() -> URL {
        if let override = ProcessInfo.processInfo.environment[environmentOverride], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
        }
        let newDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PortVault", isDirectory: true)
        // One-time migration from the SSHVault-era data directory.
        let oldDir = legacyDirectory
        let fm = FileManager.default
        if fm.fileExists(atPath: oldDir.path),
           !fm.fileExists(atPath: newDir.appendingPathComponent("store.json").path) {
            try? fm.createDirectory(at: newDir.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.moveItem(at: oldDir, to: newDir)
        }
        return newDir
    }

    public var fileURL: URL { directory.appendingPathComponent("store.json") }
    public var backupsDirectory: URL { directory.appendingPathComponent("backups", isDirectory: true) }

    public func load() -> StoredModel {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return StoredModel() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let model = try? decoder.decode(StoredModel.self, from: data) { return model }
        // Keep the unreadable file around instead of silently replacing it.
        let stamp = Int(Date().timeIntervalSince1970)
        try? FileManager.default.moveItem(at: fileURL, to: directory.appendingPathComponent("store.unreadable-\(stamp).json"))
        return StoredModel()
    }

    public func save(_ model: StoredModel) throws {
        lock.lock()
        defer { lock.unlock() }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(model)
        try FileIO.atomicWrite(data, to: fileURL, permissions: 0o600)
    }
}
