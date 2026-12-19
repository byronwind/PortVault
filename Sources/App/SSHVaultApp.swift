import AppKit
import PortVaultCore
import SwiftUI

@main
struct PortVaultApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel.shared

    var body: some Scene {
        WindowGroup("PortVault", id: "main") {
            // Rebuilt from scratch whenever the language changes, so no view keeps text
            // resolved in the previous one.
            RootView(model: model).id(model.languageGeneration)
        }
        .defaultSize(width: 1240, height: 780)
        .commands {
            AppCommands(model: model)
        }
        .environment(\.locale, Localized.locale ?? .current)

        Settings {
            SettingsView(model: model).id(model.languageGeneration)
        }
        .environment(\.locale, Localized.locale ?? .current)

        Window(Localized.text("帮助与使用说明"), id: "help") {
            HelpView(model: model).id(model.languageGeneration)
        }
        .defaultSize(width: 500, height: 620)

        // The custom About window replaces the standard panel; opened from the app menu.
        Window(Localized.text("关于 PortVault"), id: "about") {
            AboutView(model: model).id(model.languageGeneration)
        }
        .defaultSize(width: 360, height: 500)
        .windowResizability(.contentSize)

        MenuBarExtra("PortVault", systemImage: model.menuBarSymbol) {
            MenuBarView(model: model).id(model.languageGeneration)
        }
        .menuBarExtraStyle(.menu)
        .environment(\.locale, Localized.locale ?? .current)
    }
}

struct AppCommands: Commands {
    let model: AppModel

    var body: some Commands {
        // Menu titles come from Localized.text, so the menus have to be rebuilt whenever the
        // language changes: reading the generation is what makes this body depend on it.
        let _ = model.languageGeneration
        CommandGroup(replacing: .newItem) {
            Button(Localized.text("新建隧道")) { model.createTunnel(for: nil) }
                .keyboardShortcut("n")
            Button(Localized.text("新建主机")) { model.beginNewHost() }
                .keyboardShortcut("n", modifiers: [.command, .option])
            Button(Localized.text("生成密钥…")) { model.section = .generateKey }
                .keyboardShortcut("n", modifiers: [.command, .shift])
        }
        CommandGroup(after: .toolbar) {
            Button(Localized.text("重新扫描")) { Task { await model.reloadAll() } }
                .keyboardShortcut("r")
            Button(Localized.text("在 Finder 中显示 config")) {
                if let path = model.configPath { Finder.reveal(path) }
            }
        }
        CommandGroup(replacing: .help) {
            Button(Localized.text("帮助与使用说明…")) { model.openHelpWindow?() }
            Button(Localized.text("打开完整 README.md")) { HelpCenter.openReadme() }
        }
        CommandGroup(replacing: .appInfo) {
            Button(Localized.text("关于 PortVault")) {
                if let open = model.openAboutWindow {
                    open()
                } else {
                    // Only reachable before the first window has appeared; the standard
                    // panel is a reasonable stand-in.
                    NSApp.orderFrontStandardAboutPanel(nil)
                }
            }
        }
        CommandMenu(Localized.text("跳转")) {
            ForEach(AppModel.Section.allCases) { section in
                Button(section.title) { model.section = section }
                    .keyboardShortcut(section.shortcut, modifiers: .command)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var snapshotTask: Task<Void, Never>?

    func applicationWillFinishLaunching(_ notification: Notification) {
        let model = AppModel.shared
        model.applyLanguage(model.launch.language)
        model.applyAppearance(model.launch.snapshotAppearance)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = AppModel.shared
        if model.launch.help {
            NSApp.setActivationPolicy(.prohibited)
            FileHandle.standardOutput.write(Data((LaunchOptions.usage + "\n").utf8))
            exit(0)
        }
        if model.launch.check {
            // Read-only report on stdout; nothing is shown on screen.
            NSApp.setActivationPolicy(.prohibited)
            Task { @MainActor in
                let report = await model.checkReport()
                FileHandle.standardOutput.write(Data((report + "\n").utf8))
                exit(0)
            }
            return
        }
        if model.launch.isSnapshot {
            snapshotTask = Task { @MainActor in await SnapshotRunner.run(model: model) }
        }
    }

    // Closing the last window keeps the app alive (the system default), so tunnels and the
    // menu bar item keep working; the dock icon reopens it through applicationShouldHandleReopen.

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { AppModel.shared.reopenMainWindow?() }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        let model = AppModel.shared
        if model.settings.stopTunnelsOnQuit { model.tunnels.stopAll() }
    }
}

/// `PortVault --snapshot <dir>`: walks through every page, screenshots the real windows and
/// quits. A development aid for checking the UI; never runs during normal launches.
@MainActor
enum SnapshotRunner {
    static func run(model: AppModel) async {
        let options = model.launch
        guard let directory = options.snapshotDirectory else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        switch options.snapshotAppearance {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
        try? await Task.sleep(nanoseconds: 1_200_000_000)

        let window = NSApp.windows.first { $0.isVisible && $0.frame.width > 300 }
        window?.setFrame(NSRect(x: 60, y: 140, width: options.snapshotWidth, height: options.snapshotHeight), display: true)
        await model.bootstrap()
        try? await Task.sleep(nanoseconds: 800_000_000)

        let pages = options.snapshotPages.isEmpty ? AppModel.Section.allCases : options.snapshotPages
        var written: [URL] = []
        for page in pages {
            model.section = page
            selectDefault(for: page, model: model, options: options)
            try? await Task.sleep(nanoseconds: UInt64(options.snapshotDelay * 1_000_000_000))
            await applyExtras(for: page, model: model, options: options)
            try? await Task.sleep(nanoseconds: UInt64(options.snapshotDelay * 1_000_000_000))
            if options.snapshotDebug {
                for w in NSApp.windows { print("window \(w.windowNumber) visible=\(w.isVisible) \(Int(w.frame.width))x\(Int(w.frame.height)) \(w.title) sheet=\(w.sheetParent != nil)") }
                print("menus:", NSApp.mainMenu?.items.compactMap(\.title).joined(separator: " | ") ?? "")
                print("app menu:", NSApp.mainMenu?.items.first?.submenu?.items.compactMap(\.title).filter { !$0.isEmpty }.joined(separator: " | ") ?? "")
            }
            written += WindowCapture.captureVisibleWindows(to: directory, prefix: page.rawValue)
        }
        FileHandle.standardOutput.write(Data(("snapshots:\n" + written.map(\.path).joined(separator: "\n") + "\n").utf8))
        exit(0)
    }

    /// Opens a sheet / the settings window, or really generates a key in the fixture directory.
    private static func applyExtras(for page: AppModel.Section, model: AppModel, options: LaunchOptions) async {
        if options.snapshotOpen == "help" {
            model.openHelpWindow?()
        }
        if options.snapshotOpen == "about" {
            model.openAboutWindow?()
        }
        if options.snapshotOpen?.hasPrefix("settings") == true {
            // `showSettingsWindow:` is reported as handled but shows nothing here; fire the menu item.
            // The Settings item is the only SwiftUI-backed entry in the app menu, whatever its locale.
            let appMenu = NSApp.mainMenu?.items.first?.submenu?.items ?? []
            if let item = appMenu.first(where: { $0.action?.description.contains("menuAction") == true }) {
                NSApp.sendAction(item.action!, to: item.target, from: item)
            }
            try? await Task.sleep(nanoseconds: 800_000_000)
            // The settings window is the only other visible one narrower than 1000 points.
            NSApp.windows.first { $0.isVisible && $0.frame.width > 300 && $0.frame.width < 1000 }?.makeKeyAndOrderFront(nil)
        }
        if page == .generateKey, options.snapshotGenerate {
            var request = KeyGenerationRequest()
            request.fileName = "snapshot_\(Int(Date().timeIntervalSince1970))"
            request.comment = "snapshot demo"
            await model.generateKey(request)
        }
        guard let sheet = options.snapshotSheet else { return }
        switch (page, sheet) {
        case (.hosts, "newhost"): model.beginNewHost()
        case (.keys, "passphrase"): model.passphraseTarget = model.selectedKey
        case (.keys, "rename"): model.renameTarget = model.selectedKey
        case (.knownHosts, "lookup"): model.showLookup = true
        default: break
        }
    }

    private static func selectDefault(for page: AppModel.Section, model: AppModel, options: LaunchOptions) {
        let wanted = options.snapshotSelection
        switch page {
        case .hosts:
            model.selectedHostID = hostID(model, wanted) ?? (model.filteredHosts.first { !$0.isPattern } ?? model.filteredHosts.first)?.id
            model.hostFilter = .all
        case .keys:
            model.selectedKeyID = wanted.flatMap { model.key(named: $0)?.id } ?? model.filteredKeys.first?.id
        case .generateKey:
            break
        case .knownHosts:
            model.selectedKnownHostIDs = wanted.map { lookup in Set(model.knownHosts.filter { $0.hostDisplay.contains(lookup) }.map(\.id)) }
                ?? Set(model.filteredKnownHosts.prefix(1).map(\.id))
        case .tunnels:
            model.selectedTunnelID = wanted.flatMap { name in model.model.tunnels.first { $0.name == name }?.id }
                ?? model.model.tunnels.first?.id
        case .health:
            model.selectedFindingID = model.findings.first?.id
        }
    }

    private static func hostID(_ model: AppModel, _ alias: String?) -> String? {
        guard let alias else { return nil }
        return model.hostEntries.first { $0.alias.caseInsensitiveCompare(alias) == .orderedSame }?.id
    }
}
