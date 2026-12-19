import PortVaultCore
import SwiftUI

struct KeyListView: View {
    @Bindable var model: AppModel

    var body: some View {
        let records = model.filteredKeys
        let pairs = records.filter { !$0.isPublicOnly }
        let publicOnly = records.filter(\.isPublicOnly)

        List(selection: $model.selectedKeyID) {
            if !model.vaultKeys.isEmpty {
                Section(Localized.text("保险库 · \(model.vaultKeys.count)")) {
                    ForEach(model.vaultKeys) { key in
                        vaultKeyRow(key)
                            .listRowSeparator(.hidden)
                    }
                }
            }
            if !pairs.isEmpty {
                Section(Localized.text("私钥 · \(pairs.count)")) {
                    ForEach(pairs) { record in
                        KeyRow(model: model, record: record)
                            .tag(record.id)
                            .listRowSeparator(.hidden)
                    }
                }
            }
            if !publicOnly.isEmpty {
                Section(Localized.text("仅公钥 · \(publicOnly.count)")) {
                    ForEach(publicOnly) { record in
                        KeyRow(model: model, record: record)
                            .tag(record.id)
                            .listRowSeparator(.hidden)
                    }
                }
            }
        }
        .listStyle(.inset)
        .searchable(text: $model.keyQuery, placement: .toolbar, prompt: Localized.text("搜索名称、注释或指纹"))
        .task { model.selectFirstIfNeeded() }
        .navigationTitle(Localized.text("密钥"))
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    model.importKeys()
                } label: {
                    Label(Localized.text("导入"), systemImage: "square.and.arrow.down")
                }
                .help(Localized.text("把已有的密钥文件复制到 \(model.environment.sshDirectory.path)，私钥权限设为 600"))


                Button {
                    model.section = .generateKey
                } label: {
                    Label(Localized.text("生成密钥"), systemImage: "plus")
                }
                .help(Localized.text("用 ssh-keygen 生成新密钥（⇧⌘N）"))
            }
        }
        .overlay {
            if records.isEmpty && model.vaultKeys.isEmpty {
                if !model.keyQuery.isEmpty {
                    ContentUnavailableView.search(text: model.keyQuery)
                } else if !model.vaultKeys.isEmpty {
                    EmptyView()
                } else {
                    ContentUnavailableView(Localized.text("没有找到密钥"), systemImage: "key",
                                           description: Text(Localized.text("\(model.environment.sshDirectory.path) 中没有可识别的密钥文件。")))
                }
            }
        }
    }

    private var subtitle: String {
        let pairs = model.inventory.records.filter { !$0.isPublicOnly }.count
        if !model.inventory.scan.agentAvailable { return Localized.text("\(pairs) 把私钥 · ssh-agent 不可用") }
        let loaded = model.inventory.records.filter { model.inventory.isInAgent($0) }.count
        return Localized.text("\(pairs) 把私钥 · agent 已加载 \(loaded)")
    }
}

struct KeyRow: View {
    let model: AppModel
    let record: SSHKeyRecord

    var body: some View {
        let inAgent = model.inventory.isInAgent(record)
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(record.isPublicOnly ? Color.secondary.opacity(0.12) : Color.accentColor.opacity(0.13))
                    .frame(width: 28, height: 28)
                Image(systemName: record.isPublicOnly ? "key" : "key.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(record.isPublicOnly ? Color.secondary : Color.accentColor)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(record.name)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    if record.isPublicOnly { Pill(text: Localized.text("公钥"), color: .secondary) }
                    if record.hasCertificate { Pill(text: Localized.text("证书"), color: .purple) }
                    Spacer(minLength: 4)
                    if inAgent {
                        Image(systemName: "person.crop.circle.badge.checkmark")
                            .foregroundStyle(.green)
                            .help(Localized.text("已在 ssh-agent 中"))
                    }
                    protectionBadge
                    if !record.hasSafePermissions && !record.isPublicOnly {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .help(Localized.text("权限过宽（\(record.octalPermissions ?? "")），ssh 会拒绝使用"))
                    }
                }
                Text("\(record.displayName)  ·  \(shortFingerprint)\(record.comment.isEmpty ? "" : "  ·  \(record.comment)")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.vertical, 5)
    }

    private var shortFingerprint: String {
        guard let fingerprint = record.fingerprint else { return Localized.text("无指纹") }
        let body = fingerprint.replacingOccurrences(of: "SHA256:", with: "")
        return "SHA256:" + body.prefix(10) + "…"
    }

    @ViewBuilder
    private var protectionBadge: some View {
        if record.isPublicOnly {
            EmptyView()
        } else if record.isEncrypted == true {
            Image(systemName: "lock.fill")
                .foregroundStyle(.green)
                .help(Localized.text("已用口令保护"))
        } else if record.isEncrypted == false {
            Image(systemName: "lock.open.fill")
                .foregroundStyle(.orange)
                .help(Localized.text("没有口令保护"))
        } else {
            Image(systemName: "questionmark.circle")
                .foregroundStyle(.tertiary)
                .help(Localized.text("需要口令才能判断是否加密"))
        }
    }
}


extension KeyListView {
    @ViewBuilder
    private func vaultKeyRow(_ key: VaultKeyRecord) -> some View {
        let exportTarget = model.environment.sshDirectory.appendingPathComponent(key.originalFileName)
        VaultKeyRow(key: key)
            .contextMenu {
                Button {
                    Task { await model.exportKeyFromVault(key) }
                } label: {
                    Label(Localized.text("移出到 ~/.ssh"), systemImage: "square.and.arrow.up")
                }
                .disabled(FileManager.default.fileExists(atPath: exportTarget.path))
                Divider()
                Button {
                    model.confirm(title: Localized.text("从保险库删除 \(key.name)"),
                                  message: Localized.text("只删除保险库里的这份；~/.ssh 里的原文件不动。"),
                                  buttonTitle: Localized.text("删除")) {
                        model.removeVaultKey(key)
                    }
                } label: {
                    Label(Localized.text("从保险库删除"), systemImage: "trash")
                }
            }
    }
}

/// A key that lives (encrypted) in the vault and is offered through the built-in agent.
struct VaultKeyRow: View {
    let key: VaultKeyRecord

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "lock.shield")
                .font(.system(size: 15))
                .foregroundStyle(.tint)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(key.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Text("\(key.keyType) · \(key.fingerprintDisplay)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 5)
    }
}
