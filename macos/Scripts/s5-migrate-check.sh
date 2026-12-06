#!/bin/bash
# S5-02 迁移演练（只用 .local/ 里的库副本，不碰正在使用的库、不读钥匙串）：
# 1. 把 .local/rss.db（Electron 版 v2 库的副本）复制到临时数据目录 .local/s5/data/rss.db
# 2. 记下各项计数 → 用正式包（build/release/Verso.app，Bundle ID local.verso.reader）以 VERSO_DATA_DIR 首次启动，列表上屏后退出
# 3. 检查生成了 backups/rss.db.pre-swift.bak，迁移后的库和备份的计数都与迁移前完全相同
# 4. 再用 Electron 版自己的 openDb 打开迁移后的库读写一次（S5-07 的自动部分）
set -euo pipefail
cd "$(dirname "$0")/.."
APP=build/release/Verso.app
[ -d "$APP" ] || { echo "先 make dmg"; exit 2; }
[ "$(plutil -extract CFBundleIdentifier raw "$APP/Contents/Info.plist")" = "local.verso.reader" ] || { echo "不是正式包"; exit 2; }
SRC=.local/rss.db
DIR="$PWD/.local/s5/data"
rm -rf "$DIR" && mkdir -p "$DIR"
sqlite3 "$SRC" ".backup .local/s5/data/rss.db"

counts() {
  sqlite3 "$1" "
    SELECT 'feeds', COUNT(*) FROM feeds UNION ALL
    SELECT 'folders', COUNT(*) FROM folders UNION ALL
    SELECT 'articles', COUNT(*) FROM articles UNION ALL
    SELECT 'read', COUNT(*) FROM articles WHERE is_read = 1 UNION ALL
    SELECT 'starred', COUNT(*) FROM articles WHERE is_starred = 1 UNION ALL
    SELECT 'article_bodies', COUNT(*) FROM article_bodies UNION ALL
    SELECT 'translations', COUNT(*) FROM translations UNION ALL
    SELECT 'translated_articles', COUNT(*) FROM articles WHERE translation_state != 'none' UNION ALL
    SELECT 'usage_log', COUNT(*) FROM usage_log UNION ALL
    SELECT 'settings_app', COUNT(*) FROM settings WHERE key = 'app' UNION ALL
    SELECT 'apiKeyEncrypted', COUNT(*) FROM settings WHERE key = 'apiKeyEncrypted';"
}

BEFORE="$(counts "$DIR/rss.db")"
echo "迁移前 user_version=$(sqlite3 "$DIR/rss.db" 'PRAGMA user_version')"
echo "$BEFORE" | tr '\n' ' '; echo
T0=$(python3 -c 'import time; print(time.time())')
VERSO_DATA_DIR="$DIR" VERSO_NO_KEYCHAIN=1 VERSO_SMOKE="$PWD/build/s5-migrate.png" VERSO_SMOKE_IDLE=1 \
  "$APP/Contents/MacOS/Verso" > .local/s5/migrate.log 2>&1
echo "首次启动用时 $(python3 -c "import time; print(round(time.time() - $T0, 2))") 秒（含列表上屏）"
grep -o '"msg":"[^"]*' .local/s5/migrate.log | cut -c8- | grep -E "启动|备份|smoke-idle" || true

BAK="$DIR/backups/rss.db.pre-swift.bak"
[ -f "$BAK" ] || { echo "✗ 没有生成备份"; exit 1; }
AFTER="$(counts "$DIR/rss.db")"
BACKUP="$(counts "$BAK")"
echo "迁移后 user_version=$(sqlite3 "$DIR/rss.db" 'PRAGMA user_version')，integrity=$(sqlite3 "$DIR/rss.db" 'PRAGMA integrity_check')；备份 user_version=$(sqlite3 "$BAK" 'PRAGMA user_version')"
FAIL=0
[ "$BEFORE" = "$AFTER" ] && echo "✓ 迁移后计数与迁移前完全相同" || { echo "✗ 迁移后计数不同"; diff <(echo "$BEFORE") <(echo "$AFTER") || true; FAIL=1; }
[ "$BEFORE" = "$BACKUP" ] && echo "✓ 备份计数与迁移前完全相同" || { echo "✗ 备份计数不同"; FAIL=1; }

# 第二次启动：不再备份（备份文件不变）
SUM1=$(shasum "$BAK" | cut -d' ' -f1)
VERSO_DATA_DIR="$DIR" VERSO_NO_KEYCHAIN=1 VERSO_SMOKE="$PWD/build/s5-migrate.png" VERSO_SMOKE_IDLE=1 "$APP/Contents/MacOS/Verso" > /dev/null 2>&1
[ "$SUM1" = "$(shasum "$BAK" | cut -d' ' -f1)" ] && echo "✓ 第二次启动没有覆盖备份" || { echo "✗ 备份被覆盖"; FAIL=1; }

echo "--- Electron 版打开迁移后的库（S5-07 自动部分）"
cp "$DIR/rss.db" .local/s5/electron-check.db
node Scripts/electron-open-check.mjs .local/s5/electron-check.db | tail -1
exit $FAIL
