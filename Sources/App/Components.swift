import PortVaultCore
import SwiftUI

// Small building blocks shared by every page. They only use system colours and fonts so
// the app picks up light / dark mode and accent colour like any other macOS app.

struct CopyButton: View {
    let model: AppModel
    let text: String
    var title = Localized.text("复制")
    var showsTitle = false

    var body: some View {
        Button {
            model.copy(text)
        } label: {
            if showsTitle {
                Label(title, systemImage: "doc.on.doc")
            } else {
                Image(systemName: "doc.on.doc")
            }
        }
        .buttonStyle(.borderless)
        .help(title)
        .disabled(text.isEmpty)
    }
}

struct StatusDot: View {
    let color: Color

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 9, height: 9)
    }
}

struct Pill: View {
    let text: String
    let color: Color
    var symbol: String? = nil

    var body: some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol).font(.system(size: 8, weight: .semibold)) }
            Text(text).font(.caption2.weight(.medium))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(color.opacity(0.14), in: Capsule())
        .lineLimit(1)
    }
}

struct KeyValueRow: View {
    let model: AppModel
    let label: String
    let value: String
    var copyable = true
    var monospaced = true
    /// Small grey explanation after the value, e.g. "默认".
    var note: String? = nil
    var status: (symbol: String, color: Color)? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 108, alignment: .trailing)
            Text(value.isEmpty ? "—" : value)
                .font(monospaced ? .system(.callout, design: .monospaced) : .callout)
                .foregroundStyle(value.isEmpty ? Color.secondary : Color.primary)
                .textSelection(.enabled)
            if let note, !value.isEmpty {
                Text(note).font(.caption).foregroundStyle(.tertiary)
            }
            if let status {
                Image(systemName: status.symbol).foregroundStyle(status.color).help(label)
            }
            if copyable, !value.isEmpty {
                CopyButton(model: model, text: value)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct Card<Content: View>: View {
    let title: String
    var symbol: String?
    @ViewBuilder var content: Content

    init(_ title: String, symbol: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.content = content()
    }

    var body: some View {
        GroupBox {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 2)
        } label: {
            HStack(spacing: 6) {
                if let symbol {
                    Image(systemName: symbol).foregroundStyle(.secondary)
                }
                Text(title)
            }
            .font(.headline)
        }
    }
}

/// Timestamps follow the UI language rather than the system region.
var dateTimeStyle: Date.FormatStyle {
    Date.FormatStyle(date: .abbreviated, time: .shortened,
                     locale: Locale(identifier: Localized.isEnglish ? "en_US" : "zh_CN"), calendar: .current,
                     timeZone: .current, capitalizationContext: .unknown)
}
let clockStyle = Date.FormatStyle(date: .omitted, time: .standard,
                                          locale: Locale(identifier: "en_US_POSIX"), calendar: .current,
                                          timeZone: .current, capitalizationContext: .unknown)

func formatDateTime(_ date: Date) -> String { date.formatted(dateTimeStyle) }
func formatClock(_ date: Date) -> String { date.formatted(clockStyle) }

/// Selectable monospaced text in a quiet box (public keys, fingerprints, commands).
struct CodeBlock: View {
    let text: String
    var model: AppModel? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(text.isEmpty ? "—" : text)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let model, !text.isEmpty {
                CopyButton(model: model, text: text)
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
    }
}

struct Hint: View {
    let symbol: String
    let color: Color
    let text: String

    init(_ text: String, symbol: String = "info.circle", color: Color = .secondary) {
        self.symbol = symbol
        self.color = color
        self.text = text
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbol).foregroundStyle(color)
            Text(text).foregroundStyle(color)
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct EmptyDetail: View {
    let title: String
    let symbol: String
    let description: String

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(description)
        }
    }
}

struct ToastView: View {
    let toast: Toast
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: toast.symbol)
                .foregroundStyle(toast.isError ? Color.orange : Color.accentColor)
            Text(toast.message)
                .lineLimit(2)
            if let title = toast.actionTitle, let action = toast.action {
                Button(title) {
                    action()
                    dismiss()
                }
                .buttonStyle(.link)
            }
            Spacer(minLength: 0)
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
        .frame(maxWidth: 560)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

extension TunnelState {
    var symbol: String {
        switch self {
        case .idle: return "circle"
        case .starting: return "circle.dotted"
        case .running: return "checkmark.circle.fill"
        case .stopping: return "circle.dotted"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    var color: Color {
        switch self {
        case .idle, .stopping: return .secondary
        case .starting: return .orange
        case .running: return .green
        case .failed: return .red
        }
    }
}
