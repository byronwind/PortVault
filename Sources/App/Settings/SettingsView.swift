import ServiceManagement
import PortVaultCore
import SwiftUI

struct SettingsView: View {
    @Bindable var model: AppModel
    @State private var sshDirectory = ""
    @State private var configPath = ""
    @State private var tab: Tab = .general
    @State private var installedTerminals: [TerminalApps.Terminal] = [TerminalApps.terminal]

    private enum Tab { case general, appearance, vault, data, about }

    private var directoryPermissions: Int? { FileIO.permissions(of: model.environment.sshDirectory) }

    var body: some View {
        TabView(selection: $tab) {
            Form {
                Section("SSH") {
                    LabeledContent(Localized.text("SSH 目录")) {
                        HStack(spacing: 6) {
                            TextField("~/.ssh", text: $sshDirectory, prompt: Text("~/.ssh"))
                                .textFieldStyle(.roundedBorder)
                                .labelsHidden()
                                .multilineTextAlignment(.leading)
                                .frame(width: 280)
                            Button(Localized.text("应用")) { applyPaths() }
                                .buttonStyle(.bordered)
                                .disabled(!pathsChanged)
                            Button(Localized.text("恢复默认")) {
                                sshDirectory = ""
                                configPath = ""
                                applyPaths()
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    LabeledContent(Localized.text("config 文件")) {
                        TextField("~/.ssh/config", text: $configPath, prompt: Text("~/.ssh/config"))
                            .textFieldStyle(.roundedBorder)
                            .labelsHidden()
                            .multilineTextAlignment(.leading)
                            .frame(width: 280)
                            .onSubmit { applyPaths() }
                    }
                    Text(Localized.text("PortVault 读取 config，但不改写它。新建的主机写在它自己的文件里；密钥和 known_hosts 的改动都只在你明确操作之后发生，并先备份。"))
                        .font(.caption).foregroundStyle(.secondary)
                    if let permissions = directoryPermissions, permissions & 0o022 != 0 {
                        HStack(spacing: 8) {
                            Label(Localized.text("~/.ssh 权限为 \(String(format: "%03o", permissions & 0o777))，其他用户可写"), systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Button(Localized.text("修复为 700")) { model.fixDirectoryPermissions() }
                                .buttonStyle(.bordered)
                        }
                    }
                    if !model.environment.isDefaultDirectory || !model.settings.configPath.isEmpty {
                        Hint(Localized.text("当前读取：\(model.configPath?.path ?? Localized.text("无"))"), symbol: "doc.text")
                    }
                }
                Section {
                    Toggle(Localized.text("登录时启动 PortVault"), isOn: launchAtLoginBinding)
                }
                Section(Localized.text("端口转发")) {
                    Toggle(Localized.text("退出 PortVault 时停止全部隧道"), isOn: setting(\.stopTunnelsOnQuit))
                    Toggle(Localized.text("启动时自动运行标记为“自动”的隧道"), isOn: setting(\.autoStartMarkedTunnels))
                }
                Section(Localized.text("操作确认")) {
                    Toggle(Localized.text("移除 known_hosts 记录前确认"), isOn: setting(\.confirmKnownHostsRemoval))
                    Toggle(Localized.text("把密钥移到废纸篓前确认"), isOn: setting(\.confirmKeyTrash))
                }
            }
            .formStyle(.grouped)
            .tag(Tab.general)
            .tabItem { Label(Localized.text("通用"), systemImage: "gearshape") }

            // Language, theme and terminal live on a tab of their own: together with the rest
            // they were taller than any sensible settings window.
            Form {
                Section(Localized.text("语言与外观")) {
                    Picker(Localized.text("语言"), selection: setting(\.language)) {
                        ForEach(AppSettings.Language.allCases, id: \.self) { language in
                            Text(language.name).tag(language)
                        }
                    }
                    Text(Localized.text("界面立即切换；菜单栏里由 macOS 提供的文字（文件、编辑、显示、设置…）在重新启动 PortVault 后跟随。"))
                        .font(.caption).foregroundStyle(.secondary)
                    Picker(Localized.text("外观"), selection: setting(\.appearance)) {
                        ForEach(AppSettings.Appearance.allCases, id: \.self) { appearance in
                            Text(appearance.name).tag(appearance)
                        }
                    }
                }
                Section(Localized.text("终端")) {
                    Picker(Localized.text("“在终端中连接”使用"), selection: terminalSelection) {
                        ForEach(installedTerminals) { terminal in
                            Text(terminal.name).tag(terminal.identifier)
                        }
                    }
                    Text(Localized.text("只列出本机已安装的终端。iTerm2 通过 Apple Events 控制，首次使用时 macOS 会请求“自动化”权限；Ghostty、kitty 等会以独立窗口启动，会话结束后窗口自动关闭。"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .tag(Tab.appearance)
            .tabItem { Label(Localized.text("外观"), systemImage: "paintpalette") }

            VaultSettingsForm(model: model)
                .tag(Tab.vault)
                .tabItem { Label(Localized.text("保险库"), systemImage: "lock.shield") }

            Form {
                Section(Localized.text("数据")) {
                    LabeledContent(Localized.text("数据文件")) {
                        HStack {
                            Text(model.vaultState == .unlocked ? model.vault.file.path : model.store.fileURL.path)
                                .lineLimit(1).truncationMode(.middle)
                            Button("Finder") {
                                Finder.reveal(model.vaultState == .unlocked ? model.vault.file : model.store.fileURL)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    LabeledContent(Localized.text("备份目录")) {
                        HStack {
                            Text(model.store.backupsDirectory.path).lineLimit(1).truncationMode(.middle)
                            Button("Finder") { Finder.reveal(model.store.backupsDirectory) }
                                .buttonStyle(.bordered)
                        }
                    }
                    Text(model.vaultState == .unlocked
                         ? Localized.text("应用数据加密存储在 vault.bin 里（AES-256-GCM，权限 600）。明文的 store.json 已在启用保险库时删除。")
                         : Localized.text("隧道定义、主机的标签/收藏/备注和设置都保存在这一个 JSON 文件里，权限 600。这里不保存任何私钥或口令。"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section(Localized.text("版本")) {
                    LabeledContent("PortVault") { Text(Localized.text("版本 \(AppModel.appVersion)")) }
                    LabeledContent(Localized.text("系统 ssh")) { Text(model.sshVersion.isEmpty ? "/usr/bin/ssh" : model.sshVersion) }
                    LabeledContent(Localized.text("构建")) { Text(Localized.text("SwiftUI · macOS 原生")) }
                }
            }
            .formStyle(.grouped)
            .tag(Tab.data)
            .tabItem { Label(Localized.text("数据"), systemImage: "internaldrive") }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(Localized.text("所有数据都留在本机")).font(.title3.weight(.semibold))
                    privacyPoint("lock.shield", Localized.text("不联网"), Localized.text("PortVault 自己不发起任何对外连接。它只会打开本机的 Unix 套接字（把口令交给 ssh），以及为检查端口占用而探测一次隧道的本地绑定地址。其余对外流量全部来自你启动的 ssh 隧道和你在终端里发起的连接。"))
                    privacyPoint("eye.slash", Localized.text("没有账号、同步和遥测"), Localized.text("没有统计、没有崩溃上报、没有更新检查。"))
                    privacyPoint("doc.text", Localized.text("ssh config 不改写"), Localized.text("在应用里新建的主机写在它自己的文件 ~/.ssh/config.d/portvault.conf 里；~/.ssh/config 只在你确认后加过一行 Include（原文件先备份），其余内容不会被改写。主机的标签、收藏、备注保存在它自己的数据文件里。"))
                    privacyPoint("key", Localized.text("私钥不离开本机"), Localized.text("指纹和公钥直接从公钥部分计算；私钥文件只被读取头部用来判断格式和是否加密。"))
                    privacyPoint("key.horizontal", Localized.text("口令不落盘"), Localized.text("口令只在你输入时存在于内存中，经本机套接字交给 ssh / ssh-keygen，不会出现在命令行参数、环境变量或文件里。"))
                    privacyPoint("arrow.clockwise", Localized.text("可撤销的改动"), Localized.text("移除 known_hosts 记录前会备份原文件；删除密钥是移到废纸篓。"))
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .tag(Tab.about)
            .tabItem { Label(Localized.text("关于"), systemImage: "info.circle") }
        }
        // One size for every tab, tall enough for the longest (General, in English).
        .frame(width: 560, height: 580)
        .padding(.top, 4)
        .onAppear {
            sshDirectory = model.settings.sshDirectory
            configPath = model.settings.configPath
            installedTerminals = TerminalRegistry.installed()
            switch model.launch.snapshotOpen {
            case "settings-vault": tab = .vault
            case "settings-appearance": tab = .appearance
            case "settings-data": tab = .data
            case "settings-about": tab = .about
            default: break
            }
        }
    }

    /// A terminal that was uninstalled since it was chosen falls back to Terminal.app in the picker.
    private var terminalSelection: Binding<String> {
        Binding(
            get: { installedTerminals.contains { $0.identifier == model.settings.terminalID } ? model.settings.terminalID : TerminalApps.terminal.identifier },
            set: { identifier in model.updateSettings { $0.terminalID = identifier } }
        )
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { SMAppService.mainApp.status == .enabled },
            set: { enabled in
                do {
                    if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                } catch {
                    model.showError(describe(error))
                }
            }
        )
    }

    private var pathsChanged: Bool {
        sshDirectory != model.settings.sshDirectory || configPath != model.settings.configPath
    }

    private func applyPaths() {
        model.updateSettings { settings in
            settings.sshDirectory = sshDirectory.trimmingCharacters(in: .whitespaces)
            settings.configPath = configPath.trimmingCharacters(in: .whitespaces)
        }
    }

    private func setting<T>(_ keyPath: WritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(
            get: { model.settings[keyPath: keyPath] },
            set: { value in model.updateSettings { $0[keyPath: keyPath] = value } }
        )
    }

    private func privacyPoint(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
