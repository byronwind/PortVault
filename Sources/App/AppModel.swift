import AppKit
import LocalAuthentication
import Observation
import PortVaultCore
import SwiftUI

// MARK: - Launch options

/// Command line switches used by the snapshot self-check (`--snapshot`) and by anyone who
/// wants to point the app at a different directory for a demo.
struct LaunchOptions {
    var snapshotDirectory: URL?
    var snapshotWidth: Double = 1280
    var snapshotHeight: Double = 820
    var snapshotPages: [AppModel.Section] = []
    var snapshotSelection: String?
    var snapshotAppearance: String?
    var snapshotDelay: Double = 2.6
    var sshDirectory: String?
    var dataDirectory: String?
    /// `--check`: print a read-only report of the ssh setup and exit.
    var check = false
    /// `--help`: print the command line usage and exit.
    var help = false
    /// Snapshot extras: `--sheet passphrase|rename|lookup`, `--open settings`, `--generate`.
    var snapshotSheet: String?
    var snapshotOpen: String?
    var snapshotGenerate = false
    var snapshotDebug = false
    /// `--language en|zh-Hans`: show the UI in that language for this launch only.
    var language: String?

    var isSnapshot: Bool { snapshotDirectory != nil }

    static var usage: String { Localized.isEnglish ? usageEnglish : usageChinese }

    private static let usageChinese = """
    PortVault \(AppModel.appVersion) — 本机 SSH 配置与端口转发的图形界面（数据不出本机，ssh config 只读）

    用法：
      PortVault                     正常启动
      PortVault --check             只读检查本机 ssh 配置，输出报告后退出，不显示窗口
      PortVault --ssh-dir <目录>     改读另一个 ssh 目录（默认 ~/.ssh）
      PortVault --data-dir <目录>    PortVault 自己的数据改放到另一个目录
      PortVault --help              显示这份说明

    环境变量 PORTVAULT_SSH_DIR、PORTVAULT_DATA_DIR 与上面两个目录参数等效。

    开发自检（逐页截图后退出）：
      --snapshot <目录> [--pages hosts,keys,generateKey,knownHosts,tunnels,health] [--select <名称>]
                     [--appearance light|dark] [--language en|zh-Hans] [--width <点数>] [--height <点数>] [--delay <秒>]
      与 --snapshot 搭配：--sheet passphrase|rename|lookup  --open settings|settings-appearance|settings-data|settings-about  --generate
    """

    private static let usageEnglish = """
    PortVault \(AppModel.appVersion) — a native Mac app for local SSH hosts, keys and port forwards
    (data stays on this Mac, ssh config is read-only)

    Usage:
      PortVault                     start the app
      PortVault --check             check the local ssh setup read-only, print a report and exit
      PortVault --ssh-dir <dir>      read another ssh directory (default ~/.ssh)
      PortVault --data-dir <dir>     keep PortVault's own data somewhere else
      PortVault --help              show this text

    The environment variables PORTVAULT_SSH_DIR and PORTVAULT_DATA_DIR do the same as the two
    directory options.

    Development self-check (screenshots every page, then quits):
      --snapshot <dir> [--pages hosts,keys,generateKey,knownHosts,tunnels,health] [--select <name>]
                     [--appearance light|dark] [--language en|zh-Hans] [--width <points>] [--height <points>] [--delay <s>]
      With --snapshot: --sheet passphrase|rename|lookup  --open settings|settings-appearance|settings-data|settings-about  --generate
    """

    static func parse(_ arguments: [String]) -> LaunchOptions {
        var options = LaunchOptions()
        var index = 1
        func next() -> String? {
            guard index + 1 < arguments.count else { return nil }
            index += 1
            return arguments[index]
        }
        while index < arguments.count {
            let flag = arguments[index]
            switch flag {
            case "--snapshot": if let value = next() { options.snapshotDirectory = URL(fileURLWithPath: value) }
            case "--check": options.check = true
            case "--help", "-h": options.help = true
            case "--sheet": options.snapshotSheet = next()
            case "--open": options.snapshotOpen = next()
            case "--generate": options.snapshotGenerate = true
            case "--language": options.language = next()
            case "--snapshot-debug": options.snapshotDebug = true
            case "--ssh-dir": options.sshDirectory = next()
            case "--data-dir": options.dataDirectory = next()
            case "--select": options.snapshotSelection = next()
            case "--appearance": options.snapshotAppearance = next()
            case "--width": if let value = next() { options.snapshotWidth = Double(value) ?? options.snapshotWidth }
            case "--height": if let value = next() { options.snapshotHeight = Double(value) ?? options.snapshotHeight }
            case "--delay": if let value = next() { options.snapshotDelay = Double(value) ?? options.snapshotDelay }
            case "--pages":
                if let value = next() { options.snapshotPages = value.split(separator: ",").compactMap { AppModel.Section(rawValue: String($0)) } }
            default: break
            }
            index += 1
        }
        return options
    }
}

/// Turns any error into a sentence that can go straight into a toast or an alert.
func describe(_ error: Error) -> String {
    if let user = error as? UserFacingError { return user.message }
    if let process = error as? ProcessFailure { return process.description }
    if let key = error as? PublicKeyError { return key.description }
    return (error as NSError).localizedDescription
}

// MARK: - Model

struct Toast: Identifiable, Equatable {
    let id = UUID()
    var message: String
    var symbol: String = "checkmark.circle.fill"
    var isError = false
    var actionTitle: String?
    var action: (() -> Void)?

    static func == (lhs: Toast, rhs: Toast) -> Bool { lhs.id == rhs.id }
}

struct GeneratedKey: Identifiable, Equatable {
    let id = UUID()
    let record: SSHKeyRecord
    let request: KeyGenerationRequest

    static func == (lhs: GeneratedKey, rhs: GeneratedKey) -> Bool { lhs.id == rhs.id }
}

@MainActor @Observable
final class AppModel {
    static let shared = AppModel()
    /// From the app bundle's Info.plist; the fallback covers bare `swift build` binaries.
    nonisolated static let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"

    enum Section: String, CaseIterable, Identifiable {
        case hosts
        case keys
        case generateKey
        case knownHosts
        case tunnels
        case health

        var id: String { rawValue }

        var title: String {
            switch self {
            case .hosts: return Localized.text("主机")
            case .keys: return Localized.text("密钥")
            case .generateKey: return Localized.text("生成密钥")
            case .knownHosts: return "Known Hosts"
            case .tunnels: return Localized.text("端口转发")
            case .health: return Localized.text("安全体检")
            }
        }

        var symbol: String {
            switch self {
            case .hosts: return "server.rack"
            case .keys: return "key"
            case .generateKey: return "wand.and.stars"
            case .knownHosts: return "checkmark.shield"
            case .tunnels: return "arrow.left.arrow.right"
            case .health: return "heart.text.square"
            }
        }

        /// ⌘1 … ⌘6
        var shortcut: KeyEquivalent { KeyEquivalent(Character("\(Section.allCases.firstIndex(of: self)! + 1)")) }
    }

    enum HostFilter: Hashable {
        case all
        case favorites
        case tag(String)

        var title: String {
            switch self {
            case .all: return Localized.text("全部主机")
            case .favorites: return Localized.text("收藏")
            case .tag(let tag): return "#" + tag
            }
        }
    }

    enum HostSort: String, CaseIterable, Identifiable {
        case alias, hostname, user
        var id: String { rawValue }

        var title: String {
            switch self {
            case .alias: return Localized.text("别名")
            case .hostname: return "HostName"
            case .user: return Localized.text("用户")
            }
        }
    }

    enum VaultState: Equatable {
        case none      // no master password: store.json as before
        case locked    // vault on disk, data key not in memory
        case unlocked  // vault open
    }

    enum EffectiveState: Equatable {
        case loading
        case ready([EffectiveEntry])
        case failed(String)
    }

    struct Confirmation: Identifiable {
        let id = UUID()
        var title: String
        var message: String
        var buttonTitle: String
        var isDestructive: Bool
        var action: () -> Void
    }

    // MARK: Fixed collaborators

    let launch: LaunchOptions
    let store: AppStore
    let vault: VaultStore
    let askPass: AskPassServer?
    let tunnels: TunnelManager
    var keyToolbox: KeyToolbox
    var environment: SSHEnvironment

    // MARK: Persisted state

    var model: StoredModel

    // MARK: Navigation

    var vaultState: VaultState = .none
    var section: Section = .hosts
    var hostFilter: HostFilter = .all
    var hostSort: HostSort = .alias
    var hostQuery = ""
    var keyQuery = ""
    var knownHostsQuery = ""
    /// nil shows every known_hosts file.
    var knownHostsFile: URL?
    var selectedHostID: String?
    var selectedKeyID: String?
    var selectedKnownHostIDs: Set<String> = []
    var selectedTunnelID: UUID?
    var selectedFindingID: String?

    // MARK: Loaded data

    var config: SSHConfigDocument = .empty
    var hostEntries: [HostEntry] = []
    var defaultIdentityFiles: [String] = []
    var inventory: KeyInventory
    var knownHosts: [KnownHostsEntry] = []
    /// known_hosts records per host id, so list rows do not hash on every redraw.
    var hostKeysByHostID: [String: [KnownHostsEntry]] = [:]
    var findings: [HealthFinding] = []
    var effective: [String: EffectiveState] = [:]
    var isLoading = false
    var isBusy = false
    var lastLoaded: Date?

    // MARK: Transient UI state

    var toast: Toast?
    var confirmation: Confirmation?
    var vaultRememberTarget: SSHKeyRecord?
    var vaultCopyTarget: SSHKeyRecord?
    var vaultUnlockError: String?
    var vaultKeys: [VaultKeyRecord] = []
    var passphraseTarget: SSHKeyRecord?
    var renameTarget: SSHKeyRecord?
    var generatedKey: GeneratedKey?
    var showLookup = false
    /// Shown in prompt dialogs while a key operation waits for a passphrase.
    var promptContextLine: String?
    /// Bumped on every language change so the whole view tree is rebuilt from scratch.
    private(set) var languageGeneration = 0
    var reopenMainWindow: (() -> Void)?
    var openHelpWindow: (() -> Void)?
    var openAboutWindow: (() -> Void)?

    private var vaultPassphrases: [String: String] = [:]
    @ObservationIgnored private var agentServer: AgentServer?
    private var vaultIdleTask: Task<Void, Never>?
    private var vaultEventMonitor: Any?
    private var vaultSleepObserver: NSObjectProtocol?
    @ObservationIgnored private var lastVaultActivity = Date()
    private var effectiveTasks: [String: Task<Void, Never>] = [:]
    private var watcher: DirectoryWatcher?
    private var managedConfigWatcher: DirectoryWatcher?
    private var toastTask: Task<Void, Never>?
    private var didBootstrap = false
    private var didFinishBootstrap = false

    private init() {
        let options = LaunchOptions.parse(CommandLine.arguments)
        launch = options
        if let directory = options.dataDirectory { setenv(AppStore.environmentOverride, directory, 1) }
        if let directory = options.sshDirectory { setenv("PORTVAULT_SSH_DIR", directory, 1) }
        store = AppStore(directory: AppStore.defaultDirectory())
        vault = VaultStore(file: store.directory.appendingPathComponent("vault.bin"), secureItem: KeychainSecureItemStore())
        let stored = store.load()
        if VaultStore.exists(at: vault.file) {
            // The real data sits encrypted until the master password unlocks it.
            model = StoredModel()
            vaultState = .locked
        } else {
            model = stored
            vaultState = .none
        }
        let environment = AppModel.environment(for: stored.settings)
        self.environment = environment
        inventory = KeyInventory(scan: KeyScanResult(), defaultIdentityFiles: [], hostEntries: [], environment: environment)
        let server = try? AskPassServer(helperURL: environment.askPassHelper)
        askPass = server
        tunnels = TunnelManager(ssh: environment.ssh, askPass: server, promptHandler: nil)
        keyToolbox = KeyToolbox(environment: environment, askPass: server, interactiveHandler: nil)
    }

    static func environment(for settings: AppSettings) -> SSHEnvironment {
        SSHEnvironment.current(
            sshDirectoryOverride: settings.sshDirectory.isEmpty ? nil : settings.sshDirectory,
            configPathOverride: settings.configPath.isEmpty ? nil : settings.configPath
        )
    }

    // MARK: Derived

    var settings: AppSettings { model.settings }
    var configPath: URL? { environment.configPath }
    var configExists: Bool { config.primaryFile.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }

    var selectedHost: HostEntry? { hostEntries.first { $0.id == selectedHostID } }
    var selectedKey: SSHKeyRecord? { inventory.record(id: selectedKeyID ?? "") }
    var selectedKnownHosts: [KnownHostsEntry] { knownHosts.filter { selectedKnownHostIDs.contains($0.id) } }
    var selectedTunnel: TunnelDefinition? { model.tunnels.first { $0.id == selectedTunnelID } }
    var selectedFinding: HealthFinding? { findings.first { $0.id == selectedFindingID } }

    var concreteHosts: [HostEntry] { hostEntries.filter { !$0.isPattern } }
    var patternHosts: [HostEntry] { hostEntries.filter(\.isPattern) }

    var allTags: [String] {
        var seen = Set<String>()
        var tags: [String] = []
        for meta in model.hostMeta.values {
            for tag in meta.tags where seen.insert(tag.lowercased()).inserted { tags.append(tag) }
        }
        return tags
    }

    private func hostMatchesFilter(_ host: HostEntry) -> Bool {
        guard !host.isPattern else { return true }
        let meta = model.meta(for: host.alias)
        switch hostFilter {
        case .all: return true
        case .favorites: return meta.isFavorite
        case .tag(let tag): return meta.tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
        }
    }

    var filteredHosts: [HostEntry] {
        let query = hostQuery.trimmingCharacters(in: .whitespaces).lowercased()
        return hostEntries
            .filter(hostMatchesFilter)
            .filter { host in
                guard !query.isEmpty else { return true }
                let meta = model.meta(for: host.alias)
                let haystack = [host.alias, host.resolved.hostname, host.resolved.user, meta.notes]
                    + meta.tags
                    + (host.resolved.proxyJump.map { [$0] } ?? [])
                return haystack.contains { $0.lowercased().contains(query) }
            }
            .sorted { lhs, rhs in
                switch hostSort {
                case .alias: return lhs.alias.localizedCaseInsensitiveCompare(rhs.alias) == .orderedAscending
                case .hostname: return lhs.resolved.hostname.localizedCaseInsensitiveCompare(rhs.resolved.hostname) == .orderedAscending
                case .user: return lhs.resolved.user.localizedCaseInsensitiveCompare(rhs.resolved.user) == .orderedAscending
                }
            }
    }

    var filteredKeys: [SSHKeyRecord] {
        let query = keyQuery.trimmingCharacters(in: .whitespaces).lowercased()
        return inventory.records.filter { record in
            guard !query.isEmpty else { return true }
            return [record.name, record.comment, record.familyName, record.fingerprint ?? ""].contains { $0.lowercased().contains(query) }
        }
    }

    var filteredKnownHosts: [KnownHostsEntry] {
        let query = knownHostsQuery.trimmingCharacters(in: .whitespaces).lowercased()
        return knownHosts.filter { entry in
            if let knownHostsFile, entry.file.standardizedFileURL != knownHostsFile.standardizedFileURL { return false }
            guard !query.isEmpty else { return true }
            return [entry.hostDisplay.lowercased(), entry.keyType, entry.fingerprint ?? "", entry.markers.joined(separator: " ")]
                .contains { $0.contains(query) }
        }
    }

    var healthSummary: HealthSummary { HealthSummary(findings: findings) }

    func meta(for host: HostEntry) -> HostMeta { model.meta(for: host.alias) }

    /// Read-only diagnostic (`PortVault --check`). Reports counts and problems, never key material.
    func checkReport() async -> String {
        await loadHosts()
        reloadKnownHosts()
        await reloadKeys()
        recomputeHealth()

        func octal(_ value: Int?) -> String { value.map { String(format: "%03o", $0 & 0o777) } ?? "?" }
        /// Terminal cells: CJK characters take two columns.
        func displayWidth(_ text: String) -> Int {
            text.reduce(0) { total, character in
                let wide = character.unicodeScalars.first.map { (0x2E80...0x9FFF).contains($0.value) || (0xFF00...0xFFEF).contains($0.value) } ?? false
                return total + (wide ? 2 : 1)
            }
        }
        var lines: [String] = [Localized.text("PortVault 自检") + " · " + Date().formatted(dateTimeStyle)]
        var rows: [(label: String, value: String, details: [String])] = []
        func row(_ label: String, _ value: String, details: [String] = []) {
            rows.append((label, value, details))
        }
        let hosts = hostEntries.filter { !$0.isPattern }
        let patterns = hostEntries.filter(\.isPattern)
        let hostBlocks = config.blocks.filter { $0.kind == .host }.count
        let matchBlocks = config.blocks.filter { $0.kind == .match }.count
        let globalOptions = config.blocks.first { $0.kind == .global }?.options.count ?? 0
        let explicit = hosts.filter { !$0.resolved.explicitIdentityFiles.isEmpty }.count
        let jumped = hosts.filter { ($0.resolved.proxyJump ?? "").isEmpty == false }.count

        row(Localized.text("ssh 目录"), "\(environment.sshDirectory.path)  \(octal(FileIO.permissions(of: environment.sshDirectory)))")
        if let path = configPath {
            let mode = octal(FileIO.permissions(of: path))
            let status = configExists ? "\(mode) · \(Localized.text("\(config.files.count, plural: true) 个文件（含 Include）"))" : Localized.text("不存在")
            row("config", "\(path.path)  \(status)")
            row(Localized.text("块"), "Host \(hostBlocks)  ·  Match \(matchBlocks)  ·  \(Localized.text("全局选项")) \(globalOptions)")
            let issues = config.issues.map { issue in
                let file = issue.file.map { ($0 as NSString).lastPathComponent } ?? ""
                return "  \(Localized.text("config 问题")) [\(issue.severity.rawValue)] \(file):\(issue.line ?? 0) \(issue.message)"
            }
            row(Localized.text("主机"), Localized.text("\(hosts.count) 个可连接别名  ·  \(patterns.count) 条通配规则  ·  \(jumped) 台经 ProxyJump  ·  \(explicit) 台显式指定 IdentityFile"),
                details: issues)
        }
        let hashed = knownHosts.filter(\.isHashed).count
        let plain = knownHosts.filter { $0.isPlainText && $0.isValid }.count
        let invalid = knownHosts.filter { !$0.isValid }.count
        row("known_hosts", Localized.text("\(knownHosts.count) 条  ·  已哈希 \(hashed)  ·  明文 \(plain)  ·  无法解析 \(invalid)"))

        let privates = inventory.records.filter { !$0.isPublicOnly }
        let keyLines = privates.map { record -> String in
            let protection = record.isEncrypted == true ? Localized.text("有口令")
                : record.isEncrypted == false ? Localized.text("无口令") : Localized.text("口令未知")
            let explicitCount = inventory.explicitHosts(for: record).count
            let defaultCount = inventory.defaultHosts(for: record).count
            let missing = record.hasPublicKeyFile ? "" : "  " + Localized.text("缺 .pub")
            let usage = Localized.text("显式用于 \(explicitCount) 台  默认用于 \(defaultCount) 台")
            return "  \(record.name)  \(record.displayName)  \(record.format.displayName)  \(protection)  \(record.octalPermissions ?? "?")\(missing)  \(usage)"
        }
        row(Localized.text("密钥"), Localized.text("\(privates.count) 把私钥  ·  \(inventory.records.filter(\.isPublicOnly).count) 个仅公钥"), details: keyLines)
        let agent = inventory.scan.agentAvailable ? Localized.text("可用 · \(inventory.scan.agentIdentities.count) 个身份") : Localized.text("不可用")
        row("ssh-agent", agent)

        // `ssh -G` for every concrete alias: proves the config resolves the way ssh sees it.
        var resolved = 0
        var failures: [String] = []
        for host in hosts {
            do {
                _ = try await EffectiveConfigResolver.fetch(ssh: environment.ssh, configPath: configPath, alias: host.alias)
                resolved += 1
            } catch {
                failures.append("\(host.alias): \(describe(error))")
            }
        }
        row("ssh -G", Localized.text("\(resolved)/\(hosts.count) 个别名可解析（不建立连接）"),
            details: failures.prefix(10).map { "  \(Localized.text("解析失败"))  \($0)" })

        let summary = healthSummary
        row(Localized.text("体检"), Localized.text("高 \(summary.count(.high)) · 中 \(summary.count(.medium)) · 低 \(summary.count(.low)) · 提示 \(summary.count(.info))"),
            details: findings.map { "  [\($0.level.title)] \($0.title)  (\(Localized.text("\($0.evidence.count, plural: true) 项")))" })

        let width = rows.map { displayWidth($0.label) }.max() ?? 0
        for item in rows {
            let padding = String(repeating: " ", count: max(2, width - displayWidth(item.label) + 2))
            lines.append(item.label + padding + item.value)
            lines += item.details
        }
        return lines.joined(separator: "\n")
    }

    /// Keeps the detail pane useful: when nothing is selected, show the first row.
    func selectFirstIfNeeded() {
        switch section {
        case .hosts:
            // A real host makes a better first impression than the `*` rule that sorts first.
            if selectedHostID == nil { selectedHostID = (filteredHosts.first { !$0.isPattern } ?? filteredHosts.first)?.id }
        case .keys:
            if selectedKeyID == nil { selectedKeyID = filteredKeys.first?.id }
        case .knownHosts:
            if selectedKnownHostIDs.isEmpty { selectedKnownHostIDs = Set(filteredKnownHosts.prefix(1).map(\.id)) }
        case .tunnels:
            if selectedTunnelID == nil { selectedTunnelID = model.tunnels.first?.id }
        case .health:
            if selectedFindingID == nil { selectedFindingID = findings.first?.id }
        case .generateKey:
            break
        }
    }

    func knownHostEntries(for host: HostEntry) -> [KnownHostsEntry] {
        hostKeysByHostID[host.id] ?? []
    }

    private func indexHostKeys() {
        var index: [String: [KnownHostsEntry]] = [:]
        for host in hostEntries where !host.isPattern {
            let records = knownHosts.filter { $0.isValid && $0.matches(host: host.resolved.hostname, port: host.resolved.port) }
            if !records.isEmpty { index[host.id] = records }
        }
        hostKeysByHostID = index
    }

    func key(named name: String) -> SSHKeyRecord? { inventory.records.first { $0.name == name } }

    func host(alias: String) -> HostEntry? { hostEntries.first { $0.alias.caseInsensitiveCompare(alias) == .orderedSame } }

    // MARK: Lifecycle

    /// e.g. "OpenSSH 10.5p1", read from `ssh -V`; empty until known.
    var sshVersion = ""

    func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true
        tunnels.promptHandler = PromptPresenter.handler(for: self)
        keyToolbox.interactiveHandler = PromptPresenter.handler(for: self)
        // A locked vault keeps everything else waiting; unlocking calls finishBootstrap().
        guard vaultState != .locked else { return }
        await finishBootstrap()
    }

    /// Everything bootstrap does once the app's own data is available.
    func finishBootstrap() async {
        guard !didFinishBootstrap else { return }
        didFinishBootstrap = true
        tunnels.configPath = configPath
        if !launch.isSnapshot && settings.autoStartMarkedTunnels {
            for tunnel in model.tunnels where tunnel.startAtLaunch { tunnels.start(tunnel) }
        }
        await reloadAll()
        refreshSSHVersion()
        if !launch.isSnapshot {
            startWatcher()
        }
        startIdleMonitor()
    }

    private func refreshSSHVersion() {
        guard sshVersion.isEmpty else { return }
        Task {
            guard let output = try? await runProcess(URL(fileURLWithPath: "/usr/bin/ssh"), arguments: ["-V"]),
                  let version = output.stderr.split(separator: ",").first else { return }
            sshVersion = "OpenSSH " + version.split(separator: "_").last.map(String.init)!.trimmingCharacters(in: .whitespaces)
        }
    }

    private func startWatcher() {
        watcher = DirectoryWatcher(url: environment.sshDirectory, delay: 0.8) { [weak self] in
            Task { @MainActor in await self?.reloadAll() }
        }
        // Hosts added in the app live one directory deeper; hand edits there refresh too.
        managedConfigWatcher = nil
        let managedDirectory = environment.sshDirectory.appendingPathComponent(ManagedHosts.directoryName)
        if FileManager.default.fileExists(atPath: managedDirectory.path) {
            managedConfigWatcher = DirectoryWatcher(url: managedDirectory, delay: 0.8) { [weak self] in
                Task { @MainActor in await self?.reloadAll() }
            }
        }
    }

    func reloadAll() async {
        isLoading = true
        defer { isLoading = false }
        effectiveTasks.values.forEach { $0.cancel() }
        effectiveTasks = [:]
        effective = [:]
        await loadHosts()
        reloadKnownHosts()
        await reloadKeys()
        recomputeHealth()
        lastLoaded = Date()
        // Keep whatever is selected visible, or drop selections that no longer exist.
        if let id = selectedHostID, !hostEntries.contains(where: { $0.id == id }) { selectedHostID = nil }
        if let id = selectedKeyID, inventory.record(id: id) == nil { selectedKeyID = nil }
        selectedKnownHostIDs = selectedKnownHostIDs.filter { id in knownHosts.contains { $0.id == id } }
    }

    private func loadHosts() async {
        guard let path = environment.configPath else {
            config = .empty
            hostEntries = []
            return
        }
        if FileManager.default.fileExists(atPath: path.path) {
            config = SSHConfigParser().parse(primaryFile: path, sshDirectory: environment.sshDirectory, home: environment.homeDirectory)
        } else {
            config = .empty
        }
        if defaultIdentityFiles.isEmpty {
            defaultIdentityFiles = await EffectiveConfigResolver.fetchDefaultIdentityFiles(ssh: environment.ssh)
        }
        hostEntries = config.hostEntries(localUser: NSUserName(), defaultIdentityFiles: defaultIdentityFiles)
        appendUnloadedManagedHosts()
    }

    /// Hosts in PortVault's own file are listed even before the `Include` line exists, so what
    /// the user created is never invisible; the UI says loudly that ssh does not read them yet.
    private func appendUnloadedManagedHosts() {
        managedDocument = .empty
        let managed = ManagedHosts(environment: environment)
        guard !managed.isIncluded(in: config), FileManager.default.fileExists(atPath: managed.file.path) else { return }
        let document = SSHConfigParser().parse(primaryFile: managed.file, sshDirectory: environment.sshDirectory, home: environment.homeDirectory)
        let existing = Set(hostEntries.map(\.id))
        hostEntries += document.hostEntries(localUser: NSUserName(), defaultIdentityFiles: defaultIdentityFiles)
            .filter { !existing.contains($0.id) }
        managedDocument = document
    }

    func reloadKeys() async {
        let current = environment
        let scan = await KeyScanner(environment: current).scan()
        inventory = KeyInventory(scan: scan, defaultIdentityFiles: defaultIdentityFiles, hostEntries: hostEntries, environment: current)
        if let generatedKey, let record = inventory.record(id: generatedKey.record.id) {
            self.generatedKey = GeneratedKey(record: record, request: generatedKey.request)
        }
    }

    func reloadKnownHosts() {
        knownHosts = KnownHostsEditor.load(files: environment.knownHostsPaths)
    }

    func recomputeHealth() {
        indexHostKeys()
        findings = HealthChecker.run(environment: environment, config: config, hostEntries: hostEntries,
                                     inventory: inventory, knownHosts: knownHosts,
                                     vaultLocked: vaultState == .locked,
                                     agentSocketPath: agentSocketURL.standardizedFileURL.path)
        if let id = selectedFindingID, !findings.contains(where: { $0.id == id }) { selectedFindingID = nil }
    }

    // MARK: Effective configuration

    func loadEffectiveConfig(for host: HostEntry, force: Bool = false) {
        if !force, effective[host.id] != nil { return }
        effective[host.id] = .loading
        effectiveTasks[host.id]?.cancel()
        effectiveTasks[host.id] = Task { [weak self] in
            guard let self else { return }
            let alias = host.isPattern ? host.sampleName : host.alias
            do {
                let entries = try await EffectiveConfigResolver.fetch(ssh: self.environment.ssh, configPath: self.configPath, alias: alias)
                guard !Task.isCancelled else { return }
                self.effective[host.id] = .ready(entries)
            } catch {
                guard !Task.isCancelled else { return }
                self.effective[host.id] = .failed(describe(error))
            }
        }
    }

    // MARK: Hosts

    func toggleFavorite(_ host: HostEntry) {
        var meta = model.meta(for: host.alias)
        meta.isFavorite.toggle()
        model.setMeta(meta, for: host.alias)
        persist()
    }

    func setTags(_ tags: [String], for host: HostEntry) {
        var meta = model.meta(for: host.alias)
        meta.tags = tags
        model.setMeta(meta, for: host.alias)
        persist()
    }

    func setNotes(_ notes: String, for host: HostEntry) {
        var meta = model.meta(for: host.alias)
        meta.notes = notes
        model.setMeta(meta, for: host.alias)
        persist()
    }

    func connect(_ host: HostEntry) {
        TerminalLauncher.connect(alias: host.alias, terminalID: settings.terminalID) { message in self.showToast(message) }
    }

    /// Name of the terminal "Connect in Terminal" will open.
    var terminalName: String { TerminalApps.named(settings.terminalID)?.name ?? settings.terminalID }

    /// The menu bar icon follows the vault state: locked shows a lock, unlocked a key.
    var menuBarSymbol: String {
        switch vaultState {
        case .locked: return "lock.fill"
        case .unlocked: return "key.horizontal.fill"
        case .none: return "key.horizontal"
        }
    }

    /// Resolves UI text in the chosen language. `forced` overrides the setting for this launch.
    func applyLanguage(_ forced: String? = nil) {
        Localized.setOverride(forced ?? settings.language.localization)
        languageGeneration += 1
        // Findings carry pre-localized text; build them again in the new language.
        guard didBootstrap else { return }
        recomputeHealth()
    }

    /// `forced` ("light" / "dark") overrides the setting for this launch.
    func applyAppearance(_ forced: String? = nil) {
        switch forced ?? settings.appearance.rawValue {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }

    func createTunnel(for host: HostEntry?) {
        var tunnel = TunnelDefinition()
        tunnel.name = host.map { Localized.text("\($0.alias) 转发") } ?? Localized.text("新建隧道")
        tunnel.host = host?.alias ?? ""
        model.tunnels.append(tunnel)
        selectedTunnelID = tunnel.id
        section = .tunnels
        persist()
    }

    // MARK: Managed hosts

    struct HostEditorContext: Identifiable {
        let id = UUID()
        /// The host being edited, or nil when a new one is being created.
        let original: HostEntry?
    }

    var hostEditor: HostEditorContext?

    /// The managed file's own parse, when it is not part of the main config yet.
    private var managedDocument: SSHConfigDocument = .empty

    /// The config file hosts added in the app are written to.
    var managedHosts: ManagedHosts { ManagedHosts(environment: environment) }

    /// ssh only reads the managed file through an `Include` line in the main config.
    var managedHostsIncluded: Bool { managedHosts.isIncluded(in: config) }

    func isManagedHost(_ host: HostEntry) -> Bool {
        URL(fileURLWithPath: host.file).standardizedFileURL.path == managedHosts.file.standardizedFileURL.path
    }

    /// Hosts the editor form can represent; everything else is removed or edited by hand.
    func canEditManagedHost(_ host: HostEntry) -> Bool {
        guard isManagedHost(host), let block = block(for: host) else { return false }
        return managedHosts.draft(for: block) != nil
    }

    /// The block a host entry belongs to. Entries of a not-yet-included managed file come from
    /// that file's own parse, whose block ids the main config does not know.
    func block(for host: HostEntry) -> SSHConfigBlock? {
        (managedHostsIncluded ? config : managedDocument).block(id: host.blockID)
    }

    func beginNewHost() {
        hostEditor = HostEditorContext(original: nil)
    }

    func beginEditHost(_ host: HostEntry) {
        guard canEditManagedHost(host) else { return }
        hostEditor = HostEditorContext(original: host)
    }

    func validateHostDraft(_ draft: HostDraft, excluding original: String?) -> String? {
        draft.validationError(
            existingAliases: Set(hostEntries.filter { !$0.isPattern }.map { $0.alias.lowercased() }),
            keyNames: Set(inventory.records.filter { $0.privateKeyURL != nil }.map(\.name)),
            jumpAliases: Set(concreteHosts.map { $0.alias.lowercased() }),
            excluding: original
        )
    }

    /// Writes the draft into the managed file and, on the first use, the `Include` line into
    /// the main config (after a backup). Returns an error message for the form, or nil.
    @MainActor
    func saveHost(_ draft: HostDraft, addIncludeLine: Bool) async -> String? {
        guard let context = hostEditor else { return nil }
        if let message = validateHostDraft(draft, excluding: context.original?.alias) { return message }
        do {
            let managed = managedHosts
            try managed.save(draft, replacing: context.original?.alias, backupDirectory: store.backupsDirectory)
            if !managedHostsIncluded, addIncludeLine {
                try managed.addInclude(backupDirectory: store.backupsDirectory,
                                       comment: Localized.text("由 PortVault 添加：在应用里新建的主机写在下面这个文件里；删除这一行即可停用。"))
            }
            hostEditor = nil
            await reloadAll()
            if let entry = hostEntries.first(where: { $0.alias.caseInsensitiveCompare(draft.alias) == .orderedSame }) {
                selectedHostID = entry.id
                if !draft.tags.isEmpty { setTags(draft.tags, for: entry) }
            }
            showToast(context.original == nil ? Localized.text("已添加主机 \(draft.alias)") : Localized.text("已更新主机 \(draft.alias)"))
            return nil
        } catch {
            return describe(error)
        }
    }

    func addManagedConfigInclude() {
        do {
            try managedHosts.addInclude(backupDirectory: store.backupsDirectory,
                                        comment: Localized.text("由 PortVault 添加：在应用里新建的主机写在下面这个文件里；删除这一行即可停用。"))
            showToast(Localized.text("已把 Include 行写进 ~/.ssh/config"))
            Task { await reloadAll() }
        } catch {
            showError(describe(error))
        }
    }

    func requestRemoveManagedHost(_ host: HostEntry) {
        guard isManagedHost(host) else { return }
        confirm(title: Localized.text("移除主机 \(host.alias)"),
                message: Localized.text("会从 \(ManagedHosts.fileName) 里删掉它的 Host 块，原文件先备份。这台主机的标签和备注仍保留在 PortVault 的数据里。"),
                buttonTitle: Localized.text("移除")) {
            Task { @MainActor in
                do {
                    try self.managedHosts.remove(alias: host.alias, backupDirectory: self.store.backupsDirectory)
                    await self.reloadAll()
                    if self.selectedHostID == host.id { self.selectedHostID = nil }
                    self.showToast(Localized.text("已移除主机 \(host.alias)"))
                } catch {
                    self.showError(describe(error))
                }
            }
        }
    }

    // MARK: Keys

    /// The suggested key comment. Screenshot runs show a demo value: this text is the
    /// placeholder of the comment field, and a real user@host would end up in the
    /// published screenshots.
    var defaultKeyComment: String {
        launch.isSnapshot ? "user@demo.local" : KeyToolbox.defaultComment(environment: environment)
    }

    func generateKey(_ request: KeyGenerationRequest) async {
        isBusy = true
        defer { isBusy = false }
        do {
            let url = try await keyToolbox.generate(request)
            await reloadKeys()
            recomputeHealth()
            if let record = inventory.records.first(where: { $0.privateKeyURL == url }) {
                generatedKey = GeneratedKey(record: record, request: request)
            }
            showToast(Localized.text("已生成 \(request.fileName)（\(request.algorithm.title)）"))
        } catch {
            showError(describe(error))
        }
    }

    func changePassphrase(_ key: SSHKeyRecord, old: String, new: String) async {
        isBusy = true
        defer { isBusy = false }
        do {
            try await keyToolbox.changePassphrase(for: key, old: old, new: new)
            await reloadKeys()
            recomputeHealth()
            showToast(new.isEmpty ? Localized.text("已移除 \(key.name) 的口令") : Localized.text("已更新 \(key.name) 的口令"))
        } catch {
            showError(describe(error))
        }
    }

    func rename(_ key: SSHKeyRecord, to name: String) async {
        do {
            try keyToolbox.rename(key, to: name)
            await reloadKeys()
            selectedKeyID = inventory.records.first { $0.name == name }?.id
            recomputeHealth()
            showToast(Localized.text("已重命名为 \(name)"))
        } catch {
            showError(describe(error))
        }
    }

    func requestTrash(_ key: SSHKeyRecord) {
        let names = [key.privateKeyURL, key.publicKeyURL, key.certificateURL].compactMap { $0?.lastPathComponent }.joined(separator: Localized.text("、"))
        confirm(title: Localized.text("把密钥移到废纸篓？"),
                message: Localized.text("\(names) 将被移到废纸篓。已经分发出去的公钥不受影响；如有主机仍在使用这把密钥，登录会失败。"),
                buttonTitle: Localized.text("移到废纸篓")) {
            do {
                try self.keyToolbox.moveToTrash(key)
                Task { @MainActor in
                    await self.reloadKeys()
                    self.recomputeHealth()
                    if self.selectedKeyID == key.id { self.selectedKeyID = nil }
                    self.showToast(Localized.text("已移到废纸篓"))
                }
            } catch {
                self.showError(describe(error))
            }
        }
    }

    func fixPermissions(_ key: SSHKeyRecord) {
        do {
            try keyToolbox.fixPermissions(key)
            Task { await reloadKeys(); recomputeHealth() }
            showToast(Localized.text("已把 \(key.name) 权限改为 600"))
        } catch {
            showError(describe(error))
        }
    }

    func fixDirectoryPermissions() {
        do {
            try keyToolbox.fixDirectoryPermissions()
            Task { await reloadAll() }
            showToast(Localized.text("已把 ~/.ssh 权限改为 700"))
        } catch {
            showError(describe(error))
        }
    }

    func addToAgent(_ key: SSHKeyRecord) async {
        isBusy = true
        defer { isBusy = false }
        promptContextLine = Localized.text("正在把 \(key.name) 加入 ssh-agent")
        defer { promptContextLine = nil }
        do {
            try await keyToolbox.addToAgent(key)
            await reloadKeys()
            recomputeHealth()
            showToast(Localized.text("\(key.name) 已加入 ssh-agent"))
        } catch {
            showError(describe(error))
        }
    }

    func removeFromAgent(_ key: SSHKeyRecord) async {
        do {
            try await keyToolbox.removeFromAgent(key)
            await reloadKeys()
            recomputeHealth()
            showToast(Localized.text("\(key.name) 已从 ssh-agent 移除"))
        } catch {
            showError(describe(error))
        }
    }

    func regeneratePublicKey(_ key: SSHKeyRecord) async {
        promptContextLine = Localized.text("正在为 \(key.name) 生成公钥")
        defer { promptContextLine = nil }
        do {
            _ = try await keyToolbox.regeneratePublicKey(for: key)
            await reloadKeys()
            showToast(Localized.text("已生成 \(key.name).pub"))
        } catch {
            showError(describe(error))
        }
    }

    func exportPublicKey(_ key: SSHKeyRecord) {
        guard key.publicKey != nil else { showError(Localized.text("这把密钥没有可导出的公钥")); return }
        let panel = NSSavePanel()
        panel.title = Localized.text("导出公钥")
        panel.nameFieldStringValue = key.name + ".pub"
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.modalPanelWindow)))
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try keyToolbox.exportPublicKey(key, to: url)
            showToast(Localized.text("公钥已导出到 \(url.lastPathComponent)"))
        } catch {
            showError(describe(error))
        }
    }

    func importKeys() {
        let panel = NSOpenPanel()
        panel.title = Localized.text("导入密钥")
        panel.prompt = Localized.text("导入")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = Localized.text("选择私钥或 .pub 文件。文件会被复制到 \(environment.sshDirectory.path)，私钥权限设为 600。")
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.modalPanelWindow)))
        guard panel.runModal() == .OK else { return }
        Task {
            do {
                let imported = try await keyToolbox.importFiles(panel.urls)
                await reloadKeys()
                recomputeHealth()
                showToast(imported.isEmpty ? Localized.text("已导入公钥") : Localized.text("已导入 \(imported.map(\.lastPathComponent).joined(separator: Localized.text("、")))"))
            } catch {
                showError(describe(error))
            }
        }
    }

    // MARK: Known hosts

    func requestRemoveKnownHosts(_ entries: [KnownHostsEntry]) {
        let writable = entries.filter { !$0.isReadOnlyFile }
        guard !writable.isEmpty else {
            showError(Localized.text("系统级 known_hosts 需要管理员权限，这里只读显示"))
            return
        }
        let names = writable.prefix(4).map(\.hostDisplay).joined(separator: Localized.text("、")) + (writable.count > 4 ? Localized.text(" 等 \(writable.count) 条") : "")
        confirm(title: Localized.text("移除这些 host key 记录？"),
                message: Localized.text("将从 \(writable[0].file.lastPathComponent) 移除：\(names)。\n\n下次连接这些主机时 ssh 会重新询问是否信任。旧内容会先备份，可在此处撤销。"),
                buttonTitle: Localized.text("移除")) {
            do {
                let rewrites = try KnownHostsEditor.remove(writable, backupDirectory: self.store.backupsDirectory)
                self.reloadKnownHosts()
                self.recomputeHealth()
                self.selectedKnownHostIDs = []
                self.showToast(Localized.text("已移除 \(writable.count, plural: true) 条记录"), actionTitle: Localized.text("撤销")) {
                    do {
                        for rewrite in rewrites { try KnownHostsEditor.restore(rewrite) }
                        self.reloadKnownHosts()
                        self.recomputeHealth()
                        self.showToast(Localized.text("已恢复"))
                    } catch {
                        self.showError(describe(error))
                    }
                }
            } catch {
                self.showError(describe(error))
            }
        }
    }

    /// Entries ssh would consult for `host:port`; used by the lookup sheet.
    func lookupKnownHost(host: String, port: Int) -> [KnownHostsEntry] {
        knownHosts.filter { $0.matches(host: host, port: port) }
    }

    // MARK: Tunnels

    func tunnelBinding(for id: UUID) -> Binding<TunnelDefinition> {
        Binding(
            get: { [weak self] in self?.model.tunnels.first { $0.id == id } ?? TunnelDefinition(id: id) },
            set: { [weak self] value in
                guard let self, let index = self.model.tunnels.firstIndex(where: { $0.id == id }) else { return }
                self.model.tunnels[index] = value
                self.persist()
            }
        )
    }

    func toggleTunnel(_ tunnel: TunnelDefinition) {
        let session = tunnels.session(for: tunnel.id)
        if session.state.isActive {
            tunnels.stop(tunnel.id)
        } else {
            tunnels.start(tunnel)
        }
    }

    func requestDeleteTunnel(_ tunnel: TunnelDefinition) {
        confirm(title: Localized.text("删除隧道“\(tunnel.name)”？"), message: Localized.text("只删除这份转发定义，不影响 ssh config。"), buttonTitle: Localized.text("删除"), destructive: true) {
            self.tunnels.stop(tunnel.id)
            self.tunnels.forget(id: tunnel.id)
            self.model.tunnels.removeAll { $0.id == tunnel.id }
            if self.selectedTunnelID == tunnel.id { self.selectedTunnelID = nil }
            self.persist()
        }
    }

    // MARK: Settings

    func updateSettings(_ change: (inout AppSettings) -> Void) {
        var settings = model.settings
        change(&settings)
        guard settings != model.settings else { return }
        let previous = model.settings
        model.settings = settings
        persist()
        // A launch-only override wins until the app restarts.
        if settings.language != previous.language, launch.language == nil {
            applyLanguage()
            SystemLanguage.follow(settings.language)
        }
        if settings.appearance != previous.appearance, launch.snapshotAppearance == nil { applyAppearance() }

        let next = AppModel.environment(for: settings)
        guard next != previousEnvironment(previous) else { return }
        environment = next
        keyToolbox.environment = next
        tunnels.configPath = next.configPath
        selectedHostID = nil
        selectedKeyID = nil
        selectedKnownHostIDs = []
        if !launch.isSnapshot { startWatcher() }
        Task { await reloadAll() }
    }

    private func previousEnvironment(_ settings: AppSettings) -> SSHEnvironment {
        AppModel.environment(for: settings)
    }

    // MARK: Vault

    var biometricAvailable: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    @MainActor
    func unlockVault(password: String) async {
        do {
            try vault.unlock(password: password)
            try await adoptUnlockedVault()
            vaultUnlockError = nil
        } catch {
            vaultUnlockError = describe(error)
        }
    }

    @MainActor
    func unlockVaultBiometric() async {
        let context = LAContext()
        context.localizedReason = Localized.text("解锁 PortVault 保险库")
        do {
            try vault.unlockBiometric(context: context)
            try await adoptUnlockedVault()
            vaultUnlockError = nil
        } catch {
            vaultUnlockError = describe(error)
        }
    }

    /// Loads the decrypted store and brings the rest of the app up with it.
    private func adoptUnlockedVault() async throws {
        let payload = try vault.read()
        vaultPassphrases = payload.passphrases
        model = try JSONDecoder().decode(StoredModel.self, from: payload.model)
        vaultState = .unlocked
        adoptVaultKeys(payload.agentKeys ?? [])
        applyLanguage()
        applyAppearance()
        environment = AppModel.environment(for: settings)
        keyToolbox.environment = environment
        tunnels.configPath = configPath
        await finishBootstrap()
    }

    /// Drops the data key: the UI switches to the lock screen until the vault is unlocked.
    @MainActor
    func lockVault() {
        guard vaultState == .unlocked else { return }
        stopIdleMonitor()
        stopAgent()
        vault.lock()
        vaultKeys = []
        vaultPassphrases = [:]
        model = StoredModel()
        vaultState = .locked
        selectedHostID = nil
        selectedKeyID = nil
        selectedKnownHostIDs = []
        selectedTunnelID = nil
        selectedFindingID = nil
    }

    /// Encrypts the app's current data into a fresh vault and removes the plaintext store.
    @MainActor
    func enableVault(password: String) async -> String? {
        do {
            try vault.setup(password: password, modelJSON: JSONEncoder().encode(model), passphrases: [:])
            if FileManager.default.fileExists(atPath: store.fileURL.path) {
                let backup = store.backupsDirectory.appendingPathComponent("store.json.\(Self.stamp())")
                try FileIO.atomicWrite(try Data(contentsOf: store.fileURL), to: backup, permissions: 0o600)
                try FileManager.default.removeItem(at: store.fileURL)
            }
            vaultState = .unlocked
            vaultPassphrases = [:]
            startIdleMonitor()
            showToast(Localized.text("保险库已启用，数据现在加密存储"))
            return nil
        } catch {
            return describe(error)
        }
    }

    @MainActor
    func changeVaultPassword(current: String, new: String) async -> String? {
        do {
            try vault.changeMasterPassword(current: current, new: new)
            return nil
        } catch {
            return describe(error)
        }
    }

    @MainActor
    func setVaultAutoLock(minutes: UInt32) {
        do {
            try vault.setAutoLock(minutes: minutes)
            startIdleMonitor()
        } catch {
            showError(describe(error))
        }
    }

    @MainActor
    func setVaultConfirmSignatures(_ enabled: Bool) {
        updateSettings { $0.vaultConfirmSignatures = enabled }
        rebuildAgent()
    }

    @MainActor
    func setVaultBiometric(_ enabled: Bool) {
        do {
            if enabled {
                try vault.enableBiometricUnlock()
                showToast(Localized.text("Touch ID 解锁已开启"))
            } else {
                try vault.disableBiometricUnlock()
                showToast(Localized.text("Touch ID 解锁已关闭"))
            }
        } catch {
            showError(describe(error))
        }
    }

    /// The last resort for a forgotten master password: the encrypted data is gone (settings,
    /// tunnels, tags, notes), everything in ~/.ssh is untouched.
    @MainActor
    func resetVault() {
        try? vault.destroy()
        stopAgent()
        model = StoredModel()
        vaultKeys = []
        vaultPassphrases = [:]
        vaultState = .none
        environment = AppModel.environment(for: settings)
        keyToolbox.environment = environment
        tunnels.configPath = configPath
        applyLanguage()
        applyAppearance()
        showToast(Localized.text("保险库已重置，应用数据恢复为默认"))
        if !didFinishBootstrap {
            Task { await finishBootstrap() }
        } else {
            Task { await reloadAll() }
        }
    }

    // MARK: Vault agent

    var agentSocketURL: URL { AgentServer.defaultSocketURL(home: environment.homeDirectory) }
    var agentRunning: Bool { agentServer?.isRunning == true }

    private func adoptVaultKeys(_ keys: [VaultKeyRecord]) {
        vaultKeys = keys
        rebuildAgent()
    }

    /// Offers the vault's keys on the in-process ssh-agent; runs while the vault is open.
    private func rebuildAgent() {
        guard vaultState == .unlocked, !vaultKeys.isEmpty else { stopAgent(); return }
        let confirmPerUse = settings.vaultConfirmSignatures
        let ring = vaultKeys.compactMap { record -> AgentServer.Key? in
            let parsed: ParsedPrivateKey
            do {
                if PKCS8Support.isPKCS8(record.privateKeyData) {
                    parsed = try PKCS8Support.parsedRSAPrivateKey(pkcs8PEM: record.privateKeyData,
                                                                  publicKeyBlob: record.publicKeyBlob, comment: record.name)
                } else {
                    parsed = try SSHPrivateKeyParser.parse(record.privateKeyData)
                }
            } catch { return nil }
            return AgentServer.Key(blob: parsed.publicKeyBlob, comment: record.name) { [weak self] data, flags in
                if confirmPerUse {
                    let semaphore = DispatchSemaphore(value: 0)
                    var allowed = false
                    Task { @MainActor in
                        allowed = await PromptPresenter.confirmKeyUse(keyName: record.name, model: self ?? AppModel.shared)
                        semaphore.signal()
                    }
                    semaphore.wait()
                    guard allowed else { throw AgentKeyError.signingDeclined }
                }
                guard let signed = try parsed.sign(data: data, flags: flags) else { throw AgentKeyError.malformed }
                return signed
            }
        }
        if agentServer == nil {
            agentServer = AgentServer(socketURL: agentSocketURL)
        }
        agentServer?.setKeys(ring)
        if agentServer?.isRunning != true {
            do {
                try agentServer?.start()
            } catch {
                showError(describe(error))
            }
        }
    }

    private func stopAgent() {
        agentServer?.stop()
        agentServer = nil
    }

    /// Copies a scanned key into the vault: ssh-keygen normalizes it into an unencrypted
    /// OpenSSH container, whose bytes are stored encrypted. The original file stays in
    /// ~/.ssh unless `removeOriginal` is set, which backs it up and trashes it instead.
    @MainActor
    func importKeyToVault(_ record: SSHKeyRecord, passphrase: String, removeOriginal: Bool = false) async -> String? {
        guard vaultState == .unlocked else { return Localized.text("保险库已锁定") }
        guard let sourceURL = record.privateKeyURL else { return Localized.text("只有私钥可以存入保险库") }
        if vaultKeys.contains(where: { $0.id == Self.passphraseKeyID(for: record) }) {
            return Localized.text("这把密钥已经在保险库里了")
        }
        do {
            let temporary = FileManager.default.temporaryDirectory
                .appendingPathComponent("portvault-import-\(UUID().uuidString.prefix(8))")
            try FileManager.default.copyItem(at: sourceURL, to: temporary)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
            defer { try? FileManager.default.removeItem(at: temporary) }
            var imported: (container: Data, parsed: ParsedPrivateKey)
            // Normalize: decrypt when needed, rewrite as an unencrypted OpenSSH container
            // (RSA goes through PKCS#8, whose CRT parameters Security.framework requires).
            let temporaryRecord = SSHKeyRecord(
                id: temporary.path, name: record.name, privateKeyURL: temporary, publicKeyURL: nil, certificateURL: nil,
                format: record.format, isEncrypted: record.isEncrypted, permissions: 0o600, publicKey: record.publicKey,
                familyName: record.familyName, bits: record.bits, fingerprint: record.fingerprint, comment: record.comment,
                createdAt: record.createdAt, modifiedAt: record.modifiedAt, fileSize: record.fileSize)
            if record.familyName.uppercased() == "RSA" {
                // RSA is stored as PKCS#8: Security.framework's importer needs the CRT
                // parameters that ssh-keygen includes in PKCS#8 but omits from OpenSSH.
                try await keyToolbox.changePassphrase(for: temporaryRecord, old: passphrase, new: "", outputFormat: "PKCS8")
                let parsed = try PKCS8Support.parsedRSAPrivateKey(
                    pkcs8PEM: try Data(contentsOf: temporary),
                    publicKeyBlob: record.publicKey?.blob ?? Data(), comment: record.name)
                imported = (try Data(contentsOf: temporary), parsed)
            } else {
                try await keyToolbox.changePassphrase(for: temporaryRecord, old: passphrase, new: "")
                let container = try Data(contentsOf: temporary)
                imported = (container, try SSHPrivateKeyParser.parse(container))
            }
            let (container, parsed) = imported
            let newKey = VaultKeyRecord(name: record.name, privateKeyData: container, parsed: parsed,
                                        originalFileName: record.name,
                                        originalPassphrase: passphrase.isEmpty ? nil : passphrase)
            if vaultKeys.contains(where: { $0.id == newKey.id }) {
                return Localized.text("这把密钥已经在保险库里了")
            }
            vaultKeys.append(newKey)
            persist()
            rebuildAgent()
            if removeOriginal {
                let backup = store.backupsDirectory.appendingPathComponent("\(record.name).\(Self.stamp())")
                try FileIO.atomicWrite(try Data(contentsOf: sourceURL), to: backup, permissions: 0o600)
                try FileManager.default.trashItem(at: sourceURL, resultingItemURL: nil)
                await reloadKeys()
                recomputeHealth()
            }
            showToast(removeOriginal ? Localized.text("已移入保险库，原文件已备份并移到废纸篓")
                                     : Localized.text("已存入保险库（原文件暂时保留在 ~/.ssh）"))
            return nil
        } catch {
            return describe(error)
        }
    }

    /// Writes a vault key back into ~/.ssh, restoring its original passphrase when it had one.
    @MainActor
    func exportKeyFromVault(_ record: VaultKeyRecord) async {
        do {
            let target = environment.sshDirectory.appendingPathComponent(record.originalFileName)
            guard !FileManager.default.fileExists(atPath: target.path) else {
                showError(Localized.text("同名文件已存在：\(record.originalFileName)"))
                return
            }
            let temporary = FileManager.default.temporaryDirectory
                .appendingPathComponent("portvault-export-\(UUID().uuidString.prefix(8))")
            try FileIO.atomicWrite(record.privateKeyData, to: temporary, permissions: 0o600)
            defer { try? FileManager.default.removeItem(at: temporary) }
            if let passphrase = record.originalPassphrase, !passphrase.isEmpty {
                let temporaryRecord = SSHKeyRecord(
                    id: temporary.path, name: record.name, privateKeyURL: temporary, publicKeyURL: nil, certificateURL: nil,
                    format: .openSSH, isEncrypted: false, permissions: 0o600, publicKey: nil, familyName: "", bits: nil,
                    fingerprint: nil, comment: record.name, createdAt: nil, modifiedAt: nil, fileSize: nil)
                try await keyToolbox.changePassphrase(for: temporaryRecord, old: "", new: passphrase)
            }
            try FileManager.default.moveItem(at: temporary, to: target)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            await reloadKeys()
            recomputeHealth()
            showToast(Localized.text("已移出到 \(record.originalFileName)"))
        } catch {
            showError(describe(error))
        }
    }

    func removeVaultKey(_ record: VaultKeyRecord) {
        vaultKeys.removeAll { $0.id == record.id }
        persist()
        rebuildAgent()
        showToast(Localized.text("已从保险库删除 \(record.name)"))
    }

    // MARK: Vault migration

    @MainActor
    func exportVault(to url: URL) {
        do {
            try FileIO.atomicWrite(try Data(contentsOf: vault.file), to: url, permissions: 0o600)
            showToast(Localized.text("保险库已导出到 \(url.lastPathComponent)"))
        } catch {
            showError(describe(error))
        }
    }

    /// Replaces the current vault with an exported one (the current file is backed up first).
    /// The master password afterwards is the one of the imported file.
    @MainActor
    func importVault(from url: URL, password: String) async -> String? {
        do {
            let imported = VaultStore(file: url, secureItem: nil)
            try imported.unlock(password: password)
            let payload = try imported.read()
            _ = try JSONDecoder().decode(StoredModel.self, from: payload.model)
            if let current = try? Data(contentsOf: vault.file) {
                try FileIO.atomicWrite(current, to: store.backupsDirectory.appendingPathComponent("vault.bin.\(Self.stamp())"), permissions: 0o600)
            }
            try FileIO.atomicWrite(try Data(contentsOf: url), to: vault.file, permissions: 0o600)
            try vault.unlock(password: password)
            try await adoptUnlockedVault()
            showToast(Localized.text("保险库已导入，主密码为该备份的密码"))
            return nil
        } catch {
            return describe(error)
        }
    }

    // MARK: Vault passphrases

    /// ssh prompts name the key file; the vault keys on the key's fingerprint (stable across
    /// renames), falling back to its name.
    static func passphraseKeyID(for record: SSHKeyRecord) -> String {
        if let fingerprint = record.fingerprint, !fingerprint.isEmpty { return "fp:" + fingerprint }
        return "name:" + record.name
    }

    static func keyPath(from prompt: String) -> String? {
        guard let start = prompt.firstIndex(of: "'"), let end = prompt.lastIndex(of: "'"), start < end else { return nil }
        let path = String(prompt[prompt.index(after: start)..<end])
        return path.isEmpty ? nil : path
    }

    private func passphraseKeyID(for request: AskPassRequest) -> String? {
        guard let path = Self.keyPath(from: request.prompt) else { return nil }
        if let record = inventory.records.first(where: { $0.privateKeyURL?.path == path }) {
            return Self.passphraseKeyID(for: record)
        }
        return "path:" + path
    }

    /// The remembered passphrase for the key ssh is asking about, or nil.
    func storedPassphrase(for request: AskPassRequest) -> String? {
        guard vaultState == .unlocked, request.kind == .passphrase, let keyID = passphraseKeyID(for: request) else { return nil }
        return vaultPassphrases[keyID]
    }

    /// Called from the ssh prompt's "记住到保险库" checkbox.
    func rememberPassphrase(_ secret: String, for request: AskPassRequest) {
        guard vaultState == .unlocked, !secret.isEmpty, let keyID = passphraseKeyID(for: request) else { return }
        vaultPassphrases[keyID] = secret
        persist()
        showToast(Localized.text("口令已存入保险库"))
    }

    func hasStoredPassphrase(_ record: SSHKeyRecord) -> Bool {
        vaultState == .unlocked && vaultPassphrases[Self.passphraseKeyID(for: record)] != nil
    }

    func storePassphrase(_ secret: String, for record: SSHKeyRecord) {
        guard vaultState == .unlocked, !secret.isEmpty else { return }
        vaultPassphrases[Self.passphraseKeyID(for: record)] = secret
        persist()
    }

    func forgetPassphrase(_ record: SSHKeyRecord) {
        guard vaultPassphrases[Self.passphraseKeyID(for: record)] != nil else { return }
        vaultPassphrases.removeValue(forKey: Self.passphraseKeyID(for: record))
        persist()
        showToast(Localized.text("已从保险库移除这把密钥的口令"))
    }

    private func startIdleMonitor() {
        stopIdleMonitor()
        guard vaultState == .unlocked else { return }
        let minutes = (try? vault.header())?.autoLockMinutes ?? 15
        guard minutes > 0 else { return }
        lastVaultActivity = Date()
        vaultEventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .mouseMoved]
        ) { [weak self] event in
            self?.lastVaultActivity = Date()
            return event
        }
        vaultSleepObserver = NotificationCenter.default.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.lockVault() }
        }
        vaultIdleTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard let self, self.vaultState == .unlocked else { return }
                if Date().timeIntervalSince(self.lastVaultActivity) > TimeInterval(minutes) * 60 {
                    self.lockVault()
                    return
                }
            }
        }
    }

    private func stopIdleMonitor() {
        vaultIdleTask?.cancel()
        vaultIdleTask = nil
        if let monitor = vaultEventMonitor { NSEvent.removeMonitor(monitor); vaultEventMonitor = nil }
        if let observer = vaultSleepObserver { NotificationCenter.default.removeObserver(observer); vaultSleepObserver = nil }
    }

    private static func stamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return formatter.string(from: Date())
    }

    // MARK: Feedback

    func persist() {
        do {
                if vaultState == .unlocked {
                try vault.write(modelJSON: JSONEncoder().encode(model), passphrases: vaultPassphrases, agentKeys: vaultKeys)
            } else {
                try store.save(model)
            }
        } catch {
            showError(describe(error))
        }
    }

    func copy(_ text: String, message: String = Localized.text("已复制到剪贴板")) {
        Clipboard.copy(text)
        showToast(message, symbol: "doc.on.doc")
    }

    func showToast(_ message: String, symbol: String = "checkmark.circle.fill", isError: Bool = false,
                    actionTitle: String? = nil, action: (() -> Void)? = nil) {
        toast = Toast(message: message, symbol: symbol, isError: isError, actionTitle: actionTitle, action: action)
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((action == nil ? 3.5 : 9.0) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    func showError(_ message: String) {
        showToast(message, symbol: "exclamationmark.triangle.fill", isError: true)
    }

    func confirm(title: String, message: String, buttonTitle: String, destructive: Bool = true, action: @escaping () -> Void) {
        confirmation = Confirmation(title: title, message: message, buttonTitle: buttonTitle, isDestructive: destructive, action: action)
    }

    /// Text shown at the top of an askpass dialog: what was being attempted when ssh asked.
    func promptContext(for request: AskPassRequest) -> (operation: String?, tunnel: String?, lines: [String]) {
        guard let token = request.session, let id = tunnels.tunnelID(forAskPassToken: token),
              let session = tunnels.sessions[id] else {
            return (promptContextLine, nil, [])
        }
        let lines = session.log.filter(\.isError).suffix(8).map(\.text)
        return (nil, session.definition?.name, lines)
    }
}

extension TunnelDefinition {
    /// A blank definition carrying an existing id, used as a stand-in while a binding is resolving.
    init(id: UUID) {
        self.init()
        self.id = id
    }
}
