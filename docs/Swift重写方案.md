# Verso 原生重写方案（Swift + SwiftUI，合成版）

> 由 Claude Opus 5.5 与 Gemini 4 Carbon 各自独立出方案后对比合成。两份原稿见 `docs/草稿/swift重写-claude.md`、`docs/草稿/swift重写-gemini.md`，分歧与取舍见文末附录。
> 基线：提交 `bcd1ad0`（v0.3.0 之后）。接口与验收见 `docs/Swift接口与验收.md`，其中阶段 S0–S5 对应本文的 M0–M5。

## 1. 结论、目标、非目标

**结论**：值得做，前提是守住一条边界——**正文用系统 WKWebView 显示**。RSS 正文是任意 HTML（表格、figure、横向滚动代码块、srcset），SwiftUI 没有可用的 HTML 排版能力；NetNewsWire、Reeder、Mail 都是「原生外壳 + WebView 正文」。除正文外，窗口、侧栏、列表、设置、播放器、数据库、网络全部原生。

**目标**
1. 安装包 < 20MB，常驻内存约 100MB 量级，冷启动 < 0.5s。
2. 功能与 v0.3.0 实际代码对齐（不止早期文档）：流式逐段上屏、视口优先翻译、列表标题翻译、峰谷计价、PDF 导出、原图查看、Dock 角标、登录启动、全部 19 项设置。
3. 旧数据零丢失：直接接管 `~/Library/Application Support/Verso/rss.db`，**译文缓存 100% 命中**，不让用户重花翻译费。
4. **双向可回退**：不改现有表的列名和类型，新版用一周后仍可打开 Electron 版读写同一个库。
5. 全程命令行：编译、测试、运行、截图自检、打包签名都是一条终端命令，不需要打开 Xcode。

**非目标**：iOS/iPad、同步、App Store、沙盒、全文搜索、AI 摘要；重写期间不加新功能；不一比一复刻 HeroUI 界面，按 macOS 原生习惯 + 现有八条交互原则重做。

## 2. 技术选型

| 项 | 选型 | 理由 | 备选 / 回退 |
|---|---|---|---|
| 最低系统 | **macOS 26**，仅 arm64 | 自用，本机 macOS 27；能用最新 List 性能、`@Observable`、`SMAppService` | macOS 15 |
| 语言模式 | Swift 6；**App 目标开「默认主线程隔离」**，逻辑模块用严格并发检查 | 逻辑层的数据竞争在编译期暴露；界面层不被 Sendable 报错淹没（Gemini 担心的 AI 卡壳问题由此解决） | 卡得厉害的模块单独降到 Swift 5 模式 |
| 工程 | **纯 SwiftPM（`Package.swift`）+ `Makefile` + 打包脚本**，不建 `.xcodeproj` | 加文件不用改工程文件；`swift build/test` 纯文本输出，AI 闭环最快 | Xcode 工程（文件夹同步分组）+ `xcodebuild`。M0 若遇到资源包或签名问题就切过去 |
| 签名 | 一次性生成本地自签名证书「Verso Local Dev」，每次构建都用它签 | 身份固定，钥匙串不会每次重编都弹授权框；不需要开发者账号 | ad-hoc 签名（会反复弹框） |
| 数据库 | **GRDB.swift 7**（`DatabasePool`，WAL） | 裸 SQL，现有迁移和触发器原样接管；`ValueObservation` 自动驱动计数、角标 | — |
| 网络 | URLSession；SSE 用 `bytes(for:)` | 自动走系统代理（当初选 `net.fetch` 的理由天然满足） | 不用 AsyncHTTPClient（不读系统代理） |
| RSS/Atom/JSON Feed | **自己写**：`XMLParser` 建轻量节点树 + `JSONDecoder` | 兜底 guid 是 `sha256(title + "\0" + rawDate)`，而 RSS 的 `rawDate` 现在取的是 rss-parser 生成的 `isoDate`（JS `toISOString()` 格式）。必须精确控制原始字段和日期格式，否则老源刷新会冒出重复文章；FeedKit 只给解析后的 `Date`，控制不了 | FeedKit |
| OPML | `XMLDocument` | macOS 自带，几十行 | — |
| 入库时 HTML 处理 | **SwiftSoup**（关闭 prettyPrint） | 补全相对路径、摘要、词数、首图、站点发现；不影响译文缓存 | — |
| 切段 + 译文还原 + 全文抽取 | **系统 JavaScriptCore 里跑一个打包好的 `dom-worker.js`**（linkedom + 现有 `segmenter.ts` + `@mozilla/readability`） | 和现在**是同一个库、同一份代码**，切段结果逐字节一致，旧译文 100% 命中；Readability 效果不变；JSContext 没有网络和 DOM 副作用，抓回的网页脚本不会执行；不占包体积 | SwiftSoup 重写切段 + 二级兼容查找（按段序号 + 归一化纯文本） |
| 正文显示 | **WKWebView（`NSViewRepresentable`），单例复用**，本地 `reader-shell.html` + DOMPurify | 成熟 API：消息通道、导航拦截、`pdf()` 导出、Safari 检查器 | SwiftUI 原生 `WebView`（macOS 26 新 API，能力够了再换） |
| 列表缩略图 | **Nuke + NukeUI** | 磁盘缓存、后台缩小到 80pt、可去掉 Referer；`AsyncImage` 无缓存、快速滚动会错位 | — |
| 密钥 | Keychain（`Security.framework`，约 60 行封装） | 库和日志里不出现 Key | — |
| 播放器 | AVPlayer（`.timeDomain` 变速不变调）+ `MPNowPlayingInfoCenter` + `MPRemoteCommandCenter` | 原生接管媒体键、AirPods、控制中心 | — |
| 测试 | Swift Testing；直接读仓库现有 `tests/fixtures/` | 现有 112 个用例逐条改写 | — |
| 日志 | `os.Logger` + 脱敏 JSONL 文件日志 | AI 直接读日志文件定位问题，替代 DevTools | — |

## 3. 架构

### 3.1 模块（SwiftPM targets）

```
VersoApp（可执行，SwiftUI 界面 + 系统集成）
   ├── VersoFeeds        HTTP、解析、发现、站点图标、全文、OPML、刷新调度
   ├── VersoTranslation  DeepSeek SSE 客户端、增量扫描器、提示词、计价、翻译调度
   ├── VersoPlayer       AVPlayer、媒体中心、进度持久化
   ├── VersoDOM          JSContext 封装（dom-worker.js：切段、还原、Readability）
   └── VersoStorage      GRDB、迁移、各 Repository、Keychain、设置
          └── VersoModels  纯值类型模型 + VersoError（沿用现有 15 个错误码）
```

**铁律**：除 `VersoApp` 外，任何模块不得 `import SwiftUI` / `WebKit`。外部副作用抽成协议（`HTTPFetching`、`SecretStoring`、时钟），对应现在 `src/main/deps.ts` 的依赖注入，测试全部用假实现，`swift test` 几秒跑完。

### 3.2 目录

```
macos/                         与现有 Electron 代码同仓库，切换完成前互不影响
├─ Package.swift
├─ Makefile                    build / test / dev / smoke / dmg / setup-cert
├─ Config/                     Info.plist（Bundle ID 沿用 local.verso.reader）、entitlements（无沙盒）、AppIcon
├─ Scripts/                    setup-cert.sh、dev-run.sh、build-dom-worker.mjs、package-dmg.sh
├─ Sources/
│  ├─ VersoModels/  VersoStorage/  VersoDOM/  VersoFeeds/  VersoTranslation/  VersoPlayer/
│  └─ VersoApp/
│     ├─ VersoApp.swift  AppEnvironment.swift（依赖装配、定时刷新）
│     ├─ Stores/        SidebarStore、ArticleListStore、ReaderStore、SettingsStore（@Observable）
│     ├─ Views/         MainSplitView、Sidebar/、ArticleList/、Reader/、Player/、Settings/、Feeds/
│     ├─ Resources/reader/  reader-shell.html、reader.css、purify.min.js、reader-bridge.js
│     └─ System/        Dock 角标、登录启动、外链、日志、诊断快照
└─ Tests/                      VersoFeedsTests、VersoTranslationTests、VersoStorageTests、VersoDOMTests
```

`dom-worker.js` 由 `Scripts/build-dom-worker.mjs` 用 esbuild 从现有 `src/main/services/translation/segmenter.ts`、linkedom、readability 打包，产物提交进仓库。只有改切段逻辑时才需要 Node。

### 3.3 并发与数据流

- **主线程**：所有 Store、WKWebView、AVPlayer。
- **actor**：`RefreshCoordinator`（全局 16 并发、每域名 2 并发、失败 1 秒后重试一次）、`TranslationCoordinator`（同一时间只翻一篇，3 批并发）、`DOMWorker`（串行复用一个 JSContext，JSContext 不能并发重入）。
- **数据库**：`DatabasePool` 多读一写；后台刷新写库不阻塞翻页和打开文章。
- **取消**：`Task.cancel()` 替代 `AbortController`，已完成的段落在回调时已落库。
- **响应式**：侧栏计数、Dock 角标、列表都用 `ValueObservation` 订阅数据库。现在 `handlers.ts` 里每个写操作后手动 `syncBadge()`、`emit` 的做法整体去掉，结构上杜绝计数不同步。

## 4. 模块映射

| 现在 | Swift | 难度 | 要点 |
|---|---|---|---|
| `shared/api.ts`、`errors.ts` | `VersoModels` | 低 | 方法签名尽量照搬，方便逐条对照验收文档；`feeds.last_error` 的 JSON 字段名不变 |
| `shared/srcset.ts` | `SrcsetParser` | 低 | 逐行移植状态机（URL 里本身带逗号，不能简单 split） |
| `db/client.ts`、`migrations.ts` | `VersoStorage` | 低 | PRAGMA 完全一致；按 `user_version` 判断，v2 老库直接接管；时间一律毫秒 `Int64` |
| `services/settings.ts` | `SettingsRepository` + Keychain | 低 | 仍读 `settings` 表 `'app'` 键的 JSON，键名不变，缺省值与 `DEFAULT_SETTINGS` 一致 |
| `feeds/http.ts` | `URLSessionHTTPClient` | 低 | 15s 超时（发现源 30s）、ETag/304、错误码映射；野生 URL 先做百分号编码容错 |
| `feeds/html.ts` | `DOMWorker.processArticles`（JavaScriptCore 里跑原版 html.ts） | 中 | 补路径、摘要、词数、首图与 TS 版逐字节相同；不用 SwiftSoup（HTML5 树构建器的序列化与 linkedom 不同） |
| `feeds/parser.ts` | `FeedParser` | **中高** | RSS 2.0/1.0/Atom/JSON Feed；正文优先级；三级 guid（兜底公式和日期字符串必须与现在一致）；旧 guid 跳过解析；播客只留最新 50 集 |
| `feeds/discover.ts`、`siteicon.ts` | `FeedDiscoverer`、`SiteIconFinder` | 低 | 直连 → `<link rel=alternate>` → 6 个常见路径 |
| `feeds/fulltext.ts` | `FullTextService` → `DOMWorker.readability` | 中 | 用最终跳转后的 URL 补路径；新正文比原内容短就判失败；更新封面；已译文章降为 `partial` |
| `feeds/refresh.ts` | `RefreshCoordinator` | 中 | 每域名信号量用 actor 排队实现，不能阻塞线程 |
| `feeds/articles.ts` | `ArticleRepository` | 低 | 游标是无填充 base64url；500 条分片标已读；10 秒撤销 |
| `feeds/opml.ts` | `OPMLService` | 低 | 嵌套目录拍平成一层；进度和取消 |
| `translation/segmenter.ts` | `DOMWorker.segment` / `restore` | 低 | 原代码直接跑；hash 用 CryptoKit 在 Swift 侧算（输入字符串一致即可） |
| `translation/deepseek.ts` | `DeepSeekClient` + `IncrementalScanner` | 中 | 按 UTF-8 字节扫描 JSON 数组，闭合一个元素就回调；剥 ```json 围栏；日志不记请求头 |
| `translation/translator.ts` | `TranslationCoordinator` | 中高 | 3 篇切段缓存、视口优先、首批最多 3 段、3 批并发、每批 ≤2000 字符 / 8 段、缺 id 补发一次、429/5xx 退避 2s→5s、401/402 整篇停、标题每次 30 条 |
| `translation/prompt.ts`、`pricing.ts` | 同名 | 低 | 提示词逐字照搬（保住 DeepSeek 前缀缓存）；北京时间峰谷计价 |
| `main/index.ts` | `System/*` | 低 | PDF 导出、登录启动、Dock 角标、打开外链/数据目录、定时刷新 |
| `renderer/*` | `Views/*` + `VersoPlayer` | 高 | 工作量最大的一块：悬停浮出控制栏、焦点环、Esc 分级退出等细节要逐个打磨 |

## 5. 难点解法

### 5.1 正文显示与逐段插入译文
1. 整个生命周期只有一个 WKWebView，启动时加载本地 `reader-shell.html`。换文章时不重新加载页面，而是调用 `VersoReader.loadArticle(json)`：先用 DOMPurify 净化（保留 `data-block-id`、`data-verso-lead`、`srcset`），再一次性挂上已有的缓存译文，然后滚回顶部。图片不闪，不白屏。
2. 插入规则沿用 `BilingualBody.tsx`：`data-verso-lead`（`li` 里子列表之前的文字）插在其后；叶子 `li/td/th/dt/dd` 插在内部末尾；其余插在块后面。译文同样过 DOMPurify，只放行 `a/strong/em/code/sup/sub` 和 `href`。
3. 失败段落显示「此段翻译失败 · 重试」，点击后通过 `webkit.messageHandlers.verso` 通知 Swift 重试这一段，按钮立即变为「正在重新翻译…」。
4. 切换「对照 / 译文 / 原文」只改 `body` 的 class，同时以视口顶部第一个可见段落为锚点做偏移补偿，滚动位置不变。
5. `IntersectionObserver` 维护可见段落 id，点「翻译」时作为 `priorityBlockIds` 传给 Swift。
6. 点图片 → JS 把 `src`、`srcset`、外层链接发给 Swift → `SrcsetParser` 选最大图 → 原生覆盖层查看。
7. 链接一律拦截交给 `NSWorkspace`；`<meta name="referrer" content="no-referrer">`；CSP 只允许自带脚本；字体、字号、行高、强调色、深浅色通过 CSS 变量注入；Debug 构建打开 `isInspectable`。

### 5.2 全文抽取
Swift 用 URLSession 抓网页（走系统代理、统一超时）→ `DOMWorker.readability(html, finalURL)` 在 JSContext 里用 linkedom + Readability 抽正文（和现在 `fulltext.ts` 同一套）→ 回到 Swift 补路径、算词数、做「变短即失败」校验。全文抓取最多 4 个同时进行。

### 5.3 大列表
- 数据层沿用 v2：列表查询只读热表、走 `(published_at DESC, id DESC)` 复合索引和游标分页，第 1 页和第 200 页一样快。
- 用 SwiftUI `List`（macOS 上底层是 NSTableView，有单元格复用和原生方向键选择），不用 `ScrollView + LazyVStack`。
- 行视图实现 `Equatable`，只接收值类型；阅读页流式更新译文只改 `ReaderStore`，不触发列表重算。缩略图用 NukeUI 后台缩小。
- 不达标时只把文章列表换成 `NSTableView` 封装，其他不动。（S2 已采用：S0 实测 SwiftUI `List` 换范围 93–135 ms，且刷新插入新文章时要按可见行补偿滚动，NSTableView 更好控制。）

### 5.4 流式翻译
`URLSession.bytes` 按行读 SSE → 拼 `delta.content` → 字节级增量扫描器每闭合一个 `{"id","text"}` 就回调 → 标题（id `t`）写 `articles.title_zh`；正文段调 `DOMWorker.restore` 还原链接、校验标签（对不上降级纯文本）→ 写 `translations` → 推给阅读页。停止或切文章时取消 Task，已回调的段落都已落库，「继续翻译」自动跳过。

### 5.5 译文缓存一致性
`para_hash = sha256(段落源码).hex 前 16 位`，源码只要差一个空格或实体，旧译文就失效。解法就是不重写：切段和还原都在 JSContext 里跑原版 `segmenter.ts` + linkedom。再加两道锁：
- 现有 `segmenter.test.ts` 和 `tests/fixtures/articles/*.html` 全部搬进 `VersoDOMTests`，逐段比对 id、source、links、hash、segmentedHtml。
- M0 用真实库副本对账（见 §8）。

## 6. 数据迁移

| 数据 | 做法 |
|---|---|
| `rss.db` | 不开沙盒，同一路径直接打开。首次启动前用 SQLite 在线备份生成 `backups/rss.db.pre-swift.bak`（会合并 WAL）。`user_version = 0` 时跑 v1、v2；`= 2` 时直接接管。**只允许新增表或列，不改现有列**，保证 Electron 版还能打开（它看到更高的 `user_version` 会跳过迁移） |
| 设置 | 读 `settings` 表 `'app'` 键，原样生效；启动时按 `launchAtLogin`、`showDockBadge` 同步系统状态 |
| API Key | 默认：新版用自己的 Keychain 条目，首次启动提示「重新粘贴一次 API Key」；旧 `apiKeyEncrypted` 行保留不删，留给回退用。可选：设置页「从旧版导入」按钮，读钥匙串里的 `Verso Safe Storage`（系统会弹一次授权），按 Chromium 的规则解密（PBKDF2-SHA1、盐 `saltysalt`、1003 轮、AES-128-CBC、`v10` 前缀） |
| 播放状态 | 旧的在 Chromium localStorage（LevelDB），不迁移。新版存到 `settings` 表的 `playerState`、`playerPositions` 两个键（播放中每 3 秒防抖写一次，暂停/退出立即写），不改表结构 |
| 开发期 | 一律用库的副本；两个 App 不同时开同一个库 |

## 7. AI 编程工作流

| 命令 | 作用 | 对应现在 |
|---|---|---|
| `make setup-cert` | 生成自签名证书（用户执行一次，系统会要密码） | — |
| `make build` | `swift build` | `npm run typecheck` |
| `make test [FILTER=…]` | `swift test` | `npm test` |
| `make dev` | 编译 → 组装 `build/dev/Verso.app`（带 Info.plist）→ 签名 → 启动并在终端输出日志 | `npm run dev` |
| `make smoke` | 用样本库启动、渲染三栏、截图到文件后退出，AI 自己看截图 | — |
| `make dmg` | release 编译 → 组装 → 签名 → `hdiutil` 出 dmg | `npm run build:mac` |

- **不要 `swift run` 启动界面**：没有 `.app` 包裹时窗口拿不到焦点、输入法不弹、钥匙串和媒体中心都不正常。`make dev` 负责组装。
- **资源包**：SwiftPM 自动生成的 `Bundle.module` 在手工组装的 `.app` 里路径不对，还可能破坏签名。资源统一拷进 `Contents/Resources`，代码里通过 `Bundle.main` 查找（M0 SP-01 验证）。
- **排错通道**：① 脱敏 JSONL 日志 `~/Library/Application Support/Verso/logs/verso.log`（过滤 `Authorization` 和 `sk-`），AI 直接读；② 菜单「生成诊断快照」（⇧⌘D），导出当前文章原始 HTML、切段结果、段落状态、脱敏设置，AI 可以直接把它变成回归测试；③ 正文 WKWebView 可用 Safari 检查器。
- **项目规则**（写进 `macos/CLAUDE.md`）：单个 View 的 `body` 不超过 50 行，复杂分支拆子视图；数据映射在 Store 里预先算好，避免「编译器无法在合理时间内检查类型」这类报错。
- 节奏不变：小步、每步跑测试、每步提交。

## 8. 里程碑

### M0 风险原型（约 2 天，过不了就停）

| 编号 | 内容 | 通过标准 |
|---|---|---|
| SP-01 | 命令行工程闭环：`Package.swift`、`Makefile`、签名证书、`make dev` 打开带输入框的窗口，读写一次 Keychain | 中英文都能输入；连续重编两次，钥匙串不再弹框；资源文件能从 `.app` 里读到 |
| SP-02 | 缓存对账：只读打开真实库副本，对所有已翻译文章用 `DOMWorker` 重新切段，与 `translations` 表比对 | **命中率 100%**；fixtures 快照全部一致 |
| SP-03 | 列表性能：用真实库副本（必要时灌到 2 万篇）渲染文章列表 | 触控板快速滚动不掉帧；切换范围 < 100ms |
| SP-04 | 阅读 + 翻译 + 全文单页原型：selfh.st 抓全文；Ahead of AI 长文流式翻译；切换对照/原文；导出 PDF | 全文抽取成功；首段译文 < 4 秒；切换时滚动位置不动；PDF 为浅色 |

### M1–M5

| 阶段 | 范围 | 验收 |
|---|---|---|
| M1 数据与抓取 | `VersoModels`、`VersoStorage`、`VersoFeeds`、`VersoDOM` | 原 feeds、settings、srcset 测试全部改写通过；同一批真实订阅刷新后与 Electron 版文章数一致、连刷两次无重复 |
| M2 三栏阅读 | 三栏布局、侧栏与文件夹、文章列表、阅读页（不含翻译）、添加/编辑订阅、全部已读撤销、深浅色 | `接口与验收.md` 的 AC-M0-05、AC-M1-07 至 AC-M1-15 |
| M3 翻译 | `VersoTranslation`、顶栏翻译状态、错误横幅、超长文确认、标题翻译、设置页翻译与用量 | AC-M2-01 至 AC-M2-20；原翻译测试全部改写通过；数据库和日志里搜不到 `sk-` |
| M4 全文、播客、系统集成 | 全文抓取 UI、播放器三处入口与媒体键、OPML、定时刷新、PDF、登录启动、Dock 角标 | AC-M3-01 至 AC-M3-14 |
| M5 切换 | 悬停提示与焦点环补齐、真实库迁移演练、打包、与 Electron 版并行用一周 | AC-M4-01 至 AC-M4-05；dmg < 20MB；冷启动 < 0.5s；一周无回退后，Electron 版改名为 `Verso-Electron.app` 保留一段时间，再从仓库删除 |

## 9. 风险与回退

| 风险 | 对策 | 回退 |
|---|---|---|
| 旧译文 hash 对不上 | 用原版代码 + linkedom 切段；M0 对账 | 加二级兼容查找（段序号 + 归一化纯文本 hash） |
| 老源刷新冒出重复文章 | `FeedParser` 的 guid 回退和日期字符串格式与现在一致；用 fixtures 和真实订阅对比 | 迁移后首次刷新先「只比对不写库」，打印差异 |
| SwiftPM 组装 `.app` 出问题（资源、签名、焦点） | M0 SP-01 先验证 | 改用 Xcode 工程（文件夹同步分组）+ `xcodebuild` |
| `NavigationSplitView` 列宽跳动、折叠不听话 | 显式设置列宽范围 | 用 `NSSplitViewController` 封装承载三个 SwiftUI 面板 |
| 文章列表卡顿 | M0 SP-03 验证 | `NSTableView` 封装 |
| 图片 HTTP/3 卡住（现在 Electron 里关了 QUIC） | 注意：URLSession 的 `assumesHTTP3Capable` 默认就是 false，它**不能**关掉通过 Alt-Svc 升级的 HTTP/3；WKWebView 也没有全局开关 | 注册自定义 scheme（如 `verso-img://`），图片改由 URLSession + Nuke 加载 |
| 非 UTF-8 源、非法 XML 字符 | 按 HTTP 头和 XML 声明解码，入解析器前剔除非法控制字符 | `XMLDocument` 的 tidy 模式修复后再解析 |
| AI 在 SwiftUI 或并发上反复卡壳 | 默认主线程隔离、视图拆小、单 target 编译 | 卡住的控件改用 AppKit `NSViewRepresentable` |
| 上线后遇到没预料的问题 | 首次启动自动备份；不改旧表结构 | 打开 Electron 版继续用同一个库 |

## 10. 工作量

两份原稿的估计差别很大（Gemini 约 9–11 天，Claude 约 3–4 周）。合成估计：

| 阶段 | 日历时间 |
|---|---|
| M0 | 2 天 |
| M1 | 2–3 天 |
| M2 | 3–4 天 |
| M3 | 2–3 天 |
| M4 | 2–3 天 |
| M5 | 1–2 天编码 + 1 周并行使用 |
| **合计** | **约 2–3 周编码，外加 1 周并行试用** |

逻辑层是确定性的移植（规则、SQL、提示词、测试样本都现成），快；真正耗时的是界面细节和用户点测反馈。M0 是唯一的决策点。

---

## 附录：两份原稿对比

### 一致的地方
- 正文必须用 WKWebView，其余原生；不开沙盒、直接接管旧库；GRDB；URLSession；Keychain；AVPlayer + 媒体中心；Swift Testing 复用现有 fixtures。
- 译文缓存靠段落 hash 命中，**切段必须复用现有 TS 代码**，不能用 Swift 重写。
- 先做风险原型，过不了就停；API Key 默认重新填，解密旧值作为可选项。

### 分歧与取舍

| 问题 | Claude 稿 | Gemini 稿 | 采用 | 原因 |
|---|---|---|---|---|
| 切段在哪跑 | 阅读页 WebKit DOM 里 | JavaScriptCore + linkedom | **Gemini** | 和现在是同一个 DOM 库，hash 真正逐字节一致；可在 `swift test` 里无界面测试；不依赖阅读页是否打开 |
| 全文抽取 | 隐藏的 WebPage | JavaScriptCore + linkedom | **Gemini** | 同上，且和现在 `fulltext.ts` 完全同构，不加载任何网页资源 |
| `restoreTranslation` | 移到 Swift | 留在 JS | **Gemini** | 和切段同一个文件，零移植成本 |
| 工程组织 | Xcode 工程（文件夹同步）+ 本地包 | 纯 SwiftPM + Makefile | **Gemini**，Claude 方案作回退 | 完全没有工程文件，对 AI 最友好；风险（资源包、签名）放进 SP-01 验证 |
| 签名 | ad-hoc | 自签名证书 | **Gemini** | ad-hoc 每次重编身份都变，钥匙串会反复弹框 |
| 最低系统 | macOS 26 | macOS 14 | **Claude** | 只给自己用，本机 macOS 27，没有理由放弃新 API |
| 正文控件 | SwiftUI 原生 `WebView` | `NSViewRepresentable` 包 WKWebView | **Gemini** | API 成熟，消息通道、PDF、检查器都有现成做法 |
| 语言模式 | Swift 6 严格 | Swift 5.10 模式 | **折中** | Swift 6 + App 目标默认主线程隔离，兼顾安全和不卡壳 |
| RSS 解析 | 自己写 | FeedKit | **Claude** | 兜底 guid 依赖原始日期字符串（rss-parser 的 `isoDate`），FeedKit 拿不到 |
| 播放进度 | 新建表 | `settings` 表的键 | **Gemini** | 不改表结构，保住双向回退 |
| 双向回退 | 没提 | 明确要求 | **Gemini** | 成本几乎为零，安全感很大 |
| 列表缩略图 | 自己写缓存 | Nuke | **Gemini** | 磁盘缓存和后台缩小是现成的 |
| 排错工具 | `log stream` | JSONL 日志 + 诊断快照 + 截图自检 | **Gemini** | 用户一句话描述问题，AI 就能自己拿到上下文 |
| 原型范围 | 列表性能、hash、全文、流式翻译 | 工程闭环、hash、阅读页单页 | **合并** | 四项都要验 |
| 工作量 | 3–4 周 | 9–11 天 | **2–3 周 + 1 周并行** | Gemini 的小时数偏乐观，没算界面返工 |

### 校正
- Claude 稿写「同时最多 2 批」，来自旧方案文档；现在代码是 3 批并发、每批 8 段（`translator.ts`），以代码为准。
- Gemini 稿说 `assumesHTTP3Capable = false` 可以对齐 Electron 的 `disable-quic`。这个说法不对：该属性默认就是 false，管不住通过 Alt-Svc 升级的 HTTP/3。已改为风险项，回退方案是自定义 scheme。
- Gemini 稿里的内存、启动时间、切段耗时等具体数字是估计值，不是实测，以 M0 实测为准。
