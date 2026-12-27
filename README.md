# PortVault

本机 SSH 的图形化管理工具，macOS 原生应用（Swift + SwiftUI，非网页套壳）。

管理 `~/.ssh/config` 里的主机、密钥（查看 / 生成 / 改口令）、`known_hosts` 和 SSH 端口转发。
界面有简体中文和英文两种语言，支持亮色 / 深色外观。

> **所有数据不出本机；`~/.ssh/config` 不改写。**
>
> PortVault 自己不发起任何对外连接；新建的主机写在它自己的文件里，`~/.ssh/config` 只在你确认后加过一行 `Include`（先备份），其余内容不会被改写。

![主机](docs/screenshots/hosts.png)

## 功能

| 页面 | 能做什么 |
| --- | --- |
| **主机** | 读取 config（`Host` / `Match` / `Include`、`=` 写法、引号、`%h` 等通配）；标签、收藏、备注；搜索和排序；展开 `ProxyJump` 跳板链；显示每个主机的 `ssh -G` 生效配置（可筛选）；复制 `ssh` 命令；在终端里连接（Terminal.app、iTerm2、Ghostty、kitty、Alacritty、WezTerm，只列出本机装了的）；**新建主机**（见下） |
| **密钥** | 扫描 `~/.ssh` 里的私钥和公钥：类型、位数、SHA256 / MD5 指纹、是否设口令、权限、被哪些主机显式或默认使用、是否在 ssh-agent 里；改口令、重命名、重新生成 `.pub`、导出 / 导入公钥、加入或移出 ssh-agent、修复权限、移到废纸篓 |
| **生成密钥** | Ed25519 / RSA（3072、4096）/ ECDSA（256、384、521），口令可选并存入钥匙串；生成后一键复制公钥，并给出需要你手动粘贴的 config 片段 |
| **Known Hosts** | 列出 `~/.ssh/known_hosts` 和 `/etc/ssh/ssh_known_hosts` 的记录（明文、哈希、`@cert-authority`、`@revoked`），显示每条记录被哪些主机使用；按主机名查找；复制 `ssh-keygen -R`；移除记录（先备份，可恢复） |
| **端口转发** | 本地 `-L`、远程 `-R`、动态 SOCKS `-D`，一条隧道可带多条规则；启动 / 停止 / 重启；断线自动重连；保活探测；启动 PortVault 时自动运行；实时日志；菜单栏快速开关 |
| **安全体检** | 检查私钥无口令、权限过宽、弱算法或过短的 RSA、缺 `.pub`、超过一年未更换、未被任何主机使用；config 指向不存在的 `IdentityFile` 或 `Include`；config 和 `~/.ssh` 权限；备份残留；known_hosts 明文主机名；尚未记录 host key 的主机；ssh-agent 状态 |
| **设置** | 语言（跟随系统 / 简体中文 / English）、外观（跟随系统 / 浅色 / 深色）、“在终端中连接”用哪个终端、隧道与确认选项；**保险库**（主密码加密、Touch ID 解锁、记住密钥口令）；入口在侧栏左下角的齿轮 |

| | |
| --- | --- |
| ![密钥](docs/screenshots/keys.png) | ![端口转发](docs/screenshots/tunnels.png) |
| ![Known Hosts](docs/screenshots/knownHosts.png) | ![安全体检](docs/screenshots/health.png) |

## 隐私与安全

| 承诺 | 怎么做到的 |
| --- | --- |
| **不联网** | 源码里没有任何网络 API（可以搜 `URLSession`、`NWConnection`、`CFNetwork`，一处都没有）。应用自己只会打开本机的 Unix 套接字（把口令交给 ssh），以及为检查端口占用而探测一次隧道的本地绑定地址。其余对外流量全部来自你启动的 ssh 隧道和你在终端里发起的连接 |
| **没有账号、同步、遥测** | 没有统计、没有崩溃上报、没有更新检查 |
| **ssh config 不改写** | 新建的主机写进 PortVault 自己的文件 `~/.ssh/config.d/portvault.conf`；`~/.ssh/config` 只在新建主机时按你的确认加一行 `Include`（先备份），其余内容没有任何代码路径会改写。其余写入点：PortVault 自己的数据文件和偏好、密钥文件、`known_hosts` |
| **私钥不离开本机** | 界面只显示公钥和指纹；扫描时 PortVault 自己最多只读取私钥文件的前 8 KB，用来判断格式和是否加密、取出其中内嵌的公钥。改口令等操作交给系统自带的 `ssh-keygen`。唯一的例外是你主动把私钥存入保险库，那时会读取整个文件 |
| **口令不落盘** | 口令只在弹窗里输入、只存在于内存，经本机 Unix 套接字交给 `ssh` / `ssh-keygen`，不会出现在命令行参数、环境变量或文件里。套接字放在权限 700 的私有临时目录里，权限 600 |
| **改动可撤销** | 移除 `known_hosts` 记录前会备份原文件，并提供恢复；删除密钥是移到废纸篓；重命名失败时回滚 |
| **保险库加密** | 设置主密码后，应用数据和记住的密钥口令用 AES-256-GCM 加密存储；加密密钥由 PBKDF2-HMAC-SHA256（60 万次迭代）从主密码派生，主密码本身不落盘。Touch ID 解锁由系统钥匙串按生物识别保护 |
| **使用系统 ssh** | 连接和隧道都由 `/usr/bin/ssh` 完成，和你在终端里的行为完全一致：跳板、密钥、agent 都沿用你的配置 |

![关于](docs/screenshots/settings-about.png)

## 语言与外观

| | |
| --- | --- |
| ![外观设置](docs/screenshots/settings-appearance.png) | ![英文 · 深色](docs/screenshots/hosts-en-dark.png) |

- **语言**默认跟随 macOS：系统首选语言是简体中文就显示中文，是英文就显示英文。也可以在设置里固定为简体中文或 English，窗口立即切换。
- 菜单栏里由 macOS 提供的文字（文件、编辑、显示、设置…）取决于应用启动时的语言，应用内切换改不了它们。所以切换语言时，PortVault 会把选择同时写进 macOS 的“按应用语言”偏好 —— 和“系统设置 › 语言与地区 › 应用程序”里手动指定是同一处，只在本机 —— 重新启动后整个应用（含菜单栏）就是同一种语言。
- **外观**跟随系统，或固定为浅色 / 深色，立即生效。

## 终端

“在终端中连接”把 `ssh <别名>` 交给你在设置里选的终端，PortVault 自己不持有任何 SSH 会话。列表只显示本机装了的终端，按 bundle id 识别：

| 终端 | 怎么打开 |
| --- | --- |
| Terminal.app | 生成一个自删除的 `.command` 文件交给 Terminal.app，不需要“自动化”权限 |
| iTerm2 | 通过 Apple Events 新建窗口并写入命令，首次使用时 macOS 会请求“自动化”权限 |
| Ghostty | 以独立实例启动，`-e` 后跟登录 shell 里的 `exec ssh <别名>`，会话结束后窗口自动关闭 |
| kitty | 启动新实例，参数是登录 shell 里的 `exec ssh <别名>` |
| Alacritty | 启动新实例，`--command` 后跟登录 shell 里的 `exec ssh <别名>` |
| WezTerm | 调用应用内的 `wezterm start --`，在已运行的 WezTerm 里开窗口（没运行则启动它） |

选中的终端后来被卸载时，自动改用 Terminal.app 并提示一次。Terminal.app、iTerm2、Ghostty 的启动方式在本机实测过；kitty、Alacritty、WezTerm 的机器上没装，是按各自文档写的，还没有实测。

## 新建主机

![新建主机](docs/screenshots/new-host.png)

- 主机表单：别名、主机名（填 `user@example.com` 会自动拆成用户和主机名）、用户、端口、私钥（只列出 `~/.ssh` 里的私钥，选中后自动带 `IdentitiesOnly yes`）、跳板机（从 config 里选）、标签和其他选项。
- **写到独立文件**：新主机写进 `~/.ssh/config.d/portvault.conf`，你自己的 `~/.ssh/config` 不改写。
- **让 ssh 生效**：OpenSSH 只读 `~/.ssh/config`，所以需要一行 `Include ~/.ssh/config.d/portvault.conf`。首次保存时可以勾选“自动加到 config 开头”（原文件先备份），也可以复制这一行自己加。
- 还没加 Include 时，新建的主机照样列出来，但列表和详情页会有橙色提示，一键加上即可。
- 管理的主机带“管理”徽标，可以随时编辑、移除（文件先备份）；文件本身也欢迎手动改，PortVault 按文件里的最新内容显示。

## 保险库（主密码加密）

在 设置 › 保险库 里可以设置一个主密码：

- 设置之后，PortVault 自己的数据（设置、隧道定义、主机的标签和备注）用 AES-256-GCM 加密存进 `vault.bin`，明文的 `store.json` 删除（备份留在 backups 里）。
- 解锁支持 Touch ID（数据密钥由系统钥匙串按生物识别保护），也可以只用主密码。闲置自动锁定（默认 15 分钟，可调），Mac 睡眠时立即锁定，菜单栏可一键锁定。
- 可以把某把私钥的**口令**存进保险库（密钥页“更多”菜单，或 ssh 弹口令框时勾选“记住到保险库”）：解锁一次后，ssh 需要口令时自动填入，不再弹窗。口令加密存放在保险库里，不进钥匙串、不落盘。
- 更改主密码只重新封装数据密钥，数据不需要重新加密。
- 忘记主密码 = 无法恢复：只能在设置里重置保险库（应用数据清空，`~/.ssh` 里的文件不受影响）。没有找回机制，请选记得住的密码。
- 锁定后界面回到解锁窗口；正在运行的隧道继续工作，菜单栏暂时不能切换它们。
- 全部使用系统框架：CryptoKit 的 AES-GCM、CommonCrypto 的 PBKDF2-HMAC-SHA256（60 万次迭代），没有第三方依赖，也没有任何网络代码。

## 内置 ssh-agent（密钥不落盘）

设置 › 保险库 › “存入保险库…”（密钥页“更多”菜单里也有）可以把 **Ed25519 / ECDSA / RSA** 私钥复制进加密保险库（RSA 以 PKCS#8 格式保存）：之后由 PortVault 内置的 ssh-agent（本机 Unix 套接字，权限 600）把这些密钥提供给 ssh，`~/.ssh` 里不再需要明文私钥文件。默认保留原文件；导入面板里可以勾选“导入后把 ~/.ssh 里的原文件移到废纸篓（先备份）”，备份是原文件在 PortVault 备份目录里的一份副本。

- **怎么用**：在“新建主机”表单的“私钥”里选“保险库（agent 提供）”，托管 config 会写一行 `IdentityAgent` 指向 agent 套接字；你自己的 config 不动。
- **锁定即失效**：保险库锁定时 agent 不提供任何身份（ssh 回退到其他认证方式）；解锁后立即可用。正在运行的隧道不受锁定影响。
- **换机器迁移**：设置 › 保险库 › “导出保险库到文件…”/“从备份文件导入…”。导出的是整个加密保险库（数据 + 密钥 + 记住的口令，主密码保护），拷到新机器导入即可。

- **RSA 也支持**：RSA 私钥以 PKCS#8 格式存入保险库（含 CRT 参数），agent 用系统 Security.framework 签名（rsa-sha2-256/512）。FIDO/`sk-` 硬件密钥不适用，继续留在 `~/.ssh`。
- **签名前确认**（设置 › 保险库，默认关闭）：开启后，每次用保险库密钥签名都会弹窗询问；关闭则静默签名（与 ssh-agent 相同的边界）。
- **登录时启动**（设置 › 通用）：开机后 PortVault 自动运行，agent 套接字就绪，终端里的 ssh 直接可用。
- **终端集成**：IdentityAgent 已覆盖 config 里的主机；想让别的场景（如没写进 config 的临时连接）也用保险库密钥，把设置里给出的 `export SSH_AUTH_SOCK=…` 行加进 `~/.zshrc`。
- 安全边界：解锁期间私钥在内存中；本机同用户的进程可以向 agent 请求签名（与 ssh-agent / 1Password 相同的边界，可用“签名前确认”收紧）。
- **体检联动**：保险库锁定时，体检会提示“这些主机通过 PortVault 的 agent 认证，解锁后才能连接”。

## 快速开始

需要 macOS 14 或更高版本，以及 Xcode 或命令行工具（`xcode-select -p` 能输出路径即可）。

```bash
./scripts/build-app.sh        # 构建 build/PortVault.app（默认通用二进制 arm64 + x86_64）
open build/PortVault.app
```

只想构建本机架构（更快）时：`PORTVAULT_ARCHES=arm64 ./scripts/build-app.sh`。

也可以直接在 Finder 里双击 **`PortVault.command`**：首次运行（或源码有更新时）会自动构建，然后打开应用。

要放进“应用程序”：

```bash
scripts/install-app.sh        # 构建并复制到 /Applications（不可写时放到 ~/Applications）
```

应用是 ad-hoc 签名的：在自己这台 Mac 上可以直接运行。第一次打开如果系统提示无法验证开发者，在 Finder 里右键 PortVault → 打开即可。要把应用交给别人，需要先用 Developer ID 签名并公证。

### 只读自检

不开窗口，把本机 ssh 环境检查一遍并输出报告：

```bash
build/PortVault.app/Contents/MacOS/PortVault --check
```

```
PortVault 自检 · 2026年12月27日 8:32
ssh 目录     /tmp/portvault-fixture/ssh  700
config       /tmp/portvault-fixture/ssh/config  644 · 2 个文件（含 Include）
块           Host 13  ·  Match 1  ·  全局选项 2
主机         11 个可连接别名  ·  2 条通配规则  ·  3 台经 ProxyJump  ·  8 台显式指定 IdentityFile
known_hosts  9 条  ·  已哈希 4  ·  明文 5  ·  无法解析 0
密钥         5 把私钥  ·  1 个仅公钥
  demo_deploy  ED25519  OpenSSH  无口令  644  显式用于 3 台  默认用于 0 台
  …
ssh -G       11/11 个别名可解析（不建立连接）
体检         高 2 · 中 3 · 低 3 · 提示 4
```

这是用演示数据跑出来的结果（见下面的“用演示数据试试”）。`ssh -G` 只解析配置，不会连接任何主机。报告用应用当前的语言输出，加 `--language en` 可以看英文版。

### 用演示数据试试

不想拿真实的 `~/.ssh` 做实验，可以生成一套独立的演示数据：

```bash
scripts/make-fixture.sh
build/PortVault.app/Contents/MacOS/PortVault --ssh-dir /tmp/portvault-fixture/ssh --data-dir /tmp/portvault-fixture/data
```

演示数据里有跳板、`Include`、`Match`、通配规则、哈希的 known_hosts、带口令的密钥和三条隧道，上面的截图都来自它。

## 它读什么、写什么

| 路径 | 读 | 写 |
| --- | --- | --- |
| `~/.ssh/config` 及其 `Include` 的文件 | 是 | **从不改写**；唯一例外：新建主机时按你的确认在最前面加一行 `Include`（先备份） |
| `~/.ssh/config.d/portvault.conf` | 是 | 是：PortVault 管理的主机块（原子写入，权限 600，改前备份） |
| `~/.ssh/` 下的私钥、`.pub`、`-cert.pub` | 是（私钥只读开头） | 只在你明确操作时：生成、改口令、重命名、导入、生成 `.pub`、移到废纸篓 |
| `~/.ssh/known_hosts` | 是 | 只在“移除这条记录”时，先备份到 PortVault 的备份目录 |
| `/etc/ssh/ssh_known_hosts` | 是 | **从不** |
| ssh-agent | 列出身份 | 只在你点“加入 / 移出 ssh-agent”时 |
| `~/Library/Application Support/PortVault/store.json` | 是 | 是：设置、隧道定义、主机的标签 / 收藏 / 备注。权限 600，原子写入 |
| `~/Library/Application Support/PortVault/vault.bin` | 解锁后 | 是：加密存储的应用数据、记住的口令和保险库私钥（AES-256-GCM，权限 600，原子写入） |
| `~/Library/Application Support/PortVault/agent.sock` | ssh 连接它 | 只在你解锁且有保险库密钥时创建；锁定或退出即删除 |
| 钥匙串 `com.portvault.app.vault` | 仅在 Touch ID 解锁时 | 只在你开启 Touch ID 解锁时写入数据密钥 |
| 登录钥匙串 | — | 只在你点“加入 ssh-agent”时：由 `ssh-add --apple-use-keychain` 存入这把密钥的口令 |
| `~/Library/Application Support/PortVault/backups/` | — | known_hosts 与 config 的备份、store.json 加密前的副本、数据文件损坏时的副本；勾选“把原文件移到废纸篓”时，还有私钥原文件的副本 |
| 临时目录 `$TMPDIR/portvault-import-*`、`portvault-export-*` | — | 只在私钥存入 / 移出保险库的瞬间：一份未加密的私钥副本（权限 600），操作完成后立即删除；进程被强制退出时可能残留 |
| `~/Library/Preferences/com.portvault.app.plist` | 是 | PortVault 只在你切换语言时写一项 `AppleLanguages`（macOS 的“按应用语言”偏好），选回“跟随系统”时删除；窗口位置是 macOS 自己记在这里的 |

PortVault 没有沙盒化，因为它需要驱动系统 `ssh` 并按你的指令修改 `~/.ssh`。

## 快捷键

| 快捷键 | 作用 |
| --- | --- |
| `⌘1` … `⌘6` | 主机、密钥、生成密钥、Known Hosts、端口转发、安全体检 |
| `⌘N` | 新建隧道 |
| `⌥⌘N` | 新建主机 |
| `⇧⌘N` | 生成密钥 |
| `⌘R` | 重新扫描 `~/.ssh` |
| `⌘,` | 设置 |

`~/.ssh` 里的文件被其它程序改动后，界面会在一秒内自动刷新。

## 开发

```bash
swift build            # .build/debug/PortVault
swift test             # 单元测试 + 端到端测试（当前 82 个，14 个套件）
```

测试全部使用临时目录。其中 8 个端到端测试会启动一个一次性的 `sshd`，用真实的 `ssh` 跑通本地转发、SOCKS 转发、带口令的密钥、未知 host key 确认、取消口令输入、通过内置 agent 认证、端口被占用、服务器中断后的自动重连。测试进程退出时 sshd 和临时目录会被一并清理，不会碰 `~/.ssh`。

### 多语言

源码里的中文字面量就是查找键，英文表 `Sources/App/Resources/en.lproj/Localizable.strings` 按键给出译文；简体中文表是生成的恒等映射。所有要给用户看的文字都写成 `Localized.text("…")`，插值会变成 `%@`，英文的单复数用 `Localized.text("已移除 \(count, plural: true) 条记录")` 配合译文里的 `…#one` 变体。

```bash
python3 scripts/l10n.py extract   # 列出所有中文字面量和它们的键
python3 scripts/l10n.py sync      # 改过英文表后，重新生成 zh-Hans 表
python3 scripts/l10n.py check     # 有字面量没包 Localized.text、没译文、占位符对不上、两张表不一致都会报错
```

`swift test` 也会跑这个检查，并且用英文把核心模块的句子实际生成一遍：出现中文、或有句子没被测试触发过，测试就失败（少数几条在正常的 Mac 上造不出来的失败提示除外，测试里逐条列了原因）。

截图自检（开发用）：逐页截图后退出，不需要“屏幕录制”权限。

```bash
.build/debug/PortVault --snapshot /tmp/shots --ssh-dir /tmp/portvault-fixture/ssh --data-dir /tmp/portvault-fixture/data
.build/debug/PortVault --help            # 全部参数
```

### 目录结构

```
Package.swift                 Swift Package：PortVaultCore 库、PortVault 应用、portvault-askpass 辅助程序
Sources/PortVaultCore/         与界面无关的核心：config 解析、密钥、known_hosts、存储、隧道、askpass、体检
Sources/PortVaultCore/Localized.swift   文字查找：按当前语言从中英文表里取句子
Sources/PortVaultCore/TerminalApps.swift 已知终端的 bundle id
Sources/App/                  SwiftUI 界面（主机 / 密钥 / KnownHosts / 隧道 / 体检 / 设置 / 菜单栏）
Sources/App/Resources/        en.lproj（英文译文）、zh-Hans.lproj（生成的中文表）
Sources/AskPass/              portvault-askpass：把 ssh 的口令提示转交给应用的桥接程序
Tests/PortVaultCoreTests/      单元测试和端到端测试
scripts/build-app.sh          构建并组装 build/PortVault.app（图标、Info.plist、语言资源、签名；默认通用二进制）
scripts/install-app.sh        构建并安装到 /Applications
scripts/l10n.py               多语言表：提取 / 生成 / 检查
scripts/make-icon.swift       生成应用图标
scripts/make-fixture.sh       生成演示数据
PortVault.command              双击启动
```

## 已知限制

- **`~/.ssh/config` 不改写是有意的。** 新建主机写在独立文件（见“新建主机”）；其余内容请照常手动编辑 `~/.ssh/config`，PortVault 会在你保存后自动刷新。
- **切换语言后，菜单栏要到重新启动才完全跟上。** 窗口里的文字立即切换；文件、编辑、显示这些由 macOS 提供的菜单项在下次启动 PortVault 后切换（见“语言与外观”）。
- **保险库没有找回机制。** 忘记主密码只能重置保险库（应用数据清空，`~/.ssh` 不受影响）。锁定后正在运行的隧道继续工作，但菜单栏暂时不能切换隧道。
- **kitty、Alacritty、WezTerm 的启动方式还没有实测**，写它们的机器上没有装这三个终端；如果在你那里打不开，PortVault 会在启动失败时改用 Terminal.app。
- **强制退出或崩溃时，正在运行的 ssh 隧道不会被回收。** 正常退出（`⌘Q`）会停止全部隧道；如果 PortVault 被强制退出，隧道对应的 `ssh -N` 进程会继续运行，下次启动同一条隧道会提示“本地端口已被占用”。在活动监视器里结束对应的 `ssh` 即可。
- **adhoc 签名**，只保证在自己这台 Mac 上能运行；分发需要 Developer ID 签名和公证。
- **只识别 OpenSSH 的密钥格式和 `~/.ssh/config`**（含其中 `Include` 的文件）。PuTTY（`.ppk`）等其它格式不处理。
- 验证环境是 macOS 27.2（Apple Silicon）+ OpenSSH 10.5。最低系统版本设为 14.0，但没有在更老的系统上实测过。
- 没有导入已有 `ssh -N` 命令的功能；可以按需要再加。

## 许可证

MIT，见 [LICENSE](LICENSE)。
