import AppKit
import PortVaultCore
import SwiftUI

/// Quick actions from the menu bar: connect to favourite hosts, toggle tunnels, copy public
/// keys, lock/unlock the vault and reach the app's pages.
struct MenuBarView: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    private var tunnels: [TunnelDefinition] { model.model.tunnels }

    private var publicKeys: [SSHKeyRecord] {
        model.inventory.records.filter { $0.publicKey != nil }
    }

    /// Favourite hosts, ready to connect with one click; capped so the menu stays usable.
    private var favouriteHosts: [HostEntry] {
        Array(model.concreteHosts
            .filter { model.meta(for: $0).isFavorite }
            .sorted { $0.alias.localizedCaseInsensitiveCompare($1.alias) == .orderedAscending }
            .prefix(8))
    }

    var body: some View {
        if model.vaultState == .locked {
            lockedSection
        } else {
            connectSection
            tunnelSection
            keySection
            vaultSection
        }
        Divider()
        navigationSection
        Divider()
        miscSection
    }

    // MARK: Locked

    private var lockedSection: some View {
        Section {
            Label(Localized.text("保险库已锁定"), systemImage: "lock.fill")
            Button(Localized.text("解锁…")) { model.reopenMainWindow?() }
        }
    }

    // MARK: Connect

    @ViewBuilder
    private var connectSection: some View {
        Section(Localized.text("连接")) {
            if favouriteHosts.isEmpty {
                Text(Localized.text("在主机页收藏主机后，这里可以一键连接"))
            }
            ForEach(favouriteHosts) { host in
                Button {
                    model.connect(host)
                } label: {
                    Label(host.alias, systemImage: "terminal")
                }
                .help(Localized.text("在 \(model.terminalName) 中运行 ssh \(host.alias)"))
            }
        }
    }

    // MARK: Tunnels

    private var tunnelSection: some View {
        Section(Localized.text("隧道")) {
            if tunnels.isEmpty {
                Text(Localized.text("还没有隧道"))
            }
            ForEach(tunnels) { tunnel in
                let state = model.tunnels.sessions[tunnel.id]?.state ?? .idle
                Button {
                    model.toggleTunnel(tunnel)
                } label: {
                    Label("\(state.symbol)  \(tunnel.name)  ·  \(state.label)", systemImage: state.isActive ? "stop.circle" : "play.circle")
                }
                .disabled(tunnel.validationError != nil && !state.isActive)
            }
        }
    }

    // MARK: Public keys

    private var keySection: some View {
        Section(Localized.text("复制公钥")) {
            if publicKeys.isEmpty {
                Text(Localized.text("没有找到公钥"))
            }
            ForEach(publicKeys) { key in
                Button("\(key.name)  (\(key.displayName))") {
                    if let publicKey = key.publicKey { model.copy(publicKey.line, message: Localized.text("已复制 \(key.name) 的公钥")) }
                }
            }
        }
    }

    // MARK: Vault

    @ViewBuilder
    private var vaultSection: some View {
        Section(Localized.text("保险库")) {
            Label(model.agentRunning ? Localized.text("agent 运行中") : Localized.text("agent 未运行"),
                  systemImage: model.agentRunning ? "dot.radiowaves.left.and.right" : "minus.circle")
            Button(Localized.text("锁定保险库")) { model.lockVault() }
        }
    }

    // MARK: Navigation & misc

    private var navigationSection: some View {
        Section {
            Button(Localized.text("打开 PortVault")) { model.reopenMainWindow?() }
            pageButton(.hosts, Localized.text("主机"), systemImage: "server.rack")
            pageButton(.keys, Localized.text("密钥"), systemImage: "key")
            pageButton(.tunnels, Localized.text("端口转发"), systemImage: "arrow.left.arrow.right")
            pageButton(.health, Localized.text("安全体检"), systemImage: "checkmark.seal")
            SettingsLink {
                Label(Localized.text("设置…"), systemImage: "gearshape")
            }
        }
    }

    private func pageButton(_ section: AppModel.Section, _ title: String, systemImage: String) -> some View {
        Button {
            model.section = section
            model.reopenMainWindow?()
        } label: {
            Label(title, systemImage: systemImage)
        }
    }

    private var miscSection: some View {
        Section {
            Button(Localized.text("重新扫描")) {
                Task { await model.reloadAll() }
            }
            Button(Localized.text("退出 PortVault")) { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
    }
}
