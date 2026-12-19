import AppKit
import PortVaultCore

enum Clipboard {
    @MainActor static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

enum Finder {
    @MainActor static func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @MainActor static func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }
}

/// Terminal emulators on this Mac that PortVault knows how to drive.
@MainActor
enum TerminalRegistry {
    static func installed() -> [TerminalApps.Terminal] {
        TerminalApps.all.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.identifier) != nil }
    }
}

/// macOS words the menu bar's standard items (File, Edit, Settings…) in the language it picked
/// for the app when it launched, which no in-app switch can change. Saving the choice where
/// System Settings › Language & Region › Applications saves it makes the next launch use it
/// too, so nothing is left in the previous language after a restart.
@MainActor
enum SystemLanguage {
    private static let key = "AppleLanguages"

    static func follow(_ language: AppSettings.Language) {
        guard let localization = language.localization else {
            UserDefaults.standard.removeObject(forKey: key)  // back to whatever macOS uses
            return
        }
        UserDefaults.standard.set([localization], forKey: key)
    }
}

/// Opens `ssh <alias>` in the user's terminal. The app itself never holds an SSH session.
///
/// Every terminal gets the command the way its own documentation says; Terminal.app is the
/// fallback whenever the chosen one cannot be used.
enum TerminalLauncher {
    private static let ghostty = "com.mitchellh.ghostty"
    private static let kitty = "net.kovidgoyal.kitty"
    private static let alacritty = "org.alacritty"
    private static let wezterm = "com.github.wez.wezterm"

    /// `notify` receives a sentence to show when the chosen terminal could not be used.
    @MainActor static func connect(alias: String, terminalID: String, notify: ((String) -> Void)? = nil) {
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: terminalID) {
            let command = shellCommand(alias)
            switch terminalID {
            case TerminalApps.terminal.identifier:
                connectViaTerminalApp(alias: alias)
                return
            case TerminalApps.iTerm2.identifier:
                if openIniTerm(command: "ssh " + shellQuote(alias)) { return }
            case ghostty:
                // `open -na Ghostty --args -e <command>`: a separate instance whose window
                // closes when the command ends.
                openNewInstance(app, arguments: ["-e"] + command, alias: alias)
                return
            case kitty:
                openNewInstance(app, arguments: command, alias: alias)
                return
            case alacritty:
                openNewInstance(app, arguments: ["--command"] + command, alias: alias)
                return
            case wezterm:
                if runWezTermCLI(app, command: command) { return }
            default:
                break
            }
        } else {
            notify?(Localized.text("未找到 \(TerminalApps.named(terminalID)?.name ?? terminalID)，已改用 Terminal.app"))
        }
        connectViaTerminalApp(alias: alias)
    }

    /// `exec ssh <alias>` in a login shell, so the session gets the same PATH and
    /// environment as a terminal the user opens by hand.
    private static func shellCommand(_ alias: String) -> [String] {
        [ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh", "-l", "-c", "exec ssh " + shellQuote(alias)]
    }

    @MainActor private static func openNewInstance(_ app: URL, arguments: [String], alias: String) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.arguments = arguments
        NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, error in
            guard error != nil else { return }
            Task { @MainActor in connectViaTerminalApp(alias: alias) }
        }
    }

    /// `wezterm start -- <command>` opens a window in the running WezTerm, or starts it.
    @MainActor private static func runWezTermCLI(_ app: URL, command: [String]) -> Bool {
        let cli = app.appendingPathComponent("Contents/MacOS/wezterm")
        guard FileManager.default.isExecutableFile(atPath: cli.path) else { return false }
        let process = Process()
        process.executableURL = cli
        process.arguments = ["start", "--"] + command
        return (try? process.run()) != nil
    }

    /// Handing a self-deleting `.command` file to Terminal.app needs no Automation permission.
    @MainActor private static func connectViaTerminalApp(alias: String) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("portvault-connect-\(UUID().uuidString.prefix(8)).command")
        let script = "#!/bin/sh\nrm -f \"$0\" 2>/dev/null\nexec ssh \(shellQuote(alias))\n"
        do {
            try Data(script.utf8).write(to: url)
            chmod(url.path, 0o755)
        } catch {
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = false
        NSWorkspace.shared.open([url], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
                                configuration: configuration) { _, error in
            if error != nil { try? FileManager.default.removeItem(at: url) }
        }
    }

    private static func openIniTerm(command: String) -> Bool {
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let source = """
        tell application id "\(TerminalApps.iTerm2.identifier)"
            activate
            tell current window
                create window with default profile
                tell current session
                    write text "\(escaped)"
                end tell
            end tell
        end tell
        """
        guard let script = NSAppleScript(source: source) else { return false }
        var failure: NSDictionary?
        _ = script.executeAndReturnError(&failure)
        // The descriptor comes back either way; the dictionary is the only failure signal.
        return failure == nil
    }
}

/// Calls back (debounced) whenever something inside a directory changes.
final class DirectoryWatcher {
    private let url: URL
    private let delay: TimeInterval
    private let onChange: () -> Void
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?

    init(url: URL, delay: TimeInterval, onChange: @escaping () -> Void) {
        self.url = url
        self.delay = delay
        self.onChange = onChange
        start()
    }

    deinit {
        source?.cancel()
        pending?.cancel()
    }

    private func start() {
        let descriptor = open(url.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .extend, .attrib, .rename, .delete, .revoke],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            // The directory may have been replaced, so always re-open it.
            self?.source?.cancel()
            self?.source = nil
            self?.schedule()
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
    }

    private func schedule() {
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.start()
            self?.onChange()
        }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }
}

/// Screenshots of the app's own windows. Used by the `--snapshot` self-check so every page
/// can be verified visually without Screen Recording permission.
@MainActor
enum WindowCapture {
    static func captureVisibleWindows(to directory: URL, prefix: String) -> [URL] {
        var written: [URL] = []
        // Deprecated in favour of ScreenCaptureKit, which would ask for Screen Recording
        // permission; capturing the app's own windows this way needs none.
        for window in NSApp.windows where window.isVisible && window.frame.width > 80 && window.frame.height > 80 {
            guard let image = CGWindowListCreateImage(.null, .optionIncludingWindow, CGWindowID(window.windowNumber),
                                                      [.bestResolution, .boundsIgnoreFraming]) else { continue }
            let bitmap = NSBitmapImageRep(cgImage: image)
            guard let data = bitmap.representation(using: .png, properties: [:]) else { continue }
            let url = directory.appendingPathComponent("\(prefix)-\(written.count).png")
            guard (try? data.write(to: url)) != nil else { continue }
            written.append(url)
        }
        return written
    }
}
