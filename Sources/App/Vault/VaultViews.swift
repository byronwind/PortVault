import LocalAuthentication
import PortVaultCore
import SwiftUI

/// The whole window while the vault is locked: nothing else loads before it is unlocked.
struct VaultLockView: View {
    @Bindable var model: AppModel
    @State private var password = ""
    @State private var busy = false
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.shield")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.tint)
            Text(Localized.text("PortVault 已锁定")).font(.title2.weight(.semibold))
            Text(Localized.text("输入主密码解锁保险库。正在运行的隧道不受影响。"))
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            SecureField(Localized.text("主密码"), text: $password)
                .textFieldStyle(.roundedBorder)
                .frame(width: 280)
                .focused($fieldFocused)
                .onSubmit(unlock)
                .disabled(busy)
            if let error = model.vaultUnlockError {
                Text(error).font(.callout).foregroundStyle(.red)
            }
            HStack(spacing: 10) {
                Button(Localized.text("解锁"), action: unlock)
                    .keyboardShortcut(.defaultAction)
                    .disabled(password.isEmpty || busy)
                if model.biometricAvailable {
                    Button {
                        Task { await model.unlockVaultBiometric() }
                    } label: {
                        Image(systemName: "touchid")
                    }
                    .help(Localized.text("用 Touch ID 解锁"))
                    .disabled(busy)
                }
            }
            Text(Localized.text("忘记主密码？只能在设置 › 保险库里重置：应用数据会清空，~/.ssh 里的文件不受影响。"))
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .frame(width: 340)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
        .onAppear {
            model.vaultUnlockError = nil
            fieldFocused = true
        }
    }

    private func unlock() {
        guard !password.isEmpty, !busy else { return }
        busy = true
        let entered = password
        password = ""
        Task {
            await model.unlockVault(password: entered)
            busy = false
            fieldFocused = true
        }
    }
}

/// The 保险库 tab: set up, change the password, Touch ID, auto-lock, reset.
struct VaultSettingsForm: View {
    @Bindable var model: AppModel

    @State private var newPassword = ""
    @State private var confirmedPassword = ""
    @State private var enableError: String?
    @State private var currentPassword = ""
    @State private var changedPassword = ""
    @State private var changeError: String?
    @State private var confirmReset = false

    private var autoLockMinutes: UInt32 { (try? model.vault.header())?.autoLockMinutes ?? 15 }

    var body: some View {
        Form {
            switch model.vaultState {
            case .none:
                setupSection
            case .unlocked:
                unlockedSections
            case .locked:
                Section(Localized.text("保险库")) {
                    Label(Localized.text("保险库已锁定，解锁后才能更改。"), systemImage: "lock.fill")
                    Button(Localized.text("打开 PortVault 解锁")) { model.reopenMainWindow?() }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $importContext) { context in
            VaultImportSheet(model: model, url: context.url)
        }
        .alert(Localized.text("重置保险库？"), isPresented: $confirmReset) {
            Button(Localized.text("取消"), role: .cancel) {}
            Button(Localized.text("重置"), role: .destructive) { model.resetVault() }
        } message: {
            Text(Localized.text("加密的数据会被删除：设置、隧道、标签、备注和记住的口令全部清空，且无法恢复。~/.ssh 里的文件不受影响。"))
        }
    }

    @ViewBuilder
    private var setupSection: some View {
        Section(Localized.text("保险库")) {
            Text(Localized.text("设置主密码后，PortVault 的数据（设置、隧道、标签、备注）加密存储，密钥口令也可以存进保险库。解锁支持 Touch ID。"))
                .font(.caption).foregroundStyle(.secondary)
            LabeledContent(Localized.text("新主密码")) {
                SecureField("", text: $newPassword)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
            }
            LabeledContent(Localized.text("确认")) {
                SecureField("", text: $confirmedPassword)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
                    .onSubmit(enable)
            }
            if let enableError {
                Text(enableError).font(.callout).foregroundStyle(.red)
            }
            Button(Localized.text("启用加密"), action: enable)
                .disabled(newPassword.count < 8 || newPassword != confirmedPassword)
        }
        Section {
            Text(Localized.text("忘记主密码将无法恢复数据：只能在设置里重置保险库（应用数据清空，~/.ssh 不受影响）。请选择自己记得住的密码。"))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var unlockedSections: some View {
        Section(Localized.text("主密码")) {
            LabeledContent(Localized.text("当前主密码")) {
                SecureField("", text: $currentPassword)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
            }
            LabeledContent(Localized.text("新主密码")) {
                SecureField("", text: $changedPassword)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
            }
            if let changeError {
                Text(changeError).font(.callout).foregroundStyle(.red)
            }
            Button(Localized.text("更改主密码")) {
                Task {
                    if let message = await model.changeVaultPassword(current: currentPassword, new: changedPassword) {
                        changeError = message
                    } else {
                        changeError = nil
                        currentPassword = ""
                        changedPassword = ""
                        model.showToast(Localized.text("主密码已更改"))
                    }
                }
            }
            .disabled(currentPassword.isEmpty || changedPassword.count < 8)
        }
        Section(Localized.text("解锁")) {
            Toggle(Localized.text("用 Touch ID 解锁"), isOn: touchIDBinding)
                .disabled(!model.biometricAvailable)
            if !model.biometricAvailable {
                Text(Localized.text("这台 Mac 没有 Touch ID，解锁仍用主密码。")).font(.caption).foregroundStyle(.secondary)
            }
            Picker(Localized.text("闲置自动锁定"), selection: autoLockBinding) {
                Text(Localized.text("永不")).tag(UInt32(0))
                Text(Localized.text("1 分钟")).tag(UInt32(1))
                Text(Localized.text("5 分钟")).tag(UInt32(5))
                Text(Localized.text("15 分钟")).tag(UInt32(15))
                Text(Localized.text("1 小时")).tag(UInt32(60))
            }
            Button(Localized.text("立即锁定")) { model.lockVault() }
            Text(Localized.text("锁定后界面回到解锁窗口；正在运行的隧道继续工作，菜单栏不能再切换它们。"))
                .font(.caption).foregroundStyle(.secondary)
        }
        Section(Localized.text("agent 与迁移")) {
            LabeledContent(Localized.text("内置 ssh-agent")) {
                HStack(spacing: 6) {
                    Text(model.agentRunning ? Localized.text("运行中") : Localized.text("未运行"))
                    if model.agentRunning {
                        CopyButton(model: model, text: model.agentSocketURL.path)
                    }
                }
            }
            Toggle(Localized.text("签名前确认"), isOn: confirmBinding)
            Text(Localized.text("开启后，每次用保险库密钥签名前都会弹窗询问；关闭则静默签名（与 ssh-agent 相同的边界）。"))
                .font(.caption).foregroundStyle(.secondary)
            if model.agentRunning {
                LabeledContent(Localized.text("终端集成（可选）")) {
                    HStack(spacing: 6) {
                        Text("SSH_AUTH_SOCK").font(.system(.caption, design: .monospaced))
                        CopyButton(model: model, text: "export SSH_AUTH_SOCK=\"\(model.agentSocketURL.path)\"")
                    }
                }
                Text(Localized.text("IdentityAgent 已覆盖 config 里的主机；想让别的场景也用保险库密钥，把上面这行加进 ~/.zshrc。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(Localized.text("保险库里的私钥由内置 agent 提供给 ssh：config 里写一行 IdentityAgent 指向它，新建主机时选“保险库”即可。"))
                .font(.caption).foregroundStyle(.secondary)
            Button(Localized.text("导出保险库到文件…")) { exportPanel() }
            Button(Localized.text("从备份文件导入…")) { importPanel() }
            Text(Localized.text("导出整个加密保险库（含应用数据和密钥，由主密码保护）；拷到新机器后在设置里导入即可完成迁移。"))
                .font(.caption).foregroundStyle(.secondary)
        }
        Section(Localized.text("记住的密钥口令")) {
            Text(Localized.text("在密钥页的“更多”菜单里，可以把某把私钥的口令存进保险库：解锁一次，ssh 需要时自动填入，不再弹窗。口令加密存储，不进钥匙串、不落盘。"))
                .font(.caption).foregroundStyle(.secondary)
        }
        Section {
            Button(Localized.text("重置保险库…"), role: .destructive) { confirmReset = true }
        } header: {
            Text(Localized.text("危险区"))
        } footer: {
            Text(Localized.text("删除加密数据并恢复为未加密的默认设置。"))
        }
    }

    private struct ImportContext: Identifiable {
        let id = UUID()
        let url: URL
    }

    @State private var importContext: ImportContext?

    private func exportPanel() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "portvault-vault.vault"
        if panel.runModal() == .OK, let url = panel.url {
            model.exportVault(to: url)
        }
    }

    private func importPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            importContext = ImportContext(url: url)
        }
    }

    private var confirmBinding: Binding<Bool> {
        Binding(
            get: { model.settings.vaultConfirmSignatures },
            set: { model.setVaultConfirmSignatures($0) }
        )
    }

    private var touchIDBinding: Binding<Bool> {
        Binding(
            get: { model.vault.biometricEnabled },
            set: { model.setVaultBiometric($0) }
        )
    }

    private var autoLockBinding: Binding<UInt32> {
        Binding(
            get: { autoLockMinutes },
            set: { model.setVaultAutoLock(minutes: $0) }
        )
    }

    private func enable() {
        Task {
            if let message = await model.enableVault(password: newPassword) {
                enableError = message
            } else {
                enableError = nil
                newPassword = ""
                confirmedPassword = ""
            }
        }
    }
}

/// Copies a scanned private key into the vault: ssh-keygen normalizes it (asked for the
/// passphrase only when the key has one), the bytes are stored encrypted. The original
/// file stays in ~/.ssh unless the user ticks the option to trash it (backed up first).
struct VaultCopyKeySheet: View {
    @Bindable var model: AppModel
    let key: SSHKeyRecord

    @State private var passphrase = ""
    @State private var removeOriginal = false
    @State private var error: String?
    @State private var busy = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 12) {
            Text(Localized.text("存入保险库")).font(.headline)
            Text(Localized.text("\(key.name) 会复制进加密保险库，由内置 ssh-agent 提供给 ssh。\(key.isEncrypted == true ? Localized.text("下面填这把密钥现在的口令。") : Localized.text("这把密钥没有口令。"))"))
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading)
            if key.isEncrypted == true {
                SecureField(Localized.text("这把密钥的口令"), text: $passphrase)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 280)
                    .disabled(busy)
            }
            Toggle(Localized.text("导入后把 ~/.ssh 里的原文件移到废纸篓（先备份）"), isOn: $removeOriginal)
                .disabled(busy)
            if let error {
                Text(error).font(.callout).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button(Localized.text("取消")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(busy)
                Button(Localized.text("存入"), action: store)
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy || (key.isEncrypted == true && passphrase.isEmpty))
            }
        }
        .padding(18)
        .frame(width: 420)
    }

    private func store() {
        busy = true
        Task {
            if let message = await model.importKeyToVault(key, passphrase: passphrase) {
                error = message
                busy = false
            } else {
                dismiss()
            }
        }
    }
}

/// Imports an exported vault file: validates it with the backup's master password, then
/// replaces the current vault (which is backed up first).
struct VaultImportSheet: View {
    @Bindable var model: AppModel
    let url: URL

    @State private var password = ""
    @State private var error: String?
    @State private var busy = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 12) {
            Text(Localized.text("导入保险库")).font(.headline)
            Text(Localized.text("导入后会替换当前保险库（当前文件先备份），主密码变为该备份的密码。文件：\(url.lastPathComponent)"))
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading)
            SecureField(Localized.text("该备份的主密码"), text: $password)
                .textFieldStyle(.roundedBorder)
                .frame(width: 280)
                .disabled(busy)
            if let error {
                Text(error).font(.callout).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button(Localized.text("取消")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(busy)
                Button(Localized.text("导入"), action: run)
                    .keyboardShortcut(.defaultAction)
                    .disabled(password.isEmpty || busy)
            }
        }
        .padding(18)
        .frame(width: 420)
    }

    private func run() {
        busy = true
        Task {
            if let message = await model.importVault(from: url, password: password) {
                error = message
                busy = false
            } else {
                dismiss()
            }
        }
    }
}

/// Types a private key's passphrase once and stores it in the (unlocked) vault.
struct VaultPassphraseSheet: View {
    @Bindable var model: AppModel
    let key: SSHKeyRecord

    @State private var secret = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 12) {
            Text(Localized.text("把口令存入保险库")).font(.headline)
            Text(Localized.text("解锁保险库后，ssh 需要这把密钥的口令时会自动填入，不再弹窗。口令加密保存在保险库里，不进钥匙串、不落盘。"))
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading)
            SecureField(Localized.text("口令"), text: $secret)
                .textFieldStyle(.roundedBorder)
                .frame(width: 280)
                .onSubmit(save)
            HStack {
                if model.hasStoredPassphrase(key) {
                    Button(Localized.text("移除"), role: .destructive) {
                        model.forgetPassphrase(key)
                        dismiss()
                    }
                }
                Spacer()
                Button(Localized.text("取消")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(Localized.text("存入"), action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(secret.isEmpty)
            }
        }
        .padding(18)
        .frame(width: 420)
    }

    private func save() {
        model.storePassphrase(secret, for: key)
        dismiss()
    }
}
