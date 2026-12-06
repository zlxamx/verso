#!/bin/bash
# S0-03：.app 能从 Contents/Resources 读到资源；codesign --verify --deep --strict 通过。
set -euo pipefail
APP="${1:-build/debug/Verso.app}"
codesign --verify --deep --strict --verbose=2 "$APP"
echo "签名身份：$(codesign -dvv "$APP" 2>&1 | grep -E '^Authority=' | head -1 | sed -E 's/: .*@[^ ]* /: <账号> /' || echo ad-hoc)，$(codesign -dvv "$APP" 2>&1 | grep -E '^TeamIdentifier=')"
"$APP/Contents/MacOS/Verso" --self-check
