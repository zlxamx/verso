# Verso 原生版命令（契约 §6.4）。界面一律用 make dev 启动，不要 swift run。
SHELL := /bin/bash
FILTER ?=
WORK_DB := $(CURDIR)/.local/work.db
# make dev DEV_DB=.local/s2.db 可以换成别的库副本（不能是正在使用的库）
DEV_DB ?= $(WORK_DB)
# make smoke-book-notes 量 release 的速度时换成 build/release/Verso.app
SMOKE_APP ?= build/debug/Verso.app

.PHONY: smoke-update smoke-feed-review setup-cert build test test-js app dev dev-release smoke smoke-translate smoke-fulltext smoke-reading smoke-search smoke-focus smoke-book smoke-shelf smoke-book-reader smoke-book-spread book-spread smoke-book-notes smoke-books book-ui-perf smoke-notes smoke-cards smoke-quit smoke-p3 smoke-chain smoke-share smoke-pdf smoke-system verify ios-project ios-build ios-test ios-run dom-worker copy-db work-db reconcile bump dmg clean

setup-cert:            ## 生成并信任「Verso Local Dev」签名证书（需要输入系统密码，只跑一次）
	@Scripts/setup-cert.sh

build:
	swift build

test:
	swift test $(if $(FILTER),--filter $(FILTER),)

test-js:               ## reader-bridge.js 的 Vitest（jsdom）；第一次先 npm install
	npx vitest run --config js/vitest.config.mjs

app:                   ## 组装并签名 build/debug/Verso.app
	@Scripts/assemble-app.sh debug

verify: app            ## S0-03：签名校验 + 从 Contents/Resources 读资源
	@Scripts/verify-bundle.sh build/debug/Verso.app

dev: app work-db       ## 组装、签名、启动，终端输出日志（默认读 .local/work.db 副本，DEV_DB=… 可换）
	DB="$(DEV_DB)"; [[ "$$DB" = /* ]] || DB="$(CURDIR)/$$DB"; VERSO_DB="$$DB" build/debug/Verso.app/Contents/MacOS/Verso

dev-release: work-db   ## 同 make dev，但用 release 优化构建（测性能、手感用）
	@VERSO_DEV_ID=1 Scripts/assemble-app.sh release
	VERSO_DB="$(WORK_DB)" build/release/Verso.app/Contents/MacOS/Verso

smoke: app work-db     ## 启动、加载第一篇文章、截图到 build/smoke.png 后退出
	VERSO_DB="$(WORK_DB)" VERSO_SMOKE="$(CURDIR)/build/smoke.png" build/debug/Verso.app/Contents/MacOS/Verso

smoke-translate: app work-db  ## 用本地模拟 DeepSeek 跑一遍流式翻译、模式切换、深色下导出 PDF（不访问真实接口）
	@python3 Scripts/mock-deepseek.py 8765 & PID=$$!; sleep 0.5; \
	VERSO_DB="$(WORK_DB)" VERSO_SMOKE="$(CURDIR)/build/smoke-translate.png" VERSO_SMOKE_ARTICLE=113 \
	  VERSO_MOCK_DEEPSEEK=http://127.0.0.1:8765 build/debug/Verso.app/Contents/MacOS/Verso; RC=$$?; kill $$PID; exit $$RC

smoke-fulltext: app    ## 翻译途中自动抓到全文，译文不错位；网页进程被杀后正文自动恢复（只有一篇假文章的临时库，不联网）
	@Scripts/smoke-fulltext.sh

smoke-reading: app work-db ## 文末上一篇 / 下一篇、阅读位置（切走、去笔记、进速览、杀网页进程、退出前）、缩略图开关（改 .local/work.db）
	VERSO_DB="$(WORK_DB)" VERSO_SMOKE="$(CURDIR)/build/smoke-reading.png" VERSO_SMOKE_READING=1 VERSO_NO_KEYCHAIN=1 build/debug/Verso.app/Contents/MacOS/Verso

smoke-search: app      ## 文章搜索和正文查找（真实库副本 + 脚本生成的书，不联网）：列表里搜、打开后定位、⌘F / ⌘G / Esc、书的滚动和双页，⌘V 存网页；截图在 build/smoke-search/；PAGE=<网址> 换成真实网页（联网）
	@[ -f .local/rss.db ] || Scripts/copy-db.sh
	@rm -rf .local/smoke-search && mkdir -p .local/smoke-search && python3 Scripts/make-book.py novel-en .local/smoke-search/novel.epub
	@sqlite3 .local/rss.db ".backup .local/smoke-search/rss.db" && sqlite3 .local/smoke-search/rss.db "select 1" >/dev/null
	@cp Config/icon.png .local/smoke-search/a.png && python3 -c "print('<html><head><title>Saved Page</title></head><body><article><h1>Saved Page</h1>' + '<p>A page worth keeping is a page worth reading twice, slowly, with a pencil in hand.</p>' * 12 + '<img src=a.png></article></body></html>')" > .local/smoke-search/page.html
	@python3 -m http.server 8771 --bind 127.0.0.1 -d .local/smoke-search >/dev/null 2>&1 & PID=$$!; sleep 0.5; \
	VERSO_DB="$(CURDIR)/.local/smoke-search/rss.db" VERSO_SMOKE="$(CURDIR)/build/smoke-search.png" VERSO_NO_KEYCHAIN=1 \
	  VERSO_SMOKE_PAGE="$(or $(PAGE),http://127.0.0.1:8771/page.html)" \
	  VERSO_SMOKE_SEARCH="$(CURDIR)/.local/smoke-search/novel.epub" build/debug/Verso.app/Contents/MacOS/Verso; RC=$$?; kill $$PID; exit $$RC

smoke-update: app     ## 应用内更新（临时目录里的两个开发版，本地服务器）：检查、下载、校验、替换、重启、清理；别的证书签的要拒绝；ONLINE=1 再去 GitHub 检查下载一次。截图在 build/smoke-update/
	@ONLINE="$(ONLINE)" Scripts/smoke-update.sh

smoke-feed-review: app ## 整理订阅（真实库副本，不联网）：分组、全选、退订后侧栏和库里都没了；截图在 build/smoke-feed-review/（要录屏权限）
	@[ -f .local/rss.db ] || Scripts/copy-db.sh
	@rm -rf .local/smoke-feed-review build/smoke-feed-review && mkdir -p .local/smoke-feed-review build/smoke-feed-review
	@sqlite3 .local/rss.db ".backup .local/smoke-feed-review/rss.db" && sqlite3 .local/smoke-feed-review/rss.db "select 1" >/dev/null
	@VERSO_DB="$(CURDIR)/.local/smoke-feed-review/rss.db" VERSO_SMOKE="$(CURDIR)/build/smoke-feed-review.png" VERSO_NO_KEYCHAIN=1 VERSO_SMOKE_FEED_REVIEW=1 \
	  build/debug/Verso.app/Contents/MacOS/Verso

smoke-focus: app work-db ## 专注模式：进入、工具栏、切文章、文末、翻译途中进出、窄窗口、退出（改 .local/work.db，不读钥匙串，不联网翻译）
	@python3 Scripts/mock-deepseek.py 8766 & PID=$$!; sleep 0.5; \
	VERSO_DB="$(WORK_DB)" VERSO_SMOKE="$(CURDIR)/build/smoke-focus.png" VERSO_SMOKE_FOCUS=1 VERSO_NO_KEYCHAIN=1 \
	  VERSO_MOCK_DEEPSEEK=http://127.0.0.1:8766 build/debug/Verso.app/Contents/MacOS/Verso; RC=$$?; kill $$PID; exit $$RC

smoke-book: app        ## 图书阅读页（临时库 + 脚本生成的书，不联网）：书内图片能显示、远程图片和别的书的图片被拦、书内链接、章内定位、按章翻译
	@rm -rf .local/smoke-book && mkdir -p .local/smoke-book && python3 Scripts/make-book.py sample .local/smoke-book/sample.epub
	@python3 Scripts/mock-deepseek.py 8768 & PID=$$!; sleep 0.5; \
	VERSO_DB="$(CURDIR)/.local/smoke-book/rss.db" VERSO_SMOKE="$(CURDIR)/build/smoke-book.png" VERSO_SMOKE_BOOK="$(CURDIR)/.local/smoke-book/sample.epub" \
	  VERSO_MOCK_DEEPSEEK=http://127.0.0.1:8768 build/debug/Verso.app/Contents/MacOS/Verso; RC=$$?; kill $$PID; exit $$RC

smoke-shelf: app       ## 书架（真实库副本 + 空库，脚本生成的书，不联网）：导入 EPUB / TXT / 重复 / 损坏、书架首次出现、筛选、改状态、删除、三种侧栏、首次打开、拖放、重启回到书架；截图在 build/smoke-shelf/
	@[ -f .local/rss.db ] || Scripts/copy-db.sh
	@D=.local/smoke-shelf; rm -rf $$D build/smoke-shelf && mkdir -p $$D/books-in $$D/both $$D/only $$D/trash build/smoke-shelf && python3 Scripts/make-book.py shelf $$D/books-in && \
	  sqlite3 .local/rss.db ".backup $$D/both/rss.db" && sqlite3 $$D/both/rss.db "select 1" >/dev/null
	@set -e; for m in both:both restore:both only:only; do echo "== smoke-shelf $${m%%:*}"; \
	  VERSO_DB="$(CURDIR)/.local/smoke-shelf/$${m##*:}/rss.db" VERSO_SMOKE="$(CURDIR)/build/smoke-shelf/end.png" VERSO_SMOKE_SHELF=$${m%%:*} \
	  VERSO_SMOKE_SHELF_BOOKS="$(CURDIR)/.local/smoke-shelf/books-in" VERSO_TRASH_DIR="$(CURDIR)/.local/smoke-shelf/trash" VERSO_NO_KEYCHAIN=1 \
	  build/debug/Verso.app/Contents/MacOS/Verso; done

smoke-book-reader: app work-db ## 图书阅读视图（工作库的副本 + 脚本生成的书，不联网）：打开、换章、回到原处、杀网页进程、目录、注释、翻译、划线、专注、读完
	@rm -rf .local/smoke-book-reader && mkdir -p .local/smoke-book-reader && python3 Scripts/make-book.py novel-en .local/smoke-book-reader/novel.epub
	@sqlite3 .local/work.db ".backup .local/smoke-book-reader/rss.db" && sqlite3 .local/smoke-book-reader/rss.db "select 1" >/dev/null
	@python3 Scripts/mock-deepseek.py 8769 & PID=$$!; sleep 0.5; \
	VERSO_DB="$(CURDIR)/.local/smoke-book-reader/rss.db" VERSO_SMOKE="$(CURDIR)/build/smoke-book-reader.png" VERSO_NO_KEYCHAIN=1 \
	  VERSO_SMOKE_BOOK_READER="$(CURDIR)/.local/smoke-book-reader/novel.epub" \
	  VERSO_MOCK_DEEPSEEK=http://127.0.0.1:8769 build/debug/Verso.app/Contents/MacOS/Verso; RC=$$?; kill $$PID; exit $$RC

smoke-book-spread: app ## 双页版式（两个进程同时跑，只跑一半加 PART=zh|en；空库 + 脚本生成的书，不联网）：分页、翻页、位置、划线、注释、左原文右译文、很长的一章的速度；浅色和深色截图在 build/smoke-book-spread/（要录屏权限）
	@D=.local/smoke-book-spread; rm -rf $$D build/smoke-book-spread && mkdir -p $$D build/smoke-book-spread && python3 Scripts/make-book.py spread-zh $$D/zh.epub && python3 Scripts/make-book.py spread-en $$D/en.epub
	@python3 Scripts/mock-deepseek.py 8771 & PID=$$!; sleep 0.5; RC=0; JOBS=; for m in $(or $(PART),zh en); do \
	  mkdir -p .local/smoke-book-spread/$$m; \
	  VERSO_DB="$(CURDIR)/.local/smoke-book-spread/$$m/rss.db" VERSO_SMOKE="$(CURDIR)/build/smoke-book-spread/end.png" VERSO_NO_KEYCHAIN=1 VERSO_SMOKE_PART=$$m \
	  VERSO_SMOKE_BOOK_SPREAD="$(CURDIR)/.local/smoke-book-spread" VERSO_MOCK_DEEPSEEK=http://127.0.0.1:8771 $(SMOKE_APP)/Contents/MacOS/Verso & JOBS="$$JOBS $$!"; done; \
	  for j in $$JOBS; do wait $$j || RC=1; done; kill $$PID; exit $$RC

book-spread: app       ## 真实的书排成双页有没有字被切、出页、空白页：F=<放着几本 EPUB / TXT 的目录>，只读，导入到临时库；截图在 build/book-spread/
	@rm -rf .local/book-spread build/book-spread && mkdir -p .local/book-spread build/book-spread
	VERSO_DB="$(CURDIR)/.local/book-spread/rss.db" VERSO_SMOKE="$(CURDIR)/build/book-spread/end.png" VERSO_NO_KEYCHAIN=1 VERSO_SMOKE_REAL_BOOKS="$(F)" $(SMOKE_APP)/Contents/MacOS/Verso

smoke-book-notes: app  ## 笔记按书、按章整理（库副本 .local/book-notes/，造书和摘录，不联网、不读钥匙串）：筛选、一本书一行、章内操作、回到书里、书已删除、导出、500 条的速度；CLICK=1 再加真实鼠标点击（抢一两秒前台）；截图 build/smoke-book-notes-*.png
	@[ -f .local/rss.db ] || Scripts/copy-db.sh
	@rm -rf .local/book-notes && mkdir -p .local/book-notes && sqlite3 .local/rss.db ".backup .local/book-notes/rss.db" && sqlite3 .local/book-notes/rss.db "select 1" >/dev/null
	@python3 Scripts/make-book.py sample .local/book-notes/sample.epub && python3 Scripts/make-book.py big-txt .local/book-notes/big.txt
	VERSO_DB="$(CURDIR)/.local/book-notes/rss.db" VERSO_SMOKE="$(CURDIR)/build/smoke-book-notes.png" VERSO_SMOKE_BOOK_NOTES="$(CURDIR)/.local/book-notes" \
	  VERSO_SMOKE_CLICK=$(CLICK) VERSO_NO_KEYCHAIN=1 $(SMOKE_APP)/Contents/MacOS/Verso

smoke-books: app       ## 电子书主流程（真实库副本 + 脚本生成的书，不联网）：没有书 → 导入 → 开始读 → 划线、想法、翻译 → ⌘1 / ⌘2 → 笔记页 → 回到书里 → 读完 → 重新启动 → 读着时删除 → 笔记还在
	@[ -f .local/rss.db ] || Scripts/copy-db.sh
	@D=.local/smoke-books; rm -rf $$D && mkdir -p $$D/trash && python3 Scripts/make-book.py novel-listed $$D/novel.epub && \
	  sqlite3 .local/rss.db ".backup $$D/rss.db" && sqlite3 $$D/rss.db "select 1" >/dev/null
	@python3 Scripts/mock-deepseek.py 8770 & PID=$$!; sleep 0.5; RC=0; for m in read restart; do echo "== smoke-books $$m"; \
	  VERSO_DB="$(CURDIR)/.local/smoke-books/rss.db" VERSO_SMOKE="$(CURDIR)/build/smoke-books.png" VERSO_SMOKE_BOOKS=$$m VERSO_NO_KEYCHAIN=1 \
	  VERSO_SMOKE_BOOKS_FILE="$(CURDIR)/.local/smoke-books/novel.epub" VERSO_TRASH_DIR="$(CURDIR)/.local/smoke-books/trash" \
	  VERSO_MOCK_DEEPSEEK=http://127.0.0.1:8770 build/debug/Verso.app/Contents/MacOS/Verso || { RC=1; break; }; done; kill $$PID; exit $$RC

book-ui-perf: app      ## 在真的窗口里量一本书：导入、打开、目录、换章（用法：make book-ui-perf F=<epub/txt>；量 release 加 SMOKE_APP=build/release/Verso.app；空库，不改原文件）
	@rm -rf .local/book-ui-perf && mkdir -p .local/book-ui-perf
	@VERSO_DB="$(CURDIR)/.local/book-ui-perf/rss.db" VERSO_SMOKE="$(CURDIR)/build/book-ui-perf.png" VERSO_SMOKE_BOOKS=perf VERSO_NO_KEYCHAIN=1 \
	  VERSO_SMOKE_BOOKS_FILE="$(F)" $(SMOKE_APP)/Contents/MacOS/Verso

smoke-notes: app work-db ## N1-03/N1-04 自查：JS 造选区 → 划词浮层四个操作 → 高亮面板换色 → 笔记页流转 → 跳回原文（改 .local/work.db）
	VERSO_DB="$(WORK_DB)" VERSO_SMOKE="$(CURDIR)/build/smoke-notes.png" VERSO_SMOKE_NOTES=1 VERSO_SMOKE_ARTICLE=113 build/debug/Verso.app/Contents/MacOS/Verso

smoke-cards: app work-db ## N2-01~N2-04 自查：新建 / 编辑 / 预览卡片、自动保存与 ⌘S、写成卡片后的流转、[[ 补全与双链、⇧⌘N / ⌘E / 随机重温（改 .local/work.db）
	VERSO_DB="$(WORK_DB)" VERSO_SMOKE="$(CURDIR)/build/smoke-cards.png" VERSO_SMOKE_CARDS=1 VERSO_SMOKE_ARTICLE=113 build/debug/Verso.app/Contents/MacOS/Verso

smoke-p3: app work-db  ## 笔记 Phase 3 自查：本文笔记抽屉、双语摘录联动、Markdown 导出（不弹保存框，改 .local/work.db）
	VERSO_DB="$(WORK_DB)" VERSO_SMOKE="$(CURDIR)/build/smoke-p3.png" VERSO_SMOKE_P3=1 VERSO_SMOKE_MD_DIR="$(CURDIR)/build/smoke-md" VERSO_SMOKE_ARTICLE=113 build/debug/Verso.app/Contents/MacOS/Verso

smoke-chain: app work-db ## N4-01/N4-02 自查：笔记改版与思维链连读，截卡片阅读 / 连读 / 待整理（含深色）到 build/smoke-chain-*.png（改 .local/work.db）
	VERSO_DB="$(WORK_DB)" VERSO_SMOKE="$(CURDIR)/build/smoke-chain.png" VERSO_SMOKE_CHAIN=1 VERSO_SMOKE_ARTICLE=113 build/debug/Verso.app/Contents/MacOS/Verso

smoke-share: app work-db ## N5-01/N5-02 自查：分享为图片，各种组合写成 build/smoke-share/*.png（不弹面板）、截单张和连读两种面板（改 .local/work.db）
	VERSO_DB="$(WORK_DB)" VERSO_SMOKE="$(CURDIR)/build/smoke-share.png" VERSO_SMOKE_SHARE="$(CURDIR)/build/smoke-share" VERSO_SMOKE_ARTICLE=113 build/debug/Verso.app/Contents/MacOS/Verso

smoke-quit: app work-db ## N2-01 遗留：卡片正文输入后不等 500ms 停顿就退出，退出后查库确认已存（改 .local/work.db）
	VERSO_DB="$(WORK_DB)" VERSO_SMOKE="$(CURDIR)/build/smoke-quit.png" VERSO_SMOKE_QUIT=1 VERSO_SMOKE_ARTICLE=113 build/debug/Verso.app/Contents/MacOS/Verso
	@BODY="$$(sqlite3 "$(WORK_DB)" "select body from cards where title = 'SC·退出前保存'")"; \
	  sqlite3 "$(WORK_DB)" "delete from cards where title = 'SC·退出前保存'"; \
	  if [ "$$BODY" = "退出前最后一句" ]; then echo "smoke-quit 通过：退出前存掉了防抖中的正文"; \
	  else echo "smoke-quit 失败：库里的正文是「$$BODY」"; exit 1; fi

smoke-pdf: app work-db ## 深色模式下导出 PDF（不弹保存框）：A4 分页、浅色背景、导出后外观恢复
	VERSO_DB="$(WORK_DB)" VERSO_SMOKE="$(CURDIR)/build/smoke-pdf.png" VERSO_SMOKE_SCHEME=dark \
	  VERSO_SMOKE_PDF="$(CURDIR)/build/smoke.pdf" VERSO_SMOKE_ARTICLE=113 build/debug/Verso.app/Contents/MacOS/Verso

smoke-system: app      ## S4 系统集成自查（在 .local/s4sys/rss.db 副本上，真实联网刷新）：定时 / 唤醒刷新、Dock 角标、登录项（测完恢复）、快照、日志
	@[ -f .local/rss.db ] || Scripts/copy-db.sh
	mkdir -p .local/s4sys && rm -rf .local/s4sys/* && sqlite3 .local/rss.db ".backup .local/s4sys/rss.db" && sqlite3 .local/s4sys/rss.db "select 1" >/dev/null
	VERSO_DB="$(CURDIR)/.local/s4sys/rss.db" VERSO_SMOKE="$(CURDIR)/build/smoke-system.png" VERSO_SMOKE_SYSTEM=1 build/debug/Verso.app/Contents/MacOS/Verso

# ---- 手机端（ios/，XcodeGen 生成工程；需要 brew install xcodegen）----
# 模拟器名字或 UDID；并行会话请各用一台（同一台上同一个 Bundle ID 会互相覆盖安装）
IOS_SIM ?= iPhone 18 Pro
IOS_DERIVED := $(CURDIR)/build/ios
IOS_APP := $(IOS_DERIVED)/Build/Products/Debug-iphonesimulator/VersoPhone.app
IOS_XCB := xcodebuild -project ios/VersoPhone.xcodeproj -scheme VersoPhone -derivedDataPath "$(IOS_DERIVED)"

ios-project:           ## 由 ios/project.yml 生成 ios/VersoPhone.xcodeproj（加删文件后重跑；生成物不入库）
	cd ios && xcodegen generate --quiet

ios-build: ios-project ## 为 iOS 模拟器编译 build/ios/…/VersoPhone.app（不签名、不需要开发者账号）
	$(IOS_XCB) -destination 'generic/platform=iOS Simulator' -quiet build

ios-test: ios-project  ## 在模拟器 $(IOS_SIM) 上跑 VersoPhoneTests（宿主是 App，检查资源和库）
	set -o pipefail; $(IOS_XCB) -destination 'platform=iOS Simulator,name=$(IOS_SIM)' test 2>&1 \
	  | grep -E "✔|✘|Test run|error:|TEST (SUCCEEDED|FAILED)"

ios-run: ios-build     ## 启动模拟器 $(IOS_SIM)，安装并启动 App（IOS_SIM=… 换一台）
	xcrun simctl boot "$(IOS_SIM)" 2>/dev/null || true
	open -a Simulator 2>/dev/null || true  # Xcode 27 不再带 Simulator.app，没有就只在后台跑
	xcrun simctl install "$(IOS_SIM)" "$(IOS_APP)"
	xcrun simctl launch "$(IOS_SIM)" local.verso.reader.ios.dev

dom-worker:            ## 重新打包 dom-worker.js（只在改切段逻辑或升级 linkedom/readability 时用）
	node Scripts/build-dom-worker.mjs

copy-db:               ## 把正在用的库备份到 .local/rss.db（只读源库）
	@Scripts/copy-db.sh

work-db:               ## 原型用的工作库：rss.db 副本灌到 2 万篇
	@if [ ! -f .local/work.db ]; then \
	  [ -f .local/rss.db ] || Scripts/copy-db.sh; \
	  sqlite3 .local/rss.db ".backup .local/work.db"; \
	  swift run -q verso-tool fill .local/work.db 20000; \
	fi

book:                  ## 解析书并打印章目录、字数、耗时、警告（用法：make book F=<epub/txt/目录>；只读，不入库）
	swift run -q -c release verso-tool book "$(F)"

reconcile:             ## S0-05：缓存对账（只读打开 .local/rss.db）
	@[ -f .local/rss.db ] || Scripts/copy-db.sh
	swift run -q -c release verso-tool reconcile .local/rss.db

bump:                  ## 按 SemVer 升级版本号并让 Build 号 +1（用法：make bump V=0.5.0）
	@Scripts/bump-version.sh "$(V)"

dmg:                   ## S5-01：release 编译、正式 Bundle ID、签名，产出 dist/Verso-arm64.{dmg,zip} + SHA256SUMS.txt
	@Scripts/package-dmg.sh

clean:
	rm -rf .build build
