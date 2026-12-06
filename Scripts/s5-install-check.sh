#!/bin/bash
# S5-05（自动部分）：不装进 /Applications，装到 .local/s5/install/；直接执行包里的程序并用环境变量把数据目录指向
# .local/s5/data 副本、不读钥匙串。不用 open --env 经 LaunchServices 启动：实测环境变量没有传到 App，
# 而正式包没有 VERSO_DATA_DIR 时会打开正在使用的库——太危险。「脱离终端启动」留给用户核对。
# 1. 装 A 版 → 启动（打开第一篇，标为已读）→ 记计数  2. 用 B 版（Build 号 +1）覆盖安装 → 启动 → 计数不变、备份没被覆盖、版本号变了
set -euo pipefail
cd "$(dirname "$0")/.."
DIR="$PWD/.local/s5/data"
INST="$PWD/.local/s5/install"
[ -f "$DIR/rss.db" ] || { echo "先跑 Scripts/s5-migrate-check.sh"; exit 2; }
rm -rf "$INST" && mkdir -p "$INST"
counts() { sqlite3 "$DIR/rss.db" "SELECT COUNT(*), SUM(is_read), SUM(is_starred) FROM articles; SELECT COUNT(*) FROM feeds; SELECT COUNT(*) FROM translations;" | paste -sd' ' -; }
launch() {
  env VERSO_DATA_DIR="$DIR" VERSO_NO_KEYCHAIN=1 VERSO_SMOKE="$PWD/build/s5-install.png" $1 "$INST/Verso.app/Contents/MacOS/Verso" > /dev/null 2>&1
}
BAK="$DIR/backups/rss.db.pre-swift.bak"
SUM=$(shasum "$BAK" | cut -d' ' -f1)

cp -R build/release/Verso.app "$INST/"
launch ""
A=$(counts)
echo "A 版 $(plutil -extract CFBundleVersion raw "$INST/Verso.app/Contents/Info.plist")：$A"
grep -o '"msg":"启动：[^"]*' "$DIR/logs/verso.log" | tail -1 | cut -c8-80

# B 版：Build 号 +1，重新签名后整个替换（等同拖进「应用程序」选「替换」）
rm -rf build/s5-B && cp -R build/release/Verso.app build/s5-B.app
NEXT=$(( $(plutil -extract CFBundleVersion raw build/s5-B.app/Contents/Info.plist) + 1 ))
plutil -replace CFBundleVersion -string "$NEXT" build/s5-B.app/Contents/Info.plist
IDENTITY="$(security find-identity -v -p codesigning | grep '"Apple Development:' | head -1 | awk '{print $2}')"
codesign --force --sign "${IDENTITY:--}" --entitlements Config/Verso.entitlements --timestamp=none build/s5-B.app 2>/dev/null
rm -rf "$INST/Verso.app" && cp -R build/s5-B.app "$INST/Verso.app" && rm -rf build/s5-B.app
launch "VERSO_SMOKE_IDLE=1"
B=$(counts)
echo "B 版 $(plutil -extract CFBundleVersion raw "$INST/Verso.app/Contents/Info.plist")：$B"
grep -o '"msg":"启动：[^"]*' "$DIR/logs/verso.log" | tail -1 | cut -c8-80
FAIL=0
[ "$A" = "$B" ] && echo "✓ 覆盖安装后数据不变" || { echo "✗ 数据变了"; FAIL=1; }
[ "$SUM" = "$(shasum "$BAK" | cut -d' ' -f1)" ] && echo "✓ 备份没被覆盖" || { echo "✗ 备份被覆盖"; FAIL=1; }
SHORT_VER="$(plutil -extract CFBundleShortVersionString raw "$INST/Verso.app/Contents/Info.plist")"
grep -q "启动：版本 ${SHORT_VER}（$NEXT）" "$DIR/logs/verso.log" && echo "✓ 新版本（Build $NEXT）启动并打开了同一个库" || { echo "✗ 新版本没启动"; FAIL=1; }
rm -rf "$INST"
exit $FAIL
