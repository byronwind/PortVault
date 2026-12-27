#!/bin/bash
# Builds a throwaway ~/.ssh look-alike with demo data so PortVault can be tried out
# (or screenshot-tested) without touching the real files.
#
#   scripts/make-fixture.sh [目标目录]      默认 /tmp/portvault-fixture
#
# 启动： build/PortVault.app/Contents/MacOS/PortVault --ssh-dir <目录>/ssh --data-dir <目录>/data
set -euo pipefail

DEST="${1:-/tmp/portvault-fixture}"
SSH="$DEST/ssh"
DATA="$DEST/data"
rm -rf "$DEST"
mkdir -p "$SSH/conf.d" "$DATA"
chmod 700 "$SSH"

echo "生成演示密钥…"
ssh-keygen -q -t ed25519 -N '' -C 'user@demo.local' -f "$SSH/id_ed25519"
ssh-keygen -q -t rsa -b 4096 -N 'fixture-pass' -C 'demo-laptop' -f "$SSH/id_rsa"
ssh-keygen -q -t ed25519 -N '' -C 'ops@ci' -f "$SSH/demo_deploy"
chmod 644 "$SSH/demo_deploy"                     # 权限过宽，用来演示体检告警
ssh-keygen -q -t ecdsa -b 256 -N 'fixture-pass' -C 'staging' -f "$SSH/demo_ecdsa"
rm "$SSH/demo_ecdsa.pub"                          # 缺少 .pub
ssh-keygen -q -t ed25519 -N '' -C 'demo-old' -f "$SSH/demo_legacy"
touch -t 202501010000 "$SSH/demo_legacy"
cp "$SSH/id_ed25519.pub" "$SSH/friend_ed25519.pub"   # 只有一把公钥
ssh-keygen -q -t ed25519 -N '' -C 'ops@ci' -f "$SSH/demo_deploy-cert-source" >/dev/null 2>&1 || true
cp "$SSH/demo_deploy.pub" "$SSH/demo_deploy-cert.pub"
rm -f "$SSH/demo_deploy-cert-source" "$SSH/demo_deploy-cert-source.pub"

echo "生成演示 host key…"
HOSTKEYS="$(mktemp -d)"
for name in github demo-gitlab corp demo-nas staging prod ca revoked; do
    ssh-keygen -q -t ed25519 -N '' -C 'host@demo' -f "$HOSTKEYS/$name" >/dev/null
done
printf 'Host demo-printer\n    HostName 192.0.2.22\n    User pi\n' > "$SSH/conf.d/demo-printers.conf"

echo "写入 ssh config…"
cat > "$SSH/config" <<EOF
# ===== 全局默认 =====
AddKeysToAgent yes
UseKeychain yes

# ===== 生产环境 =====
# 所有生产主机都经 demo-gateway 跳板进入
Host demo-gateway
    HostName demo-gateway.corp.example.com
    User admin
    Port 2222
    IdentityFile $SSH/id_ed25519

Host demo-web-1
    HostName 192.0.2.11
    User ubuntu
    IdentityFile $SSH/demo_deploy
    ProxyJump demo-gateway

Host demo-web-2
    HostName 192.0.2.13
    User ubuntu
    IdentityFile $SSH/demo_deploy
    ProxyJump demo-gateway

# 数据库只读账号
Host demo-db
    HostName 192.0.2.10
    User reader
    IdentityFile $SSH/demo_deploy
    IdentityFile $SSH/ghost_key
    IdentitiesOnly yes
    ProxyJump demo-gateway

# ===== 预发 / 办公 =====
Host demo-staging
    HostName staging.corp.example.com
    User deploy
    IdentityFile $SSH/demo_ecdsa

Host demo-vps
    HostName 192.0.2.30
    User root
    Port 2200
    IdentityFile $SSH/id_rsa

# ===== 代码托管 =====
Host github
    HostName git.example.com
    User git
    IdentityFile $SSH/id_ed25519
    IdentitiesOnly yes

Host demo-gitlab
    HostName demo-gitlab.com
    User git
    IdentityFile $SSH/id_ed25519

# ===== 家庭实验室 =====
Host demo-nas
    HostName 192.0.2.21
    User admin
    Port 2222

Host demo-home
    HostName 192.0.2.20
    User root

Include conf.d/*.conf
Include conf.d/missing.conf

Host *.dev
    User demo
    User developer
    IdentityFile $SSH/id_ed25519

Match host 192.0.2.* user root
    StrictHostKeyChecking accept-new

Host *
    User demo
    ServerAliveInterval 60
    ServerAliveCountMax 3
    AddKeysToAgent yes
EOF
printf '# 旧的 config 备份，体检里会提示残留\nHost old\n' > "$SSH/config.bak"

echo "写入 known_hosts…"
PLAIN="$HOSTKEYS/plain"
{
    echo "git.example.com $(cat "$HOSTKEYS/github.pub")"
    echo "demo-gitlab.com $(cat "$HOSTKEYS/demo-gitlab.pub")"
    echo "demo-gateway.corp.example.com $(cat "$HOSTKEYS/corp.pub")"
    echo "@cert-authority *.corp.example.com $(cat "$HOSTKEYS/ca.pub")"
} > "$PLAIN"
HASHED="$HOSTKEYS/hashed"
{
    echo "192.0.2.11 $(cat "$HOSTKEYS/prod.pub")"
    echo "192.0.2.13 $(cat "$HOSTKEYS/prod.pub")"
    echo "staging.corp.example.com $(cat "$HOSTKEYS/staging.pub")"
    echo "[192.0.2.21]:2222 $(cat "$HOSTKEYS/demo-nas.pub")"
    echo "@revoked compromised.corp.example.com $(cat "$HOSTKEYS/revoked.pub")"
} > "$HASHED"
ssh-keygen -H -f "$HASHED" >/dev/null 2>&1
cat "$PLAIN" "$HASHED" > "$SSH/known_hosts"
chmod 600 "$SSH/known_hosts"
rm -rf "$HOSTKEYS"

echo "写入 PortVault 自己的数据（隧道、标签）…"
cat > "$DATA/store.json" <<EOF
{
  "version" : 1,
  "settings" : { "sshDirectory" : "", "configPath" : "", "terminalID" : "com.apple.Terminal", "language" : "system", "appearance" : "system", "stopTunnelsOnQuit" : true, "autoStartMarkedTunnels" : true, "confirmKnownHostsRemoval" : true, "confirmKeyTrash" : true },
  "tunnels" : [
    {
      "id" : "11111111-1111-4111-8111-111111111111",
      "name" : "生产数据库（只读）",
      "host" : "demo-db",
      "rules" : [ { "id" : "11111111-1111-4111-8111-111111111112", "kind" : "local", "bindAddress" : "127.0.0.1", "port" : 15432, "targetHost" : "192.0.2.10", "targetPort" : 5432 } ],
      "autoReconnect" : true, "keepaliveInterval" : 30, "exitOnForwardFailure" : true,
      "extraArguments" : "", "startAtLaunch" : true, "notes" : "经 demo-gateway 跳到生产库，只读账号"
    },
    {
      "id" : "22222222-2222-4222-8222-222222222222",
      "name" : "内网 SOCKS",
      "host" : "demo-gateway",
      "rules" : [ { "id" : "22222222-2222-4222-8222-222222222223", "kind" : "dynamic", "bindAddress" : "", "port" : 1080, "targetHost" : "localhost", "targetPort" : 80 } ],
      "autoReconnect" : true, "keepaliveInterval" : 30, "exitOnForwardFailure" : true,
      "extraArguments" : "-o ConnectTimeout=10", "startAtLaunch" : false, "notes" : ""
    },
    {
      "id" : "33333333-3333-4333-8333-333333333333",
      "name" : "NAS 反向代理",
      "host" : "demo-nas",
      "rules" : [ { "id" : "33333333-3333-4333-8333-333333333334", "kind" : "remote", "bindAddress" : "", "port" : 18080, "targetHost" : "localhost", "targetPort" : 8080 } ],
      "autoReconnect" : false, "keepaliveInterval" : 0, "exitOnForwardFailure" : true,
      "extraArguments" : "", "startAtLaunch" : false, "notes" : "让 NAS 访问 Mac 上的服务"
    }
  ],
  "hostMeta" : {
    "demo-web-1" : { "tags" : [ "prod", "web" ], "isFavorite" : true, "notes" : "前置 nginx，改配置前先 dpkg -l | grep nginx" },
    "demo-web-2" : { "tags" : [ "prod", "web" ], "isFavorite" : false, "notes" : "" },
    "demo-db" : { "tags" : [ "prod", "db" ], "isFavorite" : true, "notes" : "只读账号，每日凌晨 3 点维护" },
    "github" : { "tags" : [ "代码托管" ], "isFavorite" : true, "notes" : "" },
    "demo-nas" : { "tags" : [ "demo-home" ], "isFavorite" : true, "notes" : "OMV，SMB 端口 445" },
    "demo-staging" : { "tags" : [ "staging" ], "isFavorite" : false, "notes" : "" }
  }
}
EOF
chmod 600 "$DATA/store.json"

echo "演示数据已生成：$DEST"
echo "  ssh 目录: $SSH"
echo "  数据目录: $DATA"
