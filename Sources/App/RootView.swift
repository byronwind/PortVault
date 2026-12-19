import AppKit
import PortVaultCore
import SwiftUI

/// Three-column layout: sidebar, list, detail. Which list and detail are shown depends on
/// the sidebar selection.
struct RootView: View {
    @Bindable var model: AppModel
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            if model.vaultState == .locked {
                VaultLockView(model: model)
                    .sheet(item: $model.vaultRememberTarget) { key in
                        VaultPassphraseSheet(model: model, key: key)
                    }
            } else {
                mainContent
            }
        }
        // Captured here rather than in mainContent so the menu-bar entry points also work
        // while the vault is locked.
        .onAppear {
            model.reopenMainWindow = {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
            model.openHelpWindow = { openWindow(id: "help") }
            model.openAboutWindow = { openWindow(id: "about") }
        }
    }

    private var mainContent: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(model: model)
        } content: {
            ContentColumn(model: model)
                // A fresh list per section keeps the previous page's rows from lingering.
                .id(model.section)
                .navigationSplitViewColumnWidth(min: 300, ideal: 340, max: 460)
        } detail: {
            DetailColumn(model: model)
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await model.reloadAll() }
                } label: {
                    if model.isLoading {
                        ProgressView().controlSize(.small)
                    } else {
                        Label(Localized.text("重新扫描"), systemImage: "arrow.clockwise")
                    }
                }
                .help(Localized.text("重新读取 ssh config、密钥和 known_hosts"))
                .disabled(model.isLoading)
            }
        }
        .task { await model.bootstrap() }
        .alert(model.confirmation?.title ?? "", isPresented: confirmationShown, presenting: model.confirmation) { confirmation in
            Button(Localized.text("取消"), role: .cancel) {}
            Button(confirmation.buttonTitle, role: confirmation.isDestructive ? .destructive : nil) {
                confirmation.action()
            }
        } message: { confirmation in
            Text(confirmation.message)
        }
        .sheet(item: $model.passphraseTarget) { key in
            PassphraseSheet(model: model, key: key)
        }
        .sheet(item: $model.renameTarget) { key in
            RenameSheet(model: model, key: key)
        }
        .sheet(item: $model.hostEditor) { context in
            HostEditorSheet(model: model, context: context)
        }
        .sheet(item: $model.vaultRememberTarget) { key in
            VaultPassphraseSheet(model: model, key: key)
        }
        .sheet(item: $model.vaultCopyTarget) { key in
            VaultCopyKeySheet(model: model, key: key)
        }
        .sheet(isPresented: $model.showLookup) {
            KnownHostLookupSheet(model: model)
        }
        .overlay(alignment: .bottom) {
            if let toast = model.toast {
                ToastView(toast: toast) { model.toast = nil }
                    .id(toast.id)
                    .padding(.bottom, 12)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.toast?.id)
    }

    private var confirmationShown: Binding<Bool> {
        Binding(
            get: { model.confirmation != nil },
            set: { if !$0 { model.confirmation = nil } }
        )
    }
}

struct SidebarView: View {
    @Bindable var model: AppModel

    var body: some View {
        List(selection: selection) {
            Section("SSH") {
                row(.hosts, count: model.concreteHosts.count)
                row(.keys, count: model.inventory.records.count)
                row(.generateKey)
                row(.knownHosts, count: model.knownHosts.count)
            }
            Section(Localized.text("工具")) {
                row(.tunnels, count: model.tunnels.activeCount)
                row(.health, count: model.healthSummary.total)
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 208, ideal: 228, max: 320)
        .navigationTitle("PortVault")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // The usual place for a settings entry: bottom of the sidebar, as a quiet icon.
            HStack(spacing: 6) {
                Image(systemName: "lock.shield")
                Text(Localized.text("数据只存本机")).lineLimit(1)
                    .help(Localized.text("PortVault 不发起任何对外连接；所有数据都保存在这台 Mac 上。"))
                Spacer(minLength: 4)
                SettingsLink {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.borderless)
                .help(Localized.text("设置…"))
                .accessibilityLabel(Localized.text("设置"))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
        }
    }

    private var selection: Binding<AppModel.Section?> {
        Binding(
            get: { model.section },
            set: { if let section = $0 { model.section = section } }
        )
    }

    private func row(_ section: AppModel.Section, count: Int? = nil) -> some View {
        let label = Label(section.title, systemImage: section.symbol)
        return Group {
            if let count, count > 0 {
                label.badge(count)
            } else {
                label
            }
        }
        .tag(section)
    }
}

struct ContentColumn: View {
    let model: AppModel

    var body: some View {
        switch model.section {
        case .hosts: HostListView(model: model)
        case .keys: KeyListView(model: model)
        case .generateKey: GenerateKeyForm(model: model)
        case .knownHosts: KnownHostsList(model: model)
        case .tunnels: TunnelListView(model: model)
        case .health: HealthList(model: model)
        }
    }
}

struct DetailColumn: View {
    let model: AppModel

    var body: some View {
        switch model.section {
        case .hosts:
            if let host = model.selectedHost { HostDetailView(model: model, host: host) } else { hostEmpty }
        case .keys:
            if let key = model.selectedKey { KeyDetailView(model: model, key: key) } else { keyEmpty }
        case .generateKey:
            GenerateKeyGuide(model: model)
        case .knownHosts:
            if model.selectedKnownHosts.count == 1, let entry = model.selectedKnownHosts.first {
                KnownHostDetail(model: model, entry: entry)
            } else {
                knownHostsEmpty
            }
        case .tunnels:
            if let tunnel = model.selectedTunnel { TunnelDetailView(model: model, tunnelID: tunnel.id) } else { tunnelEmpty }
        case .health:
            if let finding = model.selectedFinding { HealthDetail(model: model, finding: finding) } else { healthEmpty }
        }
    }

    private var hostEmpty: some View {
        EmptyDetail(title: Localized.text("未选择主机"), symbol: "server.rack",
                    description: model.configExists ? Localized.text("从左侧选择一台主机，查看连接参数、生效配置和 host key。") : Localized.text("没有找到 ssh config 文件。"))
    }
    private var keyEmpty: some View {
        EmptyDetail(title: Localized.text("未选择密钥"), symbol: "key", description: Localized.text("从左侧选择一把密钥，查看指纹、公钥和使用它的主机。"))
    }
    private var knownHostsEmpty: some View {
        EmptyDetail(title: model.selectedKnownHosts.count > 1 ? Localized.text("已选中 \(model.selectedKnownHosts.count, plural: true) 条记录") : Localized.text("未选择记录"),
                    symbol: "checkmark.shield", description: Localized.text("选择一条 known_hosts 记录查看指纹，或用工具栏移除所选记录。"))
    }
    private var tunnelEmpty: some View {
        EmptyDetail(title: Localized.text("未选择隧道"), symbol: "arrow.left.arrow.right", description: Localized.text("从左侧选择一条端口转发，或点 + 新建。"))
    }
    private var healthEmpty: some View {
        EmptyDetail(title: Localized.text("没有发现需要处理的问题"), symbol: "checkmark.seal", description: Localized.text("ssh 目录看起来很健康。"))
    }
}
