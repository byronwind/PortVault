import AppKit
import PortVaultCore

/// Shows ssh questions (passphrase, password, unknown host key) as native dialogs.
/// This is what `SSH_ASKPASS` requests end up as; answers go back over the askpass socket.
@MainActor
enum PromptPresenter {
    static func handler(for model: AppModel) -> AskPassHandler {
        { request in
            var reply: AskPassReply = .cancel
            await enqueue { reply = await present(request, model: model) }
            return reply
        }
    }

    private static func present(_ request: AskPassRequest, model: AppModel) async -> AskPassReply {
        let context = model.promptContext(for: request)
        let intro: [String] = [context.operation, context.tunnel.map { Localized.text("隧道“\($0)”") }].compactMap { $0 }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.window.title = "PortVault"

        switch request.kind {
        case .hostKeyConfirmation:
            alert.messageText = Localized.text("无法确认主机的真实性")
            alert.informativeText = (intro.first ?? Localized.text("这个连接")) + Localized.text("要连接的主机还不在 known_hosts 中。\n请先通过可信渠道核对下面的指纹，再决定是否继续。\n\n")
                + (context.lines.isEmpty ? Localized.text("（ssh 没有提供指纹信息）") : context.lines.joined(separator: "\n"))
            alert.alertStyle = .warning
            alert.addButton(withTitle: Localized.text("仍然继续"))
            alert.addButton(withTitle: Localized.text("取消"))

        case .userPresence:
            alert.messageText = Localized.text("需要触摸确认")
            alert.informativeText = Localized.text("ssh 正在等待安全密钥上的触摸确认。\n\n") + request.prompt
            alert.alertStyle = .informational
            alert.addButton(withTitle: Localized.text("好"))

        case .passphrase, .password, .generic:
            // The vault answers for keys whose passphrase it holds; no dialog at all.
            if request.kind == .passphrase, let stored = model.storedPassphrase(for: request) {
                return .text(stored)
            }
            alert.messageText = switch request.kind {
            case .passphrase: Localized.text("需要密钥口令")
            case .password: Localized.text("需要密码")
            default: Localized.text("ssh 需要你输入")
            }
            alert.informativeText = (intro.isEmpty ? "" : intro.joined(separator: " · ") + "\n\n") + request.prompt
            alert.alertStyle = .informational
            let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
            var rememberCheckbox: NSButton?
            if request.kind == .passphrase, model.vaultState == .unlocked {
                let checkbox = NSButton(checkboxWithTitle: Localized.text("记住到保险库"), target: nil, action: nil)
                let stack = NSStackView(views: [field, checkbox])
                stack.orientation = .vertical
                stack.spacing = 8
                alert.accessoryView = stack
                rememberCheckbox = checkbox
            } else {
                alert.accessoryView = field
            }
            alert.addButton(withTitle: Localized.text("确定"))
            alert.addButton(withTitle: Localized.text("取消"))
            alert.window.initialFirstResponder = field

            let response = await begin(alert, model: model)
            guard response == .alertFirstButtonReturn else { return .cancel }
            if let rememberCheckbox, rememberCheckbox.state == .on {
                model.rememberPassphrase(field.stringValue, for: request)
            }
            return .text(field.stringValue)
        }

        let response = await begin(alert, model: model)
        switch request.kind {
        case .hostKeyConfirmation: return response == .alertFirstButtonReturn ? .text("yes") : .cancel
        case .userPresence: return .text("yes")
        default: return .cancel
        }
    }

    // Prompts are shown one at a time: AppKit only allows one sheet per window.
    private static var tail: Task<Void, Never>?

    /// The vault agent's per-use confirmation: one alert per signature request.
    static func confirmKeyUse(keyName: String, model: AppModel) async -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.window.title = "PortVault"
        alert.messageText = Localized.text("允许使用这把密钥？")
        alert.informativeText = Localized.text("有程序正在通过 PortVault 的 agent 用“\(keyName)”签名。允许这一次使用？")
        alert.alertStyle = .warning
        alert.addButton(withTitle: Localized.text("允许一次"))
        alert.addButton(withTitle: Localized.text("取消"))
        let response = await begin(alert, model: model)
        return response == .alertFirstButtonReturn
    }

    private static func enqueue(_ operation: @escaping @MainActor () async -> Void) async {
        let previous = tail
        let task = Task { @MainActor in
            _ = await previous?.value
            await operation()
        }
        tail = task
        await task.value
        if tail == task { tail = nil }
    }

    private static func begin(_ alert: NSAlert, model: AppModel) async -> NSApplication.ModalResponse {
        var window = NSApp.keyWindow ?? NSApp.mainWindow
        if window?.isVisible != true {
            // Started from the menu bar or at launch: bring the main window back first.
            model.reopenMainWindow?()
            for _ in 0..<40 {
                try? await Task.sleep(nanoseconds: 50_000_000)
                window = NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && $0.frame.width > 300 }
                if window != nil { break }
            }
        }
        guard let window, window.isVisible else { return alert.runModal() }
        return await withCheckedContinuation { (continuation: CheckedContinuation<NSApplication.ModalResponse, Never>) in
            alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
        }
    }
}
