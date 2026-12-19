import PortVaultCore
import SwiftUI

/// The custom About window that replaces the standard panel: app identity, the three
/// privacy promises and the places to go next (website, help, license) in one small window.
struct AboutView: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var showLicense = false

    private let websiteURL = URL(string: "https://portvault.top")!

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.top, 26)
            Text(Localized.text("管理本机 ~/.ssh 的原生 Mac 应用：主机、密钥、known_hosts 和端口转发。"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 30)
                .padding(.top, 10)

            VStack(alignment: .leading, spacing: 10) {
                promiseRow("network.slash", Localized.text("不联网"), Localized.text("没有任何网络代码"))
                promiseRow("doc.plaintext", Localized.text("config 不改写"), Localized.text("~/.ssh/config 只读取，不改写"))
                promiseRow("key", Localized.text("口令不落盘"), Localized.text("口令只保存在内存里"))
            }
            .padding(.horizontal, 34)
            .padding(.top, 18)

            Divider()
                .padding(.horizontal, 24)
                .padding(.top, 20)

            HStack(spacing: 8) {
                Button(Localized.text("访问网站")) { NSWorkspace.shared.open(websiteURL) }
                Button(Localized.text("帮助与使用说明")) { openWindow(id: "help") }
                Button(Localized.text("许可证 (MIT)")) { showLicense = true }
            }
            .padding(.top, 16)

            Spacer(minLength: 0)

            Text(Localized.text("以 MIT 许可证发布"))
                .font(.caption)
                .foregroundStyle(.tertiary)
                .padding(.bottom, 16)
        }
        .frame(width: 360, height: 500)
        .sheet(isPresented: $showLicense) {
            LicenseSheet()
        }
        .onAppear {
            // The app menu opens this window through the model; capture the action while
            // this window exists so the menu works even when the About window is closed.
            model.openAboutWindow = { openWindow(id: "about") }
        }
    }

    private var header: some View {
        VStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 92, height: 92)
                .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
            Text("PortVault")
                .font(.title2.weight(.semibold))
            Text(versionLine)
                .font(.callout)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    /// "版本 1.0.0 (1)" — the two bundle numbers joined so both are selectable.
    private var versionLine: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return Localized.text("版本 \(version) (\(build))")
    }

    private func promiseRow(_ symbol: String, _ title: String, _ detail: String) -> some View {
        // Title over detail: English titles are long, so one line per row would truncate.
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.callout)
                .foregroundStyle(.tint)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.medium))
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

/// The MIT license text, read from the bundled LICENSE so it always matches the repo.
private struct LicenseSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 12) {
            Text(Localized.text("MIT 许可证"))
                .font(.headline)
            ScrollView {
                Text(licenseText)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button(Localized.text("关闭")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440, height: 400)
    }

    private var licenseText: String {
        if let url = HelpCenter.licenseURL(),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            return text
        }
        return Localized.text("没有找到 LICENSE 文件")
    }
}
