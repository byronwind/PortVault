import PortVaultCore
import SwiftUI

struct KnownHostsList: View {
    @Bindable var model: AppModel

    private var files: [URL] {
        var seen = Set<String>()
        return model.knownHosts.map(\.file).filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    private var removableSelection: [KnownHostsEntry] {
        model.selectedKnownHosts.filter { !$0.isReadOnlyFile }
    }

    var body: some View {
        let entries = model.filteredKnownHosts
        List(selection: $model.selectedKnownHostIDs) {
            ForEach(entries) { entry in
                KnownHostRow(entry: entry)
                    .tag(entry.id)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.inset)
        .searchable(text: $model.knownHostsQuery, placement: .toolbar, prompt: Localized.text("搜索主机名、类型或指纹"))
        .task { model.selectFirstIfNeeded() }
        .navigationTitle("Known Hosts")
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if files.count > 1 {
                    Picker(Localized.text("文件"), selection: $model.knownHostsFile) {
                        Text(Localized.text("全部文件")).tag(URL?.none)
                        ForEach(files, id: \.self) { file in
                            Text((file.path as NSString).lastPathComponent).tag(URL?.some(file))
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(width: 148)
                }
                Button {
                    model.showLookup = true
                } label: {
                    Label(Localized.text("查找主机"), systemImage: "magnifyingglass")
                }
                .help(Localized.text("按主机名和端口查找已记录的 host key"))
                Button(role: .destructive) {
                    model.requestRemoveKnownHosts(removableSelection)
                } label: {
                    Label(Localized.text("移除所选"), systemImage: "trash")
                }
                .disabled(removableSelection.isEmpty)
                .help(Localized.text("从 known_hosts 删除所选记录，可撤销"))
            }
        }
        .overlay {
            if entries.isEmpty {
                if !model.knownHostsQuery.isEmpty {
                    ContentUnavailableView.search(text: model.knownHostsQuery)
                } else {
                    ContentUnavailableView(Localized.text("known_hosts 是空的"), systemImage: "checkmark.shield",
                                           description: Text(Localized.text("还没有记录任何主机的密钥。首次连接并接受后 ssh 会写入这里。")))
                }
            }
        }
    }

    private var subtitle: String {
        let hashed = model.knownHosts.filter(\.isHashed).count
        let plain = model.knownHosts.filter { $0.isPlainText && $0.isValid }.count
        let invalid = model.knownHosts.filter { !$0.isValid }.count
        var text = Localized.text("\(model.knownHosts.count) 条 · 已哈希 \(hashed) · 明文 \(plain)")
        if invalid > 0 { text += Localized.text(" · 无法解析 \(invalid)") }
        return text
    }
}

struct KnownHostRow: View {
    let entry: KnownHostsEntry

    private var symbol: String {
        if !entry.isValid { return "questionmark.diamond" }
        if entry.isRevoked { return "nosign" }
        if entry.isCertAuthority { return "checkmark.seal" }
        return "checkmark.shield"
    }

    private var color: Color {
        if !entry.isValid { return .red }
        if entry.isRevoked { return .red }
        if entry.isCertAuthority { return .purple }
        return .green
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 15))
                .foregroundStyle(color)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.hostDisplay)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if entry.isCertAuthority { Pill(text: "CA", color: .purple) }
                    if entry.isRevoked { Pill(text: Localized.text("已吊销"), color: .red) }
                    if !entry.isValid { Pill(text: Localized.text("无法解析"), color: .red) }
                    Spacer(minLength: 4)
                    if entry.isHashed {
                        Image(systemName: "lock.fill").foregroundStyle(.tertiary).help(Localized.text("主机名已哈希存储"))
                    }
                }
                Text("\(entry.isValid ? entry.keyType : entry.raw)  ·  \(shortFingerprint)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 6)
            Text(":\(entry.lineNumber)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
            if entry.isReadOnlyFile {
                Image(systemName: "lock.fill").foregroundStyle(.tertiary).help(Localized.text("系统级文件，只读"))
            }
        }
        .padding(.vertical, 4)
    }

    private var shortFingerprint: String {
        guard let fingerprint = entry.fingerprint else { return Localized.text("无指纹") }
        return "SHA256:" + fingerprint.dropFirst("SHA256:".count).prefix(10) + "…"
    }
}

struct KnownHostDetail: View {
    @Bindable var model: AppModel
    let entry: KnownHostsEntry

    private var matchingHosts: [HostEntry] {
        model.hostEntries.filter { !$0.isPattern && entry.matches(host: $0.resolved.hostname, port: $0.resolved.port) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                Card(Localized.text("主机密钥"), symbol: "key") {
                    VStack(alignment: .leading, spacing: 8) {
                        KeyValueRow(model: model, label: Localized.text("类型"), value: entry.keyType, copyable: false)
                        KeyValueRow(model: model, label: Localized.text("长度"), value: entry.bits.map { Localized.text("\($0) 位") } ?? "—", copyable: false, monospaced: false)
                        KeyValueRow(model: model, label: "SHA256", value: entry.fingerprint ?? "")
                        if let md5 = entry.publicKey?.md5Fingerprint {
                            KeyValueRow(model: model, label: "MD5", value: md5)
                        }
                        if !entry.comment.isEmpty {
                            KeyValueRow(model: model, label: Localized.text("注释"), value: entry.comment, monospaced: false)
                        }
                        CodeBlock(text: entry.keyData, model: model)
                        Text(Localized.text("公钥数据（base64）")).font(.caption).foregroundStyle(.tertiary)
                    }
                }
                Card(Localized.text("位置"), symbol: "doc") {
                    VStack(alignment: .leading, spacing: 8) {
                        KeyValueRow(model: model, label: Localized.text("文件"), value: entry.file.path)
                        KeyValueRow(model: model, label: Localized.text("行"), value: String(entry.lineNumber), copyable: false, monospaced: false)
                        KeyValueRow(model: model, label: Localized.text("标记"), value: entry.markers.joined(separator: " "), monospaced: false)
                        HStack {
                            Button(Localized.text("在 Finder 中显示")) { Finder.reveal(entry.file) }
                            if entry.isReadOnlyFile {
                                Hint(Localized.text("系统级文件需要管理员权限，PortVault 只读显示。"), symbol: "lock.fill", color: .secondary)
                            }
                        }
                    }
                }
                if entry.isValid {
                    Card(Localized.text("匹配的主机"), symbol: "server.rack") {
                        VStack(alignment: .leading, spacing: 8) {
                            if matchingHosts.isEmpty {
                                Hint(Localized.text("ssh config 中没有 HostName 能匹配这条记录的主机。"), symbol: "circle.dashed")
                            } else {
                                Text(Localized.text("这些主机连接时会用这条记录校验服务器身份")).font(.caption).foregroundStyle(.secondary)
                                FlowChips(names: matchingHosts.map(\.alias)) { alias in
                                    if let host = model.host(alias: alias) {
                                        model.selectedHostID = host.id
                                        model.section = .hosts
                                    }
                                }
                            }
                        }
                    }
                }
                if !entry.isReadOnlyFile {
                    HStack {
                        if entry.isPlainText {
                            Button {
                                model.copy(removalCommand, message: Localized.text("命令已复制，请到终端执行"))
                            } label: {
                                Label(Localized.text("复制 ssh-keygen -R"), systemImage: "doc.on.doc")
                            }
                            .help(Localized.text("等价的命令行做法"))
                        }
                        Spacer()
                        Button(role: .destructive) {
                            model.requestRemoveKnownHosts([entry])
                        } label: {
                            Label(Localized.text("移除这条记录"), systemImage: "trash")
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("Known Host")
        .navigationSubtitle(entry.file.lastPathComponent)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: entry.isCertAuthority ? "checkmark.seal" : entry.isRevoked ? "nosign" : "checkmark.shield")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(entry.isRevoked ? Color.red : entry.isCertAuthority ? Color.purple : Color.green)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.hostDisplay)
                    .font(.title2.weight(.semibold))
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .truncationMode(.middle)
                Text(entry.isValid ? "\(entry.keyType)  ·  \(entry.bits.map { Localized.text("\($0) 位") } ?? "")" : entry.raw)
                    .font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            if entry.isHashed { Pill(text: Localized.text("主机名已哈希"), color: .secondary) }
            if entry.isCertAuthority { Pill(text: Localized.text("证书颁发机构"), color: .purple) }
            if entry.isRevoked { Pill(text: Localized.text("已吊销"), color: .red) }
        }
    }

    private var removalCommand: String {
        let names = entry.hosts.compactMap { field -> String? in
            if case .plain(let pattern) = field { return pattern }
            return nil
        }
        return "ssh-keygen -R \(names.joined(separator: " ")) -f \(shellQuote(entry.file.path))"
    }
}

/// "Which keys do I have for this host?" without connecting anywhere.
struct KnownHostLookupSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var host = ""
    @State private var port = 22
    @FocusState private var focused: Bool

    private var results: [KnownHostsEntry] {
        let name = host.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? [] : model.lookupKnownHost(host: name, port: port)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(Localized.text("查找主机的 host key")).font(.title3.weight(.semibold))
            Text(Localized.text("和 ssh 一样按小写主机名匹配，非 22 端口用 [主机]:端口。只查询本机 known_hosts，不会发起连接。"))
                .font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                TextField(Localized.text("主机名或 IP"), text: $host, prompt: Text(Localized.text("例如 github.com 或 10.0.0.5")))
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit { show() }
                Stepper(value: $port, in: 1...65535) {
                    Text(Localized.text("端口 \(port)")).monospacedDigit()
                }
            }
            if !host.trimmingCharacters(in: .whitespaces).isEmpty {
                if results.isEmpty {
                    Hint(Localized.text("known_hosts 中没有 \(host) 的记录。首次连接时 ssh 会询问是否信任。"), symbol: "questionmark.circle", color: .orange)
                } else {
                    Text(Localized.text("找到 \(results.count, plural: true) 条记录")).font(.callout.weight(.medium))
                    ForEach(results) { entry in
                        HStack(spacing: 8) {
                            StatusDot(color: .green)
                            Text(entry.keyType).font(.system(.callout, design: .monospaced))
                            Text(entry.fingerprint ?? "").font(.system(.callout, design: .monospaced))
                                .foregroundStyle(.secondary).lineLimit(1)
                            Spacer(minLength: 0)
                            CopyButton(model: model, text: entry.fingerprint ?? "", title: Localized.text("复制指纹"))
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button(Localized.text("关闭")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(Localized.text("在列表中显示")) { show() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(results.isEmpty)
            }
        }
        .padding(22)
        .frame(width: 560)
        .onAppear { focused = true }
    }

    private func show() {
        guard !results.isEmpty else { return }
        model.knownHostsQuery = host.trimmingCharacters(in: .whitespaces)
        model.knownHostsFile = nil
        model.selectedKnownHostIDs = Set(results.map(\.id))
        dismiss()
    }
}
