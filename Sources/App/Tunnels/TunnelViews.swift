import PortVaultCore
import SwiftUI

struct TunnelListView: View {
    @Bindable var model: AppModel

    var body: some View {
        List(selection: $model.selectedTunnelID) {
            ForEach(model.model.tunnels) { tunnel in
                TunnelRow(model: model, tunnel: tunnel)
                    .tag(tunnel.id)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.inset)
        .task { model.selectFirstIfNeeded() }
        .navigationTitle(Localized.text("端口转发"))
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if model.tunnels.activeCount > 0 {
                    Button {
                        model.tunnels.stopAll()
                    } label: {
                        Label(Localized.text("全部停止"), systemImage: "stop.circle")
                    }
                } else {
                    Button {
                        for tunnel in model.model.tunnels { model.tunnels.start(tunnel) }
                    } label: {
                        Label(Localized.text("全部启动"), systemImage: "play.circle")
                    }
                    .disabled(model.model.tunnels.isEmpty)
                }
                Button {
                    model.createTunnel(for: nil)
                } label: {
                    Label(Localized.text("新建"), systemImage: "plus")
                }
                .help(Localized.text("新建端口转发（⌘N）"))
            }
        }
        .overlay {
            if model.model.tunnels.isEmpty {
                ContentUnavailableView {
                    Label(Localized.text("还没有端口转发"), systemImage: "arrow.left.arrow.right")
                } description: {
                    Text(Localized.text("把远端端口映射到本机（-L）、把本机端口映射到远端（-R），或开一个 SOCKS 代理（-D）。"))
                } actions: {
                    Button(Localized.text("新建端口转发")) { model.createTunnel(for: nil) }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private var subtitle: String {
        let total = model.model.tunnels.count
        let running = model.tunnels.runningCount
        let starting = model.tunnels.activeCount - running
        var text = Localized.text("\(total, plural: true) 条隧道")
        if running > 0 { text += Localized.text(" · \(running) 运行中") }
        if starting > 0 { text += Localized.text(" · \(starting) 连接中") }
        return text
    }
}

struct TunnelRow: View {
    let model: AppModel
    let tunnel: TunnelDefinition

    var body: some View {
        let session = model.tunnels.sessions[tunnel.id]
        let state = session?.state ?? .idle
        HStack(spacing: 10) {
            Image(systemName: state.symbol)
                .font(.system(size: 15))
                .foregroundStyle(state.color)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(tunnel.name)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    if tunnel.startAtLaunch { Pill(text: Localized.text("自动"), color: .blue) }
                    if let retry = session?.nextRetryAt {
                        Pill(text: Localized.text("重连 \(formatClock(retry))"), color: .orange)
                    }
                }
                Text(tunnel.summary)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(Localized.text("经 \(tunnel.host.isEmpty ? Localized.text("未选择主机") : tunnel.host)"))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 6)
            if let status = statusText(session: session, state: state) {
                Text(status)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(state.color)
            }
        }
        .padding(.vertical, 5)
    }

    private func statusText(session: TunnelSession?, state: TunnelState) -> String? {
        switch state {
        case .idle: return nil
        case .starting: return Localized.text("连接中")
        case .running:
            if let started = session?.startedAt {
                let seconds = Int(Date().timeIntervalSince(started))
                return seconds < 3600 ? String(format: "%02d:%02d", seconds / 60, seconds % 60) : String(format: "%dh%02dm", seconds / 3600, (seconds % 3600) / 60)
            }
            return Localized.text("运行中")
        case .stopping: return Localized.text("停止中")
        case .failed: return Localized.text("出错")
        }
    }
}

struct TunnelDetailView: View {
    @Bindable var model: AppModel
    let tunnelID: UUID

    var body: some View {
        let binding = model.tunnelBinding(for: tunnelID)
        let tunnel = binding.wrappedValue
        let session = model.tunnels.sessions[tunnelID]
        let state = session?.state ?? .idle

        if model.model.tunnels.contains(where: { $0.id == tunnelID }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    statusHeader(tunnel: tunnel, session: session, state: state)
                    if let active = session?.definition, active != tunnel, state.isActive || state.isFailure {
                        Hint(Localized.text("转发定义已修改，重启隧道后生效。"), symbol: "pencil.and.list.clipboard", color: .orange)
                    }
                    Card(Localized.text("转发规则"), symbol: "list.bullet.rectangle") {
                        RulesEditor(model: model, tunnelID: tunnelID)
                    }
                    Card(Localized.text("连接"), symbol: "network") {
                        ConnectionForm(model: model, tunnelID: tunnelID)
                    }
                    Card(Localized.text("日志"), symbol: "doc.plaintext") {
                        TunnelLogView(model: model, tunnelID: tunnelID)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle(tunnel.name.isEmpty ? Localized.text("端口转发") : tunnel.name)
        }
    }

    private func statusHeader(tunnel: TunnelDefinition, session: TunnelSession?, state: TunnelState) -> some View {
        let binding = model.tunnelBinding(for: tunnelID)
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: state.symbol)
                .font(.system(size: 28))
                .foregroundStyle(state.color)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 4) {
                TextField(Localized.text("隧道名称"), text: binding.name, prompt: Text(Localized.text("隧道名称")))
                    .textFieldStyle(.plain)
                    .font(.title2.weight(.semibold))
                HStack(spacing: 10) {
                    Text(state.label).foregroundStyle(state.color)
                    if let pid = session?.pid { Text("PID \(pid)") }
                    if let started = session?.startedAt, state.isActive {
                        Text(timerInterval: started...Date.distantFuture, countsDown: false)
                    }
                    if let count = session?.restartCount, count > 0 { Text(Localized.text("已重连 \(count, plural: true) 次")) }
                    if let retry = session?.nextRetryAt {
                        Text(Localized.text("\(formatClock(retry)) 重连"))
                    }
                    if let status = session?.lastExitStatus, !state.isActive { Text(Localized.text("上次退出 \(status)")) }
                }
                .font(.callout)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                if let failure = state.failure {
                    Text(failure).font(.callout).foregroundStyle(.red)
                }
                if let message = tunnel.validationError {
                    Label(message, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer()
            HStack(spacing: 8) {
                switch state {
                case .starting, .running:
                    Button {
                        model.tunnels.stop(tunnelID)
                    } label: {
                        Label(Localized.text("停止"), systemImage: "stop.fill")
                    }
                    Button {
                        model.tunnels.restart(tunnel)
                    } label: {
                        Label(Localized.text("重启"), systemImage: "arrow.clockwise")
                    }
                    .disabled(state == .starting)
                case .stopping:
                    Button {
                        model.tunnels.stop(tunnelID)
                    } label: {
                        Label(Localized.text("正在停止…"), systemImage: "stop.fill")
                    }
                    .disabled(true)
                case .idle, .failed:
                    Button {
                        model.tunnels.start(tunnel)
                    } label: {
                        Label(state.isFailure ? Localized.text("重试") : Localized.text("启动"), systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(tunnel.validationError != nil)
                    if session?.lastCommand.isEmpty == false, state.isFailure {
                        Button {
                            model.tunnels.disableAutoReconnect(tunnelID)
                        } label: {
                            Label(Localized.text("不再自动重试"), systemImage: "zzz")
                        }
                    }
                }
                Menu {
                    if let command = session?.lastCommand {
                        Button(Localized.text("复制 ssh 命令")) { model.copy(command, message: Localized.text("ssh 命令已复制")) }
                    }
                    Divider()
                    Button(Localized.text("删除这条隧道"), role: .destructive) { model.requestDeleteTunnel(tunnel) }
                } label: {
                    Label(Localized.text("更多"), systemImage: "ellipsis.circle")
                }
                .fixedSize()
            }
        }
    }
}

/// One row per -L / -R / -D rule. Edits are saved as they happen.
struct RulesEditor: View {
    @Bindable var model: AppModel
    let tunnelID: UUID

    var body: some View {
        let binding = model.tunnelBinding(for: tunnelID)
        let rules = binding.wrappedValue.rules
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(rules.enumerated()), id: \.element.id) { index, rule in
                RuleRow(rule: binding.rules[index], isLast: index == rules.count - 1) {
                    binding.wrappedValue.rules.removeAll { $0.id == rule.id }
                }
                if index < rules.count - 1 { Divider() }
            }
            HStack {
                Menu {
                    ForEach(ForwardRule.Kind.allCases, id: \.self) { kind in
                        Button("\(kind.flag)  \(kind.title)") {
                            var fresh = ForwardRule(kind: kind)
                            fresh.port = (rules.map(\.port).max() ?? 8000) + 1
                            binding.wrappedValue.rules.append(fresh)
                        }
                    }
                } label: {
                    Label(Localized.text("添加规则"), systemImage: "plus")
                }
                .fixedSize()
                Spacer()
                Text(Localized.text("ssh 参数：\(binding.wrappedValue.rules.map { "\($0.kind.flag) \($0.argument)" }.joined(separator: "  "))"))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if let duplicate = duplicatePort(rules) {
                Label(Localized.text("监听端口 \(duplicate) 重复，后一条会因端口被占用而失败"), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
            if let message = rules.compactMap(\.validationError).first {
                Label(message, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func duplicatePort(_ rules: [ForwardRule]) -> Int? {
        var seen = Set<String>()
        for rule in rules {
            let key = "\(rule.kind == .remote ? "R" : "L"):\(rule.bindAddress):\(rule.port)"
            if !seen.insert(key).inserted { return rule.port }
        }
        return nil
    }
}

struct RuleRow: View {
    @Binding var rule: ForwardRule
    let isLast: Bool
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Picker("", selection: $rule.kind) {
                    ForEach(ForwardRule.Kind.allCases, id: \.self) { kind in
                        Text(kind.flag).tag(kind)
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 70)
                .labelsHidden()
                .help(Localized.text("\(rule.kind.title)（\(rule.kind.flag)）：\(rule.kind.detail)"))

                TextField(Localized.text("绑定地址"), text: $rule.bindAddress, prompt: Text("127.0.0.1"))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 104)
                    .help(Localized.text("留空表示只监听本机回环地址"))

                TextField(Localized.text("端口"), value: $rule.port, format: .number.grouping(.never))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 62)
                    .help(Localized.text("监听端口"))

                if rule.kind != .dynamic {
                    Image(systemName: "arrow.right")
                        .foregroundStyle(.secondary)
                    TextField(Localized.text("目标主机"), text: $rule.targetHost)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 130)
                        .help(rule.kind == .local ? Localized.text("从服务器那一侧访问的地址") : Localized.text("从本机访问的地址"))
                    TextField(Localized.text("端口"), value: $rule.targetPort, format: .number.grouping(.never))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 62)
                }
                Spacer(minLength: 4)
                if rule.validationError == nil {
                    Text("\(rule.kind.flag) \(rule.argument)")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Button(role: .destructive, action: remove) {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless)
                .help(Localized.text("删除这条规则"))
            }
            Text(rule.kind.detail)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }
}

struct ConnectionForm: View {
    @Bindable var model: AppModel
    let tunnelID: UUID

    var body: some View {
        let binding = model.tunnelBinding(for: tunnelID)
        let tunnel = binding.wrappedValue
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(Localized.text("主机")).foregroundStyle(.secondary).frame(width: 108, alignment: .trailing)
                Picker(Localized.text("主机"), selection: binding.host) {
                    Text(Localized.text("选择 ssh config 中的主机")).tag("")
                    ForEach(model.concreteHosts) { host in
                        Text("\(host.alias)  (\(host.resolved.user)@\(host.resolved.hostname))").tag(host.alias)
                    }
                    if !tunnel.host.isEmpty, !model.concreteHosts.contains(where: { $0.alias == tunnel.host }) {
                        Text(Localized.text("\(tunnel.host)（自定义）")).tag(tunnel.host)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(width: 300)
                TextField("user@host", text: binding.host, prompt: Text(Localized.text("或直接输入 user@host")))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 170)
            }
            Text(Localized.text("使用系统 ssh 和你的 ssh config，跳板机（ProxyJump）、密钥、agent 都和在终端里连接完全一致。"))
                .font(.caption).foregroundStyle(.tertiary)

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Toggle(Localized.text("断线自动重连"), isOn: binding.autoReconnect)
                        .help(Localized.text("连接意外断开或首次连接失败时，按 2、4、8… 秒退避重试"))
                    Toggle(Localized.text("启动 PortVault 时自动运行"), isOn: binding.startAtLaunch)
                }
                GridRow {
                    Stepper(value: binding.keepaliveInterval, in: 0...300, step: 15) {
                        Text(Localized.text("保活探测：") + (tunnel.keepaliveInterval == 0 ? Localized.text("交给 ssh config") : Localized.text("每 \(tunnel.keepaliveInterval) 秒")))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Toggle(Localized.text("转发失败即断开"), isOn: binding.exitOnForwardFailure)
                        .help(Localized.text("ExitOnForwardFailure=yes：端口被占用时 ssh 直接退出，而不是留着一个没有转发的连接"))
                }
                GridRow {
                    Text(Localized.text("额外参数")).foregroundStyle(.secondary)
                    TextField(Localized.text("例如 -v 或 -o ConnectTimeout=10"), text: binding.extraArguments)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { model.showToast(Localized.text("额外参数已保存，重启隧道后生效")) }
                }
            }
            LabeledContent(Localized.text("备注")) {
                TextEditor(text: binding.notes)
                    .font(.callout)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                    .frame(height: 52)
            }
        }
    }
}

/// Live output of the ssh process.
struct TunnelLogView: View {
    let model: AppModel
    let tunnelID: UUID

    var body: some View {
        let session = model.tunnels.sessions[tunnelID]
        let lines = session?.log ?? []
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(lines.isEmpty ? Localized.text("启动后这里会显示 ssh 的输出") : Localized.text("\(lines.count, plural: true) 行"))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if let session, !lines.isEmpty {
                    Button(Localized.text("清空")) { session.clearLog() }
                        .controlSize(.small)
                    Button(Localized.text("保存…")) { save(lines) }
                        .controlSize(.small)
                    CopyButton(model: model, text: lines.map { line in
                        "\(formatClock(line.date))  \(line.text)"
                    }.joined(separator: "\n"), title: Localized.text("复制全部日志"))
                }
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(lines) { line in
                            HStack(alignment: .top, spacing: 8) {
                                Text(formatClock(line.date))
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                                Text(line.text)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(line.isError ? Color.primary : Color.secondary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .id(line.id)
                        }
                        if lines.isEmpty {
                            Text(Localized.text("ssh -N 运行时不输出任何内容；这里只会出现警告和错误。"))
                                .font(.caption).foregroundStyle(.tertiary)
                                .padding(8)
                        }
                    }
                    .padding(8)
                }
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                .frame(height: 210)
                .onChange(of: lines.last?.id) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .bottom) }
                }
                .onAppear {
                    if let id = lines.last?.id { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
        }
    }

    private func save(_ lines: [TunnelLogLine]) {
        let panel = NSSavePanel()
        panel.title = Localized.text("保存隧道日志")
        panel.nameFieldStringValue = "portvault-tunnel.log"
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.modalPanelWindow)))
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let text = lines.map { "\(formatDateTime($0.date))  \($0.text)" }.joined(separator: "\n")
        do {
            try FileIO.atomicWrite(Data((text + "\n").utf8), to: url, permissions: 0o644)
            model.showToast(Localized.text("日志已保存到 \(url.lastPathComponent)"))
        } catch {
            model.showError(describe(error))
        }
    }
}
