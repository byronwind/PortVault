#!/bin/bash
# 双击即可：需要时先构建 build/PortVault.app，然后打开它。
cd "$(dirname "$0")" || exit 1
APP="build/PortVault.app"

needs_build() {
    [ ! -x "$APP/Contents/MacOS/PortVault" ] && return 0
    # Any source newer than the bundle means the bundle is stale.
    [ -n "$(find Sources Package.swift scripts -type f -newer "$APP/Contents/Info.plist" -print -quit 2>/dev/null)" ]
}

if needs_build; then
    echo "首次运行或源码有更新，正在构建 PortVault.app（约一两分钟）…"
    if ! scripts/build-app.sh; then
        echo
        echo "构建失败。请确认已安装 Xcode 或命令行工具（xcode-select -p）。"
        read -r -p "按回车键关闭此窗口。"
        exit 1
    fi
fi

open "$APP"
