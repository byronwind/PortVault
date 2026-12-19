import PortVaultCore
import SwiftUI

struct HostDetailView: View {
    @Bindable var model: AppModel
    let host: HostEntry

    var body: some View {
        let resolved = host.resolved
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if host.isPattern {
                    Hint(Localized.text("这是一条通配规则，不是可直接连接的主机。下面的数值按样例名 \(host.sampleName) 解析。"), symbol: "asterisk.circled", color: .purple)
                }
                if host.isCodeHosting {
                    Hint(Localized.text("这是代码托管服务的密钥配置（\(host.codeHostingLabel ?? "git")），不是可交互连接的主机。用“测试认证”验证密钥是否可用。"),
                         symbol: "chevron.left.forwardslash.chevron.right", color: .orange)
                }
                if model.isManagedHost(host) && !model.managedHostsIncluded {
                    VStack(alignment: .leading, spacing: 8) {
                        Hint(Localized.text("ssh 还读不到这个文件：~/.ssh/config 里没有 Include 行，“在终端中连接”会提示找不到主机。"),
                             symbol: "exclamationmark.triangle.fill", color: .orange)
                        HStack(spacing: 8) {
                            Button(Localized.text("把 Include 行加到 config 开头")) { model.addManagedConfigInclude() }
                                .buttonStyle(.bordered)
                            CopyButton(model: model, text: model.managedHosts.includeLine)
                        }
                        .padding(.leading, 4)
                    }
                }
                actionButtons
                if resolved.hasUnevaluatedMatch {
                    Hint(Localized.text("配置里含 Match exec，PortVault 不会执行其中的命令，因此“连接”一栏是近似值。“生效配置（ssh -G）”才是 ssh 的最终结果。"),
                         symbol: "exclamationmark.circle", color: .orange)
                }
                Card(Localized.text("连接"), symbol: "network") { connectionRows(resolved) }
                Card("Host Key", symbol: "checkmark.shield") { hostKeyRows(resolved) }
                Card(Localized.text("生效配置 · ssh -G"), symbol: "gearshape.2") {
                    EffectiveConfigView(model: model, host: host)
                }
                if !resolved.localForwards.isEmpty || !resolved.remoteForwards.isEmpty || !resolved.dynamicForwards.isEmpty {
                    Card(Localized.text("config 中定义的端口转发"), symbol: "arrow.left.arrow.right") { forwardRows(resolved) }
                }
                Card(Localized.text("配置来源"), symbol: "doc.text") { sourceRows(resolved) }
                HostNotesCard(model: model, host: host)
                    .id(host.id)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle(host.alias)
        .navigationSubtitle(model.configPath?.lastPathComponent ?? "")
        .task(id: host.id) { model.loadEffectiveConfig(for: host) }
    }

    // MARK: Header

    private var header: some View {
        let meta = model.meta(for: host)
        return HStack(alignment: .center, spacing: 12) {
            Image(systemName: host.isPattern ? "asterisk.circled" : "server.rack")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(host.alias)
                        .font(.title2.weight(.semibold))
                        .textSelection(.enabled)
                    if model.isManagedHost(host) {
                        Pill(text: Localized.text("管理"), color: .indigo, symbol: "square.and.pencil")
                    }
                    if let comment = host.comment?.split(separator: "\n").first, !comment.isEmpty {
                        Text(comment).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Text(host.isPattern
                     ? Localized.text("按样例名 \(host.sampleName) 解析")
                     : "\(host.resolved.user)@\(host.resolved.hostname)\(host.resolved.port == 22 ? "" : ":\(host.resolved.port)")")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Spacer()
            ForEach(meta.tagLabels, id: \.self) { tag in
                Button {
                    model.hostFilter = .tag(String(tag.dropFirst()))
                    model.section = .hosts
                } label: {
                    Pill(text: tag, color: .blue)
                }
                .buttonStyle(.plain)
                .help(Localized.text("筛选标签 \(tag)"))
            }
            Button {
                model.toggleFavorite(host)
            } label: {
                Image(systemName: meta.isFavorite ? "star.fill" : "star")
            }
            .buttonStyle(.borderless)
            .help(meta.isFavorite ? Localized.text("取消收藏") : Localized.text("收藏"))
            if model.isManagedHost(host) {
                if model.canEditManagedHost(host) {
                    Button {
                        model.beginEditHost(host)
                    } label: {
                        Image(systemName: "pencil")
                    }
                    .buttonStyle(.borderless)
                    .help(Localized.text("编辑主机"))
                }
                Button {
                    model.requestRemoveManagedHost(host)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help(Localized.text("从 config 文件中移除"))
            }
        }
    }

    private var actionButtons: some View {
        HStack(spacing: 8) {
            if host.isCodeHosting {
                Button {
                    model.connect(host)
                } label: {
                    Label(Localized.text("测试认证"), systemImage: "checkmark.shield")
                }
                .buttonStyle(.borderedProminent)
                .disabled(host.isPattern)
                .help(Localized.text("运行 ssh -T \(host.alias) 验证密钥是否被 \(host.codeHostingLabel ?? Localized.text("服务端")) 接受"))
            } else {
                Button {
                    model.connect(host)
                } label: {
                    Label(Localized.text("在终端中连接"), systemImage: "terminal")
                }
                .buttonStyle(.borderedProminent)
                .disabled(host.isPattern)
                .help(Localized.text("在 \(model.terminalName) 中运行 ssh \(host.alias)"))
            }

            Button {
                model.copy("ssh " + shellQuote(host.alias))
            } label: {
                Label(Localized.text("复制 ssh 命令"), systemImage: "doc.on.doc")
            }

            Menu {
                Button("sftp \(host.alias)") { model.copy("sftp " + shellQuote(host.alias), message: Localized.text("sftp 命令已复制")) }
                Button(Localized.text("scp（上传文件）")) { model.copy(Localized.text("scp <文件> \(host.alias):~/"), message: Localized.text("scp 命令已复制")) }
                Button(Localized.text("ssh -G \(host.alias)（生效配置）")) { model.copy("ssh -G " + shellQuote(host.alias), message: Localized.text("命令已复制")) }
                if host.isCodeHosting, let identityPath = host.resolved.explicitIdentityFiles.first {
                    Button(Localized.text("复制 IdentityFile 路径")) { model.copy(identityPath, message: Localized.text("已复制")) }
                }
            } label: {
                Label(Localized.text("更多命令"), systemImage: "ellipsis.circle")
            }
            .fixedSize()
            .help(Localized.text("更多可复制的命令"))

            if !host.isCodeHosting {
                Button {
                    model.createTunnel(for: host)
                } label: {
                    Label(Localized.text("新建端口转发"), systemImage: "arrow.left.arrow.right")
                }
            }
        }
        .disabled(host.isPattern)
    }

    // MARK: Connection

    @ViewBuilder
    private func connectionRows(_ resolved: ResolvedHost) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            KeyValueRow(model: model, label: "HostName", value: resolved.hostname,
                        note: resolved.first("hostname") == nil ? Localized.text("默认，等于别名") : nil)
            KeyValueRow(model: model, label: "User", value: resolved.user, monospaced: false,
                        note: resolved.first("user") == nil ? Localized.text("默认，本机用户名") : nil)

            KeyValueRow(model: model, label: "Port", value: String(resolved.port), copyable: false,
                        note: resolved.first("port") == nil ? Localized.text("默认") : nil)
            jumpRow(resolved)
            identityRow(resolved)
            HStack(spacing: 16) {
                if resolved.identitiesOnly {
                    KeyValueRow(model: model, label: "IdentitiesOnly", value: "yes", copyable: false, monospaced: false)
                }
                if let interval = resolved.serverAliveInterval {
                    KeyValueRow(model: model, label: Localized.text("保活"), value: Localized.text("每 \(interval) 秒"), copyable: false, monospaced: false)
                }
                if resolved.userKnownHostsFiles != defaultKnownHostsFiles {
                    KeyValueRow(model: model, label: "KnownHosts", value: resolved.userKnownHostsFiles.joined(separator: " "))
                }
            }
        }
    }

    private func jumpRow(_ resolved: ResolvedHost) -> some View {
        let jumps = resolved.proxyJump.map { !$0.isEmpty && $0.lowercased() != "none" } ?? false
        let chain = model.config.jumpChain(for: host.isPattern ? host.sampleName : host.alias,
                                           localUser: NSUserName(), defaultIdentityFiles: model.defaultIdentityFiles)
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("ProxyJump").foregroundStyle(.secondary).frame(width: 108, alignment: .trailing)
            if jumps {
                HStack(spacing: 5) {
                    Text(Localized.text("本机")).font(.callout.weight(.medium))
                    ForEach(Array(chain.enumerated()), id: \.offset) { _, name in
                        Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.secondary)
                        Text(name).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    }
                }
            } else {
                Text(Localized.text("无（直连）")).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
        }
    }

    private func identityRow(_ resolved: ResolvedHost) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("IdentityFile").foregroundStyle(.secondary).frame(width: 108, alignment: .trailing)
            VStack(alignment: .leading, spacing: 4) {
                if resolved.identityFiles.isEmpty {
                    Text(Localized.text("无")).foregroundStyle(.tertiary)
                }
                ForEach(Array(resolved.identityFiles.enumerated()), id: \.offset) { _, path in
                    let absolute = model.environment.absolutePath(path)
                    let exists = FileManager.default.fileExists(atPath: absolute)
                    let record = model.inventory.records.first {
                        $0.privateKeyURL?.standardizedFileURL == URL(fileURLWithPath: absolute).standardizedFileURL
                    }
                    HStack(spacing: 6) {
                        Image(systemName: exists ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .font(.caption)
                            .foregroundStyle(exists ? Color.green : Color.red)
                            .help(exists ? Localized.text("文件存在") : Localized.text("文件不存在，ssh 会跳过这把密钥"))
                        if let record {
                            Button(path) {
                                model.selectedKeyID = record.id
                                model.section = .keys
                            }
                            .buttonStyle(.link)
                            .font(.system(.callout, design: .monospaced))
                            .help(Localized.text("在“密钥”中查看"))
                        } else {
                            Text(path).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                        }
                        CopyButton(model: model, text: path)
                    }
                }
                if resolved.explicitIdentityFiles.isEmpty, !resolved.identityFiles.isEmpty {
                    Text(Localized.text("未显式指定，ssh 会依次尝试以上默认身份"))
                        .font(.caption).foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: Host key

    @ViewBuilder
    private func hostKeyRows(_ resolved: ResolvedHost) -> some View {
        let records = model.knownHostEntries(for: host)
        VStack(alignment: .leading, spacing: 8) {
            if records.isEmpty {
                Hint(Localized.text("known_hosts 中还没有 \(resolved.hostname) 的记录。首次连接时 ssh 会要求你确认指纹，请先通过可信渠道核对。"),
                     symbol: "questionmark.circle", color: .orange)
            } else {
                ForEach(records) { entry in
                    HStack(spacing: 8) {
                        StatusDot(color: entry.isCertAuthority ? .purple : .green)
                        Text(entry.keyType).font(.system(.callout, design: .monospaced))
                        Text(entry.fingerprint ?? "—")
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .lineLimit(1)
                        if entry.isCertAuthority { Pill(text: "CA", color: .purple) }
                        if entry.isRevoked { Pill(text: Localized.text("已吊销"), color: .red) }
                        Spacer(minLength: 0)
                        CopyButton(model: model, text: entry.fingerprint ?? "", title: Localized.text("复制指纹"))
                        Button(Localized.text("查看")) {
                            model.section = .knownHosts
                            model.selectedKnownHostIDs = [entry.id]
                        }
                    }
                }
                if records.allSatisfy(\.isHashed) {
                    Text(Localized.text("主机名已哈希存储（ssh-keygen -H）")).font(.caption).foregroundStyle(.tertiary)
                }
            }
        }
    }

    // MARK: Forwards declared in the config

    @ViewBuilder
    private func forwardRows(_ resolved: ResolvedHost) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(resolved.localForwards.enumerated()), id: \.offset) { _, value in
                KeyValueRow(model: model, label: "-L", value: value)
            }
            ForEach(Array(resolved.remoteForwards.enumerated()), id: \.offset) { _, value in
                KeyValueRow(model: model, label: "-R", value: value)
            }
            ForEach(Array(resolved.dynamicForwards.enumerated()), id: \.offset) { _, value in
                KeyValueRow(model: model, label: "-D", value: value)
            }
            Hint(Localized.text("这些规则写在 ssh config 里，每次连接都会生效。PortVault 只读显示，不修改。"), symbol: "lock.shield")
        }
    }

    // MARK: Source

    @ViewBuilder
    private func sourceRows(_ resolved: ResolvedHost) -> some View {
        let blocks = model.config.blocks.filter { resolved.matchedBlockIDs.contains($0.id) }
        VStack(alignment: .leading, spacing: 8) {
            if let comment = host.comment, !comment.isEmpty {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(comment.split(separator: "\n"), id: \.self) { line in
                        Text(line).font(.callout)
                    }
                }
                .foregroundStyle(.secondary)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
            }
            ForEach(blocks) { block in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(block.title).font(.callout.weight(.semibold))
                        if block.kind == .match {
                            Pill(text: "Match", color: .orange)
                        }
                        Text("\(pathLabel(block.file)):\(block.line == 0 ? "—" : String(block.line))")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button(Localized.text("在 Finder 中显示")) { Finder.reveal(URL(fileURLWithPath: block.file)) }
                            .controlSize(.small)
                    }
                    ForEach(block.options) { option in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(option.keyword)
                                .font(.system(.callout, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(width: 150, alignment: .trailing)
                            Text(option.value.isEmpty ? "—" : option.value)
                                .font(.system(.callout, design: .monospaced))
                                .textSelection(.enabled)
                            Spacer(minLength: 0)
                            CopyButton(model: model, text: option.raw, title: Localized.text("复制这一行"))
                        }
                    }
                    if block.options.isEmpty {
                        Text(Localized.text("这个块没有设置任何选项")).font(.caption).foregroundStyle(.tertiary)
                    }
                }
                .padding(10)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
            }
            if let file = model.config.primaryFile {
                HStack(spacing: 8) {
                    Image(systemName: "lock.shield").foregroundStyle(.secondary)
                    Text(file.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Finder") { Finder.reveal(file) }
                    Button(Localized.text("用编辑器打开")) { Finder.open(file) }
                        .help(Localized.text("交给默认编辑器。PortVault 自己从不写入这个文件。"))
                }
            }
            if !model.config.issues.isEmpty {
                ForEach(model.config.issues) { issue in
                    Hint("\(issue.file.map { pathLabel($0) } ?? "config")\(issue.line.map { ":\($0)" } ?? "") · \(issue.message)",
                         symbol: issue.severity == .error ? "xmark.octagon" : "exclamationmark.circle",
                         color: issue.severity == .error ? .red : .orange)
                }
            }
        }
    }

    private func pathLabel(_ path: String) -> String {
        (path as NSString).lastPathComponent
    }
}

/// `ssh -G <alias>`: what ssh will actually use, without connecting.
struct EffectiveConfigView: View {
    let model: AppModel
    let host: HostEntry
    @State private var query = ""

    var body: some View {
        switch model.effective[host.id] ?? .loading {
        case .loading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(Localized.text("正在运行 ssh -G …")).foregroundStyle(.secondary)
            }
            .padding(.vertical, 14)
        case .failed(let message):
            HStack(spacing: 8) {
                Hint(message, symbol: "xmark.octagon", color: .red)
                Spacer()
                Button(Localized.text("重试")) { model.loadEffectiveConfig(for: host, force: true) }
            }
        case .ready(let entries):
            let filtered = entries.filter { query.isEmpty || $0.keyword.contains(query.lowercased()) || $0.value.lowercased().contains(query.lowercased()) }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(Localized.text("ssh -G \(host.isPattern ? host.sampleName : host.alias) · \(filtered.count, plural: true) 项 · 不会建立连接"))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    TextField(Localized.text("筛选选项"), text: $query)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 200)
                }
                Table(filtered) {
                    TableColumn(Localized.text("选项")) { entry in
                        Text(entry.keyword).font(.system(.callout, design: .monospaced))
                    }
                    .width(min: 150, ideal: 180)
                    TableColumn(Localized.text("值")) { entry in
                        Text(entry.value.isEmpty ? "—" : entry.value)
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(entry.value.isEmpty ? Color.secondary.opacity(0.6) : Color.primary)
                            .textSelection(.enabled)
                    }
                }
                .tableStyle(.inset)
                .frame(height: 250)
            }
        }
    }
}

/// Tags and notes live in the app's own store, never in ssh config.
struct HostNotesCard: View {
    @Bindable var model: AppModel
    let host: HostEntry
    @State private var tags = ""
    @State private var notes = ""

    var body: some View {
        Card(Localized.text("备注与标签"), symbol: "tag") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(Localized.text("标签")).foregroundStyle(.secondary).frame(width: 108, alignment: .trailing)
                    TextField(Localized.text("例如：prod, db"), text: $tags, prompt: Text(Localized.text("逗号分隔")))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { model.setTags(HostMeta.parseTags(tags), for: host) }
                }
                HStack(alignment: .top, spacing: 8) {
                    Text(Localized.text("备注")).foregroundStyle(.secondary).frame(width: 108, alignment: .trailing).padding(.top, 4)
                    TextEditor(text: $notes)
                        .font(.callout)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                        .frame(minHeight: 64, maxHeight: 140)
                }
                Hint(Localized.text("标签和备注保存在 PortVault 自己的数据文件里，ssh config 保持原样。"), symbol: "lock.shield")
            }
        }
        .onAppear {
            tags = model.meta(for: host).tags.joined(separator: ", ")
            notes = model.meta(for: host).notes
        }
        .onChange(of: notes) { _, value in model.setNotes(value, for: host) }
        .onChange(of: tags) { _, value in model.setTags(HostMeta.parseTags(value), for: host) }
    }
}
