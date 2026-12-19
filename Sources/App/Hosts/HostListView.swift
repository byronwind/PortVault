import PortVaultCore
import SwiftUI

struct HostListView: View {
    @Bindable var model: AppModel

    var body: some View {
        let hosts = model.filteredHosts
        let concrete = hosts.filter { !$0.isPattern }
        let patterns = hosts.filter(\.isPattern)

        List(selection: $model.selectedHostID) {
            if !concrete.isEmpty {
                Section(Localized.text("主机 · \(concrete.count)")) {
                    ForEach(concrete) { host in
                        HostRow(model: model, host: host)
                            .tag(host.id)
                            .listRowSeparator(.hidden)
                    }
                }
            }
            if !patterns.isEmpty {
                Section(Localized.text("通配规则 · \(patterns.count)")) {
                    ForEach(patterns) { host in
                        HostRow(model: model, host: host)
                            .tag(host.id)
                            .listRowSeparator(.hidden)
                    }
                }
            }
        }
        .listStyle(.inset)
        .searchable(text: $model.hostQuery, placement: .toolbar, prompt: Localized.text("搜索主机、标签或备注"))
        .navigationTitle(Localized.text("主机"))
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    model.beginNewHost()
                } label: {
                    Label(Localized.text("新建主机"), systemImage: "plus")
                }
                .help(Localized.text("把一台新主机写进 PortVault 管理的 config 文件"))
                Picker(Localized.text("筛选"), selection: $model.hostFilter) {
                    Text(Localized.text("全部主机")).tag(AppModel.HostFilter.all)
                    Text(Localized.text("收藏")).tag(AppModel.HostFilter.favorites)
                    if !model.allTags.isEmpty {
                        Section(Localized.text("标签")) {
                            ForEach(model.allTags, id: \.self) { tag in
                                Text("#" + tag).tag(AppModel.HostFilter.tag(tag))
                            }
                        }
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 132)
                Picker(Localized.text("排序"), selection: $model.hostSort) {
                    ForEach(AppModel.HostSort.allCases) { sort in
                        Text(Localized.text("按") + sort.title).tag(sort)
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 118)
            }
        }
        .overlay {
            if hosts.isEmpty { emptyState }
        }
        .task { model.selectFirstIfNeeded() }
        .contextMenu(forSelectionType: String.self) { ids in
            if let host = ids.compactMap({ id in model.hostEntries.first { $0.id == id } }).first {
                if host.isCodeHosting {
                Button(Localized.text("测试认证（ssh -T）")) { model.connect(host) }
                    .disabled(host.isPattern)
            } else {
                Button(Localized.text("在终端中连接")) { model.connect(host) }
                    .disabled(host.isPattern)
            }
                Button(Localized.text("复制 ssh 命令")) { model.copy("ssh " + shellQuote(host.alias)) }
                Divider()
                Button(model.meta(for: host).isFavorite ? Localized.text("取消收藏") : Localized.text("收藏")) { model.toggleFavorite(host) }
                Button(Localized.text("新建端口转发")) { model.createTunnel(for: host) }
                if model.isManagedHost(host) {
                    Divider()
                    if model.canEditManagedHost(host) {
                        Button(Localized.text("编辑主机")) { model.beginEditHost(host) }
                    }
                    Button(Localized.text("从 config 文件中移除"), role: .destructive) { model.requestRemoveManagedHost(host) }
                }
            }
        }
    }

    private var subtitle: String {
        let base = Localized.text("\(model.concreteHosts.count, plural: true) 台主机")
        switch model.hostFilter {
        case .all: return base + Localized.text(" · config 不改写")
        case .favorites: return model.hostFilter.title + " · " + base
        case .tag: return model.hostFilter.title
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if !model.configExists {
            ContentUnavailableView {
                Label(Localized.text("没有 ssh config"), systemImage: "doc.questionmark")
            } description: {
                Text(model.configPath.map { Localized.text("找不到 \($0.path)") } ?? Localized.text("未设置 config 路径"))
            } actions: {
                Button(Localized.text("在设置中检查路径")) { NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) }
            }
        } else if !model.hostQuery.isEmpty {
            ContentUnavailableView.search(text: model.hostQuery)
        } else {
            ContentUnavailableView(Localized.text("没有解析到主机"), systemImage: "server.rack",
                                   description: Text(Localized.text("ssh config 中没有 Host 块，或当前筛选条件下没有主机。")))
        }
    }
}

struct HostRow: View {
    let model: AppModel
    let host: HostEntry

    var body: some View {
        let meta = model.meta(for: host)
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: symbol(favorite: meta.isFavorite))
                .font(.system(size: 15))
                .foregroundStyle(meta.isFavorite && !host.isPattern ? Color.yellow : Color.secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(host.alias)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    if host.isPattern {
                        Pill(text: Localized.text("通配"), color: .purple, symbol: "asterisk")
                    }
                    if let service = host.codeHostingLabel {
                        Pill(text: service, color: .orange, symbol: "chevron.left.forwardslash.chevron.right")
                    }
                    if model.isManagedHost(host) {
                        Pill(text: Localized.text("管理"), color: .indigo, symbol: "square.and.pencil")
                    }
                    Spacer(minLength: 4)
                    if !host.isPattern {
                        hostKeyBadge
                    }
                }
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 5)
        .help(host.comment ?? "")
    }

    private func symbol(favorite: Bool) -> String {
        if host.isPattern { return "asterisk.circled" }
        return favorite ? "star.fill" : "server.rack"
    }

    private var subtitle: String {
        var parts: [String]
        if host.isPattern {
            // Wildcard rules aren't real hosts; the resolved user/hostname would
            // leak the current username into the UI.
            parts = [Localized.text("按样例名 \(host.sampleName) 解析")]
        } else {
            parts = ["\(host.resolved.user)@\(host.resolved.hostname)" + (host.resolved.port == 22 ? "" : ":\(host.resolved.port)")]
        }
        if let jump = host.resolved.proxyJump, !jump.isEmpty {
            parts.append(Localized.text("经 \(jump)"))
        }
        let meta = model.meta(for: host)
        if !meta.tags.isEmpty {
            parts.append(meta.tagLabels.prefix(3).joined(separator: " "))
        }
        return parts.joined(separator: "  ·  ")
    }

    @ViewBuilder
    private var hostKeyBadge: some View {
        let records = model.knownHostEntries(for: host)
        if records.isEmpty {
            Image(systemName: "questionmark.circle")
                .foregroundStyle(.tertiary)
                .help(Localized.text("known_hosts 中还没有这台主机的记录"))
        } else {
            Image(systemName: "checkmark.shield")
                .foregroundStyle(.green)
                .help(Localized.text("已记录 \(records.count, plural: true) 条 host key"))
        }
    }
}
