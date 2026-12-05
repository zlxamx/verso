#!/bin/bash
# 组装 build/<config>/Verso.app：可执行文件 + Info.plist + Contents/Resources，然后签名。
# 资源一律拷进 Contents/Resources，代码用 Bundle.main 查找（不用 SwiftPM 的 Bundle.module）。
set -euo pipefail
CONFIG="${1:-debug}"
cd "$(dirname "$0")/.."
swift build -c "$CONFIG" --product VersoApp
BIN="$(swift build -c "$CONFIG" --product VersoApp --show-bin-path)/VersoApp"
APP="build/$CONFIG/Verso.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/reader"
cp "$BIN" "$APP/Contents/MacOS/Verso"
cp Config/Info.plist "$APP/Contents/Info.plist"
# 开发构建用单独的 Bundle ID：Electron 版（local.verso.reader）开着时，同 ID 的新进程完不成启动登记，一个窗口都不出（S0 实测）。
# 正式包（make dmg，S5）仍用 local.verso.reader。Keychain 条目的 service 写死在代码里，不受 Bundle ID 影响。
if [ "$CONFIG" = "debug" ] || [ -n "${VERSO_DEV_ID:-}" ]; then
  plutil -replace CFBundleIdentifier -string local.verso.reader.dev "$APP/Contents/Info.plist"
  plutil -replace CFBundleName -string "Verso Dev" "$APP/Contents/Info.plist"
fi
cp Sources/VersoDOM/Resources/dom-worker.js "$APP/Contents/Resources/"
cp Sources/VersoApp/Resources/reader/* "$APP/Contents/Resources/reader/"

# 签名身份：VERSO_SIGN_IDENTITY 可覆盖；默认优先用钥匙串里的 Apple Development 证书（有 Team ID，
# 钥匙串按 Team ID 记住授权，重编后读 Key 不再弹框，见 CLAUDE.md 坑 13），其次自建的 Verso Local Dev，最后 ad-hoc。
# 按证书 SHA-1 选，不把证书名（含邮箱）写进仓库。
IDENTITIES="$(security find-identity -v -p codesigning)"
IDENTITY="${VERSO_SIGN_IDENTITY:-}"
if [ -z "${IDENTITY}" ]; then
  IDENTITY="$(echo "${IDENTITIES}" | grep '"Apple Development:' | head -1 | awk '{print $2}')"
fi
if [ -z "${IDENTITY}" ] && echo "${IDENTITIES}" | grep -q '"Verso Local Dev"'; then
  IDENTITY="Verso Local Dev"
fi
if [ -n "${IDENTITY}" ]; then
  codesign --force --sign "${IDENTITY}" --entitlements Config/Verso.entitlements --timestamp=none "$APP"
else
  echo "⚠︎ 没有可用的签名证书，改用 ad-hoc 签名（钥匙串会在每次重编后弹框）。先运行 make setup-cert。" >&2
  codesign --force --sign - --entitlements Config/Verso.entitlements "$APP"
fi
echo "$APP"
