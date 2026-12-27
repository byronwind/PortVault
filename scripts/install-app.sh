#!/bin/bash
# Builds PortVault.app and copies it into /Applications (or ~/Applications when that is
# not writable). An existing PortVault.app there is replaced; anything else with that
# name stops the script.
#
#   PORTVAULT_INSTALL_DIR=/some/folder scripts/install-app.sh   安装到其它位置
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/build-app.sh
IDENTIFIER="com.portvault.app"
DEFAULT_DIR="/Applications"
if [ ! -w "$DEFAULT_DIR" ]; then DEFAULT_DIR="$HOME/Applications"; fi
INSTALL_DIR="${PORTVAULT_INSTALL_DIR:-$DEFAULT_DIR}"
TARGET="$INSTALL_DIR/PortVault.app"

if [ -e "$TARGET" ]; then
    EXISTING="$(defaults read "$TARGET/Contents/Info" CFBundleIdentifier 2>/dev/null || true)"
    if [ "$EXISTING" != "$IDENTIFIER" ]; then
        echo "$TARGET 已存在，而且不是这个项目生成的应用，未覆盖。" >&2
        exit 1
    fi
    rm -rf "$TARGET"
fi

mkdir -p "$INSTALL_DIR"
ditto build/PortVault.app "$TARGET"
echo "✓ 已安装 $TARGET"
echo "  首次打开：如果系统提示无法验证开发者，请在 Finder 中右键 PortVault → 打开。"
