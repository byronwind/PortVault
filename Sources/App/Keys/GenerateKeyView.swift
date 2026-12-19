import PortVaultCore
import SwiftUI

/// The generator form (middle column). ssh-keygen does the real work; the passphrase,
/// if any, reaches it through the askpass socket rather than the command line.
struct GenerateKeyForm: View {
    @Bindable var model: AppModel
    @State private var request = KeyGenerationRequest()
    @State private var usePassphrase = false
    @State private var showPassphrase = false

    private var directory: URL { model.environment.sshDirectory }
    private var conflict: String? { KeyGenerationRequest.existingConflict(fileName: request.fileName, in: directory) }
    private var defaultComment: String { KeyToolbox.defaultComment(environment: model.environment) }

    var body: some View {
        Form {
            Section(Localized.text("算法")) {
                Picker(Localized.text("算法"), selection: $request.algorithm) {
                    ForEach(KeyAlgorithm.allCases, id: \.self) { algorithm in
                        Text(algorithm.title).tag(algorithm)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(request.algorithm.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !request.algorithm.bitChoices.isEmpty {
                    Picker(Localized.text("长度"), selection: $request.bits) {
                        ForEach(request.algorithm.bitChoices, id: \.self) { bits in
                            Text(Localized.text("\(bits) 位")).tag(bits)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }

            Section(Localized.text("文件")) {
                TextField(Localized.text("文件名"), text: $request.fileName, prompt: Text(request.algorithm.defaultFileName))
                    .autocorrectionDisabled()
                HStack(spacing: 0) {
                    Text(directory.path).foregroundStyle(.secondary)
                    Text("/").foregroundStyle(.secondary)
                    Text(effectiveName)
                }
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
                if let conflict {
                    Label(Localized.text("“\(conflict)” 已存在，请换一个文件名"), systemImage: "exclamationmark.circle")
                        .font(.caption).foregroundStyle(.orange)
                }
            }

            Section(Localized.text("注释")) {
                TextField(Localized.text("注释"), text: $request.comment, prompt: Text(defaultComment))
                    .help(Localized.text("方便日后辨认，默认是 用户名@电脑名"))
            }

            Section(Localized.text("口令")) {
                Toggle(Localized.text("使用口令保护私钥"), isOn: $usePassphrase)
                    .onChange(of: usePassphrase) { _, enabled in
                        if !enabled {
                            request.passphrase = ""
                            request.confirmation = ""
                            showPassphrase = false
                        }
                    }
                if usePassphrase {
                    if showPassphrase {
                        TextField(Localized.text("口令"), text: $request.passphrase, prompt: Text(Localized.text("至少 5 个字符")))
                        TextField(Localized.text("再输一次"), text: $request.confirmation)
                    } else {
                        SecureField(Localized.text("口令"), text: $request.passphrase, prompt: Text(Localized.text("至少 5 个字符")))
                        SecureField(Localized.text("再输一次"), text: $request.confirmation)
                    }
                    Toggle(Localized.text("显示口令"), isOn: $showPassphrase)
                    if let message = passphraseProblem {
                        Label(message, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
                    } else if !request.passphrase.isEmpty {
                        Label(strength, systemImage: "checkmark.circle").font(.caption).foregroundStyle(.green)
                    }
                } else {
                    Text(Localized.text("不设口令的私钥一旦被复制就能直接使用。日常使用建议设置口令，并交给 ssh-agent 和钥匙串记住。"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section {
                Button {
                    generate()
                } label: {
                    Label(model.isBusy ? Localized.text("正在生成…") : Localized.text("生成密钥"), systemImage: "key.radiowaves.forward")
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isBusy || request.validationError != nil || conflict != nil)
                .frame(maxWidth: .infinity)
                if let message = request.validationError {
                    Label(message, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
                }
            } footer: {
                Text(Localized.text("新私钥权限为 600，生成后立刻出现在“密钥”页。"))
            }
        }
        .formStyle(.grouped)
        .navigationTitle(Localized.text("生成密钥"))
        .navigationSubtitle("ssh-keygen")
        .onChange(of: request.algorithm) { old, new in
            if request.fileName == old.defaultFileName || KeyNaming.validate(request.fileName) != nil {
                request.fileName = new.defaultFileName
            }
            request.bits = new.defaultBits
        }
    }

    private var effectiveName: String {
        request.fileName.isEmpty ? request.algorithm.defaultFileName : request.fileName
    }

    private var passphraseProblem: String? {
        if request.passphrase.count < 5 { return Localized.text("口令至少 5 个字符") }
        if !request.confirmation.isEmpty, request.confirmation != request.passphrase { return Localized.text("两次输入不一致") }
        return nil
    }

    private var strength: String {
        let passphrase = request.passphrase
        let variety = [passphrase.contains { $0.isNumber }, passphrase.contains { $0.isUppercase },
                       passphrase.contains { !$0.isLetter && !$0.isNumber }].filter { $0 }.count
        if passphrase.count >= 16 || (passphrase.count >= 10 && variety >= 2) { return Localized.text("口令强度不错") }
        return Localized.text("口令偏短，建议使用更长的口令或一组词") + (request.confirmation.isEmpty ? Localized.text("（还需再输一次）") : "")
    }

    private func generate() {
        var submission = request
        if !usePassphrase { submission.passphrase = ""; submission.confirmation = "" }
        Task {
            await model.generateKey(submission)
            if model.generatedKey != nil {
                // Forget what was typed and offer a fresh default name for the next key.
                request = KeyGenerationRequest()
                usePassphrase = false
                showPassphrase = false
            }
        }
    }
}

/// The right-hand side: guidance before, result and next steps after.
struct GenerateKeyGuide: View {
    let model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let generated = model.generatedKey, let publicKey = generated.record.publicKey {
                    result(generated, publicKey)
                } else {
                    introduction
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle(Localized.text("生成密钥"))
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "wand.and.stars")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text(Localized.text("在本机生成一对新的 SSH 密钥")).font(.title2.weight(.semibold))
                    Text(Localized.text("调用系统自带的 ssh-keygen，密钥只写入 \(model.environment.sshDirectory.path)。"))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Card(Localized.text("三种算法"), symbol: "list.number") {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(KeyAlgorithm.allCases, id: \.self) { algorithm in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(algorithm.title).font(.callout.weight(.semibold)).frame(width: 64, alignment: .leading)
                            Text(algorithm.detail).foregroundStyle(.secondary)
                        }
                    }
                    Hint(Localized.text("拿不准就选 Ed25519：OpenSSH 6.5 之后的系统都支持。"), symbol: "lightbulb")
                }
            }
            Card(Localized.text("生成之后"), symbol: "checklist") {
                VStack(alignment: .leading, spacing: 10) {
                    step(1, Localized.text("把公钥加入服务器的 ~/.ssh/authorized_keys（或在 GitHub / GitLab 等平台添加）"))
                    step(2, Localized.text("把私钥加入 ssh-agent，口令会存入 macOS 钥匙串，之后连接不用再输入"))
                    step(3, Localized.text("PortVault 不修改 ssh config。需要让某台主机使用新密钥时，请手动添加："))
                    CodeBlock(text: Localized.text("Host <别名>\n    IdentityFile ~/.ssh/<文件名>\n    IdentitiesOnly yes"), model: model)
                }
            }
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number)")
                .font(.caption.weight(.bold))
                .frame(width: 18, height: 18)
                .background(Color.accentColor.opacity(0.15), in: Circle())
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func result(_ generated: GeneratedKey, _ publicKey: PublicKeyInfo) -> some View {
        let record = generated.record
        let inAgent = model.inventory.isInAgent(record)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 3) {
                    Text(Localized.text("已生成 \(record.name)")).font(.title2.weight(.semibold))
                    Text("\(record.displayName)  ·  \(record.format.displayName)  ·  \(record.octalPermissions ?? "")  ·  \(record.isEncrypted == true ? Localized.text("有口令") : Localized.text("无口令"))")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Card(Localized.text("公钥"), symbol: "doc.on.doc") {
                VStack(alignment: .leading, spacing: 8) {
                    CodeBlock(text: publicKey.line, model: model)
                    KeyValueRow(model: model, label: "SHA256", value: publicKey.sha256Fingerprint)
                    HStack {
                        Button {
                            model.copy(publicKey.line, message: Localized.text("公钥已复制"))
                        } label: {
                            Label(Localized.text("复制公钥"), systemImage: "doc.on.doc")
                        }
                        .buttonStyle(.borderedProminent)
                        Button {
                            if let url = record.privateKeyURL { Finder.reveal(url) }
                        } label: {
                            Label(Localized.text("在 Finder 中显示"), systemImage: "folder")
                        }
                    }
                }
            }
            Card(Localized.text("下一步"), symbol: "checklist") {
                VStack(alignment: .leading, spacing: 10) {
                    step(1, Localized.text("把上面的公钥加入服务器的 ~/.ssh/authorized_keys"))
                    HStack(spacing: 8) {
                        step(2, inAgent ? Localized.text("私钥已在 ssh-agent 中") : Localized.text("把私钥加入 ssh-agent，口令存入钥匙串"))
                        if !inAgent {
                            Button(Localized.text("加入 ssh-agent")) { Task { await model.addToAgent(record) } }
                                .controlSize(.small)
                                .disabled(model.isBusy)
                        }
                    }
                    step(3, Localized.text("PortVault 不修改 ssh config。要让某台主机使用这把密钥，请手动添加："))
                    let snippet = Localized.text("Host <别名>\n    IdentityFile ~/.ssh/\(record.name)\n    IdentitiesOnly yes")
                    CodeBlock(text: snippet, model: model)
                }
            }
            Button(Localized.text("再生成一把")) { model.generatedKey = nil }
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }
}
