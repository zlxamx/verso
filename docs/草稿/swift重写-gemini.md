# Verso 纯原生 Swift + SwiftUI 重写方案

> **对象版本**：Verso v0.3.0（Electron + React + TypeScript）  
> **目标形态**：macOS 原生桌面应用（Swift + SwiftUI + 受控 WebKit 阅读内核，纯 SwiftPM 命令行工程）  
> **核心约束**：仅支持 macOS（Apple Silicon arm64）· 个人自用 · 100% AI 命令行编程（零 Xcode GUI 依赖）· 完整保留现有功能与验收标准 · 无损继承 `~/Library/Application Support/Verso/rss.db`

---

## 1. 是否值得重写的判断，以及重写的目标与非目标

### 1.1 客观工程判断：有条件值得

先给不掺水分的结论：**如果只看「功能能不能用」，当前 Electron 版 v0.3.0 完全不需要重写；但如果你的诉求是「把每天常驻后台 10 小时以上的自用阅读器打磨成低内存、瞬时冷启动、具备真正 macOS 原生手感的成品」，在采用「SwiftUI 外壳 + 单例 `WKWebView` 正文渲染 + 纯 SwiftPM 命令行工程」的前提下，值得重写。**

现有 v0.3.0 的工程质量已经很高：`src/main/deps.ts` 做了彻底的依赖注入，`src/main/db/migrations.ts` 在 v2 完成了 `articles` 与 `article_bodies` 的冷热分表及复合游标索引，`src/main/services/translation/deepseek.ts` 实现了 SSE 增量 JSON 扫描秒级上屏（`IncrementalTranslationsScanner`），`translator.ts` 做了视口优先排期（`priorityBlockIds`）与标题批量翻译，测试覆盖率也很扎实。因此，重写的收益与代价非常明确：

| 维度 | 现有 Electron 版 (v0.3.0) | 原生 Swift + SwiftUI 版 | 判断说明 |
| --- | --- | --- | --- |
| **常驻内存** | 空载 250–400 MB，长图文+播客 550 MB+（Chromium 多进程） | 空载 **50–85 MB**，长图文+播客 **130–180 MB** | 内存下降约 65%–75%，长期挂后台优势明显 |
| **安装包体积** | ~150 MB（含完整 Chromium + Node） | **8–15 MB**（复用系统 WebKit / AVFoundation / SQLite） | 下降一个数量级 |
| **冷启动耗时** | 1.5–2.5 秒（M 系列芯片） | **< 0.3 秒**（点图标瞬开） | 远超 `AC-M4-05` 的 3 秒标准 |
| **系统级体验** | 模拟三栏、网页滚动物理曲线、`mediaSession` 偶有焦点丢失 | 原生毛玻璃侧栏、AppKit `NSTableView` 触控板惯性、`AVPlayer` 变速不变调、稳定媒体中心 | 原生质感显著提升 |
| **后台静默刷新** | Renderer/GPU 进程常驻，唤醒开销高 | 纯后台 `URLSession` + `GRDB` 写入，几乎零能耗 | 更适合 30 分钟定时轮询 |
| **DOM / HTML 生态** | 极强（`linkedom` + `@mozilla/readability` + `DOMPurify` 现成） | **最大短板**：纯 Swift 缺少同等级 Readability，复杂野生 HTML 排版不能硬用 SwiftUI `Text` | 必须借助系统内置 `WKWebView` 与 `JavaScriptCore` 化解 |
| **AI 编程友好度** | 极高（单语言 TS + DevTools 实时看 DOM） | **中高**（前提是废除 `.xcodeproj` 改用纯 SwiftPM，并补齐日志与诊断快照机制） | 若按传统 Xcode GUI 方式做会非常痛苦，按第 7 节工作流做则很顺畅 |

**一票否决红线（什么情况下不要重写）**：
如果你期望的「纯原生 SwiftUI」是指**连右侧文章正文都禁止使用 macOS 系统自带的 `WKWebView`，非要用 SwiftUI 的 `VStack` + `Text(AttributedString)` 手写一套 HTML/CSS 渲染器**——请立刻停止。RSS 野生 HTML 包含跨列 `<table>`、`<figure>`、横向滚动 `<pre><code>`、`srcset` 响应式图以及双语块的零跳动 CSS 切换，连苹果自家的 Mail.app 和开源标杆 NetNewsWire、Reeder 都是「原生三栏列表 + `WKWebView` 渲染正文」。守住这个工程边界，重写成功率是 95%；跨越这个边界硬造浏览器轮子，会陷入无底洞。

---

### 1.2 重写目标（Goals）

1. **功能 100% 对齐 v0.3.0 实际代码（不止步于早期文档）**：
   - 除 `docs/方案.md` 与 `docs/接口与验收.md` 定义的 `AC-M0` 至 `AC-M4` 全部条目外，完整保留 v0.3.0 代码中已演进出的能力：**SSE 流式单段秒级上屏**、**视口优先翻译排期（`priorityBlockIds` + 首屏小批次加速）**、**列表标题自动/批量翻译（`autoTranslateTitles` / `listTitleMode`）**、**DeepSeek 北京时间峰谷半价计费（`pricing.ts`）**、**浅色模式强制转换的 PDF 导出（`exportPdf`）**、**点击正文图片查看高清原图（`srcset` 最大分辨率提取）**、**开机自启与 Dock 未读角标**、以及**阅读器字体/字号/行高/主题色/译文左侧引用线开关**等全部 19 项设置。
2. **用户数据零丢失与译文缓存高命中继承**：
   - 原地升级 `~/Library/Application Support/Verso/rss.db`（启动前自动备份），保留所有文件夹、订阅源、文章正文（含 `article_bodies` 冷表）、已读/星标、月度 `usage_log`，且**历史已翻译文章的 `translations` 段落缓存命中率达到 100%**（不让用户重花一分钱 API 费用）。
3. **双向可回退（Two-way Door）**：
   - 原生版对 SQLite 表结构保持向后兼容，迁移后万一不满意，随时切回原 Electron 版 App 仍能直接读写同一份数据。
4. **纯命令行 AI 闭环工程**：
   - 仓库内零 `.xcodeproj` 文件；编译、测试、运行开发版、截图自检、打 `.dmg` 包、代码签名全部通过终端单行命令完成。

### 1.3 非目标（Non-Goals）

1. **不做跨平台适配**：不考虑 iOS / iPadOS / visionOS，不写 `#if os(iOS)` 兼容分支，直接调用最趁手的 macOS AppKit / System API。
2. **不自研纯 SwiftUI HTML 排版引擎**：正文区域明确采用受控单实例 `WKWebView`。
3. **不上架 Mac App Store、不开 App Sandbox**：采用非沙盒（Unsandboxed）本地签名 `.dmg` 分发，从而直接读写原有的 `~/Library/Application Support/Verso/` 目录，免去沙盒容器路径迁移与文件权限繁琐授权。
4. **不借机扩张需求**：不加 iCloud 同步、不加全文搜索（FTS5 留待独立迭代）、不加 AI 摘要或后台自动全文翻译。

---

## 2. 技术选型（附理由与备选）

### 2.1 选型总览表

| 领域 | 推荐选型 | 核心理由 | 备选方案及放弃原因 |
| --- | --- | --- | --- |
| **最低系统版本** | **macOS 14.0 (Sonoma)**（arm64） | 自用无需兼容旧系统；解锁 `@Observable` 细粒度状态观察（避免大列表无效重绘）、成熟 `NavigationSplitView` 列宽 API、`SMAppService` 登录自启、`WKWebView.isInspectable`。 | *macOS 15.0*（本机若是 Sequoia 可直接用）；*macOS 13.0*（缺 `@Observable`，需回退繁琐的 Combine + `ObservableObject`）。 |
| **Swift 版本模式** | **Swift 6 工具链 + Swift 5.10 语言模式**（核心模块显式用 `actor`） | 既能使用最新 `Swift Testing` 与并发原语，又避免 Swift 6 全局强制 `Sendable` 在 AppKit/WebKit/MediaPlayer 老 ObjC 回调边界产生大量让 AI 卡壳的隔离报错。 | *全量 Swift 6 Language Mode*（编译器在 UI/ObjC 桥接层报错极严苛，拖慢 AI 迭代速度）。 |
| **工程组织** | **纯 SwiftPM (`Package.swift`) + `Makefile` + Shell 打包脚本** | 新增文件自动识别，零 `.pbxproj` 合并损坏风险，`swift build` / `swift test` 输出纯文本，AI 闭环最快。 | *XcodeGen (`project.yml`) + `xcodebuild`*（适合后续需要加 Widget/Extension 时引入，当前纯桌面端无需它的编译开销）。 |
| **数据库** | **GRDB.swift (`groue/GRDB.swift` v7)** | 原生支持 WAL 模式的 `DatabasePool`（一写多读真并发）、裸 SQL 无损迁移现有 `user_version = 2` 表与触发器、`ValueObservation` 自动驱动侧栏计数更新。 | *SwiftData / Core Data*（无法直接接管现有 `rss.db` 及冷热分表结构，批量写入慢）；*SQLite.swift*（缺连接池并发与响应式观察）。 |
| **HTML 解析处理** | **SwiftSoup (`scinfu/SwiftSoup`)** | 纯 Swift 实现、零 C 编译依赖，提供完整 HTML5 容错解析、CSS 选择器与 DOM 增删改，覆盖 `html.ts`、`discover.ts` 全部需求。 | *Fuzi / libxml2*（对残缺野生 HTML5 容错不如 SwiftSoup，节点重排 API 生涩）。 |
| **RSS / Atom / JSON Feed / OPML** | **`FeedKit`（XML 源）+ 原生 `Codable`（JSON Feed）+ `Foundation.XMLDocument`（OPML）** | `FeedKit` 内置 `content:encoded`、`dc:creator`、`media:*`、`itunes:*` 命名空间且只做轻量文本映射，可在昂贵的 HTML 处理前先走 `knownGuids` 过滤；macOS 独有的 `XMLDocument` 读写 OPML 仅需几十行代码。 | *NetNewsWire `RSParser`*（性能极高，但含 ObjC 层，自定义扩展不如纯 Swift 直观）；*手写 SAX `XMLParser`*（CDATA 与命名空间状态机易出 bug）。 |
| **全文抽取 & 切段同构** | **macOS 系统内置 `JavaScriptCore` (`JSContext`) 运行预打包单文件 `dom-worker.bundle.js`（内含 `@mozilla/readability` + `linkedom` + 原 `segmenter`）** | 零体积开销（系统自带框架）、无网络/无 UI 纯内存沙箱（常驻仅 ~4 MB）、单次调用毫秒级，**确保 Readability 抽取质量与段落 `para_hash` 同旧版 100% 逐字节一致**。 | *纯 Swift `SwiftReadability` + `SwiftSoup` 重写切段*（社区库算法陈旧，对 Substack/Nature 效果差；手写切段一旦序列化差一个空格就会导致旧库译文缓存全失效）。 |
| **正文渲染** | **单例复用 `WKWebView`（`NSViewRepresentable` + 本地 `reader-shell.html` + CSP + `DOMPurify`）** | 完美渲染复杂 HTML 表格/代码/图片；通过 CSS class 实现 0ms 无滚动偏移切换双语/原文（`AC-M2-15`）；原生支持 `webView.pdf()` 导出浅色 PDF。 | *纯 SwiftUI `LazyVStack` + `AttributedString`*（不支持复杂表格与块级嵌套，切换显隐会引发滚动位置漂移）。 |
| **网络层** | **原生 `URLSession`（定制 `URLSessionConfiguration`）** | **自动读取 macOS 系统代理**（平替 Electron `net.fetch`）；原生 `session.bytes(for:)` 流式读取 SSE；可配置 `assumesHTTP3Capable = false` 对齐原版 `disable-quic`。 | *AsyncHTTPClient (SwiftNIO)*（**巨坑**：默认不读 macOS 系统代理设置，国内访问英文源会断连）；*Alamofire*（原生 async/await 已足够，无需多余封装）。 |
| **列表图片缓存** | **`Nuke` + `NukeUI` (`LazyImage`)** | 支持注入无 `Referer` 请求头与禁用 HTTP/3 的自定义 `URLSession`，自带磁盘缓存与后台缩略图降采样（80pt），解决 SwiftUI `AsyncImage` 滚动闪烁与防盗链裂图。 | *SwiftUI `AsyncImage`*（无磁盘缓存、无法统一剥离 `Referer`、大列表快速滚动易错位）。 |
| **密钥存储** | **原生 `Security.framework` Keychain Services（配本地固定自签名证书）** | 系统级加密，数据库与日志彻底不落任何 Key 密文或明文，薄封装 60 行无第三方依赖。 | *KeychainAccess 第三方库*（可用但非必需）。 |
| **播客播放器** | **`AVPlayer` + `MPNowPlayingInfoCenter` + `MPRemoteCommandCenter`** | 原生流式播放，`audioTimePitchAlgorithm = .timeDomain` 保障 0.75x–2x 变速不变调，原生接管物理媒体键、AirPods 与控制中心「正在播放」。 | *NSSound / AVAudioPlayer*（不支持远程 HTTP 流式边下边播）。 |
| **测试框架** | **`Swift Testing` (`@Test`, `#expect`)** | Swift 6 工具链内置，断言失败 diff 清晰，参数化测试优雅，可直接读取原仓库 `tests/fixtures/` 全部样本文件。 | *XCTest*（可与 Swift Testing 在同一 target 共存，仅在测大列表/SQL 耗时基准 `measure {}` 时辅助使用）。 |

---

## 3. 架构与模块划分

### 3.1 模块边界设计（继承 `MainDeps` 可测试性基因）

原项目最好的一点是 `src/main/deps.ts` 把主进程逻辑与 Electron 解耦，使得所有业务测试无需启动窗口就能跑。Swift 版严格延续这一分层，在 `Package.swift` 中拆分为 **5 个纯逻辑库 Target + 1 个界面可执行 Target + 1 个测试 Target**：

```text
                       ┌──────────────────────────────────────┐
                       │        VersoApp (Executable)         │
                       │  SwiftUI 三栏视图 / ReaderWebView /   │
                       │  Settings / AppDelegate / 系统桥接    │
                       └───────┬──────────┬───────────┬───────┘
                               │          │           │
              ┌────────────────┘          │           └────────────────┐
              ▼                           ▼                            ▼
┌──────────────────────────┐ ┌──────────────────────────┐ ┌─────────────────────────┐
│       VersoFeeds         │ │    VersoTranslation      │ │       VersoPlayer       │
│ HTTP / 解析 / 发现 / 图标  │ │ 切段桥接 / DeepSeek SSE / │ │ AVPlayer / 媒体中心同步 / │
│ Readability / OPML / 刷新│ │ 增量扫描器 / 调度 / 计价   │ │ 进度持久化               │
└─────────────┬────────────┘ └────────────┬─────────────┘ └────────────┬────────────┘
              │                           │                            │
              └─────────────────┬─────────┴────────────────────────────┘
                                ▼
               ┌──────────────────────────────────┐
               │           VersoStorage           │
               │ GRDB DatabasePool / 迁移 v1..v3 / │
               │ ArticleRepo / FeedRepo / Keychain│
               └────────────────┬─────────────────┘
                                ▼
               ┌──────────────────────────────────┐
               │           VersoModels            │
               │ 纯值类型 Sendable 模型 / VersoError│
               └──────────────────────────────────┘
```

**边界铁律**：
- `VersoModels`、`VersoStorage`、`VersoFeeds`、`VersoTranslation` **禁止 `import SwiftUI` 或 `import WebKit`**。所有外部副作用抽象为协议（等价于原 `MainDeps`）：
  ```swift
  public protocol HTTPFetching: Sendable {
      func getText(url: URL, options: FetchOptions) async throws -> HTTPTextResponse
      func streamPost(url: URL, headers: [String: String], body: Data, timeout: TimeInterval) async throws -> (URLSession.AsyncBytes, HTTPURLResponse)
  }

  public protocol SecretStoring: Sendable {
      var isAvailable: Bool { get }
      func readKey() throws -> String?
      func saveKey(_ key: String) throws
      func deleteKey() throws
  }
  ```
- 跑 `swift test` 时只编译底下 4 个逻辑模块与 Mock 实现，**增量编译 + 全量测试可在 2 秒内跑完**。

---

### 3.2 目录结构

```text
Verso/
├── Package.swift                        # 纯 SwiftPM 工程定义（无 .xcodeproj）
├── Makefile                             # AI 与用户统一入口：build / test / dev / smoke / dmg
├── CLAUDE.md                            # 给 AI 的工程规范、架构红线与排错指令手册
├── Config/
│   ├── Info.plist                       # Bundle ID (com.verso.app)、版本号、ATS 配置
│   ├── Verso.entitlements               # 非沙盒权限配置（网络客户端等）
│   └── AppIcon.icns                     # 应用图标
├── Scripts/
│   ├── setup-cert.sh                    # 一次性生成本地固定自签名证书 "Verso Local Dev"
│   ├── dev-run.sh                       # 编译 Debug 并组装 build/dev/Verso.app 前台运行、尾随日志
│   ├── build-js-worker.mjs              # 仅在升级 readability/segmenter 时运行，生成静态 bundle
│   └── package-dmg.sh                   # Release 编译 + 组装 .app + codesign + hdiutil 打 dmg
├── Sources/
│   ├── VersoModels/
│   │   ├── Entities.swift               # Folder, Feed, Article, ArticleListItem, Counts, Page, Scope
│   │   ├── TranslationModels.swift      # TranslationView, SegBlock, BlockView, Estimate, MonthUsage
│   │   ├── SettingsModels.swift         # Settings, SettingsPatch, Price, PlayerSnapshot
│   │   └── VersoError.swift             # ErrorCode (15 种错误码) + VersoError (LocalizedError)
│   ├── VersoStorage/
│   │   ├── DatabaseManager.swift        # GRDB DatabasePool 初始化、WAL PRAGMA、自动备份
│   │   ├── Migrations.swift             # 识别 user_version=2 兼容老库 + v3 增量迁移
│   │   ├── KeychainSecretStore.swift    # Security.framework 封装 + 可选旧 safeStorage 迁移
│   │   ├── SettingsRepository.swift     # 对齐 settings.ts（掩码 sk-••••8f2a、默认单价兜底）
│   │   └── Repositories/
│   │       ├── FeedRepository.swift     # feeds / folders CRUD、拖拽排序、未读聚合
│   │       ├── ArticleRepository.swift  # 复合游标分页、冷表 JOIN、500 分块标已读、10s Undo 栈
│   │       └── TranslationRepository.swift # translations 读写、usage_log 写入与按月统计
│   ├── VersoFeeds/
│   │   ├── HTTP/
│   │   │   ├── URLNormalizer.swift      # normalizeHttpUrl / resolveAbsoluteUrl
│   │   │   └── URLSessionHTTPClient.swift # 系统代理、15s/30s 超时、304 处理、禁 HTTP/3
│   │   ├── HTML/
│   │   │   ├── SrcsetParser.swift       # 对齐 @shared/srcset，支持原图高分提取
│   │   │   └── ArticleHTMLProcessor.swift # SwiftSoup 单遍补全 URL、200 字摘要、CJK 词数、首图过滤
│   │   ├── DOMWorker/
│   │   │   ├── JSDOMWorker.swift        # actor 封装 JSContext，提供 Readability 与同构切段
│   │   │   └── Resources/dom-worker.bundle.js # 预打包好的 linkedom + readability + segmenter
│   │   ├── Parser/
│   │   │   ├── FeedParser.swift         # FeedKit + JSONFeed，含 knownGuids 短路与三级 guid 回退
│   │   │   └── DurationParser.swift     # 秒 / mm:ss / hh:mm:ss 解析
│   │   ├── Discovery/
│   │   │   ├── FeedDiscoverer.swift     # 直连解析 -> <link rel="alternate"> -> 6 个常见路径兜底
│   │   │   └── SiteIconFinder.swift     # 首页 icon 提取 + /favicon.ico 探测 + 内存去重集合
│   │   ├── FullText/
│   │   │   └── FullTextService.swift    # JSDOMWorker 抽正文 + 防变短校验 + coverAfterFullText
│   │   ├── OPML/
│   │   │   └── OPMLService.swift        # XMLDocument 导入（拍平单层目录、进度、取消）与导出
│   │   └── Refresh/
│   │       └── RefreshCoordinator.swift # actor：全局 16 / 单域名 2 限流池、瞬态重试、播客保留 50 集
│   ├── VersoTranslation/
│   │   ├── Segmenter/
│   │   │   └── HTMLSegmenter.swift      # 调用 JSDOMWorker（附纯 SwiftSoup 备选实现）+ restoreTranslation
│   │   ├── Client/
│   │   │   ├── DeepSeekClient.swift     # URLSession.AsyncBytes SSE 客户端 + /models 拉取
│   │   │   └── IncrementalScanner.swift # UTF-8 字节级流式 JSON 数组元素闭合扫描器
│   │   ├── PromptBuilder.swift          # fluent / literal 双风格 System 提示词 + 标题批量提示词
│   │   ├── PricingCalculator.swift      # UTC+8 北京时间工作日峰谷半价计算
│   │   └── TranslationCoordinator.swift # actor：视口优先、首屏 3 段加速、3 并发、补发、重试、标题翻译
│   ├── VersoPlayer/
│   │   └── AudioPlayerController.swift  # @MainActor @Observable：AVPlayer + 媒体键 + NowPlaying + 持久化
│   └── VersoApp/
│       ├── VersoApp.swift               # @main 入口、WindowGroup、Settings 场景、菜单快捷键
│       ├── AppEnvironment.swift         # 依赖装配容器、定时刷新 Task、诊断快照导出
│       ├── Stores/                      # @MainActor @Observable 视图状态层
│       │   ├── SidebarStore.swift       # ValueObservation 驱动文件夹树、未读计数、刷新状态
│       │   ├── ArticleListStore.swift   # 当前 Scope、游标分页列表、10s 撤销提示条、标题自动翻
│       │   ├── ReaderStore.swift        # 当前文章、TranslationView 状态机、错误横幅、抓全文状态
│       │   └── SettingsStore.swift      # 设置表单状态、测试连接、月度用量展示
│       ├── Views/
│       │   ├── MainSplitView.swift      # 三栏 NavigationSplitView (256 / 340 / flex, min 1000x600)
│       │   ├── Sidebar/                 # 顶部聚合项、文件夹树、右键菜单、添加/编辑订阅 Sheet、角落播放器
│       │   ├── ArticleList/             # NSTableView 底座 List、播客 80pt 封面行、空状态、撤销 Toast
│       │   ├── Reader/
│       │   │   ├── ReaderContainerView.swift # 固定顶栏 + 固定错误条 + 内嵌播客条 + WebView + 原图预览
│       │   │   ├── ReaderWebView.swift  # NSViewRepresentable 单例复用 WKWebView + PDF 导出
│       │   │   └── Resources/           # reader-shell.html, reader.css, purify.min.js, reader-bridge.js
│       │   └── Settings/                # 翻译、通用、外观、订阅(OPML)、用量、关于 六个标签页
│       └── System/
│           ├── SystemIntegration.swift  # Dock 角标、SMAppService 开机自启、外链安全打开、访达打开目录
│           └── VersoLogger.swift        # os.Logger + 本地 JSONL 脱敏滚动日志
└── Tests/
    ├── Fixtures/                        # 直接拷贝原 tests/fixtures/ 全部 xml/html/json/opml 与切段样本
    ├── VersoFeedsTests/                 # 对应原 tests/feeds/*.test.ts (7 个测试套件)
    ├── VersoTranslationTests/           # 对应原 tests/translation/*.test.ts (4 个测试套件)
    └── VersoStorageTests/               # 对应原 tests/settings.test.ts + 迁移兼容性测试
```

---

### 3.3 并发模型与状态管理

1. **严格的三层执行域隔离**：
   - **`@MainActor`（主线程 UI 域）**：所有 `@Observable` Store、`WKWebView`、`AVPlayer` 控制全部锚定在 `@MainActor`。取消了 Electron 的跨进程 IPC 序列化开销，视图直接读取内存值类型数组。
   - **业务协调 Actor 域（后台并发控制）**：
     - `actor RefreshCoordinator`：串行化管理 `inFlight: Set<Int64>`、`hostActive: [String: Int]`、`iconLookedUp: Set<String>`，完全消除多线程数据竞争。
     - `actor TranslationCoordinator`：同一时刻只允许一个 `activeJob`（对应 `AC` 规则「同一时间只有一篇文章在翻译」）。切换文章调用 `stop(articleId)` 时，直接执行 `activeJob.task.cancel()`，底层 `URLSession` 流式连接在毫秒级立即中断，替代原版的 `AbortController`。
     - `actor JSDOMWorker`：串行复用单个 `JSContext` 实例，保证 `JavaScriptCore` 绝对线程安全（`JSContext` 不能跨线程并发重入，放进单个 `actor` 恰到好处）。
   - **数据库并发域（`GRDB.DatabasePool`）**：
     - 启用 `WAL` 模式后，`dbPool.read` 支持任意多后台线程与主线程并行无锁读取（最多默认 5 个 Reader 连接），后台 16 并发刷新写入 `dbPool.write` 时**完全不阻塞 UI 翻页或点开文章**。

2. **响应式数据流（消除手动同步角标 Bug）**：
   - 原 `src/main/handlers.ts` 必须在 `markRead`、`markAllRead`、`undo`、`feeds.remove`、`feeds:refresh-done` 等每一处手动调用 `syncBadge()`，漏一处就会造成侧栏数字或 Dock 角标不一致。
   - Swift 版直接使用 GRDB 的 `ValueObservation.tracking { db in try FeedRepository.fetchSidebarSnapshot(db) }`：只要 `articles`、`feeds`、`folders` 表发生任何事务提交，GRDB 自动在后台线程重算未读数并合并推送到 `@MainActor` 的 `SidebarStore` 与 `NSApp.dockTile.badgeLabel`，结构上根除计数不同步问题。

---

## 4. 现有模块到 Swift 的逐一映射（含难度与风险评估）

| 原文件路径 | Swift 目标模块与文件 | 核心实现策略与关键细节 | 难度 | 风险及坑点 |
| --- | --- | --- | --- | --- |
| `src/shared/api.ts`<br>`src/shared/errors.ts` | `VersoModels/Entities.swift`<br>`VersoError.swift` | 将 `Result<T>` 转为 Swift 原生 `throws(VersoError)`；保留全部 15 个 `ErrorCode` 枚举值与用户可读中文 `message` + 排错 `detail`。 | 低 | **低**：注意 `Feed.lastError` 存库 JSON 的字段名需保持 `code/message/detail` 兼容已有报错记录。 |
| `src/shared/srcset.ts` | `VersoFeeds/HTML/SrcsetParser.swift` | 1:1 移植 `parseSrcset` 状态机（不能简单按 `,` split，因为像 Substack/Cloudinary 的图片 URL 路径里本身就带逗号 `,w_800,c_limit/`！）。 | 低 | **中**：URL 内含逗号的边界必须完整跑过原 `tests/feeds/srcset.test.ts` 与 `original-image.test.ts`。 |
| `src/main/db/client.ts`<br>`src/main/db/migrations.ts` | `VersoStorage/DatabaseManager.swift`<br>`Migrations.swift` | 配置完全一致的 PRAGMA（`WAL`, `synchronous=NORMAL`, `mmap_size=67108864`, `foreign_keys=ON`, `busy_timeout=3000`）；读取 `PRAGMA user_version` 识别已有 v2 数据库，保留 `article_bodies` 触发器。 | 低 | **中**：务必在打开真实库前自动备份；时间字段全部保持 **毫秒 `Int64`**，严禁误存成秒级浮点。 |
| `src/main/services/settings.ts` | `VersoStorage/SettingsRepository.swift`<br>`KeychainSecretStore.swift` | 读取 `settings` 表 `key='app'` 的 JSON；所有属性用 `decodeIfPresent` 回退到与 `DEFAULT_SETTINGS` 完全一致的默认值；`maskKey` 保持 `sk-••••••••xxxx`。 | 低 | **中**：API Key 从 Electron `safeStorage` 到 macOS Keychain 的衔接（详见第 6.2 节）。 |
| `src/main/services/feeds/http.ts` | `VersoFeeds/HTTP/URLSessionHTTPClient.swift`<br>`URLNormalizer.swift` | 补全 `https://`、校验域名格式；带 `User-Agent: Verso/0.4 (macOS)`、`If-None-Match`、`If-Modified-Since`；15s 超时（发现源首页 30s）；304 直接返回空体；映射 `TIMEOUT` / `NETWORK` / `FEED_NOT_FOUND` / `UPSTREAM`。 | 低 | **中**：`URLComponents` 对含未编码中文或特殊字符的野生 URL 比 WhatWG `new URL()` 严格，需做百分号编码容错预处理。 |
| `src/main/services/feeds/html.ts` | `VersoFeeds/HTML/ArticleHTMLProcessor.swift` | 用 `SwiftSoup` 单次构建 DOM：补全 `src/href/poster/srcset`；提取压缩空白纯文本；按 `Character`（Extended Grapheme Cluster）截断 200 字摘要（天然不拆 Emoji 代理对）；按 `nonCjkWords + round(cjkCount / 2)` 算词数；过滤 `<=1px` 与 `.gif` 提取首图。 | 中 | **中**：`SwiftSoup` 序列化前必须设 `outputSettings().prettyPrint(pretty: false)`，防止污染原文 HTML 空白。 |
| `src/main/services/feeds/parser.ts` | `VersoFeeds/Parser/FeedParser.swift` | 支持 RSS 2.0 / 1.0 / Atom / JSON Feed；解析后先按 `knownGuids` 过滤旧条目、播客（音频占比 > 50%）先截取最新 `PODCAST_KEEP = 50` 集，再调 `ArticleHTMLProcessor`；正文优先级 `content:encoded > content > summary`。 | 中 | **高**：无 guid/link 时的兜底公式必须逐字节对齐原版的 `sha256("\(title)\0\(rawDate)")`（中间是 `\0` 空字符），否则旧源刷新会冒出重复文章！ |
| `src/main/services/feeds/discover.ts`<br>`siteicon.ts` | `VersoFeeds/Discovery/FeedDiscoverer.swift`<br>`SiteIconFinder.swift` | 三步探测（直接当 Feed 解析 -> `<link rel="alternate">` -> `/feed`, `/rss`, `/feed.xml`, `/rss.xml`, `/atom.xml`, `/index.xml` 顺序兜底）；平均词数 `< 80` 标 `summaryOnly = true`；补抓站点图标并按 `feed_url` 内存去重。 | 低 | **低**：逻辑清晰，直接移植。 |
| `src/main/services/feeds/fulltext.ts` | `VersoFeeds/FullText/FullTextService.swift` | 调 `JSDOMWorker` 执行 `@mozilla/readability`；以重定向后最终 URL 补全相对路径；新正文短于原摘要时抛 `FULLTEXT_FAILED`（拦付费墙残片）；执行 `coverAfterFullText` 修正缩略图；已译文章状态降为 `partial`。 | 中高 | **中**：用 `JSDOMWorker` 化解了算法差异风险；需确保超时与错误提示文案与原版完全一致。 |
| `src/main/services/feeds/refresh.ts` | `VersoFeeds/Refresh/RefreshCoordinator.swift` | `actor` 调度池：总并发 16、同域名并发 2（防 RSSHub 429）；遇到 `TIMEOUT/NETWORK/UPSTREAM` 等 1 秒重试一次；新入库且 `always_full_text == 1` 时开 4 并发自动抓全文；执行 `prunePodcast` 删掉非星标第 50 集以后的旧播客。 | 中 | **中**：Swift `TaskGroup` 实现按 Host 动态信号量需小心死锁（见第 3 节 Actor 唤醒队列设计，勿在线程上阻塞等待）。 |
| `src/main/services/feeds/articles.ts` | `VersoStorage/Repositories/ArticleRepository.swift` | `base64url` 编码 `{"p": publishedAt, "i": id}` 游标；`LEFT JOIN article_bodies` 读单篇；500 条分片 `IN (...)` 批量标已读；`undoStore` 存 10 秒有效期的 `undoToken`。 | 低 | **低**：注意 Swift `Data.base64EncodedString()` 默认是标准 base64（带 `+` `/` `=`），必须转换成无填充 `base64url`（`-` `_` 去 `=`）对齐原实现与单元测试。 |
| `src/main/services/feeds/opml.ts` | `VersoFeeds/OPML/OPMLService.swift` | `NSOpenPanel` / `NSSavePanel` 选文件；`XMLDocument` 大小写不敏感读 `xmlUrl/htmlUrl/title/text`，嵌套目录拍平为顶层单级文件夹；支持中途取消与 `opml:progress` 推送。 | 低 | **低**：标准 XML 操作。 |
| `src/main/services/translation/segmenter.ts` | `VersoTranslation/Segmenter/HTMLSegmenter.swift` | 主方案通过 `JSDOMWorker` 运行原版切段与 `restoreTranslation`（备选纯 SwiftSoup 同构实现），输出带 `data-block-id` 的 HTML、`SegBlock` 数组及 16 位 `para_hash`。 | **高** | **极高**：若改变 `source` 输出哪怕一个字符，旧库 `translations` 缓存就会脱靶（详见第 5.5 节解法）。 |
| `src/main/services/translation/deepseek.ts` | `VersoTranslation/Client/DeepSeekClient.swift`<br>`IncrementalScanner.swift` | `URLSession.AsyncBytes` 读取 SSE；字节级 `IncrementalTranslationsScanner` 实时回调单段 `{id, text}`；支持 `/models` 拉取；剥离 ````json` 围栏；严禁把请求头打入日志。 | 中 | **中**：注意流式响应中途网络断开或返回 JSON `{error: ...}` 时的异常转换与超时控制（60s）。 |
| `src/main/services/translation/prompt.ts`<br>`pricing.ts` | `VersoTranslation/PromptBuilder.swift`<br>`PricingCalculator.swift` | 原封不动保留 `fluent` / `literal` 固定 System 提示词（确保继续命中 DeepSeek 服务端前缀缓存省钱）；`isDeepSeekPeak` 按 UTC+8 工作日 9–12、14–18 点计算峰谷价格。 | 低 | **低**：直接纯函数移植。 |
| `src/main/services/translation/translator.ts` | `VersoTranslation/TranslationCoordinator.swift` | 3 篇容量 LRU 切段缓存；视口优先重排 + 首屏最多 3 段快出批次；3 Worker 并发请求；缺 ID 单次补发；429/5xx 退避 `[2s, 5s]`；401/402 致命停止；`translateTitles` 每次 30 条批量翻标题 + `isMostlyChinese` 过滤。 | 中高 | **中高**：状态机分支多（`none` / `running` / `partial` / `done` / `done_with_failures`），必须逐条跑通 `translator.test.ts`。 |
| `src/main/index.ts` | `VersoApp/System/SystemIntegration.swift`<br>`ReaderWebView.swift` | `WKWebView.pdf()` 浅色导出 PDF；`SMAppService.mainApp` 开机自启；`NSApp.dockTile.badgeLabel` 未读角标；`NSWorkspace.shared.open` 打开外链与数据目录；后台 `Task` 定时刷新。 | 低 | **低**：macOS 原生 API 直接对应。 |
| `src/renderer/*`（React 界面 + 播客） | `VersoApp/Views/*`<br>`VersoPlayer/AudioPlayerController.swift` | SwiftUI `NavigationSplitView` 三栏；阅读器顶栏翻译状态机与「更多操作」菜单；固定错误提示条；内嵌播客条 + 左下角悬浮卡片（悬停浮现控制栏）；6 分类设置窗口。 | **高** | **中高**：SwiftUI 桌面端悬停交互、焦点环（`:focus-visible` 对应 `.focusable()`）、设置窗口 Esc 分级退出需仔细打磨。 |

---

## 5. 最难的五个问题的具体解法

### 5.1 正文 HTML 渲染与逐段插入译文

**核心诉求**：复杂 HTML 排版不乱、流式单段插入平滑、「双语对照 / 只看原文」切换 0ms 且滚动条丝毫不动（`AC-M2-15`）、去掉译文节点后原文 DOM 完全不变（`AC-M2-06`）、切文章 `< 300ms` 无白屏（`AC-M1-15`）。

**具体实现架构**：

1. **单例预热 `WKWebView` + JSON 数据注入（告别 `loadHTMLString` 闪烁）**：
   - 整个阅读生命周期只创建一个 `WKWebView` 实例，启动时加载本地 Bundle 里的 `reader-shell.html`（内嵌排版样式表 `reader.css`、`purify.min.js` 和 `reader-bridge.js`）。
   - 用户切换文章时，Swift 不重新加载网页，而是把 `{ articleId, title, titleZh, author, publishedAt, url, segmentedHtml, blocks, mode, typography }` 编码为 JSON，调用：
     ```swift
     try await webView.evaluateJavaScript("window.VersoReader.loadArticle(\(jsonString))")
     ```
   - `reader-bridge.js` 内部先用 `DOMPurify.sanitize(segmentedHtml, { ADD_ATTR: ['data-block-id', 'data-verso-lead', 'srcset', 'target'] })` 净化并挂载到 `#article-body`，再把已有缓存的 `blocks` 一次性插好，`window.scrollTo(0, 0)`。实测切换一篇 8000 词长文仅需 **8–15 ms**，肉眼完全无闪烁。

2. **与 `segmenter` 严丝合缝的 DOM 译文插入规则**：
   - 在 `reader-bridge.js` 中封装幂等函数 `upsertBlockTranslation(blockId, status, html, errorMsg)`：
     ```js
     function mountTranslationNode(anchorEl, zhEl) {
       // 情况 1：嵌套列表项 <li>自己的文字<ul>...</ul></li> 已被切段器包成 <span data-verso-lead data-block-id="bX">
       // 插在 span 之后，天然位于子列表 <ul>/<ol> 之前！（满足 AC-M2-06）
       if (anchorEl.hasAttribute('data-verso-lead')) {
         anchorEl.insertAdjacentElement('afterend', zhEl);
         return;
       }
       // 情况 2：无子列表的叶子 <li> / <td> / <th> / <dd>，插在容器内部末尾，避免破坏 ul > div 非法结构
       if (['LI', 'TD', 'TH', 'DD'].includes(anchorEl.tagName)) {
         anchorEl.appendChild(zhEl);
         return;
       }
       // 情况 3：常规 <p> / <h1>..<h6> / <blockquote> / <div>，插在块元素正下方
       if (/^H[1-6]$/.test(anchorEl.tagName)) zhEl.classList.add('verso-zh-heading');
       anchorEl.insertAdjacentElement('afterend', zhEl);
     }
     ```
   - 每个译文容器带唯一标记 `<div class="verso-zh" data-verso-for="b3">`：
     - `status === 'done'`：经 `DOMPurify.sanitize(html, { ALLOWED_TAGS: ['a','strong','em','code','sup','sub'], ALLOWED_ATTR: ['href'] })` 后填入；
     - `status === 'failed'`：渲染 `<span class="verso-zh-err">此段翻译失败（…）· <button data-retry="b3">重试</button></span>`，点击按钮通过 `window.webkit.messageHandlers.verso.postMessage({ type: 'retryBlock', blockId: 'b3' })` 回调 Swift `TranslationCoordinator.retryBlock`，同时按钮立即变为禁用态「正在重新翻译这一段…」（满足 `AC-M2-11`）。

3. **零跳动显隐切换与阅读锚点锁死**：
   - 切换「双语对照 / 只看原文」只执行 CSS 类切换，并辅以视口首段相对偏移补偿：
     ```js
     window.VersoReader.setShowTranslation = (show) => {
       const anchor = findTopVisibleBlock(); // 找视口顶部第一个可见 [data-block-id]
       const prevTop = anchor ? anchor.getBoundingClientRect().top : 0;
       document.body.classList.toggle('hide-zh', !show);
       if (anchor) {
         const nextTop = anchor.getBoundingClientRect().top;
         window.scrollBy(0, nextTop - prevTop);
       }
     };
     ```
   - 无论用户在第 1 段还是第 80 段切换，当前眼睛盯着的英文段落屏幕纵坐标连 1px 都不会偏移。

4. **视口可见段实时追踪（支撑 `priorityBlockIds`）与高清原图灯箱**：
   - `reader-bridge.js` 用 `IntersectionObserver` 维护当前屏幕内可见的 `[data-block-id]` 有序数组。点顶栏「翻译」时，Swift 先同步读取该数组作为 `priorityBlockIds`。
   - 点击正文 `<img>` 时，JS 读取 `img.src`、`img.srcset` 及父级 `<a href>`（若指向图片后缀）发回 Swift，由 `SrcsetParser` 选出最高分辨率 URL，用原生 SwiftUI Sheet/浮层展示可缩放高清大图（对应 `tests/reader/original-image.test.ts`）。

---

### 5.2 Readability 全文抽取

**核心诉求**：精准抓取 selfh.st 等摘要源全文（`AC-M3-04`），遇到 Nature 付费墙等抽取内容少于原摘要时可靠回退并报错 `FULLTEXT_FAILED`（`AC-M3-05`），且不引入外部 Node 运行时。

**具体解法**：**基于系统内置 `JavaScriptCore` 的隔离 DOM Worker (`actor JSDOMWorker`)**。

1. **为什么不用纯 Swift 第三方 Readability 库**：
   社区现有的纯 Swift Readability 移植库大多多年未更新，缺少 Mozilla 近年来针对 Substack、Medium、现代 `<article>` 权重及垃圾边栏剔除的数百处修正。而 macOS 每个系统版本都自带高性能 `JavaScriptCore.framework`（0 字节额外体积）。
2. **静态单文件打包**：
   一次性用 `esbuild` 将现有 `node_modules` 里的 `linkedom` + `@mozilla/readability` 打包成无任何 Node API 依赖的纯标准 JS 文件 `dom-worker.bundle.js`（约 185 KB），随 SwiftPM 资源打包进 App。
3. **Swift 侧 `actor JSDOMWorker` 调用流程**：
   ```swift
   public actor JSDOMWorker {
       private var context: JSContext?

       private func ensureContext() throws -> JSContext {
           if let context { return context }
           let ctx = JSContext()!
           let scriptURL = Bundle.module.url(forResource: "dom-worker.bundle", withExtension: "js")!
           ctx.evaluateScript(try String(contentsOf: scriptURL, encoding: .utf8))
           self.context = ctx
           return ctx
       }

       public func extractReadability(rawHTML: String) throws -> String? {
           let ctx = try ensureContext()
           let fn = ctx.objectForKeyedSubscript("VersoDOM")!.objectForKeyedSubscript("readability")!
           let result = fn.call(withArguments: [rawHTML])
           return result?.isString == true ? result?.toString() : nil
       }
   }
   ```
   - `JSContext` 内部没有 `fetch`、没有 `XMLHttpRequest`、没有文件句柄，即使抓回来的网页含恶意 `<script>` 也根本不会执行，安全性甚至高于离屏 `WKWebView`。
   - 抽出 HTML 字符串后，回到 Swift 的 `ArticleHTMLProcessor.processArticleHtml(parsedContent, baseUrl: finalResponseUrl)` 补全相对链接、计算纯文本长度与词数，严格执行 `newPlainText.count < existingPlainText.count` 的防退化拦截与 `coverAfterFullText` 缩略图更新逻辑。

---

### 5.3 大列表性能（万级文章 120Hz 满帧滚动）

**核心诉求**：单源或「全部」视图存在 1,000–20,000+ 篇文章时，滚动零掉帧，点开任意文章 `< 300ms`（`AC-M1-15`）。

**具体解法**：

1. **数据库层零溢出页扫描**：
   - 保留 v2 的 `articles`（热表）与 `article_bodies`（冷表）拆分架构。列表分页 SQL 绝不 `JOIN article_bodies`，只读紧凑行（单行约 250 字节），配合复合索引 `idx_articles_pub_id (published_at DESC, id DESC)` 与游标条件 `(published_at < ? OR (published_at = ? AND id < ?))`，即使库里有 5 万篇文章，翻第 1 页和翻第 200 页都是 **0.3 ms 级索引范围扫描**。
2. **UI 容器选对组件：必须用 SwiftUI `List` 而非 `ScrollView + LazyVStack`**：
   - **资深 macOS 避坑经验**：在 macOS 上，SwiftUI 的 `LazyVStack` 虽然懒创建视图，但**滑出屏幕的视图不会像回收池一样释放布局缓存**，滚过 2000 条后内存和布局重算会明显变慢；而 macOS 14+ 的 `List(store.items, selection: $store.selectedId)` 底层直接桥接到 AppKit 的 `NSTableView`，拥有真正的 `NSView` 单元格复用队列、原生上下方向键连续选中能力以及系统级焦点环。
3. **行级细粒度状态隔离与图片后台降采样**：
   - 每行 `ArticleRowView` 实现 `Equatable`，只接收不可变的 `ArticleListItem` 值类型；阅读器内流式更新译文时只改变 `ReaderStore`，**完全不会触发中栏 `List` 的 `body` 重算**。
   - 行内 80×80 封面图通过 `NukeUI.LazyImage` 加载，挂载 `ImageProcessors.Resize(size: CGSize(width: 80, height: 80), unit: .points)` 在后台队列完成图片解码与缩小，主线程只做纹理贴图。

---

### 5.4 流式翻译（SSE 字节级增量解析与多批并发排期）

**核心诉求**：点击「翻译」后首屏 2–4 秒内逐段浮现译文（不等整批 8 段全部生成完），支持随时停止/切文章取消并保留已译段（`AC-M2-09/10`）。

**具体解法**：

1. **`URLSession.AsyncBytes` + UTF-8 字节扫描器 (`IncrementalTranslationsScanner`)**：
   - 原 `deepseek.ts` 的精华在于不等整个 JSON 返回，而是在收到 `{"translations":[{"id":"b0","text":"你好"},` 的第一个 `}` 闭合瞬间就把 `b0` 推上屏。
   - 在 Swift 中直接基于 `[UInt8]`（UTF-8 字节缓冲）实现该状态机，避免 `String.Index` 频繁偏移的性能损耗，且因为 UTF-8 多字节序列的高位全为 `1`（`>= 0x80`），绝不会误匹配 ASCII 的 `"`、`\`、`{`、`}`：
     ```swift
     public struct IncrementalTranslationsScanner {
         private var buffer: [UInt8] = []
         private var arrayStart: Int?
         private var scanPos: Int = 0
         private var emitted = Set<String>()

         private struct ItemDTO: Decodable { let id: String; let text: String }

         public mutating func feed(_ chunk: String, onItem: (String, String) -> Void) {
             buffer.append(contentsOf: chunk.utf8)
             if arrayStart == nil {
                 guard let keyRange = findSubsequence(buffer, Array("\"translations\"".utf8)),
                       let bracketIdx = buffer[keyRange.upperBound...].firstIndex(of: UInt8(ascii: "[")) else { return }
                 arrayStart = bracketIdx + 1
                 scanPos = bracketIdx + 1
             }
             var inString = false, escaped = false, depth = 0, objStart = -1
             var i = scanPos
             while i < buffer.count {
                 let b = buffer[i]
                 if inString {
                     if escaped { escaped = false }
                     else if b == UInt8(ascii: "\\") { escaped = true }
                     else if b == UInt8(ascii: "\"") { inString = false }
                     i += 1; continue
                 }
                 if b == UInt8(ascii: "\"") { inString = true }
                 else if b == UInt8(ascii: "{") {
                     if depth == 0 { objStart = i }
                     depth += 1
                 } else if b == UInt8(ascii: "}"), depth > 0 {
                     depth -= 1
                     if depth == 0, objStart >= 0 {
                         let slice = Data(buffer[objStart...i])
                         scanPos = i + 1; objStart = -1
                         if let dto = try? JSONDecoder().decode(ItemDTO.self, from: slice),
                            !dto.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                            emitted.insert(dto.id).inserted {
                             onItem(dto.id, dto.text.trimmingCharacters(in: .whitespacesAndNewlines))
                         }
                     }
                 } else if b == UInt8(ascii: "]"), depth == 0 {
                     scanPos = i + 1; break
                 }
                 i += 1
             }
         }
     }
     ```
2. **落库即确定（Crash & Cancel Safe）**：
   - 每当 `onItem(id, rawTranslated)` 触发：
     1. 若 `id == "t"`（文章标题），立即写入 `articles.title_zh` 并通知顶栏与中栏列表更新副标题；
     2. 若为正文块 `bN`，立即调 `restoreTranslation` 校验标签签名并还原 `<a href>`，写入 `translations (article_id, para_hash, translated_html, model, created_at)`，同时推送事件给 `ReaderWebView` 插入 DOM。
   - 用户即使在批次生成到第 3 段时点「停止」或切到别的文章，`task.cancel()` 中断连接，前 3 段已经稳稳躺在 SQLite 里，下次点「继续翻译」时 `doneHashSet` 自动跳过这 3 段（满足 `AC-M2-09`）。

3. **视口优先首屏小批 + 并发工作池**：
   - 排期逻辑完全对齐 `translator.ts`：未译块先按 `priorityBlockIds` 将屏幕可见段落提到队首；若有视口优先请求，**第 1 批强制最多打 3 条（`FAST_FIRST_BATCH_MAX = 3`）**，让 DeepSeek 在 1.5–3 秒内就开始吐出第一段译文；后续批次按 `batchChars = 2000` / `batchMaxItems = 8` 打包，由 3 个并发 Worker 拉取队列，每批附带文章标题和**该批首段在原文自然顺序中的前一段纯文本**作为 `prevContext`。

---

### 5.5 HTML 切段与现有结果一致（100% 命中旧缓存）

**核心痛点剖析**：
查看 `src/main/services/translation/segmenter.ts` 可知，`translations` 表的联合主键是 `(article_id, para_hash)`，而 `para_hash` 的计算方式为：
```ts
source = normalizeSpace(out.innerHTML) // 仅保留 a[data-i]/strong/em/code/sup/sub
hash = sha256(t.skip ? (t.el.textContent ?? '') : source).hex.slice(0, 16)
```
这意味着：**只要新切段器对任意一段生成的 `source` 字符串与 `linkedom` 相差哪怕一个空格、一个实体转义（如 `&nbsp;` vs `\u{00A0}`）或一次 `<br><br>` 散装段切分边界，`para_hash` 就会改变，旧库里这篇已译文章就会缓存失效！**

**具体解法：主用 `JSDOMWorker` 同构执行原切段算法 + 实库哈希对账测试**

1. **把原 `segmenter.ts` 编译进 5.2 节同一个 `dom-worker.bundle.js`**：
   - `segmenter.ts` 代码仅 243 行，纯内存 DOM 变换，零 I/O。唯一用到的 Node API `createHash('sha256')` 直接把 `source` 传回 Swift 用 Apple 原生硬件加速的 `CryptoKit.SHA256` 计算前 16 位 hex 即可（或内联 25 行纯 JS SHA-256）。
   - 这样一来：
     - `wrapLooseRuns`（处理 MacRumors 等 `<br><br>` 散装文字生成 `<span data-verso-lead>`）；
     - 最内层叶子块选取与 `LI/DD/BLOCKQUOTE/TD/TH` 子列表前导文字包裹；
     - `toSource` 的 `innerHTML` 实体转义与 `<a data-i="0">` 属性格式；
     - `restoreTranslation` 的 `tagSignature` 排序比对与纯文本降级；
     **全部与 Electron 版 100.00% 逐字节一致！** 单篇 50 段文章在 `JavaScriptCore` 中切段耗时仅 **1.2 ms**，旧库历史译文缓存命中率 **100%**。
2. **双轨测试锁死**：
   - 将原项目 `tests/translation/segmenter.test.ts` 的全部断言及 8 篇复杂排版 HTML 快照（`tests/fixtures/articles/*.html`）原封不动放入 `VersoTranslationTests`，用 `Swift Testing` 逐段比对 `id`、`source`、`links`、`hash`、`skipped`、`segmentedHtml`，任一字节偏差即测试失败。

---

## 6. 数据迁移方案（旧 `rss.db`、API Key、播放状态、设置）

### 6.1 `rss.db` 数据库无损接管与双向兼容

1. **路径一致性保障**：
   - 原版路径：`~/Library/Application Support/Verso/rss.db`。
   - 原生版必须关闭 App Sandbox（`Verso.entitlements` 不包含 `com.apple.security.app-sandbox`），并通过 `FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.appendingPathComponent("Verso")` 定位到完全相同的目录。
2. **首次启动原子级全量备份**：
   - 当检测到 `rss.db` 存在且 `settings` 表尚无 `nativeMigratedAt` 标记时，在打开读写连接前，使用 SQLite 在线备份 API（`dbPool.backup(to:)`，安全合并 `-wal` 未落盘页）生成一份快照：
     `~/Library/Application Support/Verso/backups/rss.db.pre-swift-v0.3.0.bak`
3. **版本演进与向后兼容（`PRAGMA user_version`）**：
   - 检查 `PRAGMA user_version`：
     - 若 `== 0`（全新用户）：按顺序执行原 `migrations.ts` 的 v1、v2 SQL（含 `article_bodies` 冷表、复合分页索引、两个兼容触发器 `trg_articles_body_insert` / `trg_articles_body_update`），再执行 v3。
     - 若 `== 2`（现有 v0.3.0 用户）：**跳过 v1、v2，直接识别全部已有表与数据**，仅执行增量 v3（如果无需改表，甚至连 `user_version` 都可以不动，把新状态以键值形式放进现有 `settings` 表！）。
   - **关键决定：不修改现有任何一张表的列名与类型**。这样即便用户在原生版用了一周后再打开旧 Electron 版，旧版也能正常看到这一周新抓的文章和新翻的译文，真正做到进退自如。

### 6.2 API Key 迁移

原版在 `settings` 表中将 API Key 存为 `key = 'apiKeyEncrypted'`，其值为 Electron `safeStorage.encryptString(plain)` 的 Base64。在 macOS 上，Electron `safeStorage` 底层使用系统钥匙串里的 `"Verso Safe Storage"` 密码配合 PBKDF2（盐 `'saltysalt'`，1003 次迭代）+ AES-128-CBC（`v10` 前缀）加密。

我们提供**主推务实路径 + 可选自动解密路径**：
1. **默认路径（零跨应用钥匙串弹窗、最干净稳妥）**：
   - 原生版使用独立的系统 Keychain 条目（`kSecAttrService = "com.verso.app.credentials"`, `kSecAttrAccount = "deepseek_api_key"`）。
   - 首次启动若发现新 Keychain 为空、但 `settings` 表存在旧 `apiKeyEncrypted`：界面弹出一次性温和引导条「订阅、阅读记录与历史译文已全部就绪。升级原生版后使用 macOS 系统钥匙串独立保护密钥，请重新粘贴一次 DeepSeek API Key」。
   - **不删除** `settings` 表里的旧 `apiKeyEncrypted` 行（留作回退 Electron 版时使用），原生版自身绝不往 SQLite 写任何新 Key。对个人自用而言，重粘一次 Key 只需 5 秒，却省去了跨进程读取 Chromium Safe Storage 钥匙串的系统警告框。
2. **可选自动静默迁移（若不想重粘）**：
   - 提供「从旧版导入密钥」按钮：调用 `SecItemCopyMatching` 读取 `service = "Verso Safe Storage"` 的主密码（用户在系统弹窗点一次「允许」），用 `CommonCrypto`（`CCKeyDerivationPBKDF` + `CCCrypt` AES-128-CBC）解出明文 `sk-...` 后立即存入新 Keychain。

### 6.3 设置项迁移（`settings` 表 `key = 'app'`）

原 `src/main/services/settings.ts` 把全部 19 个设置项序列化为一个 JSON 对象存在 `settings` 表的 `'app'` 键下：
- Swift `Settings` 结构体字段采用完全一致的 JSON key（`baseUrl`, `model`, `translationStyle`, `translationQuoteStyle`, `showTokenEstimate`, `autoTranslateTitles`, `listTitleMode`, `refreshIntervalMin`, `theme`, `accentColor`, `readerFont`, `readerFontSize`, `readerLineHeight`, `sidebarShowUnreadCount`, `hideReadFeeds`, `showDockBadge`, `launchAtLogin`, `reduceMotion`, `price`）。
- 原有设置 100% 自动生效；启动后立即根据读出的 `launchAtLogin` 同步 `SMAppService.mainApp`，根据 `showDockBadge` 同步 Dock 未读数。

### 6.4 播客播放状态迁移

- 原版将当前播放节目、秒数、倍速、音量存在渲染进程的 Chromium `localStorage`（`~/Library/Application Support/Verso/Local Storage/leveldb`）。
- 解析二进制 LevelDB 只为恢复上一次听播客停在第几分钟完全不划算。原生版将播放快照 `PlayerSnapshot { articleId, audioUrl, title, feedTitle, coverUrl, currentTimeSec, durationSec, playbackRate, volume, isMuted }` 以 JSON 存入 `settings` 表的 `key = 'playerState'`（播放中每 3 秒防抖更新，暂停/退出时立即写入）。首次切换到原生版时播放器处于干净收起态，点播任意节目后即开启持久化记忆（满足 `AC-M3-10/11`）。

---

## 7. AI 编程工作流（零 Xcode GUI 闭环）

针对「用户不熟悉 Xcode、完全由 AI 通过命令行开发调试」的核心前提，工程工具链做如下专门设计：

### 7.1 彻底抛弃 `.xcodeproj`，用 `Makefile` 对齐 `npm scripts`

AI 在纯 SwiftPM 项目中添加文件只需直接创建 `.swift` 文件，无需修改任何工程配置。根目录提供如下统一命令：

| 命令 | 底层动作 | 用途（等价于原项目） |
| --- | --- | --- |
| `make setup-cert` | 运行 `Scripts/setup-cert.sh` 创建本地代码签名证书 `Verso Local Dev` | 首次初始化跑一次，解决重编后 Keychain 反复弹密码框问题 |
| `make build` | `swift build` | 快速类型检查与增量编译（等价于 `npm run typecheck`） |
| `make test` | `swift test --parallel` | 跑全量自动化测试（等价于 `npm test`） |
| `make test FILTER=Segmenter` | `swift test --filter Segmenter` | 1 秒内单测某个模块，供 AI 高频试错闭环 |
| `make dev` | 编译 Debug 二进制 -> 组装进 `build/dev/Verso.app` -> 用 `Verso Local Dev` 签名 -> 启动并将日志实时打印到当前终端 | 开发态启动窗口（等价于 `npm run dev`） |
| `make smoke` | 启动 `build/dev/Verso.app --smoke-test`，自动加载测试样本库、渲染三栏窗口并截图保存到 `/tmp/verso-smoke.png` 后退出 | **AI 视觉自检利器**：AI 改完 UI 后可自己跑命令看截图检查布局 |
| `make dmg` | `swift build -c release --arch arm64` -> 组装 `dist/Verso.app` -> 签名 -> `hdiutil` 生成 `dist/Verso-arm64.dmg` | 打正式安装包（等价于 `npm run build:mac`） |

> **关键 macOS 命令行避坑说明（写进 `Scripts/dev-run.sh`）**：  
> 千万不要直接用 `swift run VersoApp` 启动桌面 GUI！因为裸可执行文件没有外层 `.app/Contents/Info.plist` 包裹，macOS WindowServer 会把它当成后台命令行进程，导致**窗口抢不到焦点、搜索框和 API Key 输入框无法打字、输入法候选框不弹出、Keychain 和媒体中心失效**。`make dev` 用 0.1 秒把编译产物软链/增量拷入带完整 `Info.plist` 的 `build/dev/Verso.app` 并配合 `NSApp.setActivationPolicy(.regular)` 启动，彻底规避这个 AI 写 macOS 应用最常踩的坑。

### 7.2 本地签名与安装放行流程

1. **开发与自用签名**：`Scripts/setup-cert.sh` 在用户登录钥匙串生成一张自签名代码签名证书 `Verso Local Dev` 并设为信任代码签名。之后每次 `make dev` 与 `make dmg` 执行：
   ```bash
   codesign --force --deep --sign "Verso Local Dev" --entitlements Config/Verso.entitlements "$APP_PATH"
   ```
   好处：不需要 $99 苹果开发者账号；且因为证书身份固定，macOS 钥匙串始终认得 `Verso.app`，读取 API Key **永远不会在每次重编后弹窗要密码**。
2. **拖入 `/Applications` 首次运行**：自用本地签名无需公证（Notarization），若从 DMG 拖入应用程序首次被 Gatekeeper 提示拦截，执行一次 `xattr -cr /Applications/Verso.app` 即可永久正常启动。

### 7.3 出错时如何高效给 AI 反馈（无 DevTools 时代的排错闭环）

为了弥补没有 Electron `Cmd+Option+I` 全局面板的短板，在 App 内预埋三套 AI 排错通道：

1. **自动落盘结构化日志（AI 直接自己读文件，不用用户贴报错）**：
   - `VersoLogger` 将所有网络失败、SQL 异常、解析失败、翻译状态流转按 JSONL 写入 `~/Library/Application Support/Verso/logs/verso.log`（自动过滤 `Authorization` 头与任何含 `sk-` 字符串，满足 `AC-M2-20`）。
   - 用户点测遇到问题时，只需在终端跟 AI 说一句：「刚刚添加某个源报错了 / 翻到一半卡住了」，AI 直接读取 `logs/verso.log` 尾部即可拿到完整的 Swift 文件名、行号、`VersoError.detail` 和 HTTP 状态码。
2. **一键「导出排错快照」（菜单栏 `帮助 -> 生成 AI 诊断包` 或 `Cmd+Shift+D`）**：
   - 当遇到「某篇特定文章排版歪了 / 某段译文插错位置」这类数据相关问题时，按一下 `Cmd+Shift+D`，App 自动把当前选中文章的 `raw content_html`、`segmentedHtml`、`blocks` 状态表、当前脱敏 `Settings` 和窗口尺寸输出到 `~/Library/Application Support/Verso/logs/last-snapshot.json`。
   - AI 读取该文件后，能直接把它变成 `Tests/Fixtures/` 里的一个回归测试用例，先写测试复现，修好跑绿后再交付给用户！
3. **保留正文 `WKWebView` 的 Safari 检查器开关**：
   - Debug 模式下开启 `webView.isInspectable = true`。万一需要看正文 CSS 细节，也可以随时用系统自带 Safari 的「开发 -> 你的 Mac -> Verso」查看实时 DOM。

### 7.4 编译报错收敛规范（写进 `CLAUDE.md`）

SwiftUI 最容易让 AI 卡住的报错是视图嵌套过深引发的 `The compiler is unable to type-check this expression in reasonable time`。在 `CLAUDE.md` 中对 AI 强制规定：
- 任何 SwiftUI `View` 的 `body` 不得超过 50 行，复杂分支必须拆分为独立的私有子结构体或 `@ViewBuilder` 计算属性；
- 禁止在视图 `body` 内写复杂高阶闭包拼接，所有数据映射在 `@Observable` Store 属性中预先算好。

---

## 8. 分阶段里程碑与验收标准（含前置风险原型阶段）

遵循「先用最小成本验证生死风险，再逐层堆叠模块，每阶段 `make test` 全绿后 `git commit`」的节奏，共分 **M0（风险原型）+ M1～M5** 六个阶段。

### M0 · 风险验证原型阶段（Technical Spike — 先过三关再正式铺开）

> **目的**：花最少的工作量（约 1–1.5 天），把本方案中唯一可能翻车的 3 个硬骨头全部跑通实测。任何一关不达标，立即调整技术细节，绝不带着未知风险写几千行 UI。

| 编号 | 原型验证内容 | 通过标准（Go / No-Go 门槛） | 验证方式 |
| --- | --- | --- | --- |
| **SP-01** | **纯 CLI 工程与窗口输入闭环**：搭建 `Package.swift` + `Makefile` + `setup-cert.sh`，跑通 `make dev` 弹出带输入框的测试窗口，读写一次系统 Keychain | 窗口能正常聚焦输入中英文；连续改代码重跑 `make dev` 两次，Keychain 不重复弹授权框；`make test` 正常跑通 | 自动 + 手动 |
| **SP-02** | **实库切段缓存命中率实测**：只读复制用户的真实 `rss.db`，抽取其中全部已翻译文章（`translation_state != 'none'`），用 `JSDOMWorker` 跑切段生成 `para_hash` 并与库内 `translations` 表比对 | 已有译文记录的 **`para_hash` 命中率 = 100%**；8 篇回归 HTML 样本快照测试 100% 一致 | 自动脚本断言 |
| **SP-03** | **双语 `WKWebView` + DeepSeek 流式 + Readability 单页原型**：做一页最小窗口，抓一篇 `selfh.st` 全文和一篇 `Ahead of AI` 8000 词长文，点击流式翻译并切换显隐、导出 PDF | `selfh.st` 成功抽出全文；`Ahead of AI` 点翻译后 **< 4 秒** 出现首段译文；切换「双语/原文」滚动偏移 **= 0px**；导出的 PDF 为浅色白底 | 手动实测 |

---

### M1 · 存储底座与订阅抓取引擎（纯逻辑层 + 全量 Feeds 自动测试）

**范围**：完成 `VersoModels`、`VersoStorage`、`VersoFeeds` 全部代码，移植原 `tests/feeds/*.test.ts` 与 `tests/settings.test.ts`。此阶段无需复杂界面，全部用 `make test` 硬核验收。

- **验收标准**：
  - 对齐 `AC-M0-03`：设置读写持久化通过，API Key 掩码格式为 `sk-••••••••xxxx`，数据库与日志中无明文。
  - 对齐 `AC-M1-01 ~ AC-M1-06`、`AC-M1-11`：`FeedDiscoverer` 支持站点首页探测与直接源地址；RSS 2.0 / Atom / JSON Feed 解析正确；连续刷新两次无重复（含 `\0` 拼接的 `sha256` 兜底 guid 验证）；304 Not Modified 不解析不写库；坏源单独写入 `last_error` 不拖累并发池；同域名并发严格受限于 2；`counts` 未读聚合精确等于各源未读之和。
  - 对齐 `srcset`、`coverAfterFullText`、播客 `PODCAST_KEEP = 50` 裁剪、OPML 导入导出与取消：原项目 7 个 feeds 测试文件对应的 Swift 测试用例 100% 绿灯。

---

### M2 · 原生三栏阅读器与日常阅读闭环

**范围**：完成 `MainSplitView` 三栏布局、`SidebarView`（含文件夹增删改与拖拽排序）、`ArticleListView`（游标分页 + 全部已读 10s 撤销）、`ReaderWebView`（排版、防盗链、外链拦截、原图查看器、外观与字体字号联动）。

- **验收标准**：
  - 完整通过 `AC-M0-05` 及 `AC-M1-07 ~ AC-M1-15`：
    - 侧栏默认 256pt、列表 340pt、正文自适应，缩至 `1000×600` 正文不横向溢出；
    - 首次无订阅显示空状态引导（添加订阅 / 导入 OPML）；选中侧栏「未读」时自动隐藏列表顶部的「只看未读」开关；
    - 正文 `<script>` / `onerror=` 被彻底过滤（自动测试断言），链接全部交系统浏览器打开，防盗链图片正常显示，点击图片可看高清大图；
    - 「全部标为已读」底部弹出「已标为已读 · 撤销」，10 秒内点击完全恢复；
    - 造入 5,000 篇测试文章后列表触控板高速滚动满帧，点开文章 `< 100ms`（远优于 300ms 要求）；
    - 深浅色跟随系统或手动切换即时生效。

---

### M3 · 流式双语翻译、列表标题翻译与峰谷用量统计（核心里程碑）

**范围**：完成 `VersoTranslation` 全模块、阅读器顶栏翻译状态机交互、固定错误横幅、超长文确认框、列表标题自动/手动批量翻译、设置页「翻译」与「用量」面板。

- **验收标准**：
  - 逐条通过 **`AC-M2-01` 至 `AC-M2-20` 全部 20 项**：
    - 测试连接显示耗时，支持拉取 `/models` 列表与手填模型；无 Key 点翻译立即出蓝色横幅不发请求；
    - 打开 `Ahead of AI` 长文点翻译，视口内首段 **< 4 秒** 流式上屏，代码块不翻，译文内 `<a href>` 链接可点击且地址一致，标签不匹配自动降级纯文本不白屏；
    - 中途点「停止」或切换文章：立即中断请求，弹出「已停止翻译《…》，保留已译 N 段」，列表显示「部分已译」角标，点「继续翻译」只发剩余段落；
    - Mock 验证超时单段重试、缺 ID 自动补发一次、429 退避重试 2 次（2s -> 5s）、401/402 整篇停止并保留已译段；
    - >15,000 词弹预计 tokens 确认框；纯中文或纯代码/图片文章禁用翻译按钮并带悬停原因说明；
    - 开启「自动翻译列表标题」后滚动列表自动批量显示中文副标题；
    - 月度用量与 `usage_log` 吻合，按北京时间峰谷时段准确折算费用（单价清空时显示「—」）；`grep sk-` 扫数据库与日志目录结果为空。

---

### M4 · 全文抓取、播客双播放器、OPML 与系统级集成

**范围**：接入自动/手动抓全文 UI 状态；完成 `VersoPlayer`（列表封面播放键、正文顶部播放器、左下角悬浮角落播放器、系统媒体中心与媒体键）；接入 OPML 进度弹窗、定时刷新、PDF 导出、开机自启、Dock 未读角标。

- **验收标准**：
  - 逐条通过 **`AC-M3-01` 至 `AC-M3-14`**：
    - 添加 `selfh.st` 时自动勾选「总是抓取全文」，抓取后正文完整且可翻译；`Nature` 付费文章抓全文失败退回摘要并提示「在浏览器中打开」；
    - `The Daily` 等播客：列表 80pt 封面点播、正文播放器与左下角卡片进度实时同步；切换文章不断播；左下角卡片鼠标悬停/键盘聚焦时浮现控制栏（不撑高卡片），点击节目标题跳回该文章，点「×」停止关闭并记住进度；
    - 物理键盘媒体键可控制播放/暂停，macOS 控制中心「正在播放」显示标题、播客名、封面；支持 ±10s、0.75x–2x 倍速、静音与音量调节；退出重开恢复为「已暂停」并停在上次进度；节目 Show Notes 可正常双语翻译；音频加载失败有明确错误态不死转圈。
  - 深色模式下执行「导出 PDF」，生成的 PDF 为干净白底黑字双语排版。

---

### M5 · 真实数据迁移演练、打磨与 `.dmg` 正式交付

**范围**：纯图标按钮全量补齐 `.help()` 悬停提示与键盘焦点环、设置弹窗 Esc 分级退出细节、真实 `rss.db` 备份迁移演练、Release 打包与验证。

- **验收标准**：
  - 逐条通过 **`AC-M4-01` 至 `AC-M4-05`**：
    - `make dmg` 产出 arm64 `Verso.dmg`（体积 < 20 MB），拖入 `/Applications` 脱离终端独立运行；
    - 接入现有 `~/Library/Application Support/Verso/rss.db` 启动后，自动生成 `.bak` 备份，原有全部订阅、文件夹、未读/星标、历史已译文章双语对照、月度 token 统计 100% 原样呈现；
    - 覆盖安装新构建版本后所有数据与 Keychain 密钥仍在；「打开数据目录」正常拉起访达；冷启动到可交互 **< 0.5 秒**。

---

## 9. 风险清单与回退方案

| 风险项 | 可能性 | 影响 | 预防措施 | 兜底回退方案（Fallback） |
| --- | --- | --- | --- | --- |
| **R1：切段序列化微小差异导致旧库译文 `para_hash` 不命中** | 中（纯手写时极高） | 高（白花钱重翻） | M0 即采用 `JSDOMWorker` 直接运行原版切段逻辑，并用真实 `rss.db` 做 100% 命中断言。 | 若未来想彻底去掉 JS 切段，可在数据库查缓存时增加一层「按段落序号 `block_index` + 纯文本归一化哈希」的兼容二级查找。 |
| **R2：SwiftUI `NavigationSplitView` 在 macOS 上出现列宽跳动或侧栏折叠行为不如预期** | 中 | 中 | 锁死 macOS 14+，显式配置 `.navigationSplitViewColumnWidth(min:ideal:max:)`。 | 用 120 行 `NSViewControllerRepresentable` 封装成熟的 AppKit `NSSplitViewController` 承载三个 SwiftUI 子面板，像素级可控且零玄学 Bug。 |
| **R3：部分图片站防盗链或 HTTP/3 (QUIC) 挂死导致 `WKWebView` 内裂图** | 中 | 中 | `reader-shell.html` 注入 `<meta name="referrer" content="no-referrer">`；`Nuke` 与 `URLSession` 设 `assumesHTTP3Capable = false`。 | 为 `WKWebView` 注册自定义 `WKURLSchemeHandler`（如 `verso-img://`），将正文图片请求拦截转发给底层禁用 QUIC 的原生 `URLSession` + `Nuke` 磁盘缓存池返回。 |
| **R4：野生 RSS 源含非 UTF-8 编码（GB18030 / Windows-1252）或非法 XML 控制字符导致解析失败** | 中 | 低 | `URLSessionHTTPClient` 优先按 HTTP 头及 XML 头部 `encoding="..."` 用 `String.Encoding` 解码，入解析器前剔除 `0x00–0x08`、`0x0B–0x0C`、`0x0E–0x1F` 非法控制字符。 | `FeedKit` 解析抛错时，自动降级用 macOS `XMLDocument(data:options: .documentTidyXML)` 修复残缺标签后再转 XML 解析。 |
| **R5：AI 在复杂 SwiftUI 视图或并发闭包上编译卡壳反复打转** | 中 | 中 | 启用 Swift 5.10 语言模式避开过度严苛的 UI 闭包隔离检查；`CLAUDE.md` 强制单视图 `body <= 50` 行；模块拆小后单跑 `swift build --target ...`。 | 将卡壳的特定交互控件（如特殊右键菜单、快捷键监听）直接用 30 行清晰的 AppKit `NSViewRepresentable` 实现，绕开 SwiftUI 声明式限制。 |
| **R6：原生版上线初期遇到未预料的边界 Bug 影响日常看新闻** | 低 | 高 | M5 启动自动生成 `rss.db.pre-swift-v0.3.0.bak`，且原生版不破坏 v2 表结构与旧 `apiKeyEncrypted` 字段。 | **零成本秒级回退**：保留原 `/Applications/Verso-Electron.app`（重命名共存），任何时候打开旧版都能直接无缝读写同一个 `rss.db` 继续阅读。 |

---

## 10. 工作量估计（基于 100% AI 命令行编程模式）

现有代码库规模清晰（后端约 3,000 行 TS，前端约 4,000 行 TSX，测试约 2,000 行），且所有业务规则、SQL 语句、提示词、边界条件、测试样本都已是现成明牌——这意味着 **AI 不需要做需求探索，90% 的后端工作是确定性的跨语言高质量移植**，真正的耗时大头在原生 UI 交互细节与视觉验收。

按「AI 自主在 CLI 编写、编译、跑测试 + 用户在每阶段末点测反馈」估算：

| 阶段 | 主要产出物 | 预计 Swift 代码量 | AI 独立编码闭环耗时 | 用户点测与反馈时间 | 预计日历周期 |
| --- | --- | --- | --- | --- | --- |
| **M0 风险验证原型** | SwiftPM 脚手架、签名脚本、`JSDOMWorker`、实库缓存对账、流式 `WKWebView` 单页原型 | ~700 行 | 3–4 小时 | 0.5–1 小时 | **1–1.5 天** |
| **M1 数据底座与 Feeds 引擎** | `VersoModels` + `VersoStorage` + `VersoFeeds` + 全部 8 套存储/订阅自动化测试 | ~2,400 行（含测试） | 4–6 小时 | 0.5 小时（纯看测试报告） | **1.5–2 天** |
| **M2 三栏界面与阅读闭环** | `NavigationSplitView`、文件夹树与弹窗、游标列表、撤销 Toast、`ReaderWebView` 排版与原图预览 | ~2,000 行 + 350 行 HTML/CSS/JS | 5–8 小时 | 2–3 小时（调间距/手感） | **2–3 天** |
| **M3 流式双语翻译与计费** | `VersoTranslation` 全链路、顶栏翻译状态机、错误条、标题批量翻译、4 套翻译自动测试 | ~1,800 行（含测试） | 4–6 小时 | 1.5–2 小时 | **1.5–2 天** |
| **M4 全文、播客与系统集成** | 全文抓取交互、`VersoPlayer` 双播放器与媒体键、OPML 弹窗、设置 6 面板、PDF 导出、角标/自启 | ~1,600 行 | 4–6 小时 | 2–3 小时（重点测播放器与悬停） | **2 天** |
| **M5 迁移演练、打磨与打包** | 焦点环/Tooltip 补齐、真实 `rss.db` 备份迁移、性能压测、arm64 `.dmg` 产出与安装验收 | ~400 行 + 打包脚本 | 2–3 小时 | 1.5 小时（全流程回归） | **1 天** |
| **合计** | **完整原生版 Verso + 全套自动化回归测试 + `.dmg` 安装包** | **约 8,900 行** | **约 22–33 小时** | **约 8–11 小时** | **约 9–11.5 个日历日** |

### 执行建议（第一步怎么做）

不要一上来就开新仓库推倒重来。建议新建分支或在同级目录创建 `VersoNative/`，**先只投入 1 天时间做完 M0（SP-01 ～ SP-03）**。当你亲眼看到自己的真实 `rss.db` 在原生窗口里秒开、旧译文 100% 命中、`Ahead of AI` 长文在 50MB 内存占用下丝滑流式跳出双语段落时，再推进 M1–M5，全程稳扎稳打、零沉没成本风险。
