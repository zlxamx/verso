#!/bin/bash
# 把正在用的库做一份一致的副本到 macos/.local/（用 SQLite 在线备份，只读打开源库，会合并 WAL）。
# 之后所有开发和测试只碰副本。绝不写正在使用的库。
set -euo pipefail
cd "$(dirname "$0")/.."
SRC="$HOME/Library/Application Support/Verso/rss.db"
mkdir -p .local
rm -f .local/rss.db .local/rss.db-wal .local/rss.db-shm
sqlite3 "file:$SRC?mode=ro" ".backup .local/rss.db"
echo "已复制：$(sqlite3 .local/rss.db 'select count(*) from articles') 篇文章 → .local/rss.db"
