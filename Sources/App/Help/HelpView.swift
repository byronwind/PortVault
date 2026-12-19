import PortVaultCore
import SwiftUI

/// The in-app help window: user-facing, follows the in-app language switch.
struct HelpView: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                intro
                quickStart
                privacySection
                shortcutsSection
                moreSection
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle(Localized.text("帮助与使用说明"))
        .onAppear {
            // The Help menu opens this window through the model; capture the action now that
            // this window exists.
            model.openHelpWindow = { openWindow(id: "help") }
        }
    }

    // MARK: Sections

    private var intro: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(Localized.text("PortVault 是什么")).font(.title3.weight(.semibold))
            Text(Localized.text("管理本机 ~/.ssh 的原生 Mac 应用：config 里的主机、密钥（查看 / 生成 / 改口令）、known_hosts 和端口转发，都能在一个原生窗口里完成。所有数据不出本机；你的 ~/.ssh/config 只被读取，不会被改写。"))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var quickStart: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(Localized.text("快速上手")).font(.title3.weight(.semibold))
            helpStep(1, Localized.text("连接主机"), Localized.text("主机页列出 ssh config 里的所有主机。选中后点“在终端中连接”；点“新建主机”可以把新主机写进 PortVault 管理的独立 config 文件。"))
            helpStep(2, Localized.text("密钥"), Localized.text("查看指纹和使用者、生成新密钥、改口令、加入 ssh-agent。Ed25519 / ECDSA / RSA 密钥都可以存入加密保险库。"))
            helpStep(3, Localized.text("保险库"), Localized.text("设置 › 保险库里设一个主密码：应用数据加密存储，私钥可交给内置 ssh-agent 提供给 ssh，支持 Touch ID 解锁和闲置自动锁定。"))
            helpStep(4, Localized.text("端口转发"), Localized.text("本地 -L、远程 -R、动态 SOCKS -D 都支持；断线自动重连，可在菜单栏一键开关。"))
            helpStep(5, Localized.text("安全体检"), Localized.text("一键检查私钥口令、权限、弱算法、缺失的 host key 等常见问题，并给出修复命令。"))
        }
    }

    private var privacySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(Localized.text("隐私承诺")).font(.title3.weight(.semibold))
            privacyRow("network.slash", Localized.text("不联网"), Localized.text("没有任何网络代码；对外流量只来自你发起的 ssh 连接和隧道。"))
            privacyRow("doc.text", Localized.text("config 不改写"), Localized.text("~/.ssh/config 只在你确认后加过一行 Include（先备份），其余内容不会被改写。"))
            privacyRow("key", Localized.text("口令不落盘"), Localized.text("口令只在内存中，经本机套接字交给 ssh，不进命令行、环境变量或文件。"))
        }
    }

    private var shortcutsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(Localized.text("键盘快捷键")).font(.title3.weight(.semibold))
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    shortcutRow("⌘1 … ⌘6", Localized.text("主机、密钥、生成密钥、Known Hosts、端口转发、安全体检"))
                    Divider()
                    shortcutRow("⌘N", Localized.text("新建隧道"))
                    Divider()
                    shortcutRow("⌥⌘N", Localized.text("新建主机"))
                    Divider()
                    shortcutRow("⇧⌘N", Localized.text("生成密钥"))
                    Divider()
                    shortcutRow("⌘R", Localized.text("重新扫描 ~/.ssh"))
                    Divider()
                    shortcutRow("⌘,", Localized.text("设置"))
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var moreSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(Localized.text("进一步了解")).font(.title3.weight(.semibold))
            Text(Localized.text("完整文档（隐私与安全、读写文件清单、已知限制、开发说明）在项目的 README.md 里。"))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button(Localized.text("打开完整 README.md")) { HelpCenter.openReadme() }
        }
    }

    // MARK: Pieces

    private func helpStep(_ number: Int, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.tint)
                .frame(width: 22, height: 22)
                .background(.tint.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout.weight(.semibold))
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func privacyRow(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.callout)
                .foregroundStyle(.tint)
                .frame(width: 20)
            Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func shortcutRow(_ keys: String, _ action: String) -> some View {
        HStack(spacing: 12) {
            Text(keys)
                .font(.system(.caption, design: .monospaced).weight(.medium))
                .frame(width: 90, alignment: .leading)
            Text(action).font(.callout).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
    }
}
