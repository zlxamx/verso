#!/bin/bash
# make smoke-fulltext：用 .local/rss.db 的表结构建一个只有一篇文章的临时库，文章网页和 DeepSeek 都由本地脚本模拟
set -euo pipefail
cd "$(dirname "$0")/.."
[ -f .local/rss.db ] || Scripts/copy-db.sh
DIR=.local/smoke-fulltext
PORT=8767
rm -rf "$DIR" && mkdir -p "$DIR"
sqlite3 -readonly .local/rss.db .schema | grep -v sqlite_sequence | sqlite3 "$DIR/rss.db"
NOW=$(($(date +%s) * 1000))
BODY=$(python3 Scripts/mock-deepseek.py --rss-body)
sqlite3 "$DIR/rss.db" "
  PRAGMA user_version = $(sqlite3 -readonly .local/rss.db 'PRAGMA user_version');
  INSERT INTO feeds (id, title, feed_url, always_full_text, created_at) VALUES (1, 'Smoke', 'http://127.0.0.1:$PORT/feed', 1, $NOW);
  INSERT INTO articles (id, feed_id, guid, title, url, content_html, word_count, published_at, fetched_at)
    VALUES (1, 1, 'g', 'Smoke article', 'http://127.0.0.1:$PORT/post', '$BODY', 2000, $NOW, $NOW);"
python3 Scripts/mock-deepseek.py $PORT & PID=$!
trap 'kill $PID' EXIT
sleep 0.5
VERSO_DB="$PWD/$DIR/rss.db" VERSO_SMOKE="$PWD/build/smoke-fulltext.png" VERSO_SMOKE_ARTICLE=1 VERSO_SMOKE_FULLTEXT=1 \
  VERSO_MOCK_DEEPSEEK=http://127.0.0.1:$PORT build/debug/Verso.app/Contents/MacOS/Verso
