import PortVaultCore
import SwiftUI

struct KeyDetailView: View {
    @Bindable var model: AppModel
    let key: SSHKeyRecord

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                warningList
                if !key.isPublicOnly { actionButtons }
                publicKeyCard
                fileCard
                if !key.isPublicOnly { usageCard }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle(key.name)
        .navigationSubtitle(key.displayName)
    }

    // MARK: Header

    private var header: some View {
        let inAgent = model.inventory.isInAgent(key)
        return HStack(alignment: .center, spacing: 12) {
            Image(systemName: key.isPublicOnly ? "key" : "key.fill")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 3) {
                Text(key.name).font(.title2.weight(.semibold)).textSelection(.enabled)
                Text("\(key.displayName)  ·  \(key.format.displayName)  ·  \(key.displayPath)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            if key.isPublicOnly {
                Pill(text: Localized.text("仅公钥"), color: .secondary)
            } else if key.isEncrypted == true {
                Pill(text: Localized.text("有口令"), color: .green, symbol: "lock.fill")
            } else if key.isEncrypted == false {
                Pill(text: Localized.text("无口令"), color: .orange, symbol: "lock.open.fill")
            } else {
                Pill(text: Localized.text("口令未知"), color: .secondary, symbol: "questionmark.circle")
            }
            if inAgent { Pill(text: Localized.text("agent 已加载"), color: .green) }
            if key.hasCertificate { Pill(text: Localized.text("证书"), color: .purple) }
        }
    }

    // MARK: Warnings

    private struct Warning: Identifiable {
        let id: String
        let symbol: String
        let color: Color
        let text: String
        let fix: String?
        let action: (() -> Void)?

        init(_ id: String, _ symbol: String, _ color: Color, _ text: String, fix: String? = nil, action: (() -> Void)? = nil) {
            self.id = id
            self.symbol = symbol
            self.color = color
            self.text = text
            self.fix = fix
            self.action = action
        }
    }

    private var warningItems: [Warning] {
        guard !key.isPublicOnly else { return [] }
        var items: [Warning] = []
        if key.familyName == "DSA" || (key.familyName == "RSA" && (key.bits ?? 0) < 2048) {
            items.append(Warning("weak", "xmark.octagon.fill", .red, Localized.text("弱密钥：\(key.displayName)。请改用 Ed25519 重新生成并替换服务器上的公钥。")))
        }
        if key.isEncrypted == false {
            items.append(Warning("naked", "lock.open.fill", .orange, Localized.text("这把私钥没有口令保护，文件一旦被复制就能直接使用。"), fix: Localized.text("设置口令")) {
                model.passphraseTarget = key
            })
        }
        if !key.hasSafePermissions {
            items.append(Warning("perm", "exclamationmark.triangle.fill", .red,
                                 Localized.text("权限 \(key.octalPermissions ?? "") 过宽，ssh 会直接拒绝使用这把私钥。"), fix: Localized.text("修复为 600")) {
                model.fixPermissions(key)
            })
        }
        if !key.hasPublicKeyFile {
            items.append(Warning("pub", "doc.badge.plus", .orange, Localized.text("缺少 .pub 公钥文件，分发公钥会不方便。"), fix: Localized.text("重新生成公钥")) {
                Task { await model.regeneratePublicKey(key) }
            })
        }
        if let days = key.ageInDays, days >= 730 {
            items.append(Warning("age", "clock.badge.exclamationmark", .secondary, Localized.text("这把密钥已经 \(days, plural: true) 天没有更换过。")))
        }
        if model.inventory.isUnused(key) {
            items.append(Warning("unused", "circle.dashed", .secondary, Localized.text("没有被任何主机使用：既不在 IdentityFile 里，也不是 ssh 默认尝试的身份。")))
        }
        return items
    }

    @ViewBuilder
    private var warningList: some View {
        ForEach(warningItems) { warning in
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: warning.symbol).foregroundStyle(warning.color)
                Text(warning.text).foregroundStyle(warning.color).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if let fix = warning.fix, let action = warning.action {
                    Button(fix, action: action).controlSize(.small)
                }
            }
            .padding(10)
            .background(warning.color.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    // MARK: Actions

    private var actionButtons: some View {
        let inAgent = model.inventory.isInAgent(key)
        return HStack(spacing: 8) {
            Button {
                if let publicKey = key.publicKey { model.copy(publicKey.line, message: Localized.text("公钥已复制")) }
            } label: {
                Label(Localized.text("复制公钥"), systemImage: "doc.on.doc")
            }
            .buttonStyle(.borderedProminent)
            .disabled(key.publicKey == nil)
            .help(Localized.text("复制 authorized_keys 格式的公钥"))

            if inAgent {
                Button(role: .destructive) {
                    Task { await model.removeFromAgent(key) }
                } label: {
                    Label(Localized.text("从 agent 移除"), systemImage: "person.crop.circle.badge.minus")
                }
            } else {
                Button {
                    Task { await model.addToAgent(key) }
                } label: {
                    Label(Localized.text("加入 ssh-agent"), systemImage: "person.crop.circle.badge.plus")
                }
                .help(Localized.text("ssh-add --apple-use-keychain：加载密钥，口令存入登录钥匙串"))
            }

            Button {
                model.passphraseTarget = key
            } label: {
                Label(Localized.text("口令"), systemImage: "lock.rotation")
            }
            .help(Localized.text("设置、更改或移除口令"))

            Menu {
                Button(Localized.text("导出公钥…")) { model.exportPublicKey(key) }
                Button(Localized.text("重新生成 .pub")) { Task { await model.regeneratePublicKey(key) } }
                    .disabled(key.hasPublicKeyFile)
                Divider()
                Button(Localized.text("重命名…")) { model.renameTarget = key }
                Button(Localized.text("在 Finder 中显示")) {
                    if let url = key.privateKeyURL ?? key.publicKeyURL { Finder.reveal(url) }
                }
                if model.vaultState == .unlocked {
                    Divider()
                    Button(Localized.text("存入保险库…")) { model.vaultCopyTarget = key }
                        .disabled(key.privateKeyURL == nil)
                    if model.hasStoredPassphrase(key) {
                        Button(Localized.text("从保险库移除口令")) { model.forgetPassphrase(key) }
                    } else {
                        Button(Localized.text("记住口令到保险库…")) { model.vaultRememberTarget = key }
                    }
                }
                Divider()
                Button(Localized.text("移到废纸篓"), role: .destructive) { model.requestTrash(key) }
            } label: {
                Label(Localized.text("更多"), systemImage: "ellipsis.circle")
            }
            .fixedSize()
        }
        .disabled(model.isBusy)
    }

    // MARK: Public key

    @ViewBuilder
    private var publicKeyCard: some View {
        Card(Localized.text("公钥"), symbol: "doc.on.doc") {
            VStack(alignment: .leading, spacing: 10) {
                if let publicKey = key.publicKey {
                    CodeBlock(text: publicKey.line, model: model)
                    KeyValueRow(model: model, label: "SHA256", value: publicKey.sha256Fingerprint)
                    KeyValueRow(model: model, label: "MD5", value: publicKey.md5Fingerprint)
                    KeyValueRow(model: model, label: Localized.text("类型"), value: Localized.text("\(publicKey.keyType) · \(publicKey.bits) 位"), copyable: false)
                    if !publicKey.comment.isEmpty {
                        KeyValueRow(model: model, label: Localized.text("注释"), value: publicKey.comment, monospaced: false)
                    }
                } else {
                    Hint(Localized.text("没有可用的公钥：找不到 .pub 文件，也无法在不输入口令的情况下从私钥导出。"), symbol: "questionmark.circle", color: .orange)
                    if !key.isPublicOnly {
                        Button(Localized.text("重新生成公钥")) { Task { await model.regeneratePublicKey(key) } }
                    }
                }
            }
        }
    }

    // MARK: File

    private var fileCard: some View {
        Card(Localized.text("文件"), symbol: "doc") {
            VStack(alignment: .leading, spacing: 8) {
                KeyValueRow(model: model, label: Localized.text("路径"), value: key.displayPath)
                if !key.isPublicOnly {
                    KeyValueRow(model: model, label: Localized.text("口令保护"), value: key.isEncrypted == nil ? Localized.text("未知") : key.isEncrypted! ? Localized.text("有") : Localized.text("无"),
                                copyable: false, monospaced: false,
                                status: key.isEncrypted == false ? (symbol: "exclamationmark.triangle.fill", color: .orange) : nil)
                    KeyValueRow(model: model, label: Localized.text("权限"), value: key.octalPermissions ?? "—", copyable: false,
                                status: key.hasSafePermissions ? (symbol: "checkmark.circle.fill", color: .green) : (symbol: "xmark.octagon.fill", color: .red))
                } else {
                    KeyValueRow(model: model, label: Localized.text("权限"), value: key.octalPermissions ?? "—", copyable: false)
                }
                if let certificate = key.certificateURL {
                    KeyValueRow(model: model, label: Localized.text("证书"), value: (certificate.path as NSString).lastPathComponent)
                }
                if let created = key.createdAt {
                    KeyValueRow(model: model, label: Localized.text("创建时间"), value: formatDateTime(created), copyable: false, monospaced: false)
                }
                if let modified = key.modifiedAt {
                    KeyValueRow(model: model, label: Localized.text("修改时间"),
                                value: formatDateTime(modified) + (key.ageInDays.map { Localized.text("（\($0, plural: true) 天前）") } ?? ""),
                                copyable: false, monospaced: false)
                }
                if let size = key.fileSize {
                    KeyValueRow(model: model, label: Localized.text("大小"), value: ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file), copyable: false, monospaced: false)
                }
            }
        }
    }

    // MARK: Usage

    private var usageCard: some View {
        let explicit = model.inventory.explicitHosts(for: key)
        let defaults = model.inventory.defaultHosts(for: key)
        return Card(Localized.text("被这些主机使用"), symbol: "server.rack") {
            VStack(alignment: .leading, spacing: 8) {
                if explicit.isEmpty && defaults.isEmpty {
                    Hint(Localized.text("没有主机通过 IdentityFile 引用这把密钥，它也不是 ssh 默认尝试的身份。"), symbol: "circle.dashed")
                }
                if !explicit.isEmpty {
                    Text(Localized.text("IdentityFile 显式指定")).font(.caption).foregroundStyle(.secondary)
                    FlowChips(names: explicit) { alias in
                        if let host = model.host(alias: alias) {
                            model.selectedHostID = host.id
                            model.section = .hosts
                        }
                    }
                }
                if !defaults.isEmpty {
                    Text(Localized.text("作为默认身份被尝试（主机未指定 IdentityFile）")).font(.caption).foregroundStyle(.secondary)
                    FlowChips(names: defaults) { alias in
                        if let host = model.host(alias: alias) {
                            model.selectedHostID = host.id
                            model.section = .hosts
                        }
                    }
                    .tint(.orange)
                }
            }
        }
    }
}

/// Simple wrapping row of clickable names.
struct FlowChips: View {
    let names: [String]
    let action: (String) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), alignment: .leading)], alignment: .leading, spacing: 6) {
            ForEach(names, id: \.self) { name in
                Button {
                    action(name)
                } label: {
                    Text(name)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }
}
