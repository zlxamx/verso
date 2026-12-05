# Verso 原生重写方案（Claude 稿）

> 基于 v0.3.0 之后的提交 `bcd1ad0`。目标：用 Swift + SwiftUI 重写 Verso，功能和 `docs/接口与验收.md` 对齐，旧数据不丢。

## 1. 值不值得、做什么、不做什么

**判断**：值得做，但前提是接受一个事实：**正文阅读页仍然是网页**（WKWebView）。RSS 正文是任意 HTML，SwiftUI 没有能用的 HTML 排版能力（`AttributedString(html:)` 不支持图片布局、只能在主线程、很慢）。NetNewsWire、Reeder 都是原生外壳 + WebView 正文。所以「纯原生」的准确含义是：外壳、列表、侧栏、设置、播放器、数据和网络全部原生，正文用系统 WebKit 显示。

**目标**
- 安装包从约 150MB 降到 20MB 以内，常驻内存降到 100MB 左右，冷启动 < 0.5s。
- 原生窗口、菜单栏、快捷键、「正在播放」、Dock 角标、登录启动。
- 功能和 0.3.0 对齐；旧 `rss.db` 直接接着用，译文缓存不失效（不用重新花钱翻译）。

**非目标**
- 不做 iOS / iPad、同步、App Store 上架、沙盒。
- 重写期间不加新功能。
- 不照着 HeroUI 界面一比一复刻，按 macOS 原生习惯 + 现有八条交互原则重新做界面。

## 2. 技术选型

| 项 | 选型 | 理由 | 备选 |
|---|---|---|---|
| 最低系统 | **macOS 26** | 用得上 SwiftUI 原生 `WebView` / `WebPage`、`@Observable`、新版 List 性能；自用，本机是 macOS 27 | macOS 15 + `NSViewRepresentable` 包 WKWebView |
| 语言 | Swift 6，开严格并发检查 | 数据竞争在编译期暴露，AI 改代码不容易埋并发 bug | — |
| 工程 | 一个 `Verso.xcodeproj`（只建一次，用 Xcode 16+ 的「文件夹同步分组」，新增文件不用改 pbxproj）+ 本地 Swift 包 `VersoCore` | 业务逻辑全在 `VersoCore`，`swift test` 几秒跑完，不碰 Xcode；App 目标只放界面 | XcodeGen（要多装一个工具） |
| 数据库 | **GRDB.swift**（`DatabasePool`，WAL） | 直接写 SQL，原表结构和迁移原样搬；`ValueObservation` 让未读数、列表自动刷新 | SwiftData：管不了现有表结构，排除 |
| 网络 | URLSession（`bytes(for:)` 做流式） | 自动走系统代理（当初选 `net.fetch` 的原因在这里天然满足）；支持 ETag/304 | — |
| RSS/Atom/JSON Feed | **自己写**，基于 `XMLParser` 建轻量节点树 + `JSONDecoder` | `parser.ts` 有大量定制规则（正文优先级、三级 guid、播客附件、时长/封面），FeedKit 的模型对不上，还得二次加工；直接复用 `tests/fixtures/feeds/` 做回归 | FeedKit |
| HTML 处理（入库时） | **SwiftSoup** | 补全相对路径、摘要、词数、首图、站点 `<link rel=alternate>` 发现 | — |
| 全文抽取 | **Readability.js 跑在隐藏的 `WebPage` 里**（`DOMParser` 解析，不加载子资源） | Swift 没有成熟的 Readability 实现；照搬 Mozilla 原版效果最稳 | SwiftSoup 移植 Readability（工作量大、效果难对齐） |
| 正文切段 / 净化 | **复用现有 TS 代码**，打成一个 `reader-kit.js` 在阅读页里跑（DOMPurify + segmenter） | 见 §5.1：译文缓存按段落 hash 命中，切段结果必须和现在一字不差，最稳的办法是用同一份代码 | SwiftSoup 重写 segmenter，再用真实库验证 hash 一致 |
| 正文显示 | SwiftUI `WebView` + `WebPage`，本地模板 `reader.html` | 系统 WebKit，不占包体积 | `NSViewRepresentable` 包 WKWebView |
| 密钥 | Keychain（`SecItem`，`kSecAttrService = local.verso.reader`） | 系统级加密，库里不存明文 | — |
| 播放器 | AVPlayer + `MPNowPlayingInfoCenter` + `MPRemoteCommandCenter` | 原生接「正在播放」和媒体键，比 `navigator.mediaSession` 完整 | — |
| 测试 | Swift Testing（`VersoCore`）+ 保留 Vitest（只测 `reader-kit`） | 现有 112 个用例逐条改写成 Swift 版 | XCTest |
| 日志 | `os.Logger`，subsystem `local.verso.reader` | AI 用 `log stream` 读运行日志，替代 DevTools 控制台 | — |

## 3. 架构

```
macos/
├─ Verso.xcodeproj
├─ Verso/                       App 目标（只有界面和系统集成）
│  ├─ VersoApp.swift            Scene、菜单命令、快捷键
│  ├─ Stores/                   @MainActor @Observable：AppStore、SelectionStore、PlayerStore
│  ├─ Features/
│  │  ├─ Sidebar/  List/  Reader/  Player/  Settings/  Feeds/（添加/编辑订阅、文件夹）
│  └─ Resources/reader/         reader.html、reader.css、reader-kit.js（构建产物）
├─ Packages/VersoCore/          纯逻辑，不依赖 SwiftUI
│  ├─ Sources/VersoCore/
│  │  ├─ DB/          Database.swift（打开、PRAGMA、迁移）、Records.swift
│  │  ├─ Feeds/       HTTP、FeedParser、HTMLProcess、Discover、OPML、Refresher、ArticleRepo、FullText
│  │  ├─ Translation/ Prompt、DeepSeekClient（SSE + 增量 JSON 扫描）、Translator、Restore、Pricing
│  │  ├─ Settings/    SettingsRepo、KeychainStore
│  │  └─ Errors.swift VersoError（沿用现有错误码）
│  └─ Tests/VersoCoreTests/     fixtures 直接引用仓库里现有的
└─ reader-kit/                  TS：segmenter、sanitize、双语插入；esbuild 打包进 Resources
```

**并发模型**
- 服务都是 `actor`（`Refresher`、`Translator`、`FullTextExtractor`），数据库读写走 GRDB 的 `DatabasePool`（多读一写）。
- 界面状态是 `@MainActor @Observable` 的 store；列表、计数通过 `ValueObservation` 订阅数据库变化，不再手动广播「刷新了」事件（现在 IPC 的 `emit` 那一套整个去掉）。
- 取消：`Task` 取消替代 `AbortController`。切换文章时取消翻译任务，已完成的段落已经写库。

**模块边界**：现在 `src/shared/api.ts` 的分组（feeds / folders / articles / counts / translation / settings / usage / opml / app）一一对应成 `VersoCore` 里的公开类型，方法签名尽量照搬，方便逐条对照验收文档。

## 4. 模块映射

| 现在 | Swift | 难度 | 说明 |
|---|---|---|---|
| `db/client.ts`、`migrations.ts` | `DB/Database.swift` | 低 | 同样用 `PRAGMA user_version` 记版本，v1、v2 的 SQL 原样搬，Swift 版从 v3 开始加新迁移 |
| `feeds/http.ts` | `HTTP.swift` | 低 | 15s 超时、错误映射；每个域名最多 2 并发用一个小 actor 做信号量 |
| `feeds/parser.ts` | `FeedParser.swift` | 中 | 最费时的移植之一，靠 fixtures 对齐 |
| `feeds/html.ts` | `HTMLProcess.swift`（SwiftSoup） | 中低 | 只用于入库，不影响译文缓存 |
| `feeds/refresh.ts` | `Refresher` actor | 中 | 16 并发 + 每域名 2 并发、304、去重、旧条目跳过解析、播客只留最新 N 集、`always_full_text` |
| `feeds/discover.ts`、`opml.ts` | 同名 Swift 文件 | 低 | |
| `feeds/fulltext.ts` | `FullText`：隐藏 `WebPage` + Readability.js | 中高 | 见 §5.2 |
| `feeds/articles.ts` | `ArticleRepo` | 低 | 游标分页、5 种范围、全部已读 + 10 秒撤销 |
| `translation/segmenter.ts` | 留在 `reader-kit`（JS） | 低 | `restoreTranslation` 是纯字符串处理，移到 Swift（约 50 行） |
| `translation/deepseek.ts` | `DeepSeekClient` | 中 | SSE 逐行解析 + `IncrementalTranslationsScanner` 照搬 |
| `translation/translator.ts` | `Translator` actor | 中 | 分批、2 批并发、首批快速、视口优先、退避重试、缺 id 补发、标题翻译 |
| `translation/prompt.ts`、`pricing.ts` | 同名 | 低 | 提示词逐字照搬，保证 DeepSeek 前缀缓存仍命中 |
| `settings.ts` + safeStorage | `SettingsRepo` + Keychain | 低 | 设置仍是 `settings` 表里的 JSON，键名不变 |
| `Sidebar.tsx` | `NavigationSplitView` 侧栏，`List` + `OutlineGroup` | 低 | 拖动排序、右键菜单、未读数 |
| `ArticleList.tsx` | SwiftUI `List` + 游标分页 | 中 | 见 §5.3 |
| `Reader.tsx`、`BilingualBody.tsx` | `ReaderView`（SwiftUI 顶栏 + `WebView` 正文） | 高 | 见 §5.1 |
| `ImageLightbox.tsx` | 原生覆盖层（JS 通知点了哪张图） | 低 | |
| `player/*` | `PlayerStore` + AVPlayer | 低 | 进度存数据库新表，不再用 localStorage |
| `SettingsDialog.tsx` | `Settings` Scene（`Form`） | 低 | 登录启动用 `SMAppService`，Dock 角标用 `NSApp.dockTile` |
| `exportPdf` | `WKWebView.createPDF` | 低 | |

## 5. 难点解法

### 5.1 正文显示 + 逐段插入译文（最大风险）

- 阅读页加载一次本地模板 `reader.html`（内含 `reader.css` 和 `reader-kit.js`）。换文章时不重新加载页面，而是调用 `window.verso.load({html, lang, mode})`，图片不闪、滚动位置可控。
- `reader-kit.js` 在真实 DOM 上做三件事：DOMPurify 净化 → segmenter 切段并打 `data-block-id` → 把段落列表 `[{id, hash, source, links, tag}]` 通过 `webkit.messageHandlers.verso` 发回 Swift。
- Swift 的 `Translator` 拿段落去查 `translations` 表、调 DeepSeek，每完成一段就调用 `window.verso.applyBlock(id, state, html)`，JS 只负责把译文节点插到正确位置（沿用 `BilingualBody.tsx` 现在的规则：`li/td/th/dt/dd` 插在内部）。
- 视口优先：JS 用 `IntersectionObserver` 告诉 Swift 当前可见的段落 id。
- 对照 / 只看译文 / 只看原文：切 `body` 上的 class，不重排。
- 链接一律拦截，交给 `NSWorkspace.shared.open`；图片加 `referrerpolicy="no-referrer"`；页面 CSP 禁脚本（除了自带的 reader-kit）。
- 字体、字号、行高、强调色、深色模式：Swift 把设置写成 CSS 变量注入。

**为什么切段留在 JS**：`translations` 表按 `sha256(段落源码)` 的前 16 位命中缓存。Swift 重写切段，只要空白、实体、属性顺序有一点不同，hash 就全变，旧译文全部失效，用户得重新花钱翻译。用同一份 TS 代码、只把 linkedom 换成浏览器 DOM，差异最小。原型阶段要用真实库量化命中率（见 §8 M0）。

### 5.2 全文抽取

- 一个常驻的隐藏 `WebPage`（不显示、不加载网络子资源），注入 Readability.js。
- Swift 用 URLSession 抓网页 HTML（走系统代理、统一超时）→ 交给 JS 的 `DOMParser` + `new Readability(doc).parse()` → 返回正文 HTML → Swift 再走 `HTMLProcess` 补路径、统计词数 → 沿用现在「太短就判定失败」的规则。
- 并发上限 4（现在的 `FULLTEXT_CONCURRENCY`），排队执行。

### 5.3 大列表性能

- 数据层已经是游标分页（每页 50 条）+ v2 的复合索引，SwiftUI 只持有当前已加载的行。
- `List` 行视图保持扁平：固定高度、封面图用带内存缓存的异步加载，不在行里做 HTML 处理（摘要入库时就算好）。
- M0 用真实库（几千到上万篇）测滚动；不达标就把文章列表换成 `NSTableView`（`NSViewRepresentable`），其他部分不动。

### 5.4 流式翻译

- `URLSession.bytes(for:)` → 按行读 SSE → 拼 `delta.content` → 增量扫描器每闭合一个 `{"id","text"}` 就回调。
- 回调里：`restoreTranslation`（还原链接、校验标签，对不上就降级为纯文本）→ 写 `translations` 表 → 推给阅读页。
- 错误码、重试（2s → 5s）、401/402 立即停，全部照 `translator.ts`。

## 6. 数据迁移

| 数据 | 做法 |
|---|---|
| `rss.db` | 不开沙盒，Bundle ID 继续用 `local.verso.reader`，直接打开 `~/Library/Application Support/Verso/rss.db`。首次启动先复制一份 `rss.db.electron-backup`。从 `user_version = 2` 接着迁移 |
| 译文缓存 | 表不动；切段用同一份代码保证 hash 一致（§5.1） |
| 设置 | `settings` 表里的 JSON，键名不变，直接读 |
| API Key | Electron 的 safeStorage 密文无法直接用。**建议首次启动让用户重新填一次**（设置页有提示）。可选：照 Chromium OSCrypt 的规则（钥匙串 `Verso Safe Storage` + PBKDF2 + AES-128-CBC）解密旧值，但会弹钥匙串授权框，不值得 |
| 播放进度 | 现在存在 Chromium 的 localStorage（LevelDB），不迁移；新版存数据库表 `player_state` |
| 开发期 | 开发和测试一律用库的**副本**，不碰正在用的库；两个 App 不同时打开同一个库 |

## 7. AI 编程工作流（不碰 Xcode 图形界面）

- 逻辑：`cd macos/Packages/VersoCore && swift test`，几秒出结果，和现在 `npm test` 一样用。
- 编译 App：`xcodebuild -project macos/Verso.xcodeproj -scheme Verso -configuration Debug build`，错误信息带文件和行号。
- 运行和看日志：`open` 构建产物；`log stream --predicate 'subsystem == "local.verso.reader"'` 读日志；崩溃看 `~/Library/Logs/DiagnosticReports`。
- 看界面：截图（`screencapture` 或桌面操作工具），阅读页可开 `isInspectable` 用 Safari Web 检查器。
- 打包：`xcodebuild archive` + ad-hoc 签名（`-`）+ `hdiutil` 出 dmg，写成 `scripts/build-dmg.sh` 一条命令。
- 新文件：因为用了文件夹同步分组，AI 直接在目录里加 `.swift` 文件即可，不用改工程文件。
- 规矩不变：小步、每步跑测试、每步提交。

## 8. 里程碑

| 阶段 | 内容 | 验收 |
|---|---|---|
| **M0 原型（3–4 天）** | 工程骨架；用真实库副本做三件事：①上万条文章的列表；②阅读页加载 reader-kit 切段；③Readability 抓全文；外加一次端到端流式翻译 | ① 滚动不掉帧，切换范围 < 100ms；② 对库里所有已翻译文章重新切段，**译文缓存命中率 ≥ 99%**；③ selfh.st、Nature 能抓到正文；④ 首段译文 3 秒内出现。**任一项不过就停，回 Electron 优化** |
| M1 核心逻辑 | `VersoCore`：数据库、解析、刷新、发现、OPML、文章查询、计数、设置 | 现有 feeds / settings 相关测试全部改写并通过；用真实订阅刷新，和 Electron 版文章数一致 |
| M2 三栏阅读 | 侧栏、列表、阅读页（不含翻译）、已读/星标、全部已读撤销、深色模式、添加/编辑订阅 | `接口与验收.md` 的 M1 条目逐条过 |
| M3 翻译 | 翻译全流程、标题翻译、估算、用量与费用、设置页 | 翻译相关测试改写通过；M2 验收条目逐条过 |
| M4 补齐 | 播客、全文抓取、图片查看、PDF 导出、Dock 角标、登录启动、定时刷新、键盘快捷键 | M3 验收条目逐条过 |
| M5 切换 | 打包、旧数据迁移、和 Electron 版并行用一周 | 日常使用无回退；然后删掉 Electron 代码（只保留 reader-kit 的 TS 源码和测试） |

## 9. 风险与回退

| 风险 | 对策 / 回退 |
|---|---|
| 切段 hash 对不上，旧译文失效 | M0 量化；不到 99% 就先查差异来源（通常是序列化细节），修不好就接受「旧文章打开时按需重翻」，并在设置里说明 |
| SwiftUI `WebView` / `WebPage` 能力不够（消息通道、拦截导航） | 换回 `NSViewRepresentable` 包 WKWebView，只影响 Reader 一个文件夹 |
| 文章列表卡顿 | 换 `NSTableView` |
| Readability 在 WebPage 里不稳定 | 改用 JavaScriptCore + linkedom（纯 JS，无需 WebView） |
| 图片 HTTP/3 卡住（现在 Electron 里关了 QUIC） | WebKit 没有全局开关；遇到就记录域名，必要时通过自定义 URL scheme 让图片走 URLSession |
| AI 写 SwiftUI 布局反复返工 | 先定一份界面草图（复用 `docs/design/*.dc.html` 的信息结构），每个界面截图验收 |
| 半路弃坑 | Electron 版在 M5 之前一直保留并可用，两个版本互不影响 |

## 10. 工作量

按现在的 AI 编程节奏（每天几轮会话）：M0 3–4 天，M1 4–5 天，M2 4–5 天，M3 3–4 天，M4 3–4 天，M5 2–3 天，**合计约 3–4 周**。M0 是唯一需要做决定的地方，过了 M0 后面基本是体力活。
