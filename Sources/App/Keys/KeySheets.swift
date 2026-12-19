import PortVaultCore
import SwiftUI

/// Set, change or remove a private key's passphrase (`ssh-keygen -p`).
struct PassphraseSheet: View {
    @Bindable var model: AppModel
    let key: SSHKeyRecord
    @Environment(\.dismiss) private var dismiss
    @State private var current = ""
    @State private var new = ""
    @State private var confirmation = ""

    private var asksForCurrent: Bool { key.isEncrypted != false }
    private var removesPassphrase: Bool { asksForCurrent && new.isEmpty }
    private var problem: String? {
        if new.isEmpty { return asksForCurrent ? nil : Localized.text("口令至少 5 个字符") }
        if new.count < 5 { return Localized.text("口令至少 5 个字符") }
        if new != confirmation { return Localized.text("两次输入不一致") }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "lock.rotation").font(.title2).foregroundStyle(.tint)
                Text(asksForCurrent ? Localized.text("更改“\(key.name)”的口令") : Localized.text("为“\(key.name)”设置口令"))
                    .font(.title3.weight(.semibold))
            }
            Text(Localized.text("由 ssh-keygen 完成。口令只用于这一次操作，PortVault 不会保存。"))
                .font(.callout).foregroundStyle(.secondary)

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                if asksForCurrent {
                    GridRow {
                        Text(Localized.text("当前口令"))
                        SecureField("", text: $current, prompt: Text(Localized.text("如果当前没有口令则留空")))
                    }
                }
                GridRow {
                    Text(Localized.text("新口令"))
                    SecureField("", text: $new, prompt: Text(asksForCurrent ? Localized.text("留空则移除口令保护") : Localized.text("至少 5 个字符")))
                }
                GridRow {
                    Text(Localized.text("再输一次"))
                    SecureField("", text: $confirmation).disabled(removesPassphrase).opacity(removesPassphrase ? 0.5 : 1)
                }
            }
            .textFieldStyle(.roundedBorder)

            if let problem {
                Label(problem, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
            } else if removesPassphrase {
                Label(Localized.text("新口令留空：将移除口令保护，私钥不再需要口令即可使用。"), systemImage: "lock.open")
                    .font(.caption).foregroundStyle(.orange)
            }

            HStack {
                Spacer()
                Button(Localized.text("取消")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(removesPassphrase ? Localized.text("移除口令") : Localized.text("保存")) {
                    let value = new
                    Task {
                        await model.changePassphrase(key, old: current, new: value)
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil || model.isBusy)
            }
        }
        .padding(22)
        .frame(width: 460)
        .onAppear {
            if !asksForCurrent { current = "" }
        }
    }
}

struct RenameSheet: View {
    @Bindable var model: AppModel
    let key: SSHKeyRecord
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @FocusState private var focused: Bool

    private var problem: String? {
        if let message = KeyNaming.validate(name) { return message }
        if name == key.name { return Localized.text("文件名没有变化") }
        if KeyGenerationRequest.existingConflict(fileName: name, in: model.environment.sshDirectory) != nil { return Localized.text("“\(name)” 已存在") }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(Localized.text("重命名“\(key.name)”")).font(.title3.weight(.semibold))
            Text(Localized.text("私钥、.pub 和 -cert.pub 会一起改名，内容和权限不变。"))
                .font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 0) {
                Text(model.environment.sshDirectory.path + "/").foregroundStyle(.secondary)
                TextField(Localized.text("新文件名"), text: $name)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit { save() }
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button(Localized.text("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(Localized.text("重命名")) { save() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(problem != nil)
            }
        }
        .padding(22)
        .frame(width: 440)
        .onAppear {
            name = key.name
            focused = true
        }
    }

    private func save() {
        guard problem == nil else { return }
        let target = name
        Task {
            await model.rename(key, to: target)
            dismiss()
        }
    }
}
