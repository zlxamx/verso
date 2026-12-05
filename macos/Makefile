# Verso 原生版命令（契约 §6.4）。界面一律用 make dev 启动，不要 swift run。
SHELL := /bin/bash
FILTER ?=
WORK_DB := $(CURDIR)/.local/work.db
# make dev DEV_DB=.local/s2.db 可以换成别的库副本（不能是正在使用的库）
DEV_DB ?= $(WORK_DB)

.PHONY: setup-cert build test test-js app dev dev-release smoke smoke-translate smoke-pdf smoke-system verify golden dom-worker copy-db work-db reconcile compare-db dmg clean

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

smoke-pdf: app work-db ## 深色模式下导出 PDF（不弹保存框）：A4 分页、浅色背景、导出后外观恢复
	VERSO_DB="$(WORK_DB)" VERSO_SMOKE="$(CURDIR)/build/smoke-pdf.png" VERSO_SMOKE_SCHEME=dark \
	  VERSO_SMOKE_PDF="$(CURDIR)/build/smoke.pdf" VERSO_SMOKE_ARTICLE=113 build/debug/Verso.app/Contents/MacOS/Verso

smoke-system: app      ## S4 系统集成自查（在 .local/s4sys/rss.db 副本上，真实联网刷新）：定时 / 唤醒刷新、Dock 角标、登录项（测完恢复）、快照、日志
	@[ -f .local/rss.db ] || Scripts/copy-db.sh
	mkdir -p .local/s4sys && rm -rf .local/s4sys/* && sqlite3 .local/rss.db ".backup .local/s4sys/rss.db" && sqlite3 .local/s4sys/rss.db "select 1" >/dev/null
	VERSO_DB="$(CURDIR)/.local/s4sys/rss.db" VERSO_SMOKE="$(CURDIR)/build/smoke-system.png" VERSO_SMOKE_SYSTEM=1 build/debug/Verso.app/Contents/MacOS/Verso

golden:                ## 用 Node 跑 TS 版代码重新生成 Tests/Golden（只在改基准时用）
	node Scripts/make-golden.mjs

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

reconcile:             ## S0-05：缓存对账（只读打开 .local/rss.db）
	@[ -f .local/rss.db ] || Scripts/copy-db.sh
	swift run -q -c release verso-tool reconcile .local/rss.db

compare-db:            ## 整库切段结果与 TS 版逐篇比对
	@[ -f .local/rss.db ] || Scripts/copy-db.sh
	node Scripts/make-golden.mjs --db .local/rss.db --out .local/golden-db.json
	swift run -q -c release verso-tool compare-db .local/rss.db .local/golden-db.json

dmg:                   ## S5-01：release 编译、正式 Bundle ID、签名，产出 dist/Verso-arm64.dmg（不安装、不启动）
	@Scripts/package-dmg.sh

clean:
	rm -rf .build build
