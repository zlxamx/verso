<p align="center">
  <img src="Config/banner.webp" alt="Verso" width="100%">
</p>

<h1 align="center">Verso</h1>

<p align="center">
  一个 macOS 原生本地 RSS 和电子书阅读器。用你自己的 DeepSeek API Key，把英文文章和书一键翻成双语对照。
</p>

<p align="center">
  <img src="Config/icon.png" alt="Verso 图标" width="96">
</p>

## 特点

- **原生轻量**：v0.4.0 起采用 Swift + SwiftUI 原生构建，安装包约 10 MB，启动快、内存占用低。
- **完全本地**：没有账号、没有服务器、不做同步。订阅、文章、译文和笔记都存在本机的 SQLite 数据库里，导入的书会复制一份到数据目录的 `books/`。
- **双语对照翻译**：打开英文文章后手动点「翻译」，优先翻译当前视口内容并流式逐段上屏；支持「对照 / 译文 / 原文」无缝切换（保持阅读位置）、列表标题翻译、中途取消与单段重试；翻译结果缓存在本地，不会重复花钱。
- **笔记与卡片库**（v0.9.0 起）：读的时候选中文字就能划线（涂色、横线、波浪线，四种颜色）、写想法、查词典、拷贝或分享，原文和译文都能划；整理时在「笔记」里把摘录升级为卡片，用 `[[双链]]` 和 `#标签` 串起来，一张卡片可以汇聚多篇文章的摘录。支持思维链连读、随机重温、分享为图片、导出 Markdown（可直接放进 Obsidian）。笔记只存在本机，取消订阅后摘录和出处仍会保留。
- **自带 Key 与用量统计**：使用自己的 DeepSeek API Key（也支持其他兼容 OpenAI 接口的地址和模型），Key 通过 macOS 钥匙串加密保存；设置页自带本月 token 用量统计与费用估算（支持峰谷计价）。
- **网页全文抓取**：RSS 只给摘要的源，可以单篇抓取全文，也可以设为「总是抓全文」。
- **搜索和查找**（v0.13.0 起）：⇧⌘F 搜文章的标题、作者、正文和译文，打开后停在命中的地方；读文章和书时按 ⌘F 在正文里查找。
- **存下网页**（v0.13.0 起）：复制一个文章链接，在列表里按 ⌘V 就存成一篇文章，可以翻译、划线，公众号文章也行。
- **整理订阅**（v0.15.0 起）：列出每个源最近来了多少、打开过多少，没打开过的可以一次退订几个；源换了地址时，在「编辑订阅」里直接改，已读、星标和划线都保留。
- **接着读**：记住每篇文章读到哪，重新打开时回到原处，列表里标出「读到 40%」；在单个订阅源里读时，文末可以直接去上一篇、下一篇。
- **读电子书**（v0.12.0 起）：导入 EPUB 和 TXT（「+」菜单、⌘O，或直接拖进窗口），导入第一本后侧栏才出现书架。滚动或双页两种版式，保留书自带的居中、楷体、图文环绕和底色，字号和背景单独调（v0.14.0 起）；按 T 呼出目录，注释和想法放在正文旁边，跳走后能回到刚才读的地方，读到章末停住。同样可以按章双语对照（双页时左页原文、右页译文）、划线、写想法，在「笔记」里按书、按章整理和导出。⌘1 / ⌘2 在订阅和书架之间切换，各自停在原处。不支持有 DRM 的书。
- **专注阅读**：按 F 只留正文，侧栏、列表、工具栏都收起，正在读的那一段停在原处；鼠标移到窗口顶部时工具栏出现，读完直接接下一篇，按 F 或 Esc 退出。
- **常规功能齐全**：三栏阅读、文件夹管理、未读筛选与 Dock 角标、星标、一键全部已读（支持撤销）、定时刷新、OPML 导入导出、深浅色与强调色/排版自定义、自定义单键快捷键、列表缩略图开关、原图预览、KaTeX 公式与 Mermaid 图表离线渲染、导出 A4 浅色 PDF、登录时启动、应用内分步检查/下载/安装更新。

## 安装

适用于 Apple Silicon（M 系列芯片）、macOS 14 及以上的 Mac。Intel 芯片的 Mac 可到 [Releases](https://github.com/zlxamx/verso/releases/tag/v0.3.0) 使用旧版 0.3.0。

**直接下载**：到 [Releases](https://github.com/zlxamx/verso/releases/latest) 下载最新的 `Verso-arm64.dmg`，打开后把 Verso 拖进「应用程序」。

**从源码构建**（需要 Swift 6.2+）：

```bash
git clone https://github.com/zlxamx/verso.git
cd verso
make dmg
```

构建完成后，`dist/` 下会生成 `Verso-arm64.dmg`，打开后把 Verso 拖进「应用程序」即可。

安装包没有经过 Apple 公证，第一次打开时 macOS 可能会提示「无法验证开发者」。双击打开一次、被拦下后到「系统设置 → 隐私与安全性」底部点「仍要打开」，或者在终端执行：

```bash
xattr -dr com.apple.quarantine /Applications/Verso.app
```

**从 0.3.0（Electron 版）升级**：先退出旧版后直接覆盖安装，订阅、文章、已读、星标、译文和设置都会保留（首次启动会自动备份旧库到 `~/Library/Application Support/Verso/backups/rss.db.pre-swift.bak`），重新粘贴一次 API Key 即可继续使用。

## 开发

使用纯 SwiftPM + Makefile，无需打开 Xcode：

```bash
make build     # 编译检查
make test      # 运行 Swift 测试
make app       # 组装并签名开发版 Verso.app
make dev       # 启动开发版（需已有本地库副本，或通过 DEV_DB= 指定）
make dmg       # 打包正式 dmg
```

> 界面请通过 `.app` 包启动（`make app` / `make dev`），不要直接 `swift run`。如需避免开发期重编后钥匙串反复弹窗，可先运行一次 `make setup-cert`。

技术栈：Swift 6、SwiftUI + AppKit（`NSTableView` 列表、`WKWebView` 正文）、GRDB.swift（SQLite WAL）、Nuke、JavaScriptCore（复用 `linkedom` + `@mozilla/readability` + 切段脚本）、DOMPurify、Swift Testing。`dom-worker.js` 的切段与全文提取源码位于 [`js/dom-worker/`](js/dom-worker/)。

## 许可证

[AGPL-3.0](LICENSE)
