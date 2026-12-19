import AppKit
import PortVaultCore

/// The Help menu's contents: the bundled README and a keyboard-shortcut reference.
@MainActor
enum HelpCenter {
    /// Finds README.md: bundled in the app, next to a bare executable, or at the package root.
    static func readmeURL() -> URL? {
        var candidates: [URL] = []
        if let resource = Bundle.main.resourceURL {
            candidates.append(resource.appendingPathComponent("README.md"))
        }
        if let executable = Bundle.main.executableURL {
            candidates.append(executable.deletingLastPathComponent().appendingPathComponent("README.md"))
            // SwiftPM layout: .build/<config>/<product> → package root.
            candidates.append(executable.deletingLastPathComponent()
                .appendingPathComponent("../../README.md"))
        }
        return candidates.first { FileManager.default.fileExists(atPath: $0.standardizedFileURL.path) }?
            .standardizedFileURL
    }

    static func openReadme() {
        guard let url = readmeURL() else {
            NSAlert.show(Localized.text("没有找到使用说明（README.md）"), style: .warning)
            return
        }
        NSWorkspace.shared.open(url)
    }

}

/// Small NSAlert helpers shared by the help center.
extension NSAlert {
    static func show(_ message: String, style: NSAlert.Style = .informational) {
        let alert = NSAlert()
        alert.messageText = message
        alert.alertStyle = style
        alert.runModal()
    }

    static func show(message: String, informative: String, style: NSAlert.Style) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = informative
        alert.alertStyle = style
        alert.runModal()
    }
}
