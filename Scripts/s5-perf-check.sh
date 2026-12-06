#!/bin/bash
# S5-06（自动部分）：正式包在迁移副本（.local/s5/data）上的启动时间和内存。不读钥匙串、不定时刷新（smoke 模式）。
# 启动：从执行程序到文章列表上屏（smoke-idle 日志的时间戳），连续 5 次（第一次之后磁盘缓存是热的）。
# 内存：依次打开 20 篇文章后的 phys_footprint（与 footprint / 活动监视器一致）；另用 footprint 命令核对一次。
set -euo pipefail
cd "$(dirname "$0")/.."
APP=build/release/Verso.app/Contents/MacOS/Verso
DIR="$PWD/.local/s5/data"
[ -f "$DIR/rss.db" ] || { echo "先跑 Scripts/s5-migrate-check.sh"; exit 2; }
for i in 1 2 3 4 5; do
  : > "$DIR/logs/verso.log"
  T0=$(python3 -c 'import time; print(time.time())')
  VERSO_DATA_DIR="$DIR" VERSO_NO_KEYCHAIN=1 VERSO_SMOKE="$PWD/build/s5-perf.png" VERSO_SMOKE_IDLE=1 "$APP" > /dev/null 2>&1
  grep -o '"msg":"smoke-idle[^"]*' "$DIR/logs/verso.log" | sed -E "s/.*进程启动后 ([0-9]+) ms，首次列表上屏 ([0-9-]+) ms.*/第 $i 次：进程启动到列表上屏 \2 ms/"
done
IDS=$(sqlite3 "$DIR/rss.db" "SELECT id FROM articles ORDER BY published_at DESC LIMIT 20" | paste -sd, -)
: > "$DIR/logs/verso.log"
WK_BEFORE=$(pgrep -f "com.apple.WebKit\.(WebContent|GPU|Networking)" | sort)
VERSO_DATA_DIR="$DIR" VERSO_NO_KEYCHAIN=1 VERSO_SMOKE="$PWD/build/s5-perf.png" VERSO_SMOKE_OPEN_IDS="$IDS" VERSO_SMOKE_ANY=1 VERSO_SMOKE_HOLD=8 "$APP" > /dev/null 2>&1 &
PID=$!
for _ in $(seq 1 120); do grep -q "smoke 内存" "$DIR/logs/verso.log" 2>/dev/null && break; sleep 0.5; done
grep -o '"msg":"smoke 内存[^"]*' "$DIR/logs/verso.log" | cut -c8-
# 本次启动新出现的 WebKit 进程（WebContent / GPU / Networking）算作这个 App 的
NEW=$(comm -13 <(echo "$WK_BEFORE") <(pgrep -f "com.apple.WebKit\.(WebContent|GPU|Networking)" | sort))
mb() { footprint -p "$1" 2>/dev/null | grep -m1 -o 'Footprint: [0-9.]* [KMG]B' | awk '{v=$2; if($3=="KB")v/=1024; if($3=="GB")v*=1024; printf "%.0f", v}'; }
TOTAL=$(mb $PID); echo "App 进程 $PID：$TOTAL MB"
for p in $NEW; do
  n=$(ps -o comm= -p $p | sed 's#.*/##'); m=$(mb $p); echo "  $n $p：$m MB"; TOTAL=$((TOTAL + m))
done
echo "合计（App + WebKit 子进程）：$TOTAL MB"
wait $PID || true
