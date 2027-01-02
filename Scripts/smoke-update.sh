#!/bin/bash
# make smoke-update：应用内更新走一遍（要先有 build/debug/Verso.app）。全部在 .local/smoke-update/ 里，不碰装好的 Verso、真实库和它的更新缓存。
# ONLINE=1 再加一次真的去 GitHub 检查和下载（不安装），并核对线上的包和装好的 Verso 是不是同一张证书签的。
set -euo pipefail
cd "$(dirname "$0")/.."
D="$PWD/.local/smoke-update"; SHOTS="$PWD/build/smoke-update"; PORT=8773; TO=99.0.0
rm -rf "$D" "$SHOTS"; mkdir -p "$D/web" "$SHOTS"
[ -f .local/rss.db ] || Scripts/copy-db.sh
CERT="Verso Local Dev"; OTHER="$(security find-identity -v -p codesigning | grep '"Apple Development:' | head -1 | awk '{print $2}')"
make_app() { # 目录 版本 证书
  mkdir -p "$1"; rm -rf "$1/Verso.app"; cp -R build/debug/Verso.app "$1/Verso.app"
  plutil -replace CFBundleShortVersionString -string "$2" "$1/Verso.app/Contents/Info.plist"
  codesign --force --sign "$3" --entitlements Config/Verso.entitlements --timestamp=none "$1/Verso.app" 2>/dev/null
}
release() { # 证书
  make_app "$D/new" "$TO" "$1"
  rm -f "$D/web/"*; ditto -c -k --sequesterRsrc --keepParent "$D/new/Verso.app" "$D/web/Verso-arm64.zip"
  (cd "$D/web" && shasum -a 256 Verso-arm64.zip > SHA256SUMS.txt)
  python3 - "$D/web" "$PORT" "$TO" <<'P'
import json,os,sys
d,port,v=sys.argv[1:]; u=f"http://127.0.0.1:{port}/"
json.dump({"tag_name":"v"+v,"name":"自查用的新版本","body":"- 只在自查时出现","html_url":u,"published_at":"2027-01-02T00:00:00Z",
 "assets":[{"name":n,"size":os.path.getsize(f"{d}/{n}"),"browser_download_url":u+n} for n in ("Verso-arm64.zip","SHA256SUMS.txt")]},open(d+"/latest.json","w"))
P
}
run() { # 方式 旧版本号
  sqlite3 .local/rss.db ".backup .local/smoke-update/rss.db"; sqlite3 "$D/rss.db" "select 1" >/dev/null; rm -f "$D/result"
  VERSO_DB="$D/rss.db" VERSO_SMOKE="$SHOTS/end.png" VERSO_NO_KEYCHAIN=1 VERSO_UPDATE_CACHE="$D/cache" VERSO_SMOKE_UPDATE="$D/result" \
    VERSO_SMOKE_UPDATE_MODE="$1" VERSO_SMOKE_UPDATE_TO="$TO" VERSO_SMOKE_UPDATE_SHOTS="$SHOTS" "${@:2}" "$D/app/Verso.app/Contents/MacOS/Verso"
}
version() { plutil -extract CFBundleShortVersionString raw "$D/app/Verso.app/Contents/Info.plist"; }
python3 -m http.server $PORT --bind 127.0.0.1 -d "$D/web" >/dev/null 2>&1 & SERVER=$!
trap 'kill $SERVER 2>/dev/null || true' EXIT
sleep 0.5

echo "== 同一张证书：装好并重启"
make_app "$D/app" 0.1.0 "$CERT"; release "$CERT"
run install env VERSO_UPDATE_URL="http://127.0.0.1:$PORT/latest.json"
for _ in $(seq 100); do [ -f "$D/result" ] && break; sleep 0.2; done
[ -f "$D/result" ] || { echo "✗ 新版本没有启动"; exit 1; }
cat "$D/result"; [ "$(version)" = "$TO" ] || { echo "✗ 没有换成新版本"; exit 1; }
codesign --verify --deep --strict "$D/app/Verso.app"
[ -z "$(ls "$D/app" | grep -v '^Verso.app$' || true)" ] || { echo "✗ 留下了旧版本的备份"; ls "$D/app"; exit 1; }
[ -z "$(find "$D/cache" -name '*.zip' -o -name 'staging-*' 2>/dev/null)" ] || { echo "✗ 安装包没有清理"; exit 1; }
echo "✓ 换好、重启、清理"

if [ -n "$OTHER" ]; then
  echo "== 别的证书签的：拒绝"
  make_app "$D/app" 0.1.0 "$CERT"; release "$OTHER"
  run reject env VERSO_UPDATE_URL="http://127.0.0.1:$PORT/latest.json"
  [ "$(version)" = 0.1.0 ] || { echo "✗ 旧版本被换掉了"; exit 1; }
  echo "✓ 拒绝了，旧版本还在"
fi

if [ -n "${ONLINE:-}" ]; then
  echo "== 线上的最新版：检查、下载、校验"
  make_app "$D/app" 0.1.0 "$CERT"
  run online env
  ZIP="$(find "$D/cache" -name '*.zip' | head -1)"; mkdir -p "$D/online"; ditto -xk "$ZIP" "$D/online"
  echo "下载到 $(plutil -extract CFBundleShortVersionString raw "$D/online/Verso.app/Contents/Info.plist")"
  REQ="$(codesign -d -r- "$D/app/Verso.app" 2>/dev/null | sed -n 's/^.*designated => //p' | sed 's/local.verso.reader.dev/local.verso.reader/')"
  codesign --verify --deep --strict -R="$REQ" "$D/online/Verso.app" && echo "✓ 和这张证书对得上"
fi
