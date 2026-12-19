import PortVaultCore
import SwiftUI

extension HealthFinding.Level {
    var color: Color {
        switch self {
        case .high: return .red
        case .medium: return .orange
        case .low: return .yellow
        case .info: return .secondary
        }
    }

    var symbol: String {
        switch self {
        case .high: return "exclamationmark.octagon.fill"
        case .medium: return "exclamationmark.triangle.fill"
        case .low: return "exclamationmark.circle.fill"
        case .info: return "info.circle.fill"
        }
    }
}

struct HealthList: View {
    @Bindable var model: AppModel

    var body: some View {
        List(selection: $model.selectedFindingID) {
            ForEach(HealthFinding.Level.allCases, id: \.self) { level in
                let items = model.findings.filter { $0.level == level }
                if !items.isEmpty {
                    Section("\(level.title) · \(items.count)") {
                        ForEach(items) { finding in
                            HealthRow(finding: finding)
                                .tag(finding.id)
                                .listRowSeparator(.hidden)
                        }
                    }
                }
            }
        }
        .listStyle(.inset)
        .navigationTitle(Localized.text("安全体检"))
        .navigationSubtitle(summary)
        .task { model.selectFirstIfNeeded() }
        .overlay {
            if model.findings.isEmpty {
                ContentUnavailableView(Localized.text("没有发现问题"), systemImage: "checkmark.seal",
                                       description: Text(Localized.text("ssh 目录里没有需要处理的问题。")))
            }
        }
    }

    private var summary: String {
        let counts = model.healthSummary
        if counts.total == 0 { return Localized.text("全部正常") }
        return HealthFinding.Level.allCases
            .map { level in counts.count(level) > 0 ? "\(level.title) \(counts.count(level))" : nil }
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}

struct HealthRow: View {
    let finding: HealthFinding

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: finding.level.symbol)
                .font(.system(size: 14))
                .foregroundStyle(finding.level.color)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(finding.title)
                    .font(.body.weight(.medium))
                    .lineLimit(2)
                Text((finding.evidence.first ?? "") + (finding.evidence.count > 1 ? Localized.text("  等 \(finding.evidence.count) 项") : ""))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 6)
            Text(Localized.text("\(finding.evidence.count, plural: true) 项"))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
    }
}

struct HealthDetail: View {
    @Bindable var model: AppModel
    let finding: HealthFinding

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: finding.level.symbol)
                        .font(.system(size: 30))
                        .foregroundStyle(finding.level.color)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(finding.title).font(.title2.weight(.semibold))
                        Text(finding.detail)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let command = finding.fixCommand {
                    Card(Localized.text("建议的处理方式"), symbol: "wrench.and.screwdriver") {
                        VStack(alignment: .leading, spacing: 8) {
                            CodeBlock(text: command, model: model)
                            Hint(Localized.text("命令中的 <…> 需要替换成实际文件名。请确认后自行在终端执行，PortVault 不会代你运行。"), symbol: "hand.raised")
                        }
                    }
                }
                Card(Localized.text("涉及 \(finding.evidence.count, plural: true) 项"), symbol: "list.bullet") {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(finding.evidence.enumerated()), id: \.offset) { index, item in
                            evidenceRow(item)
                            if index < finding.evidence.count - 1 { Divider() }
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle(finding.level.title)
    }

    /// Evidence lines start with the key or host they are about; offer a jump when we can tell.
    @ViewBuilder
    private func evidenceRow(_ item: String) -> some View {
        let name = item.split(separator: " · ").first.map(String.init) ?? item
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(item)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let key = model.key(named: name) {
                Button(Localized.text("查看密钥")) {
                    model.selectedKeyID = key.id
                    model.section = .keys
                }
                .controlSize(.small)
            } else if let host = model.host(alias: name) {
                Button(Localized.text("查看主机")) {
                    model.selectedHostID = host.id
                    model.section = .hosts
                }
                .controlSize(.small)
            }
        }
        .padding(.vertical, 3)
    }
}
