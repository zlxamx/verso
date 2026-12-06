#!/bin/bash
# make dmg（S5-01）：release 编译 → 组装（正式 Bundle ID local.verso.reader）→ 签名 → hdiutil 出 dist/Verso-arm64.dmg。
# dmg 里放 Verso.app 和「应用程序」的替身，拖进去即可安装。本脚本不安装、不启动 App。
set -euo pipefail
cd "$(dirname "$0")/.."
unset VERSO_DEV_ID
Scripts/assemble-app.sh release >/dev/null
APP=build/release/Verso.app
strip -x "$APP/Contents/MacOS/Verso" 2>/dev/null || true
# strip 会破坏签名，重新签一次（与 assemble-app.sh 相同的证书选择）
IDENTITY="${VERSO_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | grep '"Apple Development:' | head -1 | awk '{print $2}')}"
codesign --force --sign "${IDENTITY:--}" --entitlements Config/Verso.entitlements --timestamp=none "$APP"
codesign --verify --deep --strict "$APP"
echo "架构：$(lipo -archs "$APP/Contents/MacOS/Verso")；Bundle ID：$(plutil -extract CFBundleIdentifier raw "$APP/Contents/Info.plist")；版本：$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"
STAGE=build/dmg
rm -rf "$STAGE" && mkdir -p "$STAGE" dist
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f dist/Verso-arm64.dmg
hdiutil create -quiet -volname Verso -srcfolder "$STAGE" -ov -format UDZO dist/Verso-arm64.dmg
rm -rf "$STAGE"
echo "dist/Verso-arm64.dmg：$(du -h dist/Verso-arm64.dmg | cut -f1)（$(stat -f%z dist/Verso-arm64.dmg) 字节）；App $(du -sh "$APP" | cut -f1)"
