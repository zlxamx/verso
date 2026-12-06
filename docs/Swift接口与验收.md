# Verso 原生版 接口与验收标准

> 配套文档：`docs/Swift重写方案.md`（为什么这样做）。本文是原生版开发的**契约**：模块之间只能通过第 1–4 节的接口通信；每个阶段以第 7 节的验收条目为准，逐条打勾才算完成。
> 条目编号用 `S阶段-序号`（如 `S3-07`），写进提交信息，比如「修 S3-07」。旧的 `docs/接口与验收.md` 冻结，只作为 Electron 版的参考。
> 行为基准：提交 `bcd1ad0` 的 Electron 版。本文没写到的行为细节，以那一版的代码和测试为准。

---

## 0. 约定

### 0.1 分层与依赖方向

```
VersoApp ──> VersoFeeds / VersoTranslation / VersoPlayer / VersoDOM ──> VersoStorage ──> VersoModels
```

- 只能向右依赖，不能反过来，也不能同层互相引用（`VersoFeeds` 和 `VersoTranslation` 都可以用 `VersoDOM`）。
- 只有 `VersoApp` 可以 `import SwiftUI / AppKit / WebKit`。`VersoPlayer` 可以用 `AVFoundation / MediaPlayer`；`VersoDOM` 可以用 `JavaScriptCore`。
- 系统对话框（打开/保存面板）、外链、Dock、登录启动、PDF 都在 `VersoApp` 里做，核心模块只接收 `URL` 或数据。
- **API Key 明文**只出现在 `KeychainSecretStore` 和 `DeepSeekClient` 的请求头里。`Settings` 模型里只有掩码；界面、数据库、日志、诊断快照都拿不到明文。

### 0.2 调用方式

- 核心服务都是 `Sendable` 的协议，由 actor 或不可变类型实现；方法形如 `func x(...) async throws(VersoError) -> T`。**不抛 `VersoError` 以外的错误**：内部异常一律包成 `INTERNAL`，原因写进 `detail`。
- 界面状态是 `@MainActor @Observable` 的 Store，只调用服务，不直接碰数据库和网络（图片、音频由系统组件加载）。
- 长任务的进度走 §2.9 的事件流；侧栏树、计数用 `observe…()` 返回的 `AsyncStream`（底层是 GRDB `ValueObservation`）。订阅放在 SwiftUI 的 `.task {}` 里，视图消失时自动取消。
- **取消**：调用方取消 `Task` 即可。服务内部遇到取消时抛 `CANCELLED`，已经完成的部分必须已经写库。

### 0.3 数据约定

- **时间**：`Int64` 毫秒时间戳（`typealias EpochMillis = Int64`），和库里一致，不用 `Date` 存储。
- **ID**：`Int64`，SQLite 自增。
- **HTML**：库里存原始 HTML（已补全绝对路径、未清洗）。显示前**一律**在阅读页里过 DOMPurify。禁止用 `AttributedString(html:)` / `NSAttributedString(html:)` 显示正文。
- **持久化的 JSON 字段名不变**：`settings` 表 `'app'` 键、`feeds.last_error` 都用和 TS 版完全相同的键名，保证两个版本能读写同一个库。

### 0.4 错误

```swift
public enum ErrorCode: String, Codable, Sendable {
  case validation = "VALIDATION", network = "NETWORK", timeout = "TIMEOUT"
  case feedNotFound = "FEED_NOT_FOUND", feedParse = "FEED_PARSE", duplicate = "DUPLICATE"
  case noKey = "NO_KEY", auth = "AUTH", balance = "BALANCE", rateLimit = "RATE_LIMIT", upstream = "UPSTREAM"
  case fulltextFailed = "FULLTEXT_FAILED", cancelled = "CANCELLED", `internal` = "INTERNAL"
}

public struct VersoError: Error, Codable, Equatable, Sendable {
  public var code: ErrorCode
  public var message: String      // 可以直接显示给用户的中文
  public var detail: String?      // 排错用，不显示；写进日志
}
```

| code | 含义 | 界面处理 |
|---|---|---|
| `VALIDATION` | 参数不合法（网址格式错等） | 就地显示在输入框下 |
| `NETWORK` | 网络不通、DNS 失败、代理异常 | 提示 + 重试 |
| `TIMEOUT` | 超时（抓取 15s，发现源首页 30s，翻译 60s） | 提示 + 重试 |
| `FEED_NOT_FOUND` | 网址里找不到订阅源 | 添加订阅面板里的「没有在这个网址找到订阅源」 |
| `FEED_PARSE` | 订阅源解析失败 | 侧栏把该源标红，悬停显示原因 |
| `DUPLICATE` | 已经订阅过 | 「你已经订阅了这个源」，可跳转过去 |
| `NO_KEY` | 还没设置 API Key | 阅读页蓝色横幅「还没有设置 API Key」 |
| `AUTH` | 401 | 红色横幅「API Key 未通过验证」 |
| `BALANCE` | 402 | 红色横幅「账户余额不足」 |
| `RATE_LIMIT` | 429（已退避重试 2 次仍失败） | 对应段落标为失败 |
| `UPSTREAM` | 5xx / 返回格式不对 | 对应段落标为失败 |
| `FULLTEXT_FAILED` | 抓全文失败（付费墙等） | 退回摘要，提示「在浏览器中打开」 |
| `CANCELLED` | 用户停止 / 切换文章 / 关闭面板 | 不提示错误，只更新状态 |
| `INTERNAL` | 其他 | 通用提示「出了点问题，请重试。」，`detail` 写进日志 |

---

## 1. 数据模型（`VersoModels`）

所有类型都是 `Sendable` 值类型。字段和 TS 版 `src/shared/api.ts` 一一对应（`number` → `Int64` / `Int` / `Double`，`null` → 可选）。

```swift
public typealias EpochMillis = Int64

public enum TranslationState: String, Codable, Sendable { case none, partial, done }

public struct Folder: Identifiable, Hashable, Sendable { public var id: Int64; var name: String; var sortOrder: Int; var unread: Int }

public struct Feed: Identifiable, Hashable, Sendable {
  public var id: Int64; var folderId: Int64?; var title: String
  var feedUrl: String; var siteUrl: String?; var iconUrl: String?
  var alwaysFullText: Bool
  var lastFetchedAt: EpochMillis?; var lastError: VersoError?   // 有值时侧栏标红
  var unread: Int
}

public struct FeedTree: Equatable, Sendable { var folders: [Folder]; var feeds: [Feed] }

public struct AudioInfo: Hashable, Sendable { var url: String; var durationSec: Int?; var coverUrl: String? }

public struct ArticleListItem: Identifiable, Hashable, Sendable {
  public var id: Int64; var feedId: Int64; var title: String
  var titleZh: String?
  var snippet: String                 // 纯文本，最多 200 字
  var publishedAt: EpochMillis; var isRead: Bool; var isStarred: Bool
  var translationState: TranslationState
  var imageUrl: String?               // 列表缩略图
  var audio: AudioInfo?               // 播客
}

public struct Article: Identifiable, Sendable {
  public var id: Int64 { item.id }
  var item: ArticleListItem
  var url: String?; var author: String?
  var contentHtml: String             // 原始 HTML（已补全绝对路径，未清洗）
  var isFullText: Bool; var wordCount: Int
}

public enum Scope: Hashable, Sendable { case all, unread, starred, folder(Int64), feed(Int64) }

public struct ListQuery: Sendable { var scope: Scope; var unreadOnly: Bool; var cursor: String? = nil; var limit: Int = 50 }
public struct Page<T: Sendable>: Sendable { var items: [T]; var nextCursor: String? }

public struct Counts: Equatable, Sendable { var unread: Int; var starred: Int; var byFeed: [Int64: Int]; var byFolder: [Int64: Int] }

public struct DiscoverCandidate: Hashable, Sendable {
  var feedUrl: String; var title: String; var siteUrl: String?; var iconUrl: String?
  var itemCount: Int; var lastUpdatedAt: EpochMillis?
  var summaryOnly: Bool               // 平均正文 < 80 词 → 默认勾选「总是抓取全文」
  var alreadySubscribedFeedId: Int64?
}

public struct AddFeedInput: Sendable { var feedUrl: String; var title: String; var folderId: Int64?; var alwaysFullText: Bool }
public struct FeedPatch: Sendable { var title: String?; var folderId: Int64??; var alwaysFullText: Bool? }   // folderId: .some(nil) = 移出文件夹

public enum RefreshTarget: Sendable { case all, feeds([Int64]) }
public struct OPMLImportResult: Equatable, Sendable { var feeds: Int; var folders: Int; var skipped: Int }   // OPMLService.importFile 的返回值
public struct FeedFailure: Sendable { var feedId: Int64; var error: VersoError }
public struct RefreshSummary: Sendable { var added: Int; var failed: [FeedFailure] }

// ---------- 翻译 ----------
public enum BlockStatus: String, Sendable { case pending, done, failed, skipped }
public struct BlockView: Equatable, Sendable { var status: BlockStatus; var html: String?; var error: VersoError? }
public enum TranslationStatus: String, Sendable { case none, running, partial, done, doneWithFailures = "done_with_failures" }
public struct TranslationCounts: Equatable, Sendable { var total: Int; var done: Int; var failed: Int }   // total 不含 skipped

public struct TranslationView: Sendable {
  var articleId: Int64
  var segmentedHtml: String           // 可翻译的块带 data-block-id="b0"…
  var titleZh: String?
  var blocks: [String: BlockView]
  var status: TranslationStatus
  var counts: TranslationCounts
}

public struct Estimate: Sendable { var remainingBlocks: Int; var inputTokens: Int; var outputTokens: Int; var needsConfirm: Bool }   // needsConfirm: 剩余正文 > 15000 词
public enum TranslateMode: String, Sendable { case `continue`, retryFailed = "retry_failed", retranslate }

// ---------- 设置 ----------
public struct Price: Codable, Equatable, Sendable {           // 元 / 百万 tokens
  var inputPerM: Double?; var outputPerM: Double?               // 高峰
  var offPeakInputPerM: Double?; var offPeakOutputPerM: Double? // 非高峰
}

public struct Settings: Codable, Equatable, Sendable {          // 存在 settings 表 'app' 键，JSON 键名与 TS 版相同
  var baseUrl = "https://api.deepseek.com"
  var model = "deepseek-flash"
  var translationStyle: TranslationStyle = .fluent              // fluent | literal
  var translationQuoteStyle = true
  var showTokenEstimate = false
  var autoTranslateTitles = false
  var listTitleMode: ListTitleMode = .bilingual                 // bilingual | translation-only
  var refreshIntervalMin = 30                                   // 0 = 只手动刷新
  var theme: Theme = .system                                    // system | light | dark
  var accentColor: AccentColor = .blue                          // blue orange teal purple pink amber slate
  var readerFont: ReaderFont = .sans                            // sans | serif
  var readerFontSize = 16                                       // 15...18
  var readerLineHeight: ReaderLineHeight = .normal              // compact | normal | relaxed
  var sidebarShowUnreadCount = true
  var hideReadFeeds = false
  var showDockBadge = true
  var launchAtLogin = false
  var reduceMotion = false
  var price = Price(inputPerM: 2, outputPerM: 8, offPeakInputPerM: 1, offPeakOutputPerM: 4)
}

public struct ApiKeyStatus: Equatable, Sendable { var configured: Bool; var masked: String? }   // "sk-••••••••8f2a"
public struct ConnectionTest: Sendable { var latencyMs: Int; var model: String }
public struct MonthUsage: Sendable { var articles: Int; var inputTokens: Int; var outputTokens: Int; var estimatedCost: Double? }
```

**解码规则**：`Settings` 用 `decodeIfPresent`，缺的键取上面的默认值；`price` 里的单价**缺键**取默认价，**显式 `null`** 表示用户清空了、不填（S3 起；TS 版 `settings.ts` 用 `??` 把 null 也换回默认价，清空后永远显示不出「—」，这里不照搬。真实库里两个高峰单价就是 null：迁移后原生版显示为空、费用「—」，Electron 版显示 2 / 8）；写回 `'app'` 时**保留本版本不认识的键**（读成字典合并后再写）。

---

## 2. 核心服务接口

所有方法默认 `async throws(VersoError)`，下表只写入参和返回。

### 2.1 订阅 `FeedService`

| 方法 | 入参 → 返回 | 说明 / 错误码 |
|---|---|---|
| `tree()` | → `FeedTree` | 侧栏树 |
| `observeTree()` | → `AsyncStream<FeedTree>` | 增删改、刷新结果（`lastError`、未读数）变化时推送，不抛错 |
| `discover(_ input:)` | `String` → `[DiscoverCandidate]` | 站点首页或订阅地址都行；`VALIDATION / NETWORK / TIMEOUT / FEED_NOT_FOUND` |
| `add(_:)` | `AddFeedInput` → `Feed` | 入库后立即抓一次；抓取失败也入库，错误写进 `lastError`；已订阅 → `DUPLICATE` |
| `update(_ id:, _ patch:)` | `Int64, FeedPatch` → `Feed` | |
| `remove(_ id:)` | → `Void` | 连同文章、正文、译文一起删 |
| `refresh(_ target:)` | `RefreshTarget` → `RefreshSummary` | 进度和结果同时走事件；已在刷新中的源不重复抓；**不抛错**，单个源的失败在 `failed` 里 |

### 2.2 文件夹 `FolderService`

`create(name) → Folder`、`rename(id, name) → Folder`、`remove(id)`（里面的源变成「不放入文件夹」）、`reorder([Int64])`。名称为空或重名 → `VALIDATION`。

### 2.3 文章 `ArticleService`

| 方法 | 入参 → 返回 | 说明 |
|---|---|---|
| `list(_:)` | `ListQuery` → `Page<ArticleListItem>` | 按 `(publishedAt, id)` 倒序；游标是无填充 base64url 编码的 `{"p":publishedAt,"i":id}`，格式与 TS 版一致 |
| `get(_ id:)` | → `Article` | 只读，不改已读状态 |
| `markRead(_ ids:, _ read:)` | `[Int64], Bool` | 每 500 条一批 |
| `markAllRead(_ scope:)` | `Scope` → `(count: Int, undoToken: String)` | |
| `undo(_ token:)` | → `Void` | token 只能用一次，10 秒后失效；失效或未知的 token 静默忽略，不报错 |
| `star(_ id:, _ starred:)` | → `Void` | |
| `fetchFullText(_ id:)` | → `Article` | Readability 抽正文并保存。网址无效、HTTP 非 2xx、抽不到、抽出的纯文本比原内容短 → 一律 `FULLTEXT_FAILED`（文案与 TS 版相同） |

### 2.4 计数 `CountsService`

`get() → Counts`；`observe() → AsyncStream<Counts>`：任何影响未读、星标的写入提交后推送。侧栏和 Dock 角标都只用它，**不允许**在写操作后手动通知。

### 2.5 翻译 `TranslationService`

| 方法 | 入参 → 返回 | 说明 |
|---|---|---|
| `view(_ articleId:)` | → `TranslationView` | 打开文章时调用；有缓存直接带上译文，不发请求 |
| `estimate(_ articleId:)` | → `Estimate` | 只算还没翻的部分 |
| `start(_ articleId:, mode:, priorityBlockIds:)` | `Int64, TranslateMode, [String]` → `Void` | 立即返回，进度走事件。没有 Key → **立即**抛 `NO_KEY`，不发请求。另一篇在翻译时先停掉它 |
| `retryBlock(_ articleId:, _ blockId:)` | → `Void` | 单段重试 |
| `stop(_ articleId:)` | → `Void` | 中止未返回的请求，已完成的段落保留 |
| `clear(_ articleId:)` | → `Void` | 删除该文章全部译文和 `titleZh`，状态回到 `none` |
| `translateTitles(_ ids:)` | `[Int64]` → `[Int64: String]` | 每次请求最多 30 条；跳过已有 `titleZh`、无标题、本来就是中文的；返回本次新译出的 |
| `testConnection()` / `listModels()` | 见 §2.6 | S3 起放在 `TranslationService` 上（需要 Key 和 `DeepSeekClient`，`SettingsService` 在 `VersoStorage` 里拿不到），与 TS 版 `translator.ts` 相同 |

同一时间只有一篇文章在翻译。实现是 `VersoTranslation` 的 `TranslationCoordinator`（actor）；SQL 在 `VersoStorage` 的 `TranslationRepository`。

### 2.6 设置与用量 `SettingsService` / `UsageService`

| 方法 | 说明 |
|---|---|
| `get() → (Settings, ApiKeyStatus)` | `SettingsService` 实现 `get / update / observe / setApiKey / clearApiKey`；`testConnection / listModels` 在 `TranslationService` 上（S3） |
| `update(_ edit: @Sendable (inout Settings) -> Void) → Settings` | 校验：`readerFontSize` 在 15–18（文案「正文字号需要在 15 到 18 之间。」，TS 版没有这项校验），`refreshIntervalMin ≥ 0`，`baseUrl` 是 http(s)；不合法 → `VALIDATION` |
| `observe() → AsyncStream<Settings>` | 外观、刷新间隔等设置改了立即生效 |
| `setApiKey(_:) → ApiKeyStatus` | 存 Keychain；空串 → `VALIDATION` |
| `clearApiKey() → ApiKeyStatus` | |
| `importLegacyApiKey() → ApiKeyStatus` | 可选（S5）。解密 Electron 版的 `apiKeyEncrypted`；钥匙串授权被拒 → `CANCELLED` |
| `testConnection() → ConnectionTest` | `NO_KEY / AUTH / NETWORK / TIMEOUT` |
| `listModels() → [String]` | `GET {baseUrl}/models` |
| `UsageService.month() → MonthUsage` | 本地时间自然月起点之后的 `usage_log`；按北京时间峰谷分别计价（`Pricing`）；对应单价没填时 `estimatedCost == nil`，界面显示「—」 |

### 2.7 OPML `OPMLService`

| 方法 | 说明 |
|---|---|
| `importFile(_ url: URL) → OPMLImportResult` | 面板由界面弹；进度走 `opmlProgress` 事件；取消 = 取消调用它的 Task（抛 `CANCELLED`，已导入的保留）；导入完成后触发一次全量刷新 |
| `exportFile(to url: URL) → Void` | 标准 OPML 2.0；只导出有订阅源的文件夹 |

### 2.8 播放器 `PlayerController`（`@MainActor @Observable`，在 `VersoPlayer` 里）——**推迟（用户决定，2026-12）**

> 播客播放推迟实现，`VersoPlayer` 保持空壳。S4 的替代：带音频的文章在阅读页顶部显示「用默认播放器打开音频」（`NSWorkspace` 打开音频地址，只放行 http/https）；列表里播客条目照常显示封面和标题，没有播放键和进度条。下面的接口保留作以后实现的参考。

```swift
public struct Episode: Codable, Equatable, Sendable {
  var articleId: Int64; var audioUrl: String; var title: String
  var feedTitle: String; var coverUrl: String?; var durationSec: Int?
}
public enum PlaybackPhase: Equatable, Sendable { case idle, loading, playing, paused, failed(String) }

// 只读状态
var episode: Episode? { get }; var phase: PlaybackPhase { get }
var currentTime: Double { get }; var duration: Double? { get }
var rate: Float { get }; var volume: Float { get }; var isMuted: Bool { get }
func savedPosition(for articleId: Int64) -> Double?      // 列表里的进度条

// 操作
func play(_ episode: Episode)        // 同一集 = 继续；别的集 = 保存当前进度后切换，从该集上次进度开始
func togglePlayPause(); func seek(to seconds: Double); func skip(by seconds: Double)   // ±10
func setRate(_ rate: Float)          // 0.75 / 1 / 1.25 / 1.5 / 1.75 / 2，变速不变调
func setVolume(_ v: Float); func setMuted(_ m: Bool)
func close()                         // 停止、收起卡片，记住进度
```

- 持久化在 `settings` 表：`playerState`（当前集、进度、倍速、音量、静音）和 `playerPositions`（按文章记进度，最多 200 条）。播放中每 3 秒写一次，暂停、切集、退出时立即写。格式与解析规则见 `PlayerCodec`（S4；宽松解析同 `storage.ts`）：`playerState` = `{"episode": {articleId, audioUrl, title, feedTitle, coverUrl, durationSec} | null, "currentTime", "duration", "rate", "volume", "muted"}`；`playerPositions` = `{"<articleId>": {"time": 秒, "updatedAt": 毫秒}}`（也接受旧的 `{"<articleId>": 秒}`），超过 200 条按 `updatedAt` 淘汰最旧的；播完（距结尾 1.5 秒内）记为 0。
- 启动时恢复为 `paused`，**不发音频请求**，点播放时才加载并跳到上次位置。
- 接入 `MPNowPlayingInfoCenter`（标题、播客名、封面、进度）和 `MPRemoteCommandCenter`（播放、暂停、切换、±10 秒、拖动进度）。

### 2.9 事件 `EventBus`

```swift
public enum VersoEvent: Sendable {
  case refreshProgress(done: Int, total: Int)
  case refreshDone(RefreshSummary)
  case translationBlock(articleId: Int64, blockId: String, block: BlockView)
  case translationStatus(articleId: Int64, status: TranslationStatus, counts: TranslationCounts)
  case translationFatal(articleId: Int64, error: VersoError)   // 只用于 NO_KEY / AUTH / BALANCE
  case opmlProgress(done: Int, total: Int)
}
public protocol EventBus: Sendable {
  func stream() -> AsyncStream<VersoEvent>   // 每次调用得到一个独立订阅
  func emit(_ event: VersoEvent)             // 服务内部发事件用
}
```

### 2.10 旧接口对照

| Electron（`window.verso`） | 原生版 | 变化 |
|---|---|---|
| `feeds.list` | `FeedService.tree` + `observeTree` | 加了观察 |
| `feeds.refresh(target?)` | `FeedService.refresh(RefreshTarget)` | 返回汇总 |
| `counts.get` | `CountsService.get` + `observe` | 加了观察，去掉手动同步角标 |
| `translation.get` | `TranslationService.view` | 改名 |
| `translation.titles` | `TranslationService.translateTitles` | 改名 |
| `settings.update(patch)` | `SettingsService.update { $0... }` | 用闭包修改，类型安全 |
| `opml.import / cancel / export` | `OPMLService.importFile(url) / 取消 Task / exportFile(to:)` | 面板移到界面层 |
| `app.openExternal / openDataDir / version / exportPdf` | `VersoApp` 里的 `SystemActions` | 不属于核心服务 |
| 无 | `importLegacyApiKey`、`PlayerController` | 新增 |
| 其余方法 | 同名 | 不变 |

---

## 3. `VersoDOM`：JavaScriptCore 里的切段、还原、全文抽取

`dom-worker.js` 由 `macos/Scripts/build-dom-worker.mjs` 用 esbuild 从 linkedom、`@mozilla/readability` 和现有的 `src/main/services/translation/segmenter.ts` 打包，产物提交进仓库。打包时把 `node:crypto` 换掉：JS 不算 hash，只返回 `hashInput`，由 Swift 算。

```swift
public struct SegBlock: Equatable, Sendable {
  var id: String           // "b0"…
  var source: String       // 发给模型：只保留 a[data-i] / strong / em / code / sup / sub
  var links: [String]      // source 里 <a data-i="n"> 对应的真实地址
  var text: String         // 纯文本，用于估算和上下文
  var hash: String         // sha256(hashInput 的 UTF-8).hex 前 16 位 —— 译文缓存键
  var kind: Kind           // heading | text
  var skipped: Bool
}
public struct Segmented: Sendable { var segmentedHtml: String; var blocks: [SegBlock] }
public struct Restored: Sendable { var html: String; var plainFallback: Bool }
public struct Extracted: Sendable { var title: String?; var contentHtml: String }
// 订阅源 HTML（S1 起，原版 feeds/html.ts、discover.ts、fulltext.ts 的代码）
public struct HTMLProcessInput: Sendable { … }     // 一条文章的原始正文、摘要、链接、base
public struct HTMLProcessOutput: Sendable { … }    // 入库 HTML、snippet、词数、首图
public struct HTMLLinks: Sendable { … }            // <link rel=alternate> 与图标
public struct FullTextExtraction: Sendable { … }   // 全文 HTML、首图；抽不到 / 变短时带原因

public actor DOMWorker {
  func segment(_ html: String) throws(VersoError) -> Segmented
  func restore(_ translated: String, source: String, links: [String]) throws(VersoError) -> Restored
  func readability(_ html: String, url: String) throws(VersoError) -> Extracted?   // nil = 抽不到
  func processArticles(_ inputs: [HTMLProcessInput]) throws(VersoError) -> [HTMLProcessOutput]   // 批量，顺序与输入相同
  func htmlToPlainText(_ html: String) throws(VersoError) -> String
  func extractFirstHtmlImage(_ html: String, baseUrl: String?) throws(VersoError) -> String?
  func extractHtmlLinks(_ html: String, pageUrl: String) throws(VersoError) -> HTMLLinks
  func extractFullText(_ html: String, baseUrl: String, existingHtml: String) throws(VersoError) -> FullTextExtraction
}
```

- JS 侧全局对象 `VersoDOM`，八个函数分别对应上面八个方法，入参出参都是 JSON 字符串。JS 抛异常 → `INTERNAL`，`detail` 带 JS 的错误信息。
- `JSContext` 只创建一次，串行使用；不注入任何网络、文件、定时器能力。JavaScriptCore 没有 `URL`，由 Swift 的 `WHATWGURL` 注入垫片（`__versoParseURL`）。
- **一致性要求**：对同一输入，以上方法的输出必须与 `bcd1ad0` 的 TS 实现逐字节相同（见 §8 的基准文件）。改 `segmenter.ts`、`feeds/html.ts`、`feeds/http.ts`，或升级 linkedom / readability 后，必须 `make dom-worker && make golden && make test && make compare-db`。

---

## 4. 阅读页桥接（`reader-shell.html` ↔ Swift）

阅读页只加载一次本地 `reader-shell.html`（内含 `reader.css`、`purify.min.js`、`reader-bridge.js`）。

### 4.1 Swift → JS（`callAsyncJavaScript`，全局对象 `VersoReader`）

| 函数 | 入参 | 行为 |
|---|---|---|
| `loadArticle(a)` | `{ articleId, segmentedHtml, blocks: {id: BlockView}, running, mode, lang, header? }` | 净化 → 挂载 → 插入已有译文 → 滚回顶部。不重新加载页面。`header`（S2 起）= `{ title, titleZh?, url?, feedId?, feedTitle?, feedIcon?, author?, dateText, dateTitle, readingText, summaryOnly }`，由脚本用 `textContent` 生成文章头部，不经过 HTML 拼接；`feedIcon`、`url` 只接受 http(s) |
| `applyBlock(id, block, running)` | `String, BlockView, Bool` | 幂等更新一段译文：`done` 显示译文；`failed` 显示「此段翻译失败（原因）· 重试」；`pending` 且 `running` 显示骨架；其他情况移除译文节点 |
| `setRunning(running)` | `Bool` | 开始时给所有 pending 段落显示骨架，停止时清掉所有骨架（S3） |
| `setTitleZh(text)` | `String` | 标题译文到了：只用 `textContent` 重画文章头部的标题译文，空串 = 去掉（S3 起） |
| `setMode(mode)` | `'bilingual' \| 'zh' \| 'original'` | 只切 class（正文和文章头部都切：只看原文时不显示标题译文，只看译文时标题换成译文），并以视口顶部第一个可见段为锚做偏移补偿 |
| `setAppearance(a)` | `{ font, fontSize, lineHeight, accent, quoteStyle, scheme, reduceMotion }` | 写 CSS 变量；`accent` 是强调色名（`blue` / `orange` …），写到 `<html data-accent>`，浅色 / 深色色值由 `reader.css` 决定；深浅色跟随 WKWebView 的外观 |
| `visibleBlockIds()` | → `[String]` | 当前视口内的段落 id，按文档顺序 |
| `scrollPage(dir)` | `'down' \| 'up'` | 空格 / ⇧空格 翻页 |
| `setPrintMode(on)` | `Bool` | 导出 PDF 前切成浅色、去掉骨架和失败提示。S4：`PDFExport` 先调它、并把 WKWebView 的 `appearance` 临时设为浅色，再用 `printOperation(with:)` 按 A4（595.28×841.89pt）分页存文件，结束后恢复 |

### 4.2 JS → Swift（`webkit.messageHandlers.verso.postMessage`）

| `type` | 字段 | Swift 处理 |
|---|---|---|
| `ready` | — | 页面可用，之后才能调 `loadArticle` |
| `openLink` | `url` | 只放行 http/https，交给 `NSWorkspace` |
| `openImage` | `src, srcset, linkHref` | `SrcsetParser` 选最大图，打开原生图片查看层。普通链接里的图片按链接处理（`openLink`），没有链接或链接指向图片文件时才发 `openImage` |
| `retryBlock` | `blockId` | `TranslationService.retryBlock`；按钮立即变成「正在重新翻译这一段…」并禁用 |
| `openFeed` | `feedId` | 点文章头部的源名：切到该源（S2 起） |
| `fetchFullText` | — | 点「这篇只提供了摘要」提示里的「抓取全文」（S2 起） |

### 4.3 安全规则

- 导航策略：除了 `reader-shell.html` 本身，所有导航一律取消；http(s) 链接改由系统浏览器打开。
- CSP：`default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src http: https: data:; media-src http: https:; font-src 'self'`。
- `<meta name="referrer" content="no-referrer">`。
- 原文净化规则与现在的 `src/renderer/src/lib/sanitize.ts` 相同（禁 `style / iframe / form / input / button / object / embed`，去掉事件属性）；译文只允许 `a / strong / em / code / sup / sub` 和 http(s) 的 `href`。
- 译文插入位置与 `BilingualBody.tsx` 相同：`data-verso-lead` 后面；叶子 `li / td / th / dt / dd` 内部末尾；其他块的后面。标题译文加 `verso-zh-heading`。
- `isInspectable` 只在 Debug 构建打开。
- `Info.plist` 设 `NSAppTransportSecurity / NSAllowsArbitraryLoads = true`：订阅源、站点图标、正文图片里有 http 地址（如 feeds.feedburner.com），系统默认的 ATS 会拦下（S2 发现）。

---

## 5. DeepSeek（外部接口）

以 `bcd1ad0` 的 `deepseek.ts`、`translator.ts`、`prompt.ts` 为准。要点：

- `POST {baseUrl}/chat/completions`，`Authorization: Bearer <key>`；body：`model`、`temperature: 0.3`、`response_format: {type: "json_object"}`、`messages: [system, user]`；正文翻译加 `stream: true, stream_options: {include_usage: true}`。
- 提示词（fluent / literal 两种 system、正文 user、标题 user）**逐字照搬**，保住 DeepSeek 的前缀缓存。
- 分批：每批 ≤ 2000 字符且 ≤ 8 段；**3 批并发**；有视口优先段落时第一批最多 3 段，且其余批次等第一批存下一段（或结束）再发，最多等 1.5 秒（S3 新增：3 批同时流式返回时，较短的后续批次可能抢在屏幕内的段落之前上屏）；每批附标题和该批第一段在原文里的前一段（标注仅供参考）。
- 流式：按 SSE 逐行读，`[DONE]` 结束；字节级增量扫描 `{"translations":[…]}`，每闭合一个元素就回调一次；同一 id 只回调一次；空文本丢弃。非流式响应同样能处理。
- 返回校验：先去掉 ```json 围栏再解析；缺的 id 只补发一次；多的 id 丢弃；标签对不上退回纯文本。
- 错误：401 → `AUTH`、402 → `BALANCE`（整篇停）；429 / 5xx / 超时 / 网络错误退避 2s → 5s 重试 2 次，仍失败则该批段落标失败，其余批继续。单次请求 60 秒超时。
- 用量：每次调用把 `prompt_tokens`、`completion_tokens` 写进 `usage_log`。
- **日志不记请求头**，也不记含 `sk-` 的任何字符串（日志写出前把 `sk-…` 整段替换成 `[key]`）。
- 请求 body 与 TS 版 `JSON.stringify` 逐字节相同（键顺序 `model, temperature, messages, response_format, stream, stream_options, max_tokens`），由 `Golden/prompts/bodies.json` 锁住。

---

## 6. 存储、文件与命令

### 6.1 数据库

- 路径：`~/Library/Application Support/Verso/rss.db`（与 Electron 版相同，不开沙盒）。
- `user_version` 1、2 的 SQL 与 `src/main/db/migrations.ts` **逐字相同**，冻结不改。
- v3 及以后**只能新增**表、列、索引，不能改名、删除或修改现有列和触发器。Electron 版看到更高的 `user_version` 会跳过迁移，照常读写。
- PRAGMA 与 `src/main/db/client.ts` 相同。例外：GRDB `DatabasePool` 的读连接 busy_timeout 固定为 10 秒（写连接 3 秒，与 client.ts 相同）；WAL 下读不会被写挡住，不影响行为。

### 6.2 `settings` 表的键

| 键 | 内容 | 谁写 |
|---|---|---|
| `app` | `Settings` 的 JSON | 两个版本都写（原生版保留不认识的键） |
| `apiKeyEncrypted` | Electron safeStorage 密文 | 只有 Electron 版写；原生版只读（导入旧 Key 时），**不删除** |
| `playerState` | 当前集、进度、倍速、音量、静音 | 原生版（**暂不使用**：播客推迟） |
| `playerPositions` | `{articleId: 秒}`，最多 200 条 | 原生版（**暂不使用**：播客推迟） |

### 6.3 其他文件

| 内容 | 位置 |
|---|---|
| API Key | Keychain：service `local.verso.reader`，account `deepseek-api-key` |
| 迁移前备份 | `~/Library/Application Support/Verso/backups/rss.db.pre-swift.bak`（S5：正式包每次打开库之前检查，库存在且备份不存在时用 SQLite 在线备份生成，会合并 WAL；备份失败就不打开库；之后不再覆盖） |
| 库的位置（S5） | 正式包（Bundle ID `local.verso.reader`）默认 `~/Library/Application Support/Verso/rss.db`；`VERSO_DATA_DIR=<目录>` 改用 `<目录>/rss.db`（同样先备份，用于在副本上演练）；`VERSO_DB=<文件>` 只给开发和 smoke 用，不备份，任何构建都不允许指向正在使用的库；开发版（`local.verso.reader.dev`）两者都没有时报错。`VERSO_NO_KEYCHAIN=1` 不读钥匙串（当作没有 Key） |
| 日志 | `~/Library/Application Support/Verso/logs/verso.log`（JSONL，单文件 5MB，轮转为 `verso.1.log`、`verso.2.log`，共 3 个）。每行 `{"cat","level","msg","ts"}`；`sk-…` 换成 `[key]`。实现：`VersoStorage.VersoLog` / `JSONLLogFile`，App 和 `VersoTranslation` 共用 |
| 诊断快照 | `~/Library/Application Support/Verso/logs/last-snapshot.json`（⇧⌘D；当前文章原始 HTML、切段结果、段落状态、逐字段设置、窗口尺寸；整份过一遍 `sk-` 脱敏） |
| 开发版 | 「数据目录」= `VERSO_DB` 所在目录，日志和快照写在它下面的 `logs/`（不碰正式目录） |

### 6.4 命令（`macos/Makefile`）

| 命令 | 要求 |
|---|---|
| `make setup-cert` | 生成并信任「Verso Local Dev」代码签名证书；已存在则跳过 |
| `make build` | `swift build`，零错误 |
| `make test [FILTER=…]` | `swift test`，不访问真实网络，不读真实数据库 |
| `make dev` | 组装 `build/dev/Verso.app`、签名、启动，终端输出日志 |
| `make smoke` | 用样本库启动，截图到 `build/smoke.png` 后退出，退出码 0 |
| `make smoke-pdf` | 深色模式下导出 PDF（不弹保存框）：A4 分页、浅色背景、导出后外观和打印模式恢复（S4） |
| `make dmg` | 产出 `dist/Verso-arm64.dmg`（release、正式 Bundle ID、strip 后重新签名、dmg 里带「应用程序」替身；不安装、不启动） |
| `make smoke-system` | S4 系统集成自查（定时 / 唤醒刷新、Dock 角标、登录项测完恢复、快照、日志），在 `.local/s4sys/rss.db` 副本上 |
| `make golden` | 用 Node 跑 TS 版代码重新生成基准文件（只在改基准时用） |

---

## 7. 验收标准

标「自动」的写成测试（Swift Testing；`dom-worker.js`、`reader-bridge.js` 用 Vitest）；标「手动」的按步骤在 App 里点测。

### 每个阶段的完成定义（DoD）

1. 本阶段条目全部通过；
2. `make build`、`make test` 零错误，没有新增编译警告；
3. 公开接口与本文第 1–6 节一致（改接口先改文档）；
4. 有界面改动的阶段，`make smoke` 截图检查过；
5. `git commit`，提交信息里写完成的条目编号。

### S0 · 风险原型（任何一条不过就停，回 Electron 版优化）

| 编号 | 验收内容 | 方式 |
|---|---|---|
| S0-01 | `make dev` 打开窗口；输入框里能用中文输入法打字；窗口能正常获得焦点 | 手动 |
| S0-02 | 存一次 Key，改代码后连续 `make dev` 两次，读 Key 时钥匙串不弹授权框 | 手动 |
| S0-03 | `.app` 里能读到 `Contents/Resources` 下的资源；`codesign --verify --deep` 通过 | 自动 |
| S0-04 | `DOMWorker.segment` / `restore` 对全部基准输入的输出与 TS 版基准文件逐字节相同 | 自动 |
| S0-05 | 只读打开真实库副本，对所有有译文的文章重新切段，`translations` 表的 `para_hash` **命中率 100%**；脚本输出文章数、段落数、命中数 | 自动（脚本） |
| S0-06 | `DOMWorker.readability` 对 `sample-article.html`、`sample-paywall.html` 的输出与 TS 版基准相同；selfh.st 的一篇文章能抽出完整正文 | 自动 + 手动 |
| S0-07 | 文章列表加载真实库副本（不够就灌到 2 万篇）：触控板快速滚动不掉帧；切换范围 < 100ms | 手动 |
| S0-08 | 单页原型：Ahead of AI 长文流式翻译，首段译文 < 4 秒出现；切换对照/原文时滚动位置不动；导出的 PDF 是浅色 | 手动 |
| S0-09 | `make test` 在 10 秒内跑完，期间没有网络请求 | 自动 |

### S1 · 数据与抓取（`VersoModels`、`VersoStorage`、`VersoDOM`、`VersoFeeds`）

| 编号 | 验收内容 | 方式 |
|---|---|---|
| S1-01 | 新建空库：表结构与 Electron 版新建的库完全一致（两边 `sqlite3 .schema` 输出相同） | 自动 |
| S1-02 | 打开 `user_version = 2` 的老库副本：不改动任何已有表；打开后 Electron 版仍能正常读写这个库 | 自动 + 手动 |
| S1-03 | 读取真实库 `'app'` 键：19 项设置与 Electron 版显示的一致；缺的键取默认值；写回后，原 JSON 里本版本不认识的键还在 | 自动 |
| S1-04 | `setApiKey` 存进 Keychain，返回 `sk-••••••••8f2a` 格式的掩码；数据库、日志、`UserDefaults` 里都搜不到 `sk-` | 自动 |
| S1-05 | `discover`：站点首页、直接订阅地址、`<link rel=alternate>`、6 个常见路径兜底、`summaryOnly`、`alreadySubscribedFeedId` 全部按 `discover.test.ts` 的用例通过 | 自动 |
| S1-06 | 解析 RSS 2.0 / RSS 1.0 / Atom / JSON Feed / 播客样本：每条文章的所有字段与 TS 版基准相同 | 自动 |
| S1-07 | 没有 guid 和 link 的条目，兜底 guid 与 TS 版逐字相同（含 `isoDate` 日期格式）；**用真实库副本刷新同一批订阅，新增重复文章数为 0** | 自动 + 手动 |
| S1-08 | 入库 HTML 处理（补路径、摘要、词数、首图）对基准输入的输出与 TS 版相同 | 自动 |
| S1-09 | 连续刷新两次，文章数不变；第二次带 ETag / Last-Modified，收到 304 时不解析、不写库 | 自动 |
| S1-10 | 坏源只把自己的 `lastError` 写成与 TS 版相同的 JSON，其他源照常更新 | 自动 |
| S1-11 | 刷新并发：全局不超过 16，同一域名不超过 2（mock 记录最大并发）；临时错误 1 秒后重试一次 | 自动 |
| S1-12 | 播客源只保留最新 50 集（星标的不删）；`always_full_text` 的源对新文章自动抓全文，最多 4 个同时进行，失败时保留原内容 | 自动 |
| S1-13 | 重复添加 → `DUPLICATE`；添加时抓取失败也入库并带 `lastError` | 自动 |
| S1-14 | `list`：5 种范围 × `unreadOnly`；发布时间相同的文章分页不重不漏；游标字符串与 TS 版相同 | 自动 |
| S1-15 | `markAllRead` 后 10 秒内 `undo` 完全恢复；超过 10 秒（假时钟）或重复使用 token 时什么也不改、不报错 | 自动 |
| S1-16 | `counts.unread` = 各源未读之和；`markRead` 后 `observe()` 在 100ms 内推送新值 | 自动 |
| S1-17 | 文件夹增删改、排序；删除文件夹后里面的源 `folderId == nil` | 自动 |
| S1-18 | OPML：导入样本结构正确，已订阅的计入 `skipped`，取消后已导入的保留；导出后再导入结果相同 | 自动 |
| S1-19 | `fetchFullText`：新正文比原内容短 → `FULLTEXT_FAILED` 且原内容不变；成功后按规则更新封面；已翻译的文章状态降为 `partial` | 自动 |
| S1-20 | `SrcsetParser` 通过 `srcset.test.ts`、`original-image.test.ts` 的全部用例 | 自动 |
| S1-21 | 原 `tests/feeds/*`、`tests/settings.test.ts`、`tests/reader/*` 的每个用例都有对应的 Swift 测试（§8.4 对照表里没有空行） | 自动 |

### S2 · 三栏阅读

| 编号 | 验收内容 | 方式 |
|---|---|---|
| S2-01 | 三栏默认宽度：侧栏 256、列表 340、正文自适应；窗口最小 1000×600，正文不横向溢出；侧栏可收起 | 手动 |
| S2-02 | 没有订阅时显示空状态，可以从这里添加订阅或导入 OPML | 手动 |
| S2-03 | 添加订阅：输入网址后列出候选；`summaryOnly` 的候选默认勾选「总是抓取全文」；已订阅的显示「你已经订阅了这个源」并可跳转；可选文件夹，也可当场新建 | 手动 |
| S2-04 | 编辑订阅（标题、文件夹、总是抓全文）；删除订阅有确认 | 手动 |
| S2-05 | 侧栏：全部 / 未读 / 星标的数字正确；文件夹树可展开折叠；出错的源标红，悬停显示原因；源可拖进或拖出文件夹；文件夹可就地重命名；右键菜单可用 | 手动 |
| S2-06 | 设置「侧栏显示未读数」「隐藏已读的源」即时生效 | 手动 |
| S2-07 | 文章列表：标题、中文标题、摘要、时间、源图标、缩略图、译文角标都正确；滚到底自动加载下一页；在「未读」范围里不显示「只看未读」开关；右键菜单（已读/未读、星标、在浏览器中打开）可用 | 手动 |
| S2-08 | 正文：图片、列表、引用、表格、代码块（横向滚动）显示正常；`reader-bridge.js` 用一段恶意 HTML 断言 `<script>`、`onerror=`、`iframe` 都被去掉 | 自动 + 手动 |
| S2-09 | 点正文链接（含 ⌘ 点击）用系统浏览器打开，阅读页本身不跳转 | 手动 |
| S2-10 | 打开文章后标为已读，未读数和 Dock 角标随之减 1；加星后出现在「星标」里；重启后状态都还在 | 手动 |
| S2-11 | 「全部标为已读」后出现「已标为已读 · 撤销」，10 秒内点撤销完全恢复 | 手动 |
| S2-12 | 点图片打开原生查看层，显示 srcset 里最大的那张；可缩放、拖动；Esc 关闭 | 手动 |
| S2-13 | 外观：主题（跟随系统 / 浅色 / 深色）、强调色、正文字体、字号、行高、减少动态效果都即时生效；跟随系统时切换系统外观立即变化 | 手动 |
| S2-14 | 快捷键：J/K 上下篇、M 已读、S 星标、V 浏览器打开、E 编辑当前源、R 刷新、[ 收起侧栏、L 速览模式、空格/⇧空格 翻页、Esc 退出速览、⌘, 设置；输入框里打字时不触发 | 手动 |
| S2-15 | 刷新（R 或按钮）：显示进度；完成后列表追加新文章，当前选中和滚动位置不变 | 手动 |
| S2-16 | 已缓存的文章切换 < 100ms，图片不闪、不白屏 | 手动 |
| S2-17 | 所有只有图标的按钮都有悬停提示和 VoiceOver 标签；键盘 Tab 能走遍主要控件，焦点环可见 | 手动 |

### S3 · 翻译

| 编号 | 验收内容 | 方式 |
|---|---|---|
| S3-01 | 设置页填 Key 后显示掩码；`testConnection`：Key 正确时显示「连接正常」和耗时，错误时显示 401 文案；测试期间按钮不可点 | 手动 |
| S3-02 | 「刷新模型列表」能拉到模型；模型框也可以手动输入 | 手动 |
| S3-03 | 没有 Key 时点「翻译」：立即出现蓝色横幅，mock 记录的请求数为 0 | 自动 + 手动 |
| S3-04 | 请求 body、提示词（两种风格、正文、标题）与 TS 版基准逐字相同 | 自动 |
| S3-05 | 分批：≤ 2000 字符、≤ 8 段；同时最多 3 批；有视口优先段时第一批最多 3 段且是视口内的段落 | 自动 |
| S3-06 | 增量扫描器：同一段流在任意字节处切开（包括切在中文多字节字符中间）喂入，回调结果都相同；同一 id 只回调一次 | 自动 |
| S3-07 | 打开一篇 Ahead of AI 长文点「翻译」：4 秒内出现第一段译文且是当前屏幕内的段落，之后逐段出现；顶栏显示「正在翻译 N/M 段」和进度条 | 手动 |
| S3-08 | 代码块不翻；译文里的链接能点、地址与原文一致；加粗保留 | 自动 + 手动 |
| S3-09 | 翻到一半点「停止」：已翻的段落保留，顶栏变成「剩 N 段 · 约 X tokens」和「继续翻译」；继续时只发剩下的段落（mock 核对请求内容） | 自动 + 手动 |
| S3-10 | 翻译中切到别的文章：界面调用 `stop`，弹出「已停止翻译《…》，保留已译 N 段」（标题截前 30 字）；那篇的列表角标变成「部分已译」 | 手动 |
| S3-11 | mock 一批超时：该批段落显示「此段翻译失败（请求超时）· 重试」，其他批正常；结束后顶栏显示「1 段翻译失败 · 重试失败的段落」；单段重试时按钮显示「正在重新翻译这一段…」且不能重复点 | 自动 + 手动 |
| S3-12 | mock 401 / 402：整篇停止，显示对应横幅，已译段落保留；429：退避 2s、5s 重试两次后才标失败 | 自动 |
| S3-13 | mock 缺 id / 坏 JSON / 标签对不上：分别触发「补发一次」「该批失败」「退回纯文本」，页面不白屏 | 自动 |
| S3-14 | 翻完后切走再切回：译文立即显示，没有任何网络请求；**Electron 版翻过的文章在原生版里打开，译文同样直接显示** | 自动 + 手动 |
| S3-15 | 「对照 / 只看译文 / 只看原文」切换即时生效，屏幕上正在看的那段不移动；部分已译时也能切换 | 手动 |
| S3-16 | 「重新翻译」先显示预计 tokens，确认后重翻整篇；「清除译文」后回到未翻译状态 | 手动 |
| S3-17 | 中文文章，或全是代码 / 图片的文章：「翻译」按钮不可用，悬停说明原因 | 手动 |
| S3-18 | 剩余正文超过 15000 词时，点「翻译」先弹确认框，显示预计 tokens | 手动 |
| S3-19 | 打开「自动翻译列表标题」后，滚动列表时可见的标题批量出现中文；中文标题、已有译文的不发请求；「只显示译文」模式下列表只显示中文标题 | 手动 |
| S3-20 | 「译文引用样式」「显示预计 tokens」两个设置即时生效 | 手动 |
| S3-21 | 每次调用写入 `usage_log`；本月用量与日志之和一致；峰谷计价通过 `pricing.test.ts` 的全部用例；没填单价时显示「—」 | 自动 + 手动 |
| S3-22 | `reader-bridge.js`：插入译文后再去掉所有译文节点，DOM 与插入前完全相同；`li` 带子列表时译文在子列表之前 | 自动 |
| S3-23 | 原 `tests/translation/*` 的每个用例都有对应的 Swift 测试 | 自动 |
| S3-24 | 日志、诊断快照里 `grep sk-` 为空 | 手动 |

### S4 · 全文、播客、系统集成

| 编号 | 验收内容 | 方式 |
|---|---|---|
| S4-01 | 导入一份含 3 个以上文件夹、10 个以上源的 OPML：结构正确，有进度，能中途取消；导出的 OPML 能被 NetNewsWire 正确导入 | 手动 |
| S4-02 | 定时刷新：设 30 分钟时 App 开着就按时刷新，电脑睡眠唤醒后补一次；设 0 时只手动刷新；刷新不会触发翻译 | 手动 |
| S4-03 | 添加 selfh.st 时默认勾选「总是抓取全文」；添加后文章是完整正文，并且能翻译 | 手动 |
| S4-04 | 抓全文失败（抽出的纯文本不比原内容长）：保留原内容，提示原因和「在浏览器中打开」。付费墙页面能抽出比原内容长的预览时不算失败，正文换成预览，与 Electron 版相同（2026-12-06 用户决定） | 手动 |
| S4-05 | 「更多 → 抓取全文」对单篇生效，抓取中有加载状态 | 手动 |
| S4-06 | 播客：列表封面上点播放就能播；正文顶部播放器和侧栏底部角落播放器进度同步；列表里听过一部分的节目显示进度条 | 推迟（用户决定，2026-12） |
| S4-07 | 播放时切换文章不中断；点角落播放器的标题回到该节目 | 推迟（用户决定，2026-12） |
| S4-08 | 键盘媒体键、AirPods 能控制播放；控制中心「正在播放」显示节目名、播客名、封面和进度 | 推迟（用户决定，2026-12） |
| S4-09 | 后退 / 前进 10 秒、倍速 0.75–2×（变速不变调）、静音、音量都可用；倍速和音量重启后还在 | 推迟（用户决定，2026-12） |
| S4-10 | 播到一半退出再打开：角落播放器显示「已暂停」和上次进度，启动时没有音频请求；点播放从原位置继续 | 推迟（用户决定，2026-12） |
| S4-11 | 角落播放器：悬停或键盘聚焦时浮出控制栏，不撑高卡片；「×」停止并收起，记住进度 | 推迟（用户决定，2026-12） |
| S4-12 | 节目简介能和文章一样双语翻译 | 手动 |
| S4-13 | 音频加载失败时显示错误状态，不一直转圈 | 推迟（用户决定，2026-12） |
| S4-14 | 深色模式下「导出 PDF」：弹保存框，生成浅色双语 PDF；取消保存不报错 | 手动 |
| S4-15 | Dock 角标等于未读数，任何已读变化后自动更新；关掉「显示 Dock 角标」后消失 | 手动 |
| S4-16 | 「登录时启动」开关与系统设置的登录项一致 | 手动 |
| S4-17 | 「关于」显示版本号；「打开数据目录」在访达里打开，目录里有 `rss.db` | 手动 |
| S4-18 | ⇧⌘D 生成诊断快照：包含当前文章原始 HTML、切段结果、段落状态、脱敏设置、窗口尺寸；不含 Key | 手动 |
| S4-19 | 日志是 JSONL，超过 5MB 轮转，最多 3 个文件；网络失败、解析失败、翻译状态变化都有记录 | 手动 |

### S5 · 迁移与切换

| 编号 | 验收内容 | 方式 |
|---|---|---|
| S5-01 | `make dmg` 产出 arm64 dmg，体积 < 20MB；拖进「应用程序」后能脱离终端启动 | 手动 |
| S5-02 | 用真实库首次启动：先生成备份；订阅数、文件夹数、文章数、已读数、星标数、译文段落数、用量记录数与迁移前完全相同（脚本比对） | 自动（脚本） |
| S5-03 | 随机打开 10 篇 Electron 版翻过的文章，译文全部直接显示，没有网络请求 | 手动 |
| S5-04 | 首次启动提示重新填 API Key；或点「从旧版导入」，经一次钥匙串授权后导入成功 | 手动 |
| S5-05 | 覆盖安装新版本后，数据和 Key 都在，钥匙串不弹框 | 手动 |
| S5-06 | 冷启动到可操作 < 0.5 秒；读 20 篇文章后，App + 全部子进程的 `footprint` 合计不高于同口径下的 Electron 版（2026-12-06 用户决定，替代原 < 150MB） | 手动 |
| S5-07 | 原生版用满一周后打开 Electron 版：能看到这一周新抓的文章和新翻的译文，没有报错 | 手动 |
| S5-08 | 并行使用一周，没有「无法继续日常阅读」级别的问题；之后 Electron 版改名为 `Verso-Electron.app` 保留 | 手动 |

---

## 8. 测试数据与工具

### 8.1 基准文件（TS 版 → Swift 版的一致性桥梁）

`make golden` 运行 `macos/Scripts/make-golden.mjs`，用 `bcd1ad0` 的 TS 代码处理下列输入，把输出写进 `macos/Tests/Golden/`（提交进仓库）。Swift 测试逐字节比对：

| 基准 | 输入 | 用于 |
|---|---|---|
| `parser/*.json` | `tests/fixtures/feeds/*`（RSS、Atom、JSON Feed、播客） | S1-06、S1-07 |
| `html/*.json` | 同上各条目的正文 | S1-08 |
| `segment/*.json` | §8.2 的文章样本 + `segmenter.test.ts` 里的内联用例 | S0-04 |
| `restore/*.json` | 正常、缺标签、多标签、坏链接等译文用例 | S0-04 |
| `readability/*.json` | `sample-article.html`、`sample-paywall.html` | S0-06 |
| `prompts/*.json` | `s0-probe.json`：提示词转义样例；`bodies.json`：TS 原版 `chat()` + 假 fetch 捕获的 6 份完整请求 body（两种风格的正文批次、标题批次、测试连接、转义） | S3-04 |
| `opml/export.opml` | 固定的订阅树 | S1-18 |
| `cursor.json` | 若干 `(publishedAt, id)` | S1-14 |

### 8.2 文章样本

现在 `tests/fixtures/` 里只有订阅源样本，切段用例写在 `segmenter.test.ts` 里。S0 期间收集 8 篇排版复杂的真实文章放进 `macos/Tests/Fixtures/articles/`：嵌套列表、blockquote 里套 p、div + br 分段、代码块、表格、中英混排、纯图片段落、带脚注上标。

### 8.3 mock 与真实库

- **HTTP mock**：`URLProtocol` 子类，可配置固定响应、ETag/304、延迟、错误，并记录并发数和请求内容。订阅抓取和 DeepSeek 都用它。
- **DeepSeek 场景**：正常、流式、超时、401、402、429、坏 JSON、缺 id、标签不对。自动测试**不调用真实接口**。
- **假时钟**：撤销过期、峰谷计价、定时刷新都注入时钟（定时刷新是 `VersoFeeds.RefreshScheduler`，注入 `sleep`；唤醒补刷由 App 收到 `NSWorkspace.didWakeNotification` 后调 `didWake()`；启动后间隔 > 0 时先等 5 秒刷一次，同 `src/main/index.ts`）。
- **真实库副本**：`make` 脚本把 `rss.db*` 复制到 `macos/.local/`（已加入 `.gitignore`），只读使用；任何测试都不碰正在用的库。

### 8.4 测试对照

| 原测试 | Swift 测试套件 |
|---|---|
| `tests/feeds/parse-and-refresh.test.ts` | `VersoFeedsTests/ParserTests`、`RefreshTests` |
| `tests/feeds/discover.test.ts` | `VersoFeedsTests/DiscoverTests` |
| `tests/feeds/articles-folders-counts.test.ts` | `VersoStorageTests/ArticleRepositoryTests`、`FolderTests`、`CountsTests` |
| `tests/feeds/fulltext-and-opml.test.ts` | `VersoFeedsTests/FullTextTests`、`OPMLTests` |
| `tests/feeds/cover-after-fulltext.test.ts` | `VersoFeedsTests/FullTextTests` |
| `tests/feeds/srcset.test.ts`、`tests/reader/original-image.test.ts` | `VersoFeedsTests/SrcsetTests` |
| `tests/settings.test.ts` | `VersoStorageTests/SettingsTests` |
| `tests/translation/segmenter.test.ts` | `VersoDOMTests/SegmentTests`（基准比对）+ `macos/js` 的 Vitest |
| `tests/translation/translator.test.ts` | `VersoTranslationTests/CoordinatorTests`、`CoordinatorCoreTests` |
| `tests/translation/titles.test.ts` | `VersoTranslationTests/TitleTests` |
| `tests/translation/pricing.test.ts` | `VersoTranslationTests/PricingTests` |
| 新增 | `VersoTranslationTests/ScannerTests`（S3-06）、`PromptGoldenTests`（S3-04）、`VersoStorageTests/MigrationTests`（S1-01～03） |

S1-21、S3-23 要求这张表在实现时细化到「每个原用例 → 对应的 Swift 测试名」，不能有空行。
