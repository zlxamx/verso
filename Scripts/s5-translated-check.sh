#!/bin/bash
# S5-03：在迁移演练后的副本（.local/s5/data，先跑 s5-migrate-check.sh）上随机打开 10 篇 Electron 版翻过的文章：
# 译文直接显示、没有网络请求（DeepSeek 地址指向不存在的端口 127.0.0.1:9，任何请求都会失败并进日志）。
set -euo pipefail
cd "$(dirname "$0")/.."
APP=build/release/Verso.app
DIR="$PWD/.local/s5/data"
[ -f "$DIR/rss.db" ] || { echo "先跑 Scripts/s5-migrate-check.sh"; exit 2; }
IDS=$(sqlite3 "$DIR/rss.db" "SELECT id FROM articles WHERE translation_state = 'done' ORDER BY random() LIMIT 10" | paste -sd, -)
echo "文章：$IDS"
: > "$DIR/logs/verso.log"
VERSO_DATA_DIR="$DIR" VERSO_MOCK_DEEPSEEK=http://127.0.0.1:9 VERSO_SMOKE="$PWD/build/s5-translated.png" VERSO_SMOKE_OPEN_IDS="$IDS" \
  "$APP/Contents/MacOS/Verso" > .local/s5/translated.log 2>&1 && RC=0 || RC=$?
grep -o '"msg":"[^"]*' .local/s5/translated.log | cut -c8- | grep "smoke 检查" || true
REQ=$(grep -cE "翻译批次出错|标题批量翻译失败|段落翻译失败|翻译状态 article=[0-9]+ running" "$DIR/logs/verso.log" || true)
echo "翻译请求 / 出错日志：$REQ 条（期望 0）"
[ "$RC" = 0 ] && [ "$REQ" = 0 ]
