#!/bin/bash
# make dmg（S5-01）：release 编译 → 组装（正式 Bundle ID local.verso.reader）→ 签名 → 产出 dist/Verso-arm64.dmg、dist/Verso-arm64.zip 和 dist/SHA256SUMS.txt。
# dmg 给手动拖进「应用程序」安装；zip + SHA256SUMS.txt 给应用内一键更新使用。本脚本不安装、不启动 App。
set -euo pipefail
cd "$(dirname "$0")/.."
unset VERSO_DEV_ID
# 关于页的「更新了什么」随包带上，第一行必须是这次的版本号
VERSION="$(plutil -extract CFBundleShortVersionString raw Config/Info.plist)"
[ "$(head -1 Sources/VersoApp/Resources/whats-new.md)" = "# $VERSION" ] || { echo "✗ Sources/VersoApp/Resources/whats-new.md 还不是 $VERSION 的更新说明" >&2; exit 1; }
# 公开的安装包用自建证书「Verso Local Dev」：Apple Development 证书的名字里有邮箱，会随安装包发出去。没有这张证书（别人从源码构建）时用 ad-hoc
IDENTITY="${VERSO_SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
  security find-identity -v -p codesigning | grep -q '"Verso Local Dev"' && IDENTITY="Verso Local Dev" || IDENTITY="-"
fi
export VERSO_SIGN_IDENTITY="$IDENTITY"
Scripts/assemble-app.sh release >/dev/null
APP=build/release/Verso.app
strip -x "$APP/Contents/MacOS/Verso" 2>/dev/null || true
# strip 会破坏签名，重新签一次
codesign --force --sign "$IDENTITY" --entitlements Config/Verso.entitlements --timestamp=none "$APP"
codesign --verify --deep --strict "$APP"
if codesign -dvv "$APP" 2>&1 | grep '^Authority=' | grep -q '@'; then echo "✗ 签名证书名里有邮箱，不能用来发布" >&2; exit 1; fi
echo "架构：$(lipo -archs "$APP/Contents/MacOS/Verso")；Bundle ID：$(plutil -extract CFBundleIdentifier raw "$APP/Contents/Info.plist")；版本：$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")（$(plutil -extract CFBundleVersion raw "$APP/Contents/Info.plist")）"
STAGE=build/dmg
rm -rf "$STAGE" && mkdir -p "$STAGE" dist
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f dist/Verso-arm64.dmg dist/Verso-arm64.zip dist/SHA256SUMS.txt
hdiutil create -quiet -volname Verso -srcfolder "$STAGE" -ov -format UDZO dist/Verso-arm64.dmg
rm -rf "$STAGE"
ditto -c -k --sequesterRsrc --keepParent "$APP" dist/Verso-arm64.zip
(cd dist && shasum -a 256 Verso-arm64.zip Verso-arm64.dmg > SHA256SUMS.txt)
echo "dist/Verso-arm64.dmg：$(du -h dist/Verso-arm64.dmg | cut -f1)（$(stat -f%z dist/Verso-arm64.dmg) 字节）；dist/Verso-arm64.zip：$(du -h dist/Verso-arm64.zip | cut -f1)；App $(du -sh "$APP" | cut -f1)"
