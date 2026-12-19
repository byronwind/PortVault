import PortVaultCore
import SwiftUI

/// The form behind "新建主机" and "编辑": writes into the managed config file
/// (`~/.ssh/config.d/portvault.conf`), never into `~/.ssh/config` itself.
struct HostEditorSheet: View {
    @Bindable var model: AppModel
    let context: AppModel.HostEditorContext

    @State private var draft = HostDraft()
    @State private var tagsText = ""
    @State private var extraText = ""
    @State private var addIncludeLine = true
    @State private var saveError: String?
    @Environment(\.dismiss) private var dismiss

    private var isNew: Bool { context.original == nil }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section(isNew ? Localized.text("新建主机") : Localized.text("编辑主机 \(context.original?.alias ?? "")")) {
                    LabeledContent(Localized.text("别名")) {
                        TextField(Localized.text("例如 web-prod"), text: $draft.alias)
                            .textFieldStyle(.roundedBorder)
                            .labelsHidden()
                            .multilineTextAlignment(.leading)
                            .frame(width: 240)
                    }
                    LabeledContent(Localized.text("主机名")) {
                        TextField(Localized.text("example.com 或 user@example.com"), text: $draft.hostname)
                            .textFieldStyle(.roundedBorder)
                            .labelsHidden()
                            .multilineTextAlignment(.leading)
                            .frame(width: 240)
                    }
                    LabeledContent(Localized.text("用户")) {
                        TextField(Localized.text("留空用本机用户名"), text: $draft.user)
                            .textFieldStyle(.roundedBorder)
                            .labelsHidden()
                            .multilineTextAlignment(.leading)
                            .frame(width: 240)
                    }
                    LabeledContent(Localized.text("端口")) {
                        TextField("22", value: $draft.port, format: .number.grouping(.never))
                            .textFieldStyle(.roundedBorder)
                            .labelsHidden()
                            .multilineTextAlignment(.leading)
                            .frame(width: 110)
                    }
                    LabeledContent(Localized.text("私钥")) {
                        Picker("", selection: $draft.identity) {
                            Text(Localized.text("不指定（用 ssh 默认密钥）")).tag(HostKeyReference.none)
                            if !model.vaultKeys.isEmpty {
                                Text(Localized.text("保险库（agent 提供）")).tag(HostKeyReference.agent)
                            }
                            ForEach(privateKeys) { record in
                                Text(record.name).tag(HostKeyReference.disk(record.name))
                            }
                        }
                        .labelsHidden()
                        .frame(width: 240)
                    }
                    LabeledContent(Localized.text("跳板机")) {
                        Picker("", selection: $draft.proxyJump) {
                            Text(Localized.text("直连")).tag("")
                            ForEach(jumpHosts, id: \.self) { alias in
                                Text(alias).tag(alias)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 240)
                    }
                    LabeledContent(Localized.text("标签")) {
                        TextField(Localized.text("逗号分隔，例如 prod, db"), text: $tagsText)
                            .textFieldStyle(.roundedBorder)
                            .labelsHidden()
                            .multilineTextAlignment(.leading)
                            .frame(width: 240)
                    }
                }
                Section {
                    TextEditor(text: $extraText)
                        .font(.system(.caption, design: .monospaced))
                        .frame(height: 64)
                        .accessibilityLabel(Localized.text("其他选项"))
                } header: {
                    Text(Localized.text("其他选项（可选，每行一条：选项 值）"))
                }
                if !model.managedHostsIncluded {
                    Section(Localized.text("让 ssh 读到这些主机")) {
                        Text(Localized.text("OpenSSH 只读取 ~/.ssh/config。下面这一行会把它指向 PortVault 管理的文件："))
                            .font(.caption).foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            Text(model.managedHosts.includeLine)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                            CopyButton(model: model, text: model.managedHosts.includeLine)
                        }
                        Toggle(Localized.text("保存时把这一行加到 ~/.ssh/config 开头（原文件先备份）"), isOn: $addIncludeLine)
                    }
                }
            }
            .formStyle(.grouped)
            if let message = validationMessage ?? saveError {
                Text(message).font(.callout).foregroundStyle(.red).padding(.horizontal, 16)
            }
            Divider()
            HStack {
                Spacer()
                Button(Localized.text("取消")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? Localized.text("添加主机") : Localized.text("保存")) { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(validationMessage != nil)
            }
            .padding(12)
        }
        .frame(width: 520)
        .onAppear(perform: fill)
    }

    // MARK: Data

    private var privateKeys: [SSHKeyRecord] {
        model.inventory.records.filter { $0.privateKeyURL != nil }
    }

    private var jumpHosts: [String] {
        model.concreteHosts
            .filter { $0.id != context.original?.id && $0.alias.caseInsensitiveCompare(draft.alias) != .orderedSame }
            .map(\.alias)
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private var effectiveDraft: HostDraft {
        var draft = draft
        draft.extraOptions = extraText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        draft.tags = tagsText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return draft
    }

    private var validationMessage: String? {
        model.validateHostDraft(effectiveDraft, excluding: context.original?.alias)
    }

    private func fill() {
        if let original = context.original {
            if let block = model.block(for: original), let existing = model.managedHosts.draft(for: block) {
                draft = existing
                extraText = existing.extraOptions.joined(separator: "\n")
            }
            tagsText = model.meta(for: original).tags.joined(separator: ", ")
        }
    }

    private func save() {
        var draft = effectiveDraft
        draft.splitUserFromHostname()
        Task {
            if let message = await model.saveHost(draft, addIncludeLine: addIncludeLine) {
                saveError = message
            }
        }
    }
}
