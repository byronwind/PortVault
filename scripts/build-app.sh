#!/bin/bash
# Builds the release binaries and assembles build/PortVault.app.
#
#   scripts/build-app.sh                 发布配置
#   PORTVAULT_CONFIGURATION=debug scripts/build-app.sh
#
# The bundle is ad-hoc signed: it runs on this Mac, but it is not notarized. Handing the
# app to other people requires a Developer ID signature (see README).
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${PORTVAULT_VERSION:-1.0.0}"
BUILD_NUMBER="${PORTVAULT_BUILD:-1}"
CONFIGURATION="${PORTVAULT_CONFIGURATION:-release}"
IDENTIFIER="com.portvault.app"
APP="build/PortVault.app"

echo "▶ swift build -c $CONFIGURATION"
# Only the last --product flag is honoured, so build them one at a time.
for product in PortVault portvault-askpass; do
    swift build -c "$CONFIGURATION" --product "$product"
done
BIN_DIR="$(swift build -c "$CONFIGURATION" --show-bin-path)"
for binary in PortVault portvault-askpass; do
    [ -x "$BIN_DIR/$binary" ] || { echo "缺少 $BIN_DIR/$binary" >&2; exit 1; }
done

echo "▶ 生成图标"
rm -rf build/AppIcon.iconset build/AppIcon.icns
swift scripts/make-icon.swift build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
rm -rf build/AppIcon.iconset

echo "▶ 组装 $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/PortVault" "$BIN_DIR/portvault-askpass" "$APP/Contents/MacOS/"
chmod 755 "$APP/Contents/MacOS/PortVault" "$APP/Contents/MacOS/portvault-askpass"
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# zh-Hans is the source language, en the translation; see scripts/l10n.py.
cp -R Sources/App/Resources/en.lproj Sources/App/Resources/zh-Hans.lproj "$APP/Contents/Resources/"
cp README.md "$APP/Contents/Resources/README.md"
printf 'APPL?????' > "$APP/Contents/PkgInfo"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh-Hans</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>zh-Hans</string>
        <string>en</string>
    </array>
    <key>CFBundleName</key>
    <string>PortVault</string>
    <key>CFBundleDisplayName</key>
    <string>PortVault</string>
    <key>CFBundleIdentifier</key>
    <string>$IDENTIFIER</string>
    <key>CFBundleExecutable</key>
    <string>PortVault</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.developer-tools</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAppleEventsUsageDescription</key>
    <string>PortVault uses Apple Events to have iTerm2 open new SSH sessions.</string>
    <key>NSHumanReadableCopyright</key>
    <string>Local tool · Data stays on this Mac · ssh config is read-only</string>
</dict>
</plist>
EOF

echo "▶ ad-hoc 签名"
codesign --force --sign - --identifier "$IDENTIFIER" "$APP"
codesign --verify --strict --verbose=2 "$APP" 2>&1 | tail -1
plutil -lint "$APP/Contents/Info.plist"

echo "✓ 已生成 $PWD/$APP"
