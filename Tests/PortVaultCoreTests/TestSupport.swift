import Foundation
@testable import PortVaultCore

/// A throwaway home directory per test: nothing here can touch the real ~/.ssh.
struct TestEnvironment {
    let root: URL
    let home: URL
    let sshDirectory: URL
    let dataDirectory: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("portvault-tests-\(UUID().uuidString)", isDirectory: true)
        home = root.appendingPathComponent("home", isDirectory: true)
        sshDirectory = home.appendingPathComponent(".ssh", isDirectory: true)
        dataDirectory = root.appendingPathComponent("data", isDirectory: true)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dataDirectory.path) }
        try FileManager.default.createDirectory(at: sshDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
    }

    func write(_ text: String, named name: String, permissions: Int = 0o600) throws -> URL {
        let url = sshDirectory.appendingPathComponent(name)
        try FileIO.atomicWrite(Data(text.utf8), to: url, permissions: permissions)
        return url
    }

    func environment(configPath: URL?? = nil) -> SSHEnvironment {
        SSHEnvironment(homeDirectory: home, sshDirectory: sshDirectory, configPath: configPath, askPassHelper: TestSupport.askPassHelper)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }
}

enum TestSupport {
    /// portvault-askpass built next to the test bundle (SwiftPM puts both in .build/debug).
    static var askPassHelper: URL? {
        let bundle = Bundle(for: Anchor.self)
        var candidates = [
            bundle.bundleURL.deletingLastPathComponent().appendingPathComponent("portvault-askpass"),
            bundle.bundleURL.appendingPathComponent("Contents/MacOS/portvault-askpass"),
        ]
        if let executable = Bundle.main.executableURL {
            candidates.append(executable.deletingLastPathComponent().appendingPathComponent("portvault-askpass"))
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private final class Anchor {}

    /// Grabs a TCP port that is free right now.
    static func freePort() -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        _ = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        var bound = sockaddr_in()
        _ = withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        return Int(UInt16(bigEndian: bound.sin_port))
    }

    static func sshKeygen(_ arguments: [String]) async throws -> ProcessOutput {
        try await runProcess(URL(fileURLWithPath: "/usr/bin/ssh-keygen"), arguments: arguments, timeout: 60)
    }
}

/// UI sentences the way the user sees them, in either language.
///
/// `LocalizationTests` switches the process-wide language while other tests are running,
/// so a test must not compare against `Localized.text(...)`: its two sides could then be
/// resolved in different languages. These helpers read the English table directly and
/// accept the Chinese source wording as well.
enum UIText {
    static let packageRoot = URL(fileURLWithPath: #filePath)  // Tests/PortVaultCoreTests/TestSupport.swift
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The app's `en.lproj`, loaded as a bundle of its own: `Bundle.main` is the test runner.
    static let englishTable: Bundle = Bundle(
        path: packageRoot.appendingPathComponent("Sources/App/Resources/en.lproj", isDirectory: true).path
    ) ?? Bundle.main

    /// The English for a Chinese key; the key itself when the table has none.
    static func english(_ key: String) -> String {
        englishTable.localizedString(forKey: key, value: nil, table: nil)
    }
}

extension String {
    /// Equal to the sentence in Chinese or in English.
    func isLocalized(_ key: String) -> Bool {
        self == key || self == UIText.english(key)
    }

    /// Contains the sentence in Chinese or in English.
    func containsLocalized(_ key: String) -> Bool {
        contains(key) || contains(UIText.english(key))
    }

    /// Equal to the sentence with its placeholders filled, in either language: for messages
    /// that are built at runtime and cannot be compared against a plain key.
    func equalsFilled(_ key: String, _ arguments: [String]) -> Bool {
        self == LocalizedText.fill(key, with: arguments) || self == LocalizedText.fill(UIText.english(key), with: arguments)
    }
}
