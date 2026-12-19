import Foundation

/// Terminal emulators PortVault can hand `ssh <alias>` to.
///
/// Each one has a launch recipe in the app layer (`TerminalLauncher`). The registry itself
/// keeps no AppKit dependency so settings and tests stay free of it.
public enum TerminalApps {
    public struct Terminal: Identifiable, Hashable, Sendable {
        /// The app's bundle identifier; what the settings file stores.
        public let identifier: String
        public let name: String

        public init(identifier: String, name: String) {
            self.identifier = identifier
            self.name = name
        }

        public var id: String { identifier }
    }

    /// Always present on macOS, and the fallback when the chosen terminal is gone.
    public static let terminal = Terminal(identifier: "com.apple.Terminal", name: "Terminal.app")
    public static let iTerm2 = Terminal(identifier: "com.googlecode.iterm2", name: "iTerm2")

    /// In picker order.
    public static let all: [Terminal] = [
        terminal,
        iTerm2,
        Terminal(identifier: "com.mitchellh.ghostty", name: "Ghostty"),
        Terminal(identifier: "net.kovidgoyal.kitty", name: "kitty"),
        Terminal(identifier: "org.alacritty", name: "Alacritty"),
        Terminal(identifier: "com.github.wez.wezterm", name: "WezTerm"),
    ]

    public static func named(_ identifier: String) -> Terminal? {
        all.first { $0.identifier == identifier }
    }
}
