#!/bin/bash
# Builds SSHVault.app and copies it into /Applications (or ~/Applications when that is
# not writable). An existing SSHVault.app there is replaced; anything else with that
# name stops the script.
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/build-app.sh
TARGET_DIR="/Applications"
if [ ! -w "$TARGET_DIR" ]; then TARGET_DIR="$HOME/Applications"; fi
TARGET="$TARGET_DIR/SSHVault.app"

if [ -e "$TARGET" ]; then
    EXISTING="$(defaults read "$TARGET/Contents/Info" CFBundleIdentifier 2>/dev/null || true)"
    if [ "$EXISTING" != "local.sshvault.client" ]; then
        echo "$TARGET 已存在，而且不是这个项目生成的应用，未覆盖。" >&2
        exit 1
    fi
    rm -rf "$TARGET"
fi

mkdir -p "$TARGET_DIR"
ditto build/SSHVault.app "$TARGET"
echo "✓ 已安装 $TARGET"
echo "  首次打开：如果系统提示无法验证开发者，请在 Finder 中右键 SSHVault → 打开。"
