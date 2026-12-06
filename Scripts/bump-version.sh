#!/bin/bash
# 按 SemVer 2.0 更新 Config/Info.plist 的 CFBundleShortVersionString，并让 CFBundleVersion 单调 +1。
# 用法：make bump V=0.5.0（或 Scripts/bump-version.sh 0.5.0）
set -euo pipefail
cd "$(dirname "$0")/.."

NEW_VER="${1:-}"
if [[ ! "$NEW_VER" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]]; then
  echo "用法：Scripts/bump-version.sh <SemVer>（例如 0.5.0 或 0.5.1）" >&2
  exit 1
fi

PLIST="Config/Info.plist"
OLD_VER="$(plutil -extract CFBundleShortVersionString raw "$PLIST")"
OLD_BUILD="$(plutil -extract CFBundleVersion raw "$PLIST")"
NEW_BUILD=$(( OLD_BUILD + 1 ))

plutil -replace CFBundleShortVersionString -string "$NEW_VER" "$PLIST"
plutil -replace CFBundleVersion -string "$NEW_BUILD" "$PLIST"

echo "版本已更新：${OLD_VER}（${OLD_BUILD}）→ ${NEW_VER}（${NEW_BUILD}）"
