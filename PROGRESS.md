# Verso 原生版进度

每个阶段一节，记录验收结论和证据。条目定义见 `docs/Swift接口与验收.md` §7。

## S0 · 风险原型

分支 `claude/swift-s0-07cb1d`（基于 `f17f1e8`）。工具链：Swift 6.4.2 / Xcode SDK 27.2 / macOS 27.2，Node 26.13。

### 结论

**继续。** 9 条全部通过（S0-07 有保留）。决定成败的译文缓存一致性：真实库 830/830 命中、整库 77,562 段与 TS 版逐字节一致。S0-02 起初用自建证书不通过，改用用户钥匙串里现成的 Apple Development 证书签名后通过（见「S0-02 分析」）。

### 结论总览

| 编号 | 结论 | 关键证据 |
|---|---|---|
| S0-01 | ✅ 通过 | `make dev` 打开窗口、能获得焦点；用户确认「设置 → 输入法测试」里中文输入法能正常打字（日志里一条 `IMKCFRunLoopWakeUpReliable` 是系统输入法的常见噪音，不影响） |
| S0-02 | ✅ 通过（改用 Apple Development 证书后） | 用 Apple 签发的免费开发证书（Team ID `T33B3ZYTHC`）签名，用户点一次「始终允许」后，再重编 4 个不同程序哈希的版本（含 release），第一次读 Key 只要 15–24 ms，不再弹框。自建证书阶段的不通过记录见「S0-02 分析」 |
| S0-03 | ✅ 通过 | `make verify`：签名身份 Apple Development（`TeamIdentifier=T33B3ZYTHC`），`codesign --verify --deep --strict` 通过；`--self-check` 从 `Contents/Resources` 读到 5 个资源并用 DOMWorker 切段成功 |
| S0-04 | ✅ 通过 | 26 个切段基准（内联用例 18 + 自拟复杂文章 8）、11 个还原基准与 TS 版逐字节相同 |
| S0-05 | ✅ 通过 | 真实库副本 15 篇有译文的文章、830 条 `translations`，**命中 830/830 = 100%**；另：整库 745 篇 / 77,562 段与 TS 版逐篇比对 **0 篇不一致** |
| S0-06 | ✅ 自动部分通过；手动部分见下 | 2 个 Readability 基准逐字节相同；selfh.st 周刊页 TS 与 Swift 抽出的正文逐字节相同（26,671 字符，65 个段落） |
| S0-07 | ✅ 通过（有保留） | 用户：debug 版「手感有点卡卡的」，release 版「还行吧，比刚才好些」。自测切换范围查询 1–10 ms，到下一帧：全部/未读/星标 2–60 ms，按源 93–135 ms（release）；用户实操切换源 11–13 ms（debug）。S2 复测，不够就换 NSTableView |
| S0-08 | ✅ 通过 | 真实 DeepSeek：首段译文 **0.46 秒、0.97 秒**（< 4 秒）；文章中间切换对照/原文/译文锚点位移 0–0.8 px；用户确认深色下导出的 PDF 正常（浅色） |
| S0-09 | ✅ 通过 | `make test` 19 个测试（另有 44 个参数化用例）4.2 秒跑完；测试里的 HTTP 全部走 `MockURLProtocol` |

### 详细证据

**S0-03**
```
build/debug/Verso.app: valid on disk
build/debug/Verso.app: satisfies its Designated Requirement
✓ dom-worker.js（882895 字节）  ✓ reader/reader-shell.html  ✓ reader/reader.css  ✓ reader/reader-bridge.js  ✓ reader/purify.min.js
✓ DOMWorker 切段：1 段，hash 74d07d8f71dd9569
自检通过
```
`make setup-cert` 之后复核：签名身份为 `Authority=Verso Local Dev`，同样通过。

**S0-04**：`Tests/VersoDOMTests/GoldenTests.swift`。基准由 `Scripts/make-golden.mjs` 用 Node 直接跑 `src/` 下的 TS 源码生成（不经过打包），Swift 侧比较 `segmentedHtml`、每段的 `id/source/links/text/hash/kind/skipped`。`para_hash` 由 Swift 的 CryptoKit 计算，与 Node 的 `createHash('sha256')` 结果相同。

**S0-05**（`make reconcile`，release）
```
缓存对账（只读：.local/rss.db）
  有译文的文章：15 篇
  重新切段：1029 段（需翻译 996 段，其中有缓存译文 836 段）
  translations 行：830
  命中：830 / 830 = 100.00%
  切段耗时：合计 256 ms，单篇最长 151.3 ms（第一篇含 JIT 预热）
整库比对：745 篇、77562 段，不一致 0 篇；Swift 侧切段总耗时 14079 ms（平均 18.9 ms/篇）
```
真实库副本用 `sqlite3 ".backup"` 只读生成（Electron 版当时正在运行，直接拷三个文件可能不一致；在线备份会合并 WAL），没有写过正在使用的库。

**S0-06**：`verso-tool fulltext https://selfh.st/weekly/2026-12-04/` → 标题「Self-Host Weekly (4 December 2026)」，26,673 字节，约 790 词，65 个 `<p>`，抓取 1.6 秒、抽取 195 ms（debug）。同一份网页 HTML 交给 TS 版（`make-golden.mjs --readability`）和 Swift 版（`verso-tool readability-file`），输出逐字节相同。原型里「抓全文」按钮可以手动再看一遍。

**S0-07 自测**（`VERSO_SMOKE_SWITCH=1`，release，三轮）

| 范围 | 查询 | 到下一帧 |
|---|---|---|
| 全部 | 1.4–4.9 ms | 2–105 ms |
| 未读 | 1.7–4.2 ms | 38–62 ms |
| 星标 | 0.6–1.3 ms | 15–27 ms |
| 单个源 | 1.7–6.3 ms | 93–135 ms |

瓶颈在 SwiftUI `List` 替换 50 行，不在数据库；去掉缩略图后仍有 81–114 ms，给 List 换 `.id` 强制重建反而更慢（~200 ms）。「到下一帧」是状态改完后下一次主队列回调的时间，是近似值。

**S0-08 自测**（`make smoke-translate`，本地模拟 DeepSeek，Ahead of AI 一篇 322 段的长文）
```
打开：切段 129 ms，总计 228 ms（322 段，缓存译文 0 段）
开始翻译：277 段，37 批，视口优先 5 段
首段译文：0.53 秒（b12）            ← 模拟服务器固定 0.4 秒首字延迟
翻译结束：13.4 秒，完成 277/277 段
切换到「原文」：锚点段落位移 1.0 px
切换到「译文」：锚点段落位移 0.4 px
切换到「对照」：锚点段落位移 0.6 px
PDF：深色外观下导出，内容浅色；4 页（WebKit 长页）
```

**S0-09**：`/usr/bin/time make test` → real 4.23 s。想用 `sandbox-exec` 禁网再跑一遍没做成：`swift test` 自带沙盒不能嵌套，直接跑测试包时 SIP 会清掉加载 XCTest 需要的 `DYLD_*`。不联网由构造保证：`DeepSeekClientTests` 用 `protocolClasses = [MockURLProtocol]` 的会话，`MockURLProtocol.canInit` 对所有请求返回 true；`DOMWorker` 的 JSContext 里 `fetch / XMLHttpRequest / setTimeout / require` 都是 `undefined`（有测试）。

**S0-08 真实接口**（用户在 `make dev` 里操作，日志节选）
```
开始翻译《[Outliers] How to Persuade Lik》：21 段，4 批，视口优先 12 段
首段译文：0.46 秒（b0）
开始翻译《RFK Jr.’s new ultra-processed 》：33 段，10 批，视口优先 8 段
首段译文：0.97 秒（b0）
切换到「译文」：锚点段落位移 0.0 px … 切换到「对照」：锚点段落位移 0.8 px
切换到「译文」：锚点段落位移 67.9 px / 209.2 px   ← 见下
```
两次大位移用模拟服务器复现并确认：只发生在切到「只看译文」后页面变短、滚动被页面底部顶住时（日志现在会标「已到页面底部，无法补偿」），文章中间切换都 ≤ 1 px。Electron 版有同样的限制。记为已知问题，S3 可考虑文末留白。

**S0-02 分析**

用 `Verso --keychain-check`（只报告是否保存了 Key 和耗时，不打印 Key）在不同程序哈希下对照：

| 读取 | 新程序第一次 | 同一程序再读 |
|---|---|---|
| 真 Key，改代码重编后 | 5.3 s、49.2 s | 11–46 ms |
| 改回之前被允许过的那个程序 | 11 ms | — |
| 测试条目（`SecAccessCreate` 空信任列表 = 允许所有应用），连续 3 次重编 | 10.3 s、4.2 s、4.6 s | 14–51 ms |

结论：自签名证书没有 Team ID，登录钥匙串按程序哈希（cdhash）划分分区，程序一变就要重新授权；改条目的访问名单绕不过去。`setup-cert` 补设私钥 partition list 只解决了 codesign 使用私钥时的弹框，不解决 App 读条目时的弹框。

影响：开发期每次重编弹一次；正式版每次更新弹一次（与 S5-05「覆盖安装后不弹框」冲突）。日常使用（不更新）不弹。

可选方案（需要用户决定）：
1. **Apple 开发者账号（99 美元/年）+ Developer ID 证书**：有 Team ID，分区稳定，彻底解决，S5-05 也能满足。
2. **Key 存在 `~/Library/Application Support/Verso/` 下权限 0600 的文件里**（不进钥匙串）：不弹框；安全性与「允许所有应用」的钥匙串条目相当，同用户的任何程序都能读。需要改契约 §0.1、§6.3。
3. **维持钥匙串，接受每次更新弹一次**（点「始终允许」）；开发期另用环境变量或文件提供 Key。需要放宽 S5-05。

**用户决定（12-05）**：不买开发者账号；先试用户钥匙串里已有的 Apple 免费开发证书（自带 Team ID），不行再走方案 2（0600 文件 + 简单加密）。

**改用 Apple Development 证书后的复测**（仍是传统文件钥匙串，不设 `kSecUseDataProtectionKeychain`）：

| 程序（程序哈希各不相同，`TeamIdentifier=T33B3ZYTHC`） | 第一次读 | 再读 |
|---|---|---|
| A（证书切换后第一个版本） | 43.9 s（弹框） | 7.4 s（又弹了一次，前一次点的是「允许」） |
| B | 10.1 s（弹框，用户点「始终允许」） | 29 ms |
| C | 24 ms | 18 ms |
| D | 15 ms | — |
| E | 16 ms | — |
| release 构建 | 16 ms | — |

结论：有 Team ID 后，钥匙串按 Team ID 记住授权，「始终允许」一次后重新编译不再弹框。方案 2 不需要。`assemble-app.sh` 现在默认优先用钥匙串里的 Apple Development 证书（按证书 SHA-1 自动查找，证书名不写进仓库），没有时退回 Verso Local Dev，再退回 ad-hoc；可用 `VERSO_SIGN_IDENTITY` 覆盖。

遗留风险（S5 复核）：
- 正式包的 Bundle ID 是 `local.verso.reader`（开发版是 `.dev`），第一次用正式包读 Key 时可能还要点一次「始终允许」。
- 免费开发证书有有效期，到期续签后 Team ID 不变，预计不影响；S5 打包时确认。
- 没有 Developer ID 公证，dmg 拷到别的电脑会被 Gatekeeper 拦；本机自用不受影响。

### Gemini 参与情况

计划交给 Gemini 的两块（SSE 客户端 + 增量扫描器、Keychain 封装）已写好完整提示词，但调用 `~/.local/bin/agy` 两次都被 Claude Code 的自动权限分类器拒绝（判为「未经许可的外部通信」）。按规则没有绕过，这两块由 Claude 自己写完并测试。**本阶段没有 Gemini 写的文件。** 后续阶段要用 Gemini，需要用户在 Claude Code 设置里给 `Bash(~/.local/bin/agy:*)` 加允许规则。

### 本阶段的偏离和新增

- 开发构建的 Bundle ID 改为 `local.verso.reader.dev`（原因见 `CLAUDE.md` 坑 1）。正式包仍是 `local.verso.reader`。这意味着**两个版本不能同时开**，S5「并行使用一周」应理解为交替使用。
- 新增 `verso-tool`（命令行，可以 `swift run`）：`reconcile / compare-db / fill / fulltext / readability-file`。
- 新增 `make smoke-translate` 和 `Scripts/mock-deepseek.py`。
- `reader-bridge.js` 额外暴露了 `anchor()` / `anchorTopOf()` 两个调试函数（测模式切换位移），不属于契约接口。
- `DOMWorker.readability(html, url:)` 的 `url` 目前不参与抽取，与 TS 版一致（TS 版也没把 URL 交给 Readability）。
- 文章样本是自拟的 8 篇（仓库是公开的，没有放第三方文章原文）；真实文章的一致性由 `make compare-db` 在本地库副本上覆盖。

### 未解决 / 留给后续阶段

- S0-07 列表切换处在 100 ms 边缘，用户觉得 release 版「还行」，S2 复测；不达标就把文章列表换成 `NSTableView` 封装（方案 §5.3 的回退）。
- 「只看译文」在文末切换时会被页面底部顶住，位移无法补偿。
- 导出 PDF 是 WebKit 长页，S4 改成按 A4 分页。
- 原型不写库：翻译结果、全文抓取结果都只在内存里（S3、S1 实现）。
- 单段重试、停止后续翻、缺 id 补发、退避重试在原型里没有实现（S3）。
- 原生图片查看层没做（S2）。

## S1 · 数据与抓取

分支 `claude/swift-s1-b24ec0`（从 S0 分支 `5316864` 切出）。工具链同 S0（Swift 6.4.2，Node 26.13）。

### 结论

**21 条全部通过。** `make build` 零错误零警告；`make test` 117 个测试（另有参数化用例：解析基准 26、URL 58、日期 50、入库 HTML 24）全部通过，含编译 8.4 秒。

最关键的一致性：
- **订阅源解析**：用户的 23 个真实订阅源（今天抓的 16 MB 正文）、1010 条文章，Swift 与 TS 版解析结果**每个字段都相同**（guid、发布时间、入库 HTML、摘要、词数、首图、音频）。
- **去重**：在真实库副本上清空 ETag 后让 23 个源全部重新下载解析，**新增重复文章 0 篇**。
- **库兼容**：原生版打开 v2 老库副本后表结构逐字不变；之后 Electron 版自己的 `openDb` 照常读写这个副本（integrity_check=ok）。
- S0 的保证没被破坏：重新打包 `dom-worker.js` 后，缓存对账仍 830/830，整库 77,562 段与 TS 版 0 篇不一致。

### 结论总览

| 编号 | 结论 | 关键证据 |
|---|---|---|
| S1-01 | ✅ | `MigrationTests.newDatabaseSchema`：新建库的 `sqlite_master`（type/name/tbl_name/sql）与 Node 跑 `src/main/db/client.ts` 新建的库（`Golden/schema/schema.json`）逐字相同；没有 GRDB 自己的迁移表。`migrationsVerbatim`：v1/v2 SQL 与 `migrations.ts` 的模板字符串逐字节相同 |
| S1-02 | ✅ 自动 + 副本验证 | 自动：`upgradeFromV1`、`openV2Untouched`、`newerVersionIsLeftAlone`。副本：`verso-tool open-db .local/s1-02.db` → `sqlite3 .schema` 前后 `diff` 无差异；`node Scripts/electron-open-check.mjs .local/s1-02.db`（Electron 版的 `openDb` + `SettingsService` + `ArticleService`）读设置、翻两页、标已读再恢复，integrity_check=ok，之后 schema 仍相同 |
| S1-03 | ✅ | 真实库副本 `'app'` 键：原生版与 Electron 版 `SettingsService.get()` 读出的 19 项逐项相同（含 `price.inputPerM = null` 回到默认价）。写回只改动过的键，不认识的键、`null` 单价都保留（`preservesUnknownKeys`） |
| S1-04 | ✅ | `SettingsTests.apiKey`：掩码 `sk-••••••••8f2a`；`settings` 表、`UserDefaults` 里搜不到 Key。设置服务只持有 `SecretStoring`，日志不经手 Key |
| S1-05 | ✅ | `DiscoverTests` 5 个用例（`discover.test.ts` 全部） |
| S1-06 | ✅ | `ParserTests.matchesTS` 26 个基准（RSS 2.0 / RSS 1.0 / Atom / JSON Feed / 播客 / 120 集播客 / knownGuids / 10 种解析失败）逐字段相同；真实语料 23 源 1010 条全部字段相同（见下） |
| S1-07 | ✅ 自动 + 真实刷新 | `ParserTests.fallbackGuid` + 基准里的 3 条兜底 guid（含无日期、日期解析失败）；V8 `Date.parse` 50 例逐毫秒相同。真实刷新见下：重复 0 篇 |
| S1-08 | ✅ | `FeedHTMLGoldenTests` 24 个基准（补路径、srcset 里带逗号、无/坏 base、摘要回退、实体、中英词数、1×1 追踪图、emoji 截断等）逐字节相同 |
| S1-09 | ✅ | `RefreshTests.refreshDeduplicatesAndPreservesState`、`refreshConditional304`（第二次请求带 If-None-Match / If-Modified-Since，304 不写文章只更新 last_fetched_at） |
| S1-10 | ✅ | `RefreshTests.badFeedIsolationAndRecovery`、`badFeedLastErrorJsonMatchesTypeScript`（原始列值与 TS 版 JSON 逐字相同）、`KeyAndCursorTests.lastErrorJSON`（含控制字符转义） |
| S1-11 | ✅ | `RefreshTests.concurrencyLimitsGlobalAndPerHost`（22 源：全局 ≤ 16 且 ≥ 4，同域名 ≤ 2）、`transientNetworkFailureRetriesOnce`、`RefreshLimitsTests.retryDelay`（确实等了间隔；404 不重试）、`defaults`（16 / 2 / 4 / 1 秒） |
| S1-12 | ✅ | `RefreshTests.podcastKeepsLatest50AndStarred`、`podcastCleanupRunsOn304`；`RefreshLimitsTests.fullTextConcurrency`（9 篇同时抓全文最多 4 个，失败的保留原摘要） |
| S1-13 | ✅ | `RefreshTests.duplicateFeedThrowsDuplicate`；坏源添加时入库并带 `lastError`（`badFeedIsolationAndRecovery`） |
| S1-14 | ✅ | `ArticleRepositoryTests.pagination`（60 篇同一时间戳）、`scopesTimesUnreadOnly`（5 种范围 × unreadOnly，每页 2 条逐页翻完与预期完全一致）、`KeyAndCursorTests.cursor`（游标与 Node `base64url` 逐字相同） |
| S1-15 | ✅ | `ArticleServiceTests.readStarMarkAllReadAndUndoTTL`（假时钟：5 秒内撤销恢复，10.001 秒后无效）、`undoTokenSingleUseAndUnknownTokenIgnored` |
| S1-16 | ✅ | `CountsTests.sums`、`observeLatency`（markRead 后 `observe()` 推送新值，< 100 ms，实测个位数毫秒） |
| S1-17 | ✅ | `FolderTests.crud`、`validation`（重名按契约报 VALIDATION） |
| S1-18 | ✅ | `OPMLTests` 3 个用例 + `OPMLCodecTests.exportMatchesGolden`（导出与 TS 版 `serializeOpmlXml` 逐字节相同，再解析与 TS 版相同）；取消：导入中途取消 Task → `CANCELLED`，已导入的保留 |
| S1-19 | ✅ | `FullTextTests.manualFetchFullTextAndPaywallFailure`、`translatedArticleDegradesToPartialOnFullTextSuccess`、封面 4 例 |
| S1-20 | ✅ | `SrcsetTests` 3 例 + `OriginalImageTests` 5 例 |
| S1-21 | ✅ | 下面的对照表：53 个原用例都有对应的 Swift 测试，没有空行 |

### 详细证据

**真实语料比对（S1-06）**：`verso-tool fetch-corpus .local/rss.db .local/corpus` 把副本库里 23 个源各抓一次存下来（16 MB），`verso-tool parse-corpus` 用 Swift 解析（release，8.0 秒），`node Scripts/compare-parse.mjs` 用 TS 版 `parseFeedContent` 解析同一批正文并逐字段比对：
```
✓ https://www.vox.com/rss/index.xml：10 条，全部字段相同
✓ https://feeds.megaphone.fm/hubermanlab：464 条，全部字段相同
… 共 23 个源、1010 条，0 个源有差异
```
覆盖了 Substack（srcset 里带逗号）、WordPress、Hugo、Atom（codingnow）、FeedBurner、Megaphone 播客（464 集）、中英文混排。

**真实刷新（S1-07）**：`sqlite3 .backup` 生成新副本 `.local/s1-07b.db`，把 23 个源的 `etag` / `last_modified` 清空（强制每个源都返回 200 并完整解析），`verso-tool refresh` 用原生版刷新：
```
刷新完成：7.7 秒，新增 0 篇，失败 0 个源
文章数：745 → 745
新增文章里与旧文章重复：网址相同 0 篇，标题 + 发布时间相同 0 篇
```
刷新后 23 个源都重新写入了 ETag/Last-Modified 和 last_fetched_at（确实走了完整解析）。Electron 版 11 分钟前刚刷新过，所以「新增 0 篇」是正常的；关键是 23 个源当前的全部条目都按 guid 命中了已有文章。另一份不清 ETag 的副本（`.local/s1-07.db`）：5.3 秒、新增 0、失败 0。

**S0 回归**（改了 `dom-worker.js` 后按规则必须跑）：`make reconcile` 830/830 = 100%；`make compare-db` 745 篇、77,562 段，不一致 0 篇。

### 实现要点与偏离

1. **入库 HTML 处理没用 SwiftSoup**，改为在 JavaScriptCore 里跑原版 `html.ts`（`dom-worker.js` 新增 `processArticles / htmlToPlainText / extractFirstHtmlImage / extractHtmlLinks / extractFullText`）。原因：S1-08 要求与 TS 版逐字节相同，而存进库的 HTML 是 linkedom 的序列化结果（htmlparser2 的树、`html-escaper` 的转义），SwiftSoup 是 HTML5 树构建器（会补 `<tbody>`、转义规则不同），做不到逐字节。好处：少一个依赖；入库 HTML、切段、Readability 用同一份 linkedom。一个源的新文章一次 JS 调用批量处理。
2. **WHATWG URL 用纯 Swift 实现**（`VersoDOM/WHATWGURL.swift`）：JavaScriptCore 没有 `URL`，`html.ts` / `http.ts` / Readability 都要用；库里的 feed_url、文章网址、guid 兜底都是 Node `new URL()` 的序列化结果，必须一致。原计划引入 `swift-url`（WebURL），拉取新依赖被权限检查拦下，于是自己按规范写；DOMWorker 把它注入 JSContext 当 `URL` 垫片。国际化域名用的是 UTS #46 的简化版。
3. **XML 解析复刻 xml2js + sax 的行为**：`XMLObjectTree`（xml2js 对象模型）、`RSSParserCompat`（rss-parser 3.13 的取值逻辑）、`FeedParser`（parser.ts）。两处输入处理贴近 sax：HTML 命名实体（`&nbsp;` 等 253 个，表由脚本从 sax 生成）先换成数字引用；`\r` 先换成占位字符避免 libxml2 的行尾规范化。Atom 发布时间解析不了时整份解析失败——TS 版就是这样（rss-parser 没捕获 RangeError）。
4. **V8 `Date.parse` 移植**（`JSDate.swift`，按 V8 dateparser 的 ES5 + legacy 两段式）：没有时区的时间按本地时区，与 Electron 版在同一台电脑上结果一致。
5. **GRDB 读连接的 busy_timeout 是 10 秒**（DatabasePool 固定的），写连接与 client.ts 相同是 3 秒；WAL 下读不会被写挡住，不影响行为。
6. **`refresh` 不抛错**：TS 版对不存在的源 id 报 VALIDATION，原生版按契约忽略不存在的 id。
7. **文件夹重名**：TS 版报 `DUPLICATE`，原生版按契约 §2.2 报 `VALIDATION`（文案相同）。
8. **设置写回只写改动过的键**（TS 版写补丁里的键 + 整个 price 对象），对 Electron 版读取结果没有影响，并且能保留用户清空的 `null` 单价。
9. 原型代码：`VersoStorage/Prototype/AppSettingsReader.swift`、`VersoFeeds/Prototype/FullTextExtractor.swift` 仍给 S0 原型界面用，正式接口不依赖它们；`TranslationStyle` 从 `VersoTranslation/Prompt.swift` 移到 `VersoModels`（设置模型的一部分）。
10. 新增工具：`Scripts/ts-hooks.mjs`（让 Node 直接 import `src/` 下用了 `@shared` 别名和参数属性的 TS）、`Scripts/make-golden-s1.mjs`（S1 基准）、`Scripts/electron-open-check.mjs`、`Scripts/compare-parse.mjs`；`verso-tool open-db / refresh / fetch-corpus / parse-corpus`。

### Gemini 参与情况

| 文件 | 出处 | Claude 的修改 |
|---|---|---|
| `Sources/VersoDOM/SrcsetParser.swift` | Gemini | 审查通过，未改逻辑 |
| `Sources/VersoFeeds/OPML/OPMLCodec.swift` | Gemini | 导出末尾漏了 TS 版的换行（`lines.push(..., '')`），补上 |
| `Tests/VersoFeedsTests/SrcsetTests.swift`、`OPMLCodecTests.swift` | Gemini | 补上留空的 Substack 补路径用例；导出用例改为带结尾换行、`htmlUrl` 按 WHATWG 规范化为 `%27`；新增与 TS 基准逐字节比对的用例 |
| `Tests/VersoFeedsTests/RefreshTests.swift`、`DiscoverTests.swift`、`FullTextTests.swift`、`OPMLTests.swift`、`ArticleServiceTests.swift` | Gemini（TS 测试移植初稿） | 补 `await`（GRDB 在 async 上下文选了异步重载）；逐个核对断言没有被放宽（并发、304 请求头、进行中去重、取消后保留） |

其余（模型、存储、迁移、设置、DOMWorker 扩展、WHATWGURL、JSDate、XML/RSS/Atom/JSON 解析、HTTP、刷新调度、全文、发现、站点图标、各服务、基准脚本、存储层和解析基准测试）由 Claude 写。原计划交给 Gemini 的 URL、日期、解析器三块，第一次调用时 Gemini 额度用完（4 个模型共用额度，约 2.5 小时后重置），这三块在关键路径上，由 Claude 写完；额度恢复后把 srcset/OPML 和测试移植交给了 Gemini。测试移植第一次被 Gemini 的 `read_file` 工具权限拦下（后台模式无法授权），在提示词里注明「不要调用工具」后重跑成功；没有使用 `--dangerously-skip-permissions`。

### §8.4 测试对照（细化到用例）

| 原用例 | Swift 测试 |
|---|---|
| **tests/feeds/parse-and-refresh.test.ts** | |
| 正确解析 RSS 2.0（正文优先级、相对路径补全、三级 guid 回退、词数估算） | `VersoFeedsTests/RefreshTests.parseRss20` + `ParserTests.matchesTS(sample-rss)` |
| 超过 200 字符的正文生成 snippet 时自动截断到最多 200 字符 | `RefreshTests.truncateLongSnippet` + `ParserTests.matchesTS(long-snippet)` |
| 正确解析 Atom 1.0 与 JSON Feed 1.1 | `RefreshTests.parseAtomAndJsonFeed` + `ParserTests.matchesTS(sample-atom / sample-jsonfeed)` |
| 正确解析播客的第一个 audio/* enclosure、三种时长格式及封面回退 | `RefreshTests.parsePodcastEnclosuresAndDuration` + `ParserTests.matchesTS(sample-podcast)`、`ParserTests.duration` |
| 连续刷新两次不重复入库，且保留已读、星标和译文字段（AC-M1-03） | `RefreshTests.refreshDeduplicatesAndPreservesState` |
| 刷新时发送 ETag / Last-Modified，收到 304 不解析、不写文章，仅更新 last_fetched_at（AC-M1-04） | `RefreshTests.refreshConditional304` |
| 坏源刷新失败写入 last_error，不影响其他源正常更新，恢复后清空 last_error（AC-M1-05） | `RefreshTests.badFeedIsolationAndRecovery`、`badFeedLastErrorJsonMatchesTypeScript` |
| 刷新遇到临时断网会重试一次，重试成功就不标红 | `RefreshTests.transientNetworkFailureRetriesOnce`、`RefreshLimitsTests.retryDelay` |
| 一次刷新一组订阅源，只推送一轮进度和一次完成 | `RefreshTests.batchRefreshEmitsSingleCycle` |
| 重复订阅同一个 feed_url 抛出 DUPLICATE（AC-M1-06） | `RefreshTests.duplicateFeedThrowsDuplicate` |
| 全量刷新立即返回且并发受控（总并发上限与单域名限流） | `RefreshTests.concurrencyLimitsGlobalAndPerHost`、`RefreshLimitsTests.defaults` |
| 同一个源上一轮没结束时再次刷新会被忽略，只发一次请求 | `RefreshTests.inFlightFeedSkippedOnConcurrentRefresh` |
| 入库时只取最新 50 集；已有的旧节目被清理，星标的保留 | `RefreshTests.podcastKeepsLatest50AndStarred` + `ParserTests.matchesTS(podcast-120--keep-50)` |
| 源没变化（304）时也会把超出 50 集的旧节目清掉 | `RefreshTests.podcastCleanupRunsOn304` |
| 按优先级提取 media:content / media:thumbnail → image/* enclosure → 正文首图，并转绝对地址 | `ParserTests.matchesTS(image-priority)` |
| 过滤 1x1 追踪图和 .gif，回退到下一张有效图片或 null | `ParserTests.matchesTS(tracking-filter)`、`FeedHTMLGoldenTests.process(tiny-images)` |
| 入库后非播客文章返回 imageUrl，播客文章 imageUrl 为 null 且封面仍在 audio.coverUrl | `RefreshTests.nonPodcastReturnsImageUrlWhilePodcastUsesAudioCover` + `ParserTests.matchesTS(mixed-podcast)` |
| 从首页 <link rel=icon>（不带引号）取图标 | `RefreshTests.fetchSiteIconFromUnquotedLinkRelIcon` |
| 首页没声明时退回 /favicon.ico，不是图片则不写 | `RefreshTests.fallbackToFaviconIcoOnlyWhenImage` |
| **tests/feeds/discover.test.ts** | |
| 站点首页自动补 https:// 并从 <link rel=alternate> 发现多个订阅源 | `VersoFeedsTests/DiscoverTests.discoverFromSiteAlternateLinks` |
| 直接填写 RSS 地址时立即识别，并根据平均词数判断 summaryOnly | `DiscoverTests.discoverDirectFeedAndDetectLongForm` |
| HTML 没有 <link rel=alternate> 时依次按常见路径兜底发现订阅源 | `DiscoverTests.discoverFallbackCommonPaths` |
| 网址格式错误返回 VALIDATION，找不到订阅源返回 FEED_NOT_FOUND | `DiscoverTests.invalidUrlAndFeedNotFoundErrors`、`URLToolsTests.normalize` |
| 发现时首页请求超过 30 秒返回 TIMEOUT，网络异常返回 NETWORK | `DiscoverTests.timeoutAndNetworkErrors` |
| **tests/feeds/articles-folders-counts.test.ts** | |
| 60 篇文章按默认每页 50 条分两页，不重不漏（含相同时间戳 tie-breaker） | `VersoStorageTests/ArticleRepositoryTests.pagination`、`scopesTimesUnreadOnly` |
| 已读、星标、markAllRead 与 10 秒内/过期 undo（AC-M1-09 / AC-M1-10） | `VersoFeedsTests/ArticleServiceTests.readStarMarkAllReadAndUndoTTL`、`undoTokenSingleUseAndUnknownTokenIgnored` |
| counts.unread 等于各源之和，删除文件夹后源保留并变为未分组（AC-M1-11 / AC-M1-12） | `VersoStorageTests/CountsTests.sums`、`FolderTests.crud`、`FolderTests.removeFeedCascades`、`VersoFeedsTests/FeedUpdateTests.updateAndRemove` |
| **tests/feeds/fulltext-and-opml.test.ts** | |
| 手动抓取全文：成功时补全相对路径并更新正文与词数，付费墙或短内容返回 FULLTEXT_FAILED | `VersoFeedsTests/FullTextTests.manualFetchFullTextAndPaywallFailure` |
| always_full_text 源在添加与刷新时自动抓全文，单篇失败保留原内容不报错 | `FullTextTests.alwaysFullTextAutoFetchIgnoresPerItemFailure`、`RefreshLimitsTests.fullTextConcurrency` |
| 导入包含文件夹的 OPML、跳过已订阅源、推送进度，并在完成后触发全量刷新 | `VersoFeedsTests/OPMLTests.importOpmlSkipsExistingEmitsProgressAndRefreshes` |
| OPML 导入支持取消对话框返回全 0，也支持 opml.cancel() 中途停止 | `OPMLTests.importZeroOutlinesAndMidwayCancellation`（对话框在界面层，这里测空 OPML 返回全 0 + 取消 Task） |
| 导出 OPML 后重新导入新库，文件夹与订阅源结构完全一致（AC-M3-02） | `OPMLTests.exportAndReimportPreservesTreeStructure`、`OPMLCodecTests.exportMatchesGolden` |
| **tests/feeds/cover-after-fulltext.test.ts** | |
| 旧缩略图取自旧正文（可能补错了地址）时，换成全文里的第一张图 | `VersoFeedsTests/FullTextTests.coverReplacesOldBodyImageWithFirstFullTextImage` |
| 旧缩略图来自 media:thumbnail 等标签（不在旧正文里）时保留 | `FullTextTests.coverPreservesExternalMediaThumbnail` |
| 原来没有缩略图时用全文里的第一张图 | `FullTextTests.coverUsesFirstFullTextImageWhenOldCoverNil` |
| 全文里没有图时保留旧缩略图 | `FullTextTests.coverKeepsOldCoverWhenFullTextHasNoImages` |
| **tests/feeds/srcset.test.ts** | |
| 地址里带逗号时不切开 | `VersoFeedsTests/SrcsetTests.keepsCommasInsideUrl` |
| 补全相对路径时保留 Substack 地址原样 | `SrcsetTests.resolveKeepsSubstack`、`FeedHTMLGoldenTests.process(srcset-commas)` |
| 识别旧版本切坏的 srcset | `SrcsetTests.detectsBrokenSrcset` |
| **tests/reader/original-image.test.ts** | |
| 图片包在原图链接里时用链接地址 | `VersoFeedsTests/OriginalImageTests.usesEnclosingImageLink` |
| 链接不是图片文件时不用它，改用 srcset 里最大的一张 | `OriginalImageTests.ignoresNonImageLinkAndPicksLargestWidth` |
| srcset 用倍率描述时取倍率最大的 | `OriginalImageTests.picksLargestDensityDescriptor` |
| 没有更大的版本时就用正文里那张 | `OriginalImageTests.fallsBackToShownImage` |
| 没有任何地址时返回 null | `OriginalImageTests.returnsNilWhenNoUrlAvailable` |
| **tests/settings.test.ts** | |
| 迁移到最新版本，重复打开不重复执行 | `VersoStorageTests/MigrationTests.migrateOnce` |
| 冷热分表：直接写入 articles.content_html 会自动迁移至 article_bodies 并清空热表字段 | `MigrationTests.hotColdTrigger` |
| 写入后能读回，未写的项用默认值 | `VersoStorageTests/SettingsTests.roundTrip`、`decodeRules` |
| 单价只改一项时另一项保留 | `SettingsTests.pricePartial` |
| 接口地址必须是 http(s) | `SettingsTests.validation` |
| API Key 加密保存：库里没有明文，对外只给掩码 | `SettingsTests.apiKey`、`KeyAndCursorTests.mask` |
| 每个接口都有处理函数 | `VersoFeedsTests/ServiceContractTests.everyServiceImplemented`（协议实现由编译器保证） |
| 更新开机自启和 Dock 未读角标设置时会联动 AppHooks | `SettingsTests.observe`（原生版由 App 订阅 `observe()`，系统联动在 S4） |
| 抛错会变成 { ok: false }，不会把异常抛到界面 | `KeyAndCursorTests.wrapsInternal`（typed throws：GRDB 错误包成 INTERNAL） |

新增（没有对应原用例）：`MigrationTests` 的 S1-01/02 系列与 PRAGMA、`SettingsTests.preservesUnknownKeys`、`CountsTests.observeLatency / observeStarred`、`ArticleRepositoryTests.getAndValidation / markReadChunks`、`FolderTests.validation`、`ParserTests` / `JSDateTests` / `URLToolsTests` / `WHATWGURLTests` / `FeedHTMLGoldenTests` 的基准比对、`OPMLCodecTests` 单元测试。

### 建议的契约修改（未改 `docs/`）

1. §4 模块映射：`feeds/html.ts` → 「`DOMWorker.processArticles`（JavaScriptCore 里跑原版 html.ts）」，不再是 SwiftSoup。
2. §3 `DOMWorker` 加上 `processArticles / htmlToPlainText / extractFirstHtmlImage / extractHtmlLinks / extractFullText` 五个方法，JS 侧 `VersoDOM` 对应五个函数；JSContext 里有 Swift 提供的 `URL` 垫片。「改 segmenter.ts 后要 make dom-worker…」的规则扩展到 `feeds/html.ts`、`feeds/http.ts`。
3. §2.6 `SettingsService`：S1 实现了 `get / update / observe / setApiKey / clearApiKey`，`testConnection / listModels` 在 S3 随 DeepSeekClient 加；`update` 的字号校验文案「正文字号需要在 15 到 18 之间。」是新加的（TS 版没有这项校验）。
4. §1 新增 `OPMLImportResult`（`importFile` 的返回值，替代元组以便 `Sendable`）；§2.9 `EventBus` 协议加 `emit(_:)`。
5. §6.1 补一句：GRDB 读连接池的 busy_timeout 是 10 秒（写连接 3 秒与 client.ts 相同）。

### 未解决 / 留给后续阶段

- 国际化域名（非 ASCII 主机名）用的是 UTS #46 简化版，真实库里没有这种源；遇到再补。
- xml2js 的属性顺序在 XMLParser 里拿不到（只影响 Atom `type="xhtml"` 正文重建时属性的先后，已按名字排序）。
- sax 不做的 XML 属性值规范化（属性里的换行/Tab 被 libxml2 换成空格），只影响极少数写法怪异的源。
- `RefreshCoordinator` 里解析和 HTML 处理共用一个 `DOMWorker`（JSContext 串行）。23 个源全量解析 8 秒（含 464 集播客），日常增量刷新只处理新文章，够用；S4 若导入大批 OPML 觉得慢，可以给刷新单独开一个 DOMWorker。

### 对 S2 的建议

- 侧栏、计数直接订阅 `FeedService.observeTree()` / `CountsService.observe()`，写操作后不要手动刷新（S1-16 实测推送在毫秒级）。
- App 层装配用 `FeedsKit(db:http:worker:events:)`，刷新和翻译各用一个 `DOMWorker`，避免刷新时阻塞切段。
- S0-07 遗留的列表切换手感问题照计划在 S2 复测。
- 原型里的 `AppSettingsReader` / `FullTextExtractor` / `TranslationConfig` 在 S2/S3 换成正式服务后删掉。

## S2 · 三栏阅读

分支 `claude/swift-s2-150d85`（从 S1 分支 `c76a08e` 切出）。工具链同 S1。

### 结论

**17 条全部通过。** 自动部分：`make build` 零错误零警告；`make test` 118 个测试全过；新增 `make test-js`（`reader-bridge.js` 的 Vitest，11 个用例）全过；`make verify`、`make smoke` 正常。手动部分：先由 Claude 用 `make smoke` 截图 + 实际窗口点测自查（侧栏、列表、阅读页、速览、图片查看层、添加订阅、设置、深色与强调色、刷新、J/K），再由用户在真实库副本（`.local/s2.db`）上按 17 条清单逐条点测，回报只有「出错源悬停没有原因」一条不通过，修复后全部通过。

点测中发现并修复的真问题：**http 订阅源被 macOS 的 App Transport Security 拦下**（阮一峰的 `http://feeds.feedburner.com/…` 每次刷新都失败并标红；http 的正文图片也会加载失败）。S1 的真实刷新用的是命令行工具 `verso-tool`，没有 Info.plist，不受 ATS 限制，所以当时没暴露。现在 `Info.plist` 设 `NSAllowsArbitraryLoads`，复测刷新后阮一峰正常。

### 结论总览

| 编号 | 结论 | 证据 |
|---|---|---|
| S2-01 | ✅ | `NavigationSplitView` 三栏，列宽 `min/ideal/max` = 侧栏 190/256/360、列表 280/340/520、正文 min 360；窗口 `minWidth 1000, minHeight 600`；`[` 与工具栏按钮收起侧栏（状态记在 UserDefaults）。用户点测通过 |
| S2-02 | ✅ | 空库（`.local/s2-empty.db`）截图 `build/smoke-empty.png`：列表栏显示「还没有订阅」+「添加订阅」「导入 OPML…」；侧栏也显示「还没有订阅」 |
| S2-03 | ✅ | 实际窗口：输入 `daringfireball.net` 后 700 ms 自动查找，列出候选（`… · 48 篇文章 · 7 小时前更新`）、名称、文件夹选择器（含当场新建）、「总是抓取全文」开关；已订阅显示「你已经订阅了这个源」+「查看」。用户点测通过 |
| S2-04 | ✅ | 编辑面板（名称、文件夹、总是抓全文、订阅地址只读）；取消订阅在面板内二次确认；侧栏右键「取消订阅…」用 alert 确认。用户点测通过 |
| S2-05 | ✅（修复后） | 计数、文件夹折叠（记在 UserDefaults）、拖进拖出（拖到「订阅」标题 = 移出文件夹）、就地重命名、各右键菜单、出错标红 + ✕ 图标。悬停原因：SwiftUI `List` + `.draggable` 下 `.help()` 不触发，改为把原生 `toolTip` 挂到所属 `NSTableCellView`（用户修复，`07de534`）。用户复测通过 |
| S2-06 | ✅ | 设置窗口两个开关改完立即生效（侧栏订阅 `SettingsService.observe()`）；实测关掉「显示未读数」后数字变小圆点 |
| S2-07 | ✅ | 见下「列表性能」；行内容、无限滚动、「未读」「星标」里不显示「只看未读」、右键菜单。用户点测通过 |
| S2-08 | ✅ | 自动：`js/reader-bridge.test.mjs`（jsdom + 真 DOMPurify）恶意 HTML 断言 `<script>`、`onerror`/`onclick`、`iframe`、`style`、表单、`object/embed`、`javascript:`、`style/class/id` 属性都被去掉且注入脚本没执行；另测译文净化、插入位置、骨架/失败/重试、去掉译文后 DOM 还原、头部 textContent、点击消息、setMode、setAppearance。手动：图片、列表、引用、表格、代码块横向滚动正常 |
| S2-09 | ✅ | 正文链接（含 ⌘ 点击）由脚本 `preventDefault` 后发 `openLink`，Swift 只放行 http(s) 交给 `NSWorkspace`；导航策略只允许 `reader-shell.html` 本身。Vitest 覆盖；用户点测通过 |
| S2-10 | ✅ | 打开文章后标已读：未读数 12878 → 12877（实测），Dock 角标订阅 `CountsService.observe()`；重启后状态在。用户点测通过 |
| S2-11 | ✅ | 「已标为已读（N 篇）· 撤销」提示条 10 秒；撤销后列表就地恢复。用户点测通过 |
| S2-12 | ✅ | 原生查看层（`NSScrollView` 放大 + 拖动 + 双击切换适合窗口/2 倍、Esc 关闭）；按 `SrcsetParser.pickOriginalImage` 选原图，失败退回正文那张。实测打开 MacRumors 文章大图正常 |
| S2-13 | ✅ | 实测切到深色、青色强调色、衬线、18 号，侧栏、列表、正文全部即时变化；跟随系统 = `NSApp.appearance = nil`。用户点测通过 |
| S2-14 | ✅ | `NSEvent` 本地监视器（只认主窗口，焦点在输入框/输入法组字、有面板时不拦）。实测 J 两次：切到第 2 篇且两篇都标已读。用户点测全部快捷键通过 |
| S2-15 | ✅ | 刷新时工具栏转圈、副标题「正在刷新 N/M」；完成后提示「已是最新；1 个订阅源刷新失败，已在侧栏标出」；新文章按发布时间插入，已有行、选中不动，按第一个可见行补偿滚动 |
| S2-16 | ✅ | 见下「文章切换」；单例 WKWebView 不重新加载页面，旧文章留到新文章上屏，不白屏。用户点测通过 |
| S2-17 | ✅ | 所有只有图标的按钮都有 `.help` 和 Label（VoiceOver 读标签名）；列表行 `accessibilityLabel` 合并了已读、星标、标题、源、时间。用户点测通过 |

### 性能（release，`.local/work.db` 2 万篇，`VERSO_SMOKE_SWITCH=1`）

**换范围（S2-07）**：从点击到 NSTableView 布局完成后的下一轮主循环。两轮实测：全部 34–70 ms，未读 43–148 ms，星标 23–32 ms，单个源 57–115 ms（多数 < 85 ms）。数据库查询本身约 1 ms（`sqlite3 .timer`），波动来自主线程同时在画侧栏、标题和缩略图。比 S0 的 SwiftUI `List`（单个源 93–135 ms）好，但偶尔超过 100 ms；用户实际使用觉得正常。查询改用 `Task.immediate` 在点击里就发出。

**文章切换（S2-16）**：切段结果缓存最近 8 篇，打开一篇后预切列表里的下一篇。顺序 J 往下：7–40 ms；回看缓存过的：10–15 ms；第一次打开没预切的：约 120 ms（长文 61 段，含 JSContext 切段）。debug 版长文（230–320 段）冷打开 200 ms 左右。

### 实现要点与偏离

1. **文章列表用 `NSTableView` 封装**（方案 §5.3 的回退方案，直接采用）：只为可见行建视图，行是 `NSHostingView` 承载的 SwiftUI 行视图并复用，`usesAutomaticRowHeights`；选中背景用系统「未强调」灰色（不反白文字）；刷新合并时记住第一个可见旧行的位置，插入后恢复。委托回调里不直接改表格（AppKit 会报 reentrant），往外的回调都推迟一拍。
2. **速览模式**：`NavigationSplitView` 三栏不能单独隐藏中间栏，速览时换成两栏（侧栏 + 宽列表）；单例 WKWebView 由 `ReaderBridge` 持有，回到三栏时直接挂回去。
3. **文章头部在网页里**：`loadArticle` 增加可选 `header`，脚本用 `textContent` 生成标题、源名、作者、时间、阅读时长和「这篇只提供了摘要 · 抓取全文」，标题和正文一起滚动；新增 `openFeed`、`fetchFullText` 两种消息。契约 §4 已同步。
4. **S2 不做翻译**：`loadArticle` 的 `blocks` 传空（已有译文也不显示），`applyBlock / setRunning / setMode / setPrintMode` 等接口保持完整，S3 接 `TranslationService.view`。原型里的流式翻译、模式切换、导出 PDF 界面随原型一起删掉，**`make smoke-translate` 暂时不可用**（S3 恢复）。
5. **两个 DOMWorker**：刷新用 FeedsKit 里那个，阅读页切段用另一个，刷新时打开文章不排队。
6. **设置窗口**用 SwiftUI `Settings` 场景（⌘, 自动），S2 有「通用」「外观」两页；导入/导出 OPML 放在「通用」和文件菜单里（S4-01 的进度和取消界面还没做）。
7. **删掉的原型代码**：`AppSettingsReader` / `TranslationConfig`、`ArticleRepository.feedTitles()`、原型的 `ReaderView` / `ArticleListView` / `ArticleRow` / `SettingsSheet` / `ReaderWebView`；`FullTextExtractor` 从 VersoFeeds 移到 `verso-tool`（只给 `verso-tool fulltext` 探针用）。
8. `make dev` 新增 `DEV_DB=…`（相对或绝对路径），给用户点测真实库副本用；`make test-js`、`js/vitest.config.mjs`、`package.json` 加 `vitest@3`、`jsdom@27`（**esbuild 保持 0.25.12**，vitest 5 要求更新的 esbuild，会动到 `dom-worker.js` 的打包，所以用 vitest 3）。

### Gemini 参与情况

| 文件 | Claude 的修改 |
|---|---|
| `Views/Common/FeedIcon.swift` | 审查通过（哈希与 TS 版相同：按码点取第一个 UTF-16 码元、`*31` 回绕） |
| `Views/ArticleList/ArticleRowView.swift`（行、速览行、表头） | 行内选中参数固定传 false（选中背景是浅灰，不需要反白圆点） |
| `Views/Common/ToastView.swift`、`EmptyStateView.swift` | 审查通过 |
| `Views/Feeds/AddFeedSheet.swift`、`EditFeedSheet.swift`、`FolderPicker.swift` | 审查通过；实际窗口里点测发现过程正常 |
| `Views/Reader/ImageViewer.swift` | 图片原来按「像素 ÷ 屏幕倍率」排版，显示只有 Electron 版的一半大；改成 1 像素 = 1pt（与浏览器一致） |
| `Views/Settings/AppearanceSettingsView.swift`、`GeneralSettingsView.swift` | `Settings` 与 SwiftUI 的 `Settings` 场景重名，改写成 `VersoModels.Settings` |
| `Resources/reader/reader.css` | 去掉 `html { scroll-behavior: smooth }`（换文章回到顶部会有动画）和一条没用的规则 |

`reader-bridge.js` 的 Vitest 原计划交给 Gemini，调用时额度用完（约 3 小时 20 分后重置），在 S2-08 的关键路径上，由 Claude 写。Store、`NavigationSplitView` 结构、NSTableView 封装、阅读页桥接、快捷键、侧栏、列表栏、正文栏由 Claude 写。没有使用 `--dangerously-skip-permissions`。

### 未解决 / 留给后续阶段

- 换范围偶尔超过 100 ms（主线程同时画侧栏和缩略图）；用户觉得可以接受。S5 做性能时可以再看缩略图解码和侧栏重绘。
- 图片查看层只盖住窗口内容区，工具栏仍可见、可点。
- 标题里的 HTML 实体（如 `&#8217;`）原样显示，与 Electron 版相同（库里存的就是这样）。
- `make smoke-translate` 随原型一起停用，S3 接上 `TranslationService` 后恢复。
- OPML 导入只有完成提示，没有进度和取消界面（S4-01）。
- `npm install` 报 3 个依赖漏洞（vitest/jsdom 的开发依赖，不进 App）。

### 对 S3 的建议

- 阅读页：`ReaderStore.load` 里把 `blocks: [:]` 换成 `TranslationService.view` 的结果；切段缓存可以挪进 `TranslationService`（方案里的「3 篇切段缓存」），App 层的缓存和预切下一篇随之删掉或改为调 `view`。
- 事件：`AppStore.handle(_:)` 已经订阅 `EventBus`，翻译事件在这里分发给 `ReaderStore` 和列表角标。
- 恢复 `make smoke-translate`；`reader-bridge.test.mjs` 里已有「去掉译文后 DOM 还原」用例，S3-22 再补「li 带子列表时译文在子列表之前」。
- 设置窗口加「翻译」页；列表标题翻译按钮（Electron 版列表顶栏的 Languages 按钮）和「只显示译文」模式。

## S3 · 翻译

分支 `claude/swift-s3-6a4f28`（从 S2 分支 `95dbc4e` 切出）。工具链同 S2。

### 结论

**24 条全部通过。** 自动部分由测试和 `make smoke-translate` 覆盖；手动部分由用户在真实库副本 `.local/s3.db` 上用自己的 Key 逐条点测，第一轮第 10 步（S3-17）、第 13 步（S3-21）不通过，修复后复测全部通过。`make build` 零错误零警告；`make test` 163 个测试全过（翻译模块 52 个）；`make test-js` 16 个全过；`make smoke-translate` 恢复，全部检查通过；`make reconcile` 830/830 = 100%。

### 结论总览

| 编号 | 结论 | 证据 |
|---|---|---|
| S3-01 | 自动 ✅ / 用户点测 ✅ | 设置「翻译」页：Key 掩码、保存 / 清除、测试连接（测试中按钮禁用 + 转圈，成功「连接正常，模型可用（x.x 秒）」，401「连接失败：API Key 未通过验证（401）…」）；`CoordinatorSettingsTests.testConnectionOkAndAuthError`。mock 下实际窗口截图检查过布局 |
| S3-02 | 自动 ✅ / 用户点测 ✅ | 「刷新模型列表」+ 可手动输入的模型框；`CoordinatorSettingsTests.listModels` |
| S3-03 | ✅（自动）/ 用户点测 ✅ | `CoordinatorCoreTests.noKey`：立即抛 NO_KEY，mock 请求数 0；界面蓝色横幅「还没有设置 API Key」+「去设置」直接打开「翻译」页 |
| S3-04 | ✅ | `make golden` 用 TS 原版 `chat()` + 假 fetch 捕获 6 份完整 body（`prompts/bodies.json`），`PromptGoldenTests` 逐字节相同；把 `0.3` 改成 `0.30` 的变异测试会失败 |
| S3-05 | ✅ | `CoordinatorCoreTests.priority`（标题 + 视口段在最前，第一批 ≤3）、`concurrencyCap`（峰值 3）、`CoordinatorStopResumeTests.concurrencyCapTwo`、`fullFlow`（每批 ≤2 条时的切法） |
| S3-06 | ✅ | `ScannerTests`（S0 已有）+ `DeepSeekClientTests.streaming`（切在多字节字符中间） |
| S3-07 | smoke ✅ / 用户点测 ✅ | `make smoke-translate`（本地 mock，首字延迟 0.4 s）：首段 b2 **626 ms** 出现且在视口内，顶栏「正在翻译 N/M 段」+ 进度条，277 段 13 s 翻完。修了一个竞态（见偏离 2） |
| S3-08 | ✅（自动）/ 用户点测 ✅ | 代码块切段时跳过（`segment` 基准）；`fullFlow` 断言 b0 译文里链接地址与原文一致、`<strong>` 保留；smoke 截图里链接可点 |
| S3-09 | ✅（自动）/ 用户点测 ✅ | `CoordinatorCoreTests.stopAndContinue`：停止后 partial、剩 4 段，继续只发 b1 b2 b3 b5；smoke 中途停止后 22 段全部仍在页面上 |
| S3-10 | 用户点测 ✅ | `ReaderStore.stopIfLeaving`：切走时调 `stop` 并提示「已停止翻译《前 30 字》，保留已译 N 段」；列表角标随状态事件更新 |
| S3-11 | ✅（自动）/ 用户点测 ✅ | `CoordinatorCoreTests.timeoutBatch` / `CoordinatorFailureRetryTests.timeoutBatchThenRetryFailed`（「请求超时」、done_with_failures、retry_failed 后 done）、`retrySingleBlock`；Vitest「失败段落…点一次后变成『正在重新翻译这一段…』且不能重复点」 |
| S3-12 | ✅ | `fatal401`、`fatal402KeepsDone`、`retryOn429`（退避 2 s → 5 s 由 `TranslatorOptions.sleep` 注入） |
| S3-13 | ✅ | `resendDroppedBlockOnce`、`droppedTwiceMarksFailed`、`badJsonRetriesThenFails`、`mangledTagsFallbackToText` |
| S3-14 | ✅（自动）/ 用户点测 ✅ | `alreadyTranslatedSkipsRequests`；smoke 切回 103–114 ms 直接显示；`make reconcile`：Electron 版留下的 830 条译文在原生切段下 100% 命中 |
| S3-15 | smoke ✅ / 用户点测 ✅ | smoke 三种模式切换时锚点段落位移 ≤ 0.5 px；部分已译时也能切（按钮在有译文时就出现） |
| S3-16 | 用户点测 ✅ | 「更多操作 → 重新翻译…」先弹确认框显示预计 tokens；「清除译文…」确认后回到未翻译；`retranslateClearsOld`、`clearResetsToNone` |
| S3-17 | ✅（修复后） | 第一轮不通过：阮一峰周刊里 13 个以英文产品名为主的小标题被切段器（TS 原码，不能改）算作可译段，「翻译」可点（Electron 版同样如此）。改为按全文判断：汉字不少于拉丁字母 → `TranslationView.sourceIsChinese`，按钮禁用、悬停「这篇文章是中文的，不需要翻译」；真实库只有中文源被判为中文。`CoordinatorCoreTests.chineseArticleFlag`、`allChineseHasZeroBlocks`；用户复测通过 |
| S3-18 | ✅（自动） | `estimateAndConfirm`；库里没有超过 15000 词的文章，手动无法点测，界面弹框逻辑同 Reader.tsx |
| S3-19 | 用户点测 ✅ | 列表「翻译列表标题」开关 / 设置自动翻译：只翻屏幕上的行，停 300 ms 一次请求；`TitleTests` 7 例 |
| S3-20 | 用户点测 ✅ | 两个开关写回设置，阅读页经 `observe()` 即时生效 |
| S3-21 | ✅（修复后） | 第一轮不通过：清空单价后仍计费——清空存为 `null`，读回时又换成默认价（TS 版 `??` 的老问题）。改为缺键取默认价、显式 `null` = 不填（`SettingsTests.priceClearedStaysNil`，S1 的 `decodeRules` 同步改）；用户复测通过。`PricingTests` 3 例（pricing.test.ts 全部）；`fullFlowWithUsage`；mock 实测「用量」页 7 篇 / 52,494 / 86,703 tokens 与 `usage_log` 直接求和一致 |
| S3-22 | ✅ | Vitest：li 带子列表时父项译文紧跟 lead、在子 ul 之前；嵌套结构插入 done/failed/pending 后全部还原，innerHTML 完全相同 |
| S3-23 | ✅ | 下表，无空行 |
| S3-24 | smoke ✅ / 用户点测 ✅ | 日志写出前 `sk-…` 整段换成 `[key]`（App 与 VersoTranslation 两处）；mock 运行与 smoke 日志 `grep -c sk-` = 0 |

### 实现要点与偏离

0. **用户点测后的两处修复**见结论总览 S3-17、S3-21（都与 TS 版行为不同，契约已同步）。

1. **模块**：`VersoStorage/TranslationRepository`（SQL 与 translator.ts 相同）；`VersoTranslation/TranslationCoordinator`（actor，实现 `TranslationService`，含 `testConnection / listModels`）、`DeepSeekClient`（请求体按 `JSON.stringify` 键序手工拼接，新增 `events()` 异步流，取消迭代即中止请求）、`BatchPlanner`（`TranslationItem` 正文段 / 标题 "t"）、`LiveUsageService`、`Pricing`、`TitleFilter`。契约已同步（`docs:` 提交）。
2. **视口优先改为确定性（偏离 TS）**：3 批同时流式返回时，较短的后续批次可能先闭合第一个元素，屏幕外的段落先上屏（smoke 实测一次首段是 b10）。现在有优先段时，其余批次等第一批存下一段或结束再发，最多等 1.5 s。TS 版有同样的竞态。
3. **`testConnection / listModels` 放在 `TranslationService`**（契约原写在 `SettingsService`）：需要 Key 和 `DeepSeekClient`，而 `SettingsService` 在 `VersoStorage`。
4. **「剩 N 段」总显示**：TS 版只在打开「显示预计 tokens」时显示剩余信息；为满足 S3-09（顶栏「剩 N 段 · 约 X tokens」），部分已译时总显示「剩 N 段」，tokens 部分仍受开关控制。
5. **重新翻译先确认**：TS 版在菜单项里显示预计 tokens、不确认；按 S3-16 改为确认框显示预计 tokens（估算公式与 Reader.tsx 相同）。
6. **切段缓存从 ReaderStore 挪进 TranslationCoordinator（3 篇）**，阅读页和翻译共用 reader 的 DOMWorker；打开文章 `articles.get` + `translation.view` 两次读库。
7. **reader-bridge**：新增 `setTitleZh`；`setRunning(true)` 给所有 pending 段显示骨架（原来只更新已插入的节点）；`setMode` 同时切文章头部（只看译文时标题换成译文）。
8. **列表标题**：工具栏开关（设置里开了自动翻译、或速览模式时不显示，同 TS）；出错后停止自动请求直到再点一次开关；非致命错误（如 5xx）只记日志、本批不再重试（同 TS）。
9. **设置窗口**：横幅「去设置」直接打开「翻译」页（`AppStore.settingsTab`）。单价输入非法时就地提示，不像 TS 版静默清空。
10. `make smoke-translate` 新增检查：首段时间与是否在视口、中途停止后 DOM（每个译文节点有字、不透明、无残留骨架）、继续翻完后 DOM、三种模式锚点、切走再切回。`mock-deepseek.py` 对 `stream: false`（列表标题）回普通 JSON。

### Gemini 参与情况（本阶段由用户按 `macos/gemini-prompts/` 的 5 份提示词让 Gemini 完成，会话本身没有调用 Gemini）

| 提示词 | 文件 | Claude 的修改 |
|---|---|---|
| S3-1 | `Sources/VersoTranslation/Pricing.swift`、`Tests/VersoTranslationTests/PricingTests.swift` | 审查通过，与 pricing.ts 逐行一致，未改 |
| S3-2 | `Scripts/make-golden.mjs`（prompts 段）、`Tests/Golden/prompts/bodies.json`、`Tests/VersoTranslationTests/PromptGoldenTests.swift` | 审查通过；复跑 `make golden` 可复现、其他基准不变、变异测试能抓到一字节差异。后来 Claude 另在 `make-golden.mjs` 加了 `inline-16-skip-rules` 切段基准 |
| S3-3 | `Views/Settings/TranslationSettingsView.swift`、`UsageSettingsView.swift`、`TranslationSettingsParts.swift` | 测试连接失败文案按 TS 区分 NO_KEY / 401 / 其他；没有 Key 时禁用「测试连接」「刷新模型列表」；grouped Form 里文本框的标题被当成第二个标签显示（重复出现「sk-…」、地址、模型名），改为 `prompt:` + `.labelsHidden()`；模型菜单补无障碍标签 |
| S3-4 | `Tests/VersoTranslationTests/CoordinatorTests.swift`、`TitleTests.swift` | `TitleTests` **编译不过**（async 读库返回非 Sendable 的 `Row`），改为直接取 `Int64?`；恢复被放宽的断言（`Set(calls[0])` → `calls == [["1","5"]]`，与 TS 相同）。`CoordinatorTests` 审查通过 |
| S3-5 | `js/reader-bridge.test.mjs`（新增 5 例） | 审查通过，用的是 segment 基准里的真实切段结构，未改 |

Claude 写的：`TranslationRepository`、`TranslationCoordinator`、`DeepSeekClient` 改造、`BatchPlanner`、`UsageService`、`TitleFilter`、测试支撑（`DeepSeekMock`、`TestEnv`）与 `CoordinatorCoreTests`、`ReaderStore` / `ReaderBridge` / `reader-bridge.js` / `reader.css` 改动、翻译界面（`TranslationControls.swift`）、列表标题翻译、`AppStore` 事件分发与设置接口、`Smoke.swift`、`mock-deepseek.py`、日志脱敏、契约修改。

### §8.4 测试对照（S3-23，细化到用例）

| 原用例 | Swift 测试 |
|---|---|
| **tests/translation/translator.test.ts** | |
| 未翻译时：5 段可译、2 段跳过、状态 none | `VersoTranslationTests/CoordinatorNormalFlowTests.untranslatedState` |
| 翻完整篇：分批请求、逐段事件、保留链接和加粗、写入标题和用量（AC-M2-07/08/19） | `CoordinatorNormalFlowTests.fullFlowWithUsage`、`CoordinatorCoreTests.fullFlow` |
| 翻过的文章再打开不再请求（AC-M2-14） | `CoordinatorNormalFlowTests.alreadyTranslatedSkipsRequests` |
| 请求头带 Key，但事件和视图里都没有 Key（AC-M2-20） | `CoordinatorNormalFlowTests.keyOnlyInAuthHeader` |
| 兼容 ```json 围栏 | `CoordinatorNormalFlowTests.toleratesJsonFence` |
| 用量：填了单价才算费用 | `CoordinatorNormalFlowTests.usageCostWithPrice` |
| 停止后保留已完成的段落，继续翻译只发剩下的 | `CoordinatorCoreTests.stopAndContinue` |
| 同时最多 2 批在途 | `CoordinatorStopResumeTests.concurrencyCapTwo`（另有 `CoordinatorCoreTests.concurrencyCap` 测默认 3） |
| 翻译另一篇时，前一篇自动停止 | `CoordinatorStopResumeTests.startingAnotherStopsPrevious` |
| 没有 Key：立即报 NO_KEY，不发请求（AC-M2-04） | `CoordinatorCoreTests.noKey` |
| 一批超时：自动重试 2 次后标为失败，其他批正常，整体为 done_with_failures | `CoordinatorFailureRetryTests.timeoutBatchThenRetryFailed`、`CoordinatorCoreTests.timeoutBatch` |
| 单段重试 | `CoordinatorFailureRetryTests.retrySingleBlock` |
| 429 退避重试后成功 | `CoordinatorFailureRetryTests.retryOn429` |
| 401：整篇停止，发出 fatal，不再请求后续批次 | `CoordinatorFailureRetryTests.fatal401`、`CoordinatorCoreTests.fatalAuth` |
| 402：停止并保留已翻好的段落 | `CoordinatorFailureRetryTests.fatal402KeepsDone` |
| 模型漏掉某段：只补发那一段一次 | `CoordinatorFailureRetryTests.resendDroppedBlockOnce` |
| 补发后还漏：标为失败 | `CoordinatorFailureRetryTests.droppedTwiceMarksFailed` |
| 返回不是 JSON：重试，重试用完标为失败，页面数据仍完整 | `CoordinatorFailureRetryTests.badJsonRetriesThenFails` |
| 标签被弄乱：退回纯文本，不丢内容 | `CoordinatorFailureRetryTests.mangledTagsFallbackToText` |
| 重新翻译会清掉旧译文再翻（AC-M2-16） | `CoordinatorManageEstimateTests.retranslateClearsOld` |
| 清除译文后回到未翻译 | `CoordinatorManageEstimateTests.clearResetsToNone` |
| 估算：只算剩余段落；超长文章需要确认（AC-M2-18） | `CoordinatorManageEstimateTests.estimateAndConfirm` |
| 全中文文章没有可译段落（AC-M2-17） | `CoordinatorManageEstimateTests.allChineseHasZeroBlocks` |
| 测试连接成功返回模型名；401 报 AUTH | `CoordinatorSettingsTests.testConnectionOkAndAuthError` |
| 模型列表 | `CoordinatorSettingsTests.listModels` |
| SSE 流式响应：同一批未结束前已完成段落立即落库并推送，中途停止保留已流出段落 | `CoordinatorCoreTests.streamingThenStop` |
| 传入 priorityBlockIds 时优先翻译视口内段落 | `CoordinatorStreamPriorityTests.priorityBlockIdsFirst`、`CoordinatorCoreTests.priority` |
| **tests/translation/titles.test.ts** | |
| 一次请求翻多条，写入 title_zh 并返回；跳过中文、无标题、已有译文 | `TitleTranslationTests.batchTranslateSkipsUnneeded` |
| 全是不需要翻的标题时不发请求 | `TitleTranslationTests.allSkippedMakesNoRequest` |
| 超过 30 条分多次请求 | `TitleTranslationTests.splitsOver30` |
| 可重试的错误会重试；模型漏掉的条目不写入 | `TitleTranslationTests.retriesAndSkipsDropped` |
| 没有 API Key / Key 无效时抛错 | `TitleTranslationTests.throwsOnNoKeyAndAuth` |
| 同一批正在翻时重复请求直接跳过 | `TitleTranslationTests.deduplicatesInFlight` |
| isMostlyChinese（6 个参数） | `TitleFilterTests.checksIsMostlyChinese`（参数化 6 例） |
| **tests/translation/pricing.test.ts** | |
| 工作日 9–12、14–18 点（北京时间）是高峰，其余是非高峰 | `PricingTests.peakHours` |
| 按每条记录所在时段分别计价 | `PricingTests.estimateByPeriod` |
| 有单价没填时不估算 | `PricingTests.nilWhenPriceMissing` |
| **tests/translation/segmenter.test.ts**（`VersoDOMTests/GoldenTests` 的 `segment` / `restore` 基准逐字节比对） | |
| 样本 1：普通段落和标题 | `segment(inline-01-heading-paragraphs)` |
| 样本 2：blockquote 里套 p 只取里面的 p，不重复 | `segment(inline-02-blockquote-p)` |
| 样本 3：嵌套列表——li 自己的文字单独成段，子列表各自成段 | `segment(inline-03-nested-list)` + Vitest「S3-22：li 带子列表时…」 |
| 样本 4：老博客 div + br 分段——双 br 处断开，单 br 不断 | `segment(inline-04-div-br)`、`segment(inline-04-div-single)` |
| 样本 4b：根节点散装文字 + br 分段 + 夹着 div/blockquote（MacRumors 写法） | `segment(inline-04b-macrumors)` |
| 样本 5：代码块整体跳过，行内 code 保留在段落里 | `segment(inline-05-code)` |
| 样本 6：中英混排里中文占多数的段落跳过 | `segment(inline-06-cjk)` |
| 样本 7：纯图片段、纯数字、过短的段落跳过 | `segment(inline-07-skips)` |
| 样本 8：没有任何块标签的裸文本整体成段；script 被去掉 | `segment(inline-08-bare-text)` |
| 行内格式：只保留 a/strong/em/code，链接换成编号 | `segment(inline-09-inline-format)` |
| 同样的内容 hash 稳定，不同内容 hash 不同 | `segment(inline-10-hash-a)`、`segment(inline-10-hash-b)`、`DOMWorker 行为.para_hash 算法…` |
| shouldSkip 规则 | `segment(inline-16-skip-rules)`（S3 新增，四个字符串原样） |
| 去掉标记属性和包裹 span 后，与原文 DOM 一致 | `segment(inline-11-structure)`（同一输入，segmentedHtml 与 TS 逐字节相同）+ Vitest「插入译文后再全部去掉…」 |
| 标签对得上：还原真实链接 | `restore(ok-links)` |
| 标签对不上：退回纯文本（AC-M2-13） | `restore(missing-tag)`、`restore(extra-tag)` |
| 出现不允许的标签：退回纯文本，并转义 | `restore(bad-tag)` |
| 非 http 链接不还原，只保留文字 | `restore(non-http-link)` |

### 手动点测（用户在 `.local/s3.db` 上用自己的 Key）

14 步清单（S3-01/02/03/07/08/09/10/11/14/15/16/17/19/20/21/24）。第一轮：第 10 步（S3-17 中文文章仍可翻译）、第 13 步（S3-21 清空单价仍计费）不通过，其余通过；修复（`2dbb69d`）后复测全部通过。S3-11 的失败段落用真实接口难以造出，由自动测试和 Vitest 覆盖；S3-18 库里没有超过 15000 词的文章，由自动测试覆盖。

**与 Electron 版的可见差异**：真实库 `price` 里两个高峰单价是 `null`（用户以前在 Electron 版清空过，Electron 仍显示 2 / 8）；原生版显示为空、费用「—」，填上即恢复。契约 §1 解码规则已注明。

### 未解决 / 留给后续阶段

- 窗口被别的窗口完全遮住时，WebKit 暂停 CSS 动画，新上屏的译文停在淡入的第一帧（透明）；窗口重新可见后恢复。只影响后台截图，不影响使用。
- 列表标题请求非致命失败（5xx 等）后，这些行在本次运行里不再重试（与 TS 相同）。
- 日志目前只有终端 / os_log；S4 做 JSONL 文件日志和诊断快照时要沿用 `[key]` 脱敏，再按 S3-24 复查一次。
- 导出 PDF（深色下切浅色）仍是 S4；`make smoke-translate` 暂不测导出。

### 对 S4 的建议

- 全文抓取后要让 `TranslationCoordinator` 的切段缓存失效：缓存按正文比较，正文变了自动重切，不用额外处理；但已译文章要降为 `partial`（fulltext.ts 的规则），记得在 `ArticleRepository.saveManualFullText` 之后发一次翻译状态，让阅读页和列表角标刷新。
- 文件日志与诊断快照复用 `Log` 的脱敏；`TranslationLog`（VersoTranslation 内的 stderr）也要接进去。
- 打印分页导出 PDF 时调用 `setPrintMode(true)`，它已去掉骨架和失败提示。

## S4 · 全文、播客、系统集成

分支 `claude/swift-s4-ab8d7c`（从 S3 `0aaeec1` 切出）。工具链同 S3。

### 结论

**19 条里：12 条照常做，7 条按用户决定推迟（播客播放，2026-12）。** 12 条的自动部分全部通过；要用户亲眼看的部分（系统对话框、访达、系统设置、真实睡眠唤醒、NetNewsWire）列在文末「待用户核对清单」。`make build` 零错误零警告；`make test` 176 个全过；`make test-js` 16 个全过；`make smoke`、`make smoke-pdf`、`make smoke-translate`、`make smoke-system`（新增，21 项）全过；`make verify` 通过。

播客推迟后的替代：带音频的文章在阅读页顶部显示「这篇文章带有音频 · 用默认播放器打开音频」（`NSWorkspace` 打开，只放行 http/https）；列表里播客条目照常显示封面和标题。`VersoPlayer` 保持空壳。S4 前半段曾写完 `PlayerController`（AVPlayer、媒体中心、持久化，13 个测试，提交 `87e370e`），按用户决定整块删掉（`4bf134a`），以后要做可以从那次提交找回。

### 结论总览

| 编号 | 结论 | 证据 |
|---|---|---|
| S4-01 | 自动 ✅ / 待用户核对 | `verso-tool s4-opml`：副本导出 OPML（23 个订阅、3 个文件夹，`xmllint` 合法）→ 导入空库，结构（文件夹 / 订阅地址）与源库完全一致，进度事件 23 个、最后 23/23；再导一次，第 3 个进度事件时取消 → `CANCELLED「已取消导入。」`，已导入的 3 个保留。进度面板（主窗口 sheet，可取消、Esc 取消）。NetNewsWire 导入待用户核对 |
| S4-02 | 自动 ✅ / 待用户核对 | `RefreshSchedulerTests` 5 个（启动 5 秒后一次 + 每 N 分钟、唤醒补刷、0 = 只手动、改间隔重计时、**刷新进行中改间隔或唤醒不取消这次刷新**）；`make smoke-system` 真实联网：启动后刷新一次、模拟 `didWakeNotification` 补刷一次、间隔 0 时唤醒不刷、没有源被标成「已取消」。刷新只调 `FeedService.refresh(.all)`，不碰翻译。真实睡眠唤醒、30 分钟到点待用户核对 |
| S4-03 | ✅ | `verso-tool s4-fulltext`：`discover("https://selfh.st")` → `summaryOnly=true`（添加面板据此默认勾「总是抓取全文」，S2 已有）；添加后 25 篇全部是全文，平均 871 词。能翻译：全文文章走普通翻译（S3） |
| S4-04 | ✅ 与 Electron 版相同（用户确认规则）/ 真实失败待用户核对 | 规则照 `fulltext.ts`：抽出的纯文本比原内容短才算失败。实测 Nature 研究论文（付费）页面上 Readability 能抽出摘要和预览段落（如 342 词），比 RSS 里的摘要长，所以**不失败**，正文换成预览（Electron 版同样如此）。失败路径（`FULLTEXT_FAILED`、文案「…可以在浏览器中打开原文。」）由 `FullTextTests` 覆盖；界面：提示条带「在浏览器中打开」按钮（8 秒）。真实失败的样子待用户核对 |
| S4-05 | 待用户核对 | 「更多操作 → 抓取全文 / 重新抓取全文」、工具栏按钮抓取中转圈并禁用；抓全文后已翻译文章降为「部分已译」：`verso-tool s4-fulltext` 实测文章 973 `done → partial`，列表角标就地更新（`ArticleListStore.fullTextSaved`） |
| S4-06～S4-11、S4-13 | 推迟（用户决定，2026-12） | 契约 §2.8、§7 已标注 |
| S4-12 | ✅ | `smoke-translate` 打开 Huberman Lab 一集（文章 548）：节目简介切成 37 段，模拟 DeepSeek 下 36/36 译完，首段 653 ms 在视口内，三种模式锚点不动 |
| S4-14 | 自动 ✅ / 待用户核对 | `make smoke-pdf`（深色模式）：66 页、每页 595×841 pt（A4）、第一页有文字、背景亮度 1.00（浅色）、导出后 WKWebView 外观和打印模式都恢复。保存框、取消不报错待用户核对（代码：取消 → 直接返回） |
| S4-15 | ✅ | `smoke-system`：角标 = 未读数（49）；标一篇已读后自动变 48；关掉开关后角标消失 |
| S4-16 | 自动 ✅ / 待用户核对 | `smoke-system`：`SMAppService` 打开 → 系统里已启用；关闭 → 不再启用；**最后恢复成测试前的「关」**。开关以系统状态为准（启动时按系统同步设置）。系统设置里的「登录项」列表待用户核对 |
| S4-17 | 自动 ✅ / 待用户核对 | `smoke-system`：版本「0.4.0（1）」，数据目录里有 `rss.db`。「关于」页、访达打开待用户核对 |
| S4-18 | 自动 ✅ / 待用户核对 | `smoke-system`：`logs/last-snapshot.json` 含当前文章原始 HTML、切段结果、逐段状态、计数、逐字段设置、窗口尺寸，不含 `sk-`（整份过脱敏）。⇧⌘D 快捷键待用户核对 |
| S4-19 | ✅ | `FileLogTests` 6 个（行格式、脱敏、5MB 轮转保留 3 个、keep=1、自动建目录、重开续写）；`smoke-system` 日志全部是合法 JSON；刷新失败（每个源一行，含错误码和 detail）、刷新汇总、翻译状态变化（只在状态改变时记）、段落失败、全文失败、OPML、PDF、快照都有记录；S3-24 复查：带假 Key `sk-smoke-0000` 跑完 `smoke-translate` 后日志 `grep -c sk-` = 0 |

### 实现要点与偏离

1. **定时刷新**：`VersoFeeds.RefreshScheduler`（actor，注入 `sleep`）。自查时发现并修复：唤醒或改间隔会取消计时循环，原来连带取消了正在进行的刷新——23 个源全部被标成「请求已取消」（侧栏全红）。现在每次刷新是与计时循环分开的独立任务。
2. **日志**：`VersoStorage.VersoLog` / `JSONLLogFile`，App 的 `Log` 和 `VersoTranslation` 的 `TranslationLog` 都写进去；开发版写在 `VERSO_DB` 所在目录的 `logs/`。
3. **PDF**：`PDFExport`（保存面板 → `setPrintMode(true)` + WKWebView 临时浅色 → `printOperation(with:)` A4 存文件 → 恢复）。
4. **登录项**：以系统为准——开关失败或需要批准时弹提示，并把设置改回系统的真实状态。
5. **图片查看层**（S2 遗留）：改成盖住整个主窗口（含工具栏）的无边框子窗口，跟随移动缩放，Esc / 点背景关闭。
6. **抓全文**：失败提示条带「在浏览器中打开」，抓全文后列表角标就地降为「部分已译」，失败写日志。
7. 新增 `verso-tool s4-fulltext`、`s4-opml`，`make smoke-pdf`、`make smoke-system`。

### Gemini 参与情况（用户按 `macos/gemini-prompts/S4-*.md` 让 Gemini 完成，会话本身没有调用 Gemini）

| 提示词 | 文件 | Claude 的修改 |
|---|---|---|
| S4-1 | `Views/Settings/GeneralSettingsView.swift`（启动、刷新间隔、侧栏、OPML 迁移含进度与取消）、`AboutSettingsView.swift`、`SettingsView.swift`（加「关于」页）、`Views/Feeds/OPMLImportPanel.swift`、`MainView.swift`（sheet） | 审查通过：文案与 TS 逐条对照、快捷键列表与 `KeyboardShortcuts.swift` / `AppCommands` 一一对应；未改 |
| S4-2 | `Tests/VersoStorageTests/FileLogTests.swift`（6 个） | 时间戳用例 `1700000000.123` 在二进制浮点里是 `.1229999…`，格式化截断成 `.122` 导致失败，改用能精确表示的 `.125`；其余断言是精确值，未放宽 |

最初写的 4 份提示词里，播放器视图（2 份）和播放器编解码测试随播客推迟删掉。

### 未解决 / 留给后续阶段

- S4-04：付费墙页面能抽出预览时不算失败，与 Electron 版相同；2026-12-06 用户确认保留这条规则。
- 播客播放已正式舍弃（2026-12-06 用户决定）：已移除 `VersoPlayer` 空壳并更新方案与契约；保留阅读页外链打开音频及 S1 音频解析 / 50 集截断，`settings` 表不再使用 `playerState` / `playerPositions`。
- 定时刷新的提示：非手动刷新只在有源失败时弹提示条；一个源长期失败时每 30 分钟弹一次，可能嫌吵。

## S5 · 迁移与切换（副本上能安全完成的部分）

同一分支（`claude/swift-s4-ab8d7c`）。**没有**打开或写入正在使用的 `~/Library/Application Support/Verso/rss.db`（只用 S3 时备份到 `.local/rss.db` 的副本），没有装进 /Applications，没有动 Electron 版，没有读钥匙串。

### 结论总览

| 编号 | 结论 | 证据 |
|---|---|---|
| S5-01 | 自动 ✅ / 待用户核对 | `make dmg` → `dist/Verso-arm64.dmg` **3.2 MB**（< 20 MB），App 7.3 MB，arm64，Bundle ID `local.verso.reader`，`codesign --verify --strict` 通过。拖进「应用程序」后从访达启动待用户核对（试过用 `open --env` 经 LaunchServices 启动，环境变量没有传到 App，而正式包没有 `VERSO_DATA_DIR` 时会打开正在使用的库，所以停了，没有再试） |
| S5-02 | ✅ | `Scripts/s5-migrate-check.sh`：v2 库副本放进临时数据目录，正式包首次启动 → 生成 `backups/rss.db.pre-swift.bak`；订阅 23、文件夹 3、文章 745、已读 702、星标 0、正文 745、译文段落 830、翻过的文章 15、用量记录 141、`app` 设置 1、`apiKeyEncrypted` 1 —— 迁移前、迁移后、备份三者**完全相同**；`integrity_check` ok；第二次启动不覆盖备份。首次启动到列表上屏 2.4 秒（含备份） |
| S5-03 | ✅ | `Scripts/s5-translated-check.sh`：迁移副本上随机打开 10 篇 Electron 版翻过的文章，状态都是 done、页面上的译文段数 = 总段数（9～175 段），DeepSeek 地址指向不存在的端口，翻译请求 / 出错日志 0 条。另：S3 的 `make reconcile` 830/830 命中 |
| S5-04 | 待用户核对 | 没有 Key 时阅读页蓝色横幅「还没有设置 API Key · 去设置」（S3-03）。「从旧版导入」（`importLegacyApiKey`，契约里是可选）**没有做**：需要读钥匙串里 Electron 的 Safe Storage 密钥，本次不允许读 Key |
| S5-05 | 自动 ✅ / 待用户核对 | `Scripts/s5-install-check.sh`：装到 `.local/s5/install/`，A 版启动（打开一篇）→ 用 Build 号 +1 的 B 版整个替换 → 启动：文章 / 已读 / 星标 / 订阅 / 译文计数不变，备份没被覆盖，日志显示新 Build 打开了同一个库。钥匙串不弹框待用户核对（Key 的钥匙串条目按 service 名存，签名证书有 Team ID，S0 坑 13） |
| S5-06 | 启动 ✅（热启动）/ 内存 ✅（按新口径）/ 启动待屏幕亮着时核对 | `Scripts/s5-perf-check.sh`（正式包、迁移副本、smoke 模式）。启动：进程启动到文章列表上屏，优化前约 **816 ms** → 优化后约 **430 ms**（同一时间、同一条件下两个版本交替测，热启动 5–6 次的中位数）；重新编译后的第一次约 0.9 s（签名校验、磁盘缓存）。内存：读 20 篇后 App 进程约 **255–268 MB**，加上 WebKit 子进程（WebContent 约 40 MB、GPU 约 20 MB、Networking 约 8 MB）合计约 **320–345 MB**；按新口径（不高于 Electron 版）达标。分析见下 |
| S5-07 | 自动 ✅ / 待用户核对 | 迁移后的库用 Electron 版自己的 `openDb` 读写一次：`user_version=2`、两页文章、标已读再恢复、`integrity_check=ok`。用满一周后打开 Electron 版待用户核对 |
| S5-08 | 待用户核对 | 并行使用一周、改名 `Verso-Electron.app` 都要用户本人做 |

### S5-06 分析

**启动（已优化）**。用 Instruments 的 Time Profiler（`xctrace` 录全部进程，再导出主线程样本）找到列表上屏前占主线程的几块：工具栏（建按钮、排版、启动时设置 / 侧栏树 / 计数接连到达引起的反复重建，合计 300 ms 以上的样本）、阅读页 WKWebView 的创建（约 70 ms）、两个 JavaScriptCore 上下文（约 55 ms）。逐步改、逐步测（热启动中位数）：

| 步骤 | 进程启动到列表上屏 |
|---|---|
| 优化前（`fe19308`） | 约 816 ms |
| DOMWorker 懒建 JSContext（第一次调用时在它自己的执行器上建；列表上屏后预热阅读页那个） | 约 800 ms |
| 阅读页 WKWebView 等列表第一次上屏后再建（正文栏到那时才挂上它） | 约 690 ms |
| 正文栏工具栏同样推迟 | 约 580 ms |
| 列表栏工具栏同样推迟 | 约 470 ms |
| 侧栏工具栏同样推迟（`56280c8`） | **约 430 ms** |

代价：启动时工具栏按钮在列表画出来之后的下一轮主循环才出现（实测间隔几十毫秒，肉眼可能看到按钮「补上」）；空库或出错时列表不会上屏，400 ms 后兜底放出。`smoke-system` 检查工具栏 18 项都在；第一次打开文章仍然正常（`s5-translated-check.sh` 10/10，约 100 ms）。另：数据观察提前到 `AppStore` 初始化（`fe19308`）。

注意：S5-06 优化这一轮测量时屏幕处于睡眠（用户不在电脑前），窗口画到屏幕上的开销可能偏小；所以用「同一时间、两个版本交替测」来比较。屏幕亮着时的数字待用户核对（清单第 11 步）。

**内存（按新口径达标，见下方对比）**。内存不随文章数增长（只开 1 篇也是约 260 MB；主动触发 JS 回收也不变）。App 进程里 **IOSurface 约 139 MB** 是窗口各层的显示缓冲（2× 视网膜屏、1280×820 窗口；去掉 WKWebView 后仍是 139 MB），Malloc 约 60 MB，WebKit 约 14 MB。WKWebView 的网页内容在单独的进程里：App + WebContent + GPU + Networking 合计约 320–345 MB。

**Electron 版对比（2026-12-06）**：用户打开 Electron 版后用 `footprint -p` 量，刚启动 14 秒、还没读文章：主进程 86 MB + Renderer 207 MB + GPU 78 MB + utility 11 MB，合计约 **382 MB**，已高于原生版读 20 篇后的 320–345 MB。**用户决定**：内存目标改为「App + 全部子进程的 footprint 合计不高于同口径的 Electron 版」，替代原 < 150 MB；按此口径达标，内存不再优化。

### 新增的命令与脚本

`make dmg`（`Scripts/package-dmg.sh`）、`Scripts/s5-migrate-check.sh`、`s5-translated-check.sh`、`s5-install-check.sh`、`s5-perf-check.sh`（依次跑，后三个用第一个生成的 `.local/s5/data`）。App 新增 `VERSO_DATA_DIR`、`VERSO_NO_KEYCHAIN`；smoke 新增 `VERSO_SMOKE_IDLE`、`VERSO_SMOKE_OPEN_IDS`（+ `VERSO_SMOKE_ANY`、`VERSO_SMOKE_HOLD`）、`VERSO_SMOKE_SYSTEM`。

### 对后续的建议

- 正式包和 Electron 版 Bundle ID 相同（`local.verso.reader`），**同时开会互相卡住**（S0 坑 1）：切换时先退出 Electron 版。
- 第一次用正式包打开真实库前，确认 `~/Library/Application Support/Verso/` 下没有旧的 `backups/rss.db.pre-swift.bak`（有就不会再备份）。
- S5-06 启动已到约 430 ms（热启动）；内存按用户定的新口径（不高于 Electron 版）已达标。
- 「从旧版导入 Key」没做；需要的话单独做，并让用户在场授权钥匙串。

## 待用户核对清单

> 都在**副本或开发版**上做，不碰正在用的库，除了第 12、13、14 步（正式切换，需要你决定什么时候做）。命令都在仓库根目录执行（`make -C macos …`）。开始前先退出 Electron 版 Verso，以及 S3 会话留下的开发版（`pgrep -fl Verso.app` 能看到；它开着时新的开发版可能出不来窗口）。

**准备**：生成一个点测用的副本并启动开发版：

```bash
cp macos/.local/rss.db macos/.local/s4check.db
```

```bash
make -C macos dev DEV_DB=.local/s4check.db
```

1. **设置「通用」与「关于」（S4-02 / S4-15 / S4-16 / S4-17）**：⌘, 打开设置。
   - 「通用」：有「登录时启动」「Dock 图标显示未读数」「自动刷新间隔（只手动 / 15 / 30 / 60）」「侧栏」「OPML 迁移」。关掉 Dock 开关 → Dock 上的红色数字消失，再打开 → 出现且等于侧栏「未读」数。
   - 打开「登录时启动」→ 打开「系统设置 → 通用 → 登录项」，列表里出现 **Verso Dev**；关掉 → 它消失。**测完保持关闭**。
   - 「关于」：显示版本「0.4.0（1）」、快捷键列表；点「打开数据目录」→ 访达打开 `macos/.local/`，里面有 `s4check.db`。
   - 通过：以上都符合。
2. **OPML（S4-01）**：「通用 → OPML 迁移 → 导出…」存到桌面；再「选择 OPML 文件…」导入同一份 → 主窗口出现「正在导入 OPML」面板，进度走完后提示「已导入 0 个订阅…跳过 23 个已订阅的」。再导入一次，进度条走动时按「取消」→ 提示已取消。把导出的文件拖进 NetNewsWire（如果装了）→ 3 个文件夹、23 个订阅。
3. **抓全文（S4-03 / S4-04 / S4-05）**：⌘N 添加 `selfh.st` → 面板里「总是抓取全文」默认已勾 → 添加后打开一篇，正文是完整文章，点「翻译」能翻。任选一篇摘要文章 → 「更多操作（…）→ 抓取全文」，工具栏按钮转圈，完成后提示「已抓取全文」；已翻译过的文章抓全文后列表角标变成「部分已译」。找一篇抓不到的（如需要登录的站点）→ 提示「没能抓取到全文…」，带「在浏览器中打开」按钮，点它打开浏览器。
4. **带音频的文章（S4-12 + 播客替代）**：侧栏选「Huberman Lab」，打开一集 → 正文上方有「这篇文章带有音频」和「用默认播放器打开音频」，点它用系统默认播放器（如「音乐」或浏览器）打开音频；节目简介点「翻译」能逐段双语。
5. **导出 PDF（S4-14）**：「外观」设为深色，打开一篇翻过的文章 → 「更多操作 → 导出 PDF…」（或 ⇧⌘E）→ 弹保存框 → 保存后点提示里的「在访达中显示」，打开 PDF：白底、双语、A4 分页。再导出一次，在保存框点「取消」→ 没有任何报错。
6. **诊断快照与日志（S4-18 / S4-19）**：按 ⇧⌘D → 提示「已生成诊断快照」→ 点「在访达中显示」，打开 `last-snapshot.json`，里面有 `article.contentHtml`、`segmentedHtml`、`blocks`、`settings`、`window`；在文件里搜 `sk-` 没有结果。同目录 `verso.log` 每行是一条 JSON。
7. **定时刷新与睡眠唤醒（S4-02）**：「自动刷新间隔」设 15 分钟，App 开着放 15 分钟以上 → `macos/.local/logs/verso.log` 里每隔约 15 分钟有一行 `刷新完成`。让 Mac 睡眠（苹果菜单 → 睡眠）几分钟再唤醒 → 日志里马上多一行「系统唤醒，补刷一次」和 `刷新完成`。改成「只手动刷新」后再睡眠唤醒 → 不再自动刷新。
8. **图片查看层（S2 遗留）**：打开带大图的文章（如 MacRumors），点图片 → 黑色查看层盖住**整个窗口包括工具栏**，工具栏按钮点不到；Esc 或点背景关闭；查看层打开时拖动窗口，层跟着走。
9. **dmg（S5-01）**：

```bash
make -C macos dmg
```

   双击 `macos/dist/Verso-arm64.dmg`，看到 Verso 和「应用程序」两个图标即可，**先不要拖进去**（拖进去后启动会接管真实库，见第 12 步）。
10. **覆盖安装与钥匙串（S5-05）**：等第 12 步装好正式版并填了 Key 后，再执行一次第 9 步得到新 dmg，拖进「应用程序」选「替换」，启动 → 订阅、已读、译文都在；打开一篇点翻译，**钥匙串不弹框**。
11. **启动速度与 smoke-translate（S5-06，屏幕亮着时）**：在仓库根目录依次执行下面三条（只用 `.local/` 里的副本，不碰正在用的库）：

```bash
make -C macos dmg
```

```bash
macos/Scripts/s5-migrate-check.sh
```

```bash
macos/Scripts/s5-perf-check.sh
```

   通过：第 2～5 次「进程启动到列表上屏」都 < 500 ms（屏幕睡眠时测的是约 430 ms）；最后几行是内存数字，供你决定口径。另外跑一次 `make -C macos smoke-translate`，应该全部「通过」（这一轮屏幕睡眠时有 2 项「译文淡入停在透明」失败，换回优化前的版本也一样，是 CLAUDE.md 坑 30 的已知现象，屏幕亮着时会通过）。启动后留意工具栏按钮是否在列表出来后立刻补上、不闪烁得难受。
12. **正式切换（S5-02 / S5-04，需要你决定时机）**：退出 Electron 版 → 把 dmg 里的 Verso 拖进「应用程序」（会提示与 Electron 版重名，先把 Electron 版改名为 `Verso-Electron.app` 再拖）→ 从访达启动 → 第一次启动会在 `~/Library/Application Support/Verso/backups/` 生成 `rss.db.pre-swift.bak` → 订阅、文章、已读、星标和以前一样；阅读页出现「还没有设置 API Key」横幅 → 点「去设置」重新粘贴 Key（「从旧版导入」这次没有做）→ 随便打开 10 篇以前翻过的文章，译文直接显示。
13. **回到 Electron 版（S5-07）**：用正式版一段时间后，退出它，打开 `Verso-Electron.app` → 能看到这段时间新抓的文章和新翻的译文，没有报错。
14. **并行一周（S5-08）**：日常用原生版一周，记下任何「没法继续读」的问题。

## 自定义快捷键（2026-12-06）

- 设置新增「快捷键」标签：J/K/M/S/V/E/R/[/L 这 9 个单键操作可改；只接受不带修饰键的字母、数字、符号，每个操作一个键，重复时拒绝并提示「已被「X」使用」；「恢复默认」清空。空格 / Esc / Enter 固定，只列出。菜单里的 ⌘ 组合键不可改（用户决定）。
- 存储：`Settings.shortcuts` 只存改过的项，写到 `app` JSON 的 `shortcuts` 键（`{"refresh": "u"}`）；读时不认识的操作、非法键忽略，有重复键整组回到默认。Electron 版不认识这个键，原样保留。
- 阅读页、列表栏、侧栏按钮和速览行星标的悬停提示跟着改后的键变。
- 测试：`SettingsTests` 新增 3 条（读写、解码容错、校验）。S2-14a 的界面部分待手动点测。

## 侧栏订阅排序（2026-12-14）

- 侧栏「订阅」标题旁新增排序菜单：添加顺序（默认）/ 名称 / 最常读。只排文件夹内部，文件夹顺序不变；同分按名称（`localizedStandardCompare`），再按添加顺序。设置键 `feedSortOrder`（`added` / `name` / `most-read`），Electron 版不认识，原样保留。
- 迁移 v3：新表 `article_opens`（不动已有表，S1-02 仍成立），回填翻译过、加过星标的文章。真实库副本回填 27 篇。
- 「读过」的判定：打开后停留 4 秒（j / k 扫过去的不算），翻译、加星标、浏览器打开立即算。`is_read` 被「全部已读」污染，不用。
- 「最常读」= 最近 60 天打开篇数 + 翻译篇数；只在启动、每天第一次刷新、切到「最常读」时重算，当天位置不跳。
- 测试：`ReadingScoresTests` 4 条（v2→v3 回填、记录打开、阅读分、设置读写）；`MigrationTests` 改为「v1/v2 对象与 Electron 基准逐字相同 + v3 只多出新表和索引」。
- 点测（真实库副本）：停留 4 秒后写入；连按两次 j 中间那篇不写入；切到「最常读」后各文件夹按阅读分排列。排序菜单本身（后台点不开菜单）待手动点一次。

## N1-01 笔记与卡片库存储层（2026-12-14）

- 迁移 v4：按设计方案 §2.2 新建 `excerpts`、`cards`（`title UNIQUE COLLATE NOCASE`）、`card_excerpts`、`card_links` 及索引；只增不改，v1/v2 基准比对仍通过。`MigrationTests` / `ReadingScoresTests` 改为「v3、v4 各自只多出新增对象」。
- 模型 `Sources/VersoModels/NoteModels.swift`，协议 `NoteService`（`Services.swift`），实现 `NoteRepository.swift`（SQL 与双链规则）+ `LiveNoteService.swift`（事务、时钟）。`AppEnvironment.notes` 已注册，界面尚未使用。`Counts` 未改。
- 测试 `NoteServiceTests` 18 条：v3→v4 升级、删文章/删源后快照完整、写成卡片事务与两种中途失败的回滚、标题规则、`[[ ]]` 解析、改名同步（含大小写不同和带空白写法）、悬空链接生效、删卡后引用处原文不变、搜索转义与中文子串、卡片分段经摘录命中去重、关联/解除、随机重温、变更推送。`make test` 全过。
- 设计文档没写到、这里自行决定的：
  - 摘录的来源快照（文章标题、URL、订阅源名）由服务按 `articleId` 从库里读，不由调用方传；文章不存在 → VALIDATION。标题取原标题，不取 `title_zh`。
  - 「不区分大小写」只折叠 ASCII（与 SQLite `NOCASE`、`LIKE` 一致）：Swift 侧解析 `[[ ]]`、改名替换都用同一规则，避免出现库里允许两张卡、链接却分不清的情况。
  - 撞名返回 `ErrorCode.duplicate`（文案「已有同名卡片。」）；界面要「打开它」时用 `cardId(titled:)` 查 id。
  - 关联摘录时，新挂上才刷新卡片的更新时间（卡片多了一条印证，排到前面）；解除关联同理；摘录状态在解除时不变。卡片正文因改名被同步改写时也刷新更新时间（设计要求）。
  - 卡片行「Y 条链接」= 与它有双链往来（指向它或被它指向）的其他卡片数，自链不算；反链也不含自链。自链 `[[本卡标题]]` 仍存进 `card_links`，改名时一起同步。
  - 卡片详情的摘录按关联时间先后（旧的在前）；`links` 给出正文里能解析到的出链，供预览把 `[[标题]]` 换成链接。
  - 反链片段：第一处指向本卡的 `[[…]]` 所在句子（按换行和 `。！？!?；;` 切），超过 120 字时取前后各约 50 字加省略号。
  - 卡片分段搜索连带搜摘录的原文、译文、想法（文档写的是原文和想法，只有译文的摘录也能被搜到）。空查询返回该分段全部，`excerpts(_:)` / `cards()` 与它同一套 SQL。
  - 列表不分页（个人笔记量级）；`observe()` 在任何笔记写入后推送当前 `NoteTotals`、不去重，界面收到后重读当前列表。
  - 撤销（§4.3 Toast）由界面组合现有方法：撤销关联 = `unlink` + `updateExcerpt(status: .inbox)`；撤销删除纯高亮 = 用原锚点重新 `createExcerpt`（会得到新 id）。

## N1-02 阅读页摘录锚点：选区上报、高亮锚定与渲染（2026-12-14）

- **段落原文纯文本**（`reader-bridge.js` 的 `buildText`）：段落 `textContent` 跳过 `[data-verso-for]` 译文子树，另外跳过 KaTeX、mermaid（源码与渲染结果）、批注标记；空白折叠成一个空格、首尾不留。块级元素边界和 `<br>` 也算空白（否则 `a<br>b` 会粘成 `ab`），存库和画回用同一套规则。偏移是 UTF-16 下标。
- **JS → Swift**：`selectionChanged {rect, quoteText, quoteTranslated, startBlockId, startOffset, endBlockId, endOffset, prefixText, suffixText}`（`selectionchange` 防抖 150ms；滚动停下 200ms 后重新上报；文章头部、目录刻度、滚动条、按钮上的选区不上报；前后缀各 32 个 UTF-16 字符，不切开代理对）；`selectionCleared`（选区收起时立即发、开始滚动、换文章）；`highlightClicked {excerptId, rect}`（链接里的高亮按链接打开；拖选结束时的 click 不算）。`rect` 是选区最后一行（视口 CSS 像素）。
- 选区同时含原文和译文时只取原文；只在译文里时 `quoteText` 为空、`quoteTranslated` 为译文、起止段为译文所属段、偏移为空、前后缀为空串。只看译文模式下已译段落的原文看不见，首尾落在上面的部分不算原文。
- **Swift → JS**：`setHighlights(items)` 按 §3.1 三步定位（段落 + 偏移校验 → 全文唯一匹配 → 多处按前后缀公共长度挑，持平时优先原段落 → 跳过），只拆文本节点，重叠的高亮嵌套 `<mark>`，带想法的在最后一个 mark 里加 `.verso-hl-note` 小圆点；重复调用先去掉旧 mark 并 `normalize()` 合并文本节点；返回找不到的 excerptId（只划在译文上的摘录不画，段落还在就不算找不到）。`scrollToHighlight(id)` 居中 + 脉冲（减弱动画时改成静态描边），高亮看不见或只有段落锚点时滚到该段（`representative`，只看译文模式下滚到译文）；`clearSelection()`。调试用 `selectionPayload()`。
- **hash ↔ blockId**：`ReaderStore` 原来没有保留 `SegBlock`（`TranslationView` 不带 hash，又不能改 VersoModels），所以给 `TranslationCoordinator` 加了 `blockHashes(articleId) -> [id: hash]`（复用切段缓存），`ReaderStore` 打开文章时取一份存成 `BlockHashMap`。内容完全相同的几段 hash 相同，换算时返回 nil，交给 JS 按原文和前后缀找。
- **ReaderStore**：`selection`（缓存的选区负载）、`clickedHighlight`、`missingHighlightIds`、`highlightSource`（集成时接笔记服务，打开文章后自动 `refreshHighlights()`）、`setHighlights([HighlightAnchor])`、`scrollToHighlight(_:)`、`clearSelection()`。没有界面，浮层留给 N1-03。
- `reader.css`：4 色（`--hl-*`，浅色 / 深色分别调，半透明叠在底色上），打印时保留高亮（`print-color-adjust: exact`，打印用浅色那套）。
- 测试：Vitest 新增 11 条（验收六条 + 重复调用不叠加、清空后 DOM 还原、不进 KaTeX/mermaid、防抖与滚动、点高亮、scrollToHighlight），`CoordinatorTests` 新增 blockHashes 1 条。`make build`、`make test`、`make test-js`（31 条）全过。界面没有点测（N1-03 做浮层后一起测）。

## N1-03 / N1-04 划词浮层、高亮面板与笔记页（2026-12-14）

**自查**：`make smoke-notes`（新增）在 `.local/work.db` 副本上打开文章 113，用 JS 造选区，走真实的 `selectionChanged → ReaderNotesStore → NoteService → 重画高亮 → 笔记页 → 跳回原文` 链路，9 项全过：高亮一次完成且为默认黄色；展开「记想法」后网页选区消失仍按缓存的选区保存；输入草稿后点外面收起、再选中同一段，面板和草稿恢复；关联卡片后摘录挂进卡片、变已整理、带上想法；写成卡片撞名（大小写不同）报「已有同名卡片」，换名后创建；点已有高亮打开面板，换成绿色后重开文章仍是绿色；笔记页占位符带总数、标为已整理后选下一条、撤销选回原来那条；跳回原文回到原来的文章范围、打开文章并滚到高亮处。每次运行先删掉这篇文章上次留下的摘录。`make build`、`make test`（新增 `VersoAppTests` 15 条）、`make test-js`（31 条）全过。

**N1-04 笔记页**
- `SidebarItem.notes`（星标下方，`note.text`，无数量）；`scope` 改为 `Scope?`，`.notes` 为 nil 时文章列表不查询、「全部标为已读」置灰、侧栏右键菜单不出现「全部标为已读」。笔记页里单键快捷键只留「收起侧栏」（文章列表不在屏上）。
- `NotesStore`：三段、只搜当前分段（防抖 150ms，占位符带 `NoteTotals`）、选中项、处理后的流转、撤销、删除分级、跳回原文三种情况（`sourceJump`）。`AppStore.observeNotes` 订阅 `observe()`：更新总数、在笔记页时重读列表、阅读页重画高亮。
- 选中规则：选中项从列表里消失（关联、标为已整理、删除）时选同一位置上的那条（= 下一条，没有就上一条，都没有就空）；进入分段时选第一条。
- 并发重读：`observe()` 推送触发的重读和操作自己的重读会同时进行。规则是「比已上屏的那次新就上屏」（不是「只认最后发起的那次」，否则操作返回时列表可能还是旧的）；撤销要选回的那条记在 `wantedId`，等它真的出现在列表里再选（更早发起的重读可能还是旧数据）。这两个问题是 smoke 测出来的，单测里的假服务没有推送，测不到。
- 右栏模式 B：顶栏「关联卡片（弹出选择器）/ 写成卡片 / 标为已整理（移回待整理）/ 跳回原文（原文章已删除且有链接时为「在浏览器打开」，都没有时置灰并说明）/ 删除」，引用块 + 4 色 + 我的想法（停顿 500ms 自动保存，切走时立即保存）+ 已关联卡片胶囊（点击切到卡片分段，× 解除关联）。
- 「卡片」分段只读预览：标题、正文纯文本、「摘录 · N」（跳回原文 / 解除关联，0 条时显示引导）、反向链接（0 条隐藏，点击直达，没有返回栈）。顶栏只有删除。
- 撤销：标为已整理 → 移回待整理；关联 → 解除关联并恢复原状态和原想法；删除纯高亮 → 用原锚点和颜色重建（新 id；原文章已删除时不给撤销）；解除关联 → 重新关联。

**N1-03 阅读页**
- `ReaderNotesStore`：浮层弹出时缓存 JS 选区负载，存库前用 `blockHashMap` 把 blockId 换成 hash；保存后 `clearSelection()` + `refreshHighlights()`。`highlightSource` 接 `excerpts(forArticle:)`。跳回原文用 `ReaderStore.reveal`：文章打开、高亮画好后滚过去，找不到（或在 `missingHighlightIds` 里）提示「原文已变更，找不到这段了」。
- 浮层（`HighlightPopover.swift`）叠在正文栏上，位置 = JS 矩形（WebView 铺满正文栏，CSS 像素即点），默认在选区下方 8pt，放不下翻到上方，左右不出界。4 个按钮「高亮 / 记想法 / 关联卡片 / 写成卡片」。
- 收起：在正文（WKWebView）上按下鼠标或滚动（本地事件监视器按命中的视图判断，点在浮层上不算）、`Esc`、换文章。面板展开时忽略 JS 的 `selectionCleared`（点进输入框会让 WebView 失焦，选区可能消失）；只有工具条时照常收起。
- **草稿（二选一的选择）**：保留到下次展开。收起时有内容的草稿按「文章 + 原文 + 起点段与偏移」记在内存里，再次选中同一段时面板和草稿一起恢复；`Esc` 是取消，丢掉草稿。不在收起时自动存成摘录（滚动也会收起，自动保存会出乎意料）。
- 按键：面板用本地事件监视器先拿按键，输入法组字（`hasMarkedText`）时一律放行。关联选择器：`↑↓` 只在焦点在搜索框时切换，`Tab` 在搜索框与想法框之间切换，`↩` 关联当前项（想法框里也一样），最后一行「以「词」为标题写成卡片」（有同名卡片时不显示）切到写成卡片面板，搜索词作标题，已写的想法带过去当卡片正文。记想法、写成卡片：`⌘↩` 保存 / 创建。
- 高亮面板：4 色、删除（纯高亮直接删 + Toast 撤销；带想法或已关联卡片先确认）、我的想法（右上「自动保存」，停顿 500ms / 关面板时保存）、已关联卡片胶囊（点击切到笔记页那张卡片，× 解除关联）、「+ 关联卡片」「+ 写成卡片」（写好后留在面板，胶囊里多一张）。

**自行决定 / 没做**
- 中栏「+ 新建卡片」做了（弹出与写成卡片同一个面板）；「随机重温」、`⇧⌘N`、`⌘E` 是 N2-04 / Phase 2，没做。
- 关联选择器只显示前 8 张卡片。
- 撤销的 Toast 显示 8 秒。

**没能在真实界面里确认的（需要手动点一次）**：浮层和面板的实际样子（smoke 截图把 WebView 快照盖在整个正文区上，看不到原生浮层；笔记页截图正常）；鼠标拖选、双击、Shift+方向键弹出浮层（走的是 N1-02 已测的 `selectionchange`）；中文输入法在记想法框里组字；选择器的 `↑↓` / `Tab` / `↩`；贴底时翻到上方；抓全文后高亮仍在原句上（锚点机制 N1-02 已测，这里没在界面里抓一次）。

### Gemini 审查（Phase 1 界面层，16 条）处理结果（2026-12-14）

修了 14 条、部分修 1 条（#6）、跳过 1 条（#7）：
- #1 面板按键监视器：只处理面板所在窗口的按键，窗口挂着确认框（SwiftUI alert 是 sheet）或有模态窗口时放行；闭包每次刷新都换成最新的。点外收起改为「在主窗口里按下鼠标且不在浮层上」（侧栏、列表、顶栏都算），在正文上滚动仍收起；浮层位置用 `.global` 坐标记下，`make smoke-notes` 新增一项核对它和 WebView 的真实位置一致（这项当场查出量位置放在 `.offset` 外面会量错）。
- #2 `Debouncer` 加 `cancel()`、可等待的 `flush()`；删回已保存的内容时丢掉排队的保存（笔记页和高亮面板两处）。
- #3 笔记页「我的想法」草稿和自动保存收进 `NotesStore`：删除分级按未存的想法判断，确认删除时作废排队的保存；关联卡片用选择器里的想法并作废排队的保存；外面改了想法（关联、撤销）且没有待存内容时输入框跟着刷新；「已自动保存」只对当前这条生效。
- #4 点高亮加请求序号（关面板、换文章、新划选区、再点别的都作废旧请求）；再点同一条只更新位置不抹掉正在写的想法；换一条时先等上一条的想法存完并重置子面板字段；删除前作废排队保存，关联前等保存完成。
- #5 撤销返回的摘录 id 只在摘录分段里用来选中。
- #6 自动抓全文：打开文章后马上要自动抓全文时先不报「找不到」，抓完重画后（或抓取失败后）再判定。**跳过**「跳回原文时切到 .all」：文章列表的 `selectedId` 只由 `select()` 改，重读不会冲掉，阅读页独立打开文章；只是列表里可能看不到这一行。
- #7 **跳过**（与代码不符）：纯译文摘录必须交给 JS，JS 不画行内高亮，但记下段落锚点，`scrollToHighlight` 会滚到该段并返回 true；只有段落本身不在了才报找不到。在 Swift 里过滤掉反而会让跳回原文失效。
- #8 确认框标题和说明分开给（`NotesStore.confirmText`），不再按「？」拆字符串。
- #9 上下都放不下时面板贴底（比正文栏还高时贴顶）。
- #10 阅读页删除纯高亮的撤销恢复已整理状态；关联卡片第二步失败时删掉刚建的摘录；写成卡片期间禁用工具条。
- #11 右栏摘录详情按摘录 id 重建（弹出框里的表单不会带到下一条）。
- #12 重读的出错分支同样按序号和分段丢弃旧结果；卡片详情加请求序号。
- #13 胶囊按可用宽度量和放，长标题截断。
- #14 点外监视器弱引用自己，`deinit` 里移除。
- #15 选择器慢查询回来时已取消就丢掉；片段取第一个在正文里命中的词。
- #16 空状态「新建卡片」按 `searchedQuery` 去空白判断，与文案一致。
- 测试：`NotesStoreTests` +5、新增 `ReaderNotesStoreTests` 5 条（共 25 条）；`make build`、`make test`、`make test-js`（31）、`make smoke-notes`（10 项）全过。

### Gemini 审查（Phase 1 存储层与桥接，11 条）处理结果（2026-12-14）

修了 8 条，跳过 2 条（#8、#11），#4 按低优先级处理：
- #1 `LiveNoteService.observe` 改用自己的串行队列（GRDB 要求 `.async(onQueue:)` 串行；并发队列上旧总数可能晚于新总数推出）。`Observation.swift` 里同样的旧写法不动。
- #2 / #3 与界面层 #4 合成一套代次方案：`ReaderStore.contentGen`（换文章、重载正文时 +1，并立即清掉 `selection`、`clickedHighlight`、`missingHighlightIds`，让 `ReaderNotesStore` 收起浮层、作废点高亮请求）；`highlightSeq`（重画高亮在取摘录前后、画完后都核对，只认同一代里最后发起的那次）；`pendingSelectionClears`（`clearSelection()` 执行完前到达的 `selectionChanged` 丢掉，执行完再置空一次）；`ReaderNotesStore.clickSeq`（界面层 #4）。新正文的 `blockHashMap` 在 `loadArticle` 之前换上。
- #4 `BlockHashMap` 同 hash 的段落按文中先后排序（`b2` 在 `b10` 前），`==` 稳定；只划在译文上的摘录遇到重复段落时退而取第一处（有原文的仍交给 JS 按原文和前后缀找）。新增 `BlockHashMapTests` 2 条。
- #5 只看译文模式下，选区中间夹着看不见的原文段落时，只取第一段连续可见的原文。Vitest +1。
- #6 入库前规范化：全是空白的原文存成空串、空白译文存成 NULL。`NoteServiceTests` +1。
- #7 `loadArticle`、`clearSelection` 一起作废上一篇的「滚动中」状态和计时器。Vitest +1（改前这条会失败：新文章的选区要等旧计时器才上报）。
- #8 **跳过**（触发不了）：译文 HTML 经 DOMPurify 只留 `a/strong/em/code/sup/sub`（`reader-bridge.js:75`），`.verso-zh` 里不会有 `<br>` 和块级元素；试写的用例证实 `<br>` 在入页时已被去掉。
- #9 浮层贴的矩形先找有宽有高的行，再退回到有宽或有高的。jsdom 不算布局，没有 Vitest。
- #10 反链片段用 `isNewline` 判断换行（`\r\n` 在 Swift 里是一个字符），返回前去掉首尾换行。`NoteServiceTests` +1。
- #11 **跳过**（启动会话已核实）：抓全文成功后走 `load(…)`，重算 `blockHashMap` 并重画高亮。
- 测试：`make build`、`make test`（VersoAppTests 27 条，NoteServiceTests 20 条）、`make test-js`（33）、`make smoke-notes`（10 项）全过。

## N2-01 ~ N2-04 卡片盒核心闭环（2026-12-15）

**自查**：`make smoke-cards`（新增，`.local/work.db` 副本，打开文章 113）往真实的 NSTextView / 标题字段编辑器里插文字、给主窗口发按键事件（↑↓↩Esc 走 `keyDown → interpretKeyEvents → doCommandBy`）、走 `NSApp.sendEvent` 按 ⌘S / ⌘E / ⇧⌘N，17 项全过；截图 `build/smoke-cards-{edit,preview,completion,links,backlinks}.png` 与视觉稿一致。`make build`、`make test`（VersoAppTests 43 条，NoteServiceTests 23 条）、`make test-js`（33）、`make smoke-notes`（9 项）全过。卡片标题都以「SC·」开头，开始和结束时删掉。

**N2-01 卡片模式 A**
- 右栏卡片 `CardEditorView`：52pt 顶栏（有跳转历史时的返回 · 编辑 / 预览 · 删除），一个外层滚动容器：标题（编辑态大号无边框 + 淡虚线下边，预览态只读）、「创建于 … · 正在编辑 / 已自动保存 / 更新于 …」、正文、「摘录 · N」、反向链接。
- 正文编辑器 `CardBodyEditor`：不套滚动视图的 NSTextView（TextKit 1），`sizeThatFits` 按宽度算高度，随内容长高；smoke 核对 30 行时编辑器长到 796pt、外层只有一个滚动视图。停顿 500ms / 失焦自动保存，⌘S 立即保存。
- 保存规则（`NotesStore+Cards.swift`）：正文自动保存用已确认的标题；标题在失焦、回车（回车后进正文）、⌘S、切到预览时连同正文提交。撞名显示「已有同名卡片 · 打开它」、不合规显示原因，正文照常自动保存；切预览时标题有问题就留在编辑态。离开卡片时排队的正文照存，改了的标题试着提交，之前就没成功的丢掉。存之前开始读的详情回来不覆盖草稿（`cardSaveGen`）。
- 预览：`MarkdownView` 加 `MarkdownStyle`（默认仍是更新日志的紧凑样式；`.card` 是 15pt、行距约 1.8 的正文排版）和 [[ ]] 改写；行内文字解析前改写，代码块里的 [[ ]] 不动。
- [[ ]] 规则收进 `VersoModels/CardLinkSyntax.swift`（解析、只折叠 ASCII 的大小写、预览改写、补全），`NoteRepository.linkTitles / foldASCII` 改为调用它。

**N2-02**
- 写成卡片三处（划词浮层、高亮面板、待整理顶栏）建好后切到笔记页卡片分段、新卡片编辑态、光标在正文末尾；阅读页原来的「已写成卡片 · 打开」Toast 去掉。
- 「摘录 · N」：来源与日期、原文（原文译文都有时「译文」展开）、想法、跳回原文 / 在浏览器打开、解除关联；「+ 关联已有摘录」选择器搜全部摘录、不列已挂在这张卡片下的，关联走现有 `link`（摘录变已整理，Toast 可撤销）。
- 卡片分段搜索经摘录原文 / 想法找到卡片：服务层原有，smoke 在 work.db 上核对两种都能搜到。

**N2-03**
- 补全：光标前有未闭合的 `[[`（中间没有 `[ ]` 和换行）就弹出，候选标题以词开头的排前、其次包含，不列自己，最多 6 个；↑↓ 选择、↩ / Tab 插入 `[[标题]]`（光标后已有 `]]` 一起吞掉），Esc 关闭（光标还在这个 `[[` 后面时不再弹）；输入法组字时不弹。
- 预览链接 `verso-card://id` / `verso-card-new:<百分号编码的标题>`，`.environment(\.openURL)` 接住；点双链、反链进返回栈，返回时跳过已删的卡片。
- §6 的三条验收写进 `NoteServiceTests`（连同预览改写一起断言）；`CardEditingTests`、`CardLinkSyntaxTests` 覆盖返回栈、悬空新建、补全规则。

**N2-04**
- 中栏「随机重温」（`shuffle`）：`randomCardId(excluding: 当前卡片)`，没有卡片 / 只有这一张时提示。
- ⇧⌘N「新建卡片」（文件菜单，任何页面）、⌘E「切换编辑 / 预览」（显示菜单，笔记页有卡片时）、⌘S「保存卡片」（替换存储菜单项，编辑卡片时）。⌘N、⇧⌘E 没动，smoke 核对菜单里 ⌘E 只有这一项。

**自行决定的事**
- 新建空白卡片的标题：「未命名卡片」，撞名依次加「 2」「 3」……；进编辑态后标题全选，直接打字就替换。没有在离开时自动删掉没动过的空白卡片（会出乎意料）。
- 打开已有卡片用「上次手动切换的模式」（存在 UserDefaults `verso.notes.cardMode`，没切过是预览）；新建、写成卡片、点悬空链接新建都直接进编辑态，不改偏好。切到编辑时光标放到正文末尾。
- ⌘S / ⌘E / ⇧⌘N 在 `KeyboardShortcuts` 的本地事件监视器里先接住，菜单项留着给人看：smoke 实测 SwiftUI 菜单项的可用状态只在菜单刷新（打开菜单）时更新，没打开过菜单时按键落在过期的「不可用」上，什么也不发生。监视器在输入框里也生效，输入法组字时放行。
- 补全最后一行「+ 以「词」新建卡片并链接」（视觉稿有）：建一张空白卡片，不跳过去。
- 正文编辑器里 Esc 总是吞掉（NSTextView 默认会弹系统拼写补全）。
- 从阅读页切过来时 SwiftUI 拆旧页面会把焦点还给窗口：正文编辑器放焦点后约 0.6 秒内再看几次，只在焦点落在窗口本身时再放。
- 返回栈：从列表点开、换分段、随机重温、撞名「打开它」都清空；只有双链、反链、返回、点悬空链接新建保留。
- 预览里的正文用编辑中的草稿（不等存库），双链解析用详情里的出链（切预览前先存、再重读详情）。

**没能在真实界面确认的（需要手动点一次）**
- 鼠标点预览里的双链、悬空链接：smoke 直接调用 `openCardLink`，没有真的点 SwiftUI Text 里的链接（`textSelection(.enabled)` 下链接是否仍可点没法在后台验证）。
- 中文输入法在正文编辑器、标题框里组字；组字时 `[[` 补全不弹、↑↓↩ 不被拦。
- 鼠标点补全列表里的一行、悬停高亮；补全浮层靠近右栏底部时会被滚动容器裁掉一部分（没做翻到上方）。
- 「+ 关联已有摘录」选择器的弹出框和键盘（逻辑有单测和 smoke，弹出框本身没在界面里打开）。
- 真实按键下 ⌘S / ⌘E / ⇧⌘N：smoke 用 `NSApp.sendEvent` 合成按键，与真实按键同一条路，但没有人手按过。
- ⌘Q 时正文还在 500ms 防抖里的最后一点改动会丢（离开笔记页、换卡片时会存）。

**坑**
- 后台跑 smoke 时窗口被别的窗口完全挡住，AppKit 跳过绘制，SwiftUI 不建新视图（状态对、视图没出来），和坑 30 同类。`SmokeCards` 查编辑器前先 `layoutSubtreeIfNeeded()` + `displayIfNeeded()`。`smoke-notes` 第 1 步偶尔也会因此拿不到选区，重跑即过。
- `ArticleRepositoryTests` 的「markRead 后 100ms 内推送」偶发超时（与本次改动无关，重跑即过）。

## N3-01 ~ N3-03 体验打磨与数据开放（2026-12-15）

**自查**：`make build`、`make test`（VersoAppTests 56 条、VersoStorageTests 77 条，其余不变）、`make test-js`（38 条）全过；`make smoke`、`smoke-translate`、`smoke-notes`（9 项）、`smoke-cards`（17 项）、`smoke-pdf`、`smoke-quit`（新增）、`smoke-p3`（新增，10 项）全过，都在 `.local/work.db` 副本上。`make smoke-system` 没跑（真实联网刷新、会动登录项，和本阶段无关）。截图 `build/smoke-p3-{drawer,drawer-edit,drawer-empty,bilingual,card-export}.png`。
工作树分支开始时落后本地 main（停在 v0.8.0，没有 Phase 1/2），先 `git merge --ff-only main` 快进到 `2d22b5c` 再做。

**先修（N2-01 遗留）：⌘Q 丢编辑**
- `AppDelegate.applicationShouldTerminate`：有挂起的保存（`AppStore.hasPendingSaves`：卡片正文 / 标题、笔记页想法、高亮面板想法、本文笔记抽屉想法，排队的或正在写的）时返回 `.terminateLater`，`flushBeforeQuit()` 存完再 `reply`；没有挂起的直接 `.terminateNow`。
- `Debouncer.settle()`：存掉排队的，再等正在执行的（含 `flushSoon` 发出、没人等的）写完；离开卡片时发出的保存（`leaveCard` 的任务）也计数等待。
- **坑**：在主队列的 Swift 任务里同步调用 `NSApp.terminate` 时，`.terminateLater` 期间 AppKit 在嵌套的模态 run loop 里转，主队列被外层任务占着，存库任务永远轮不到——第一次 `smoke-quit` 就这样卡死。真按 ⌘Q 走事件分发，不在主队列任务里，没问题。所以：超时（3 秒）用 run loop 计时器而不是 Task 兜底；`AppUpdater` 安装更新后的 `terminate` 改成 `RunLoop.main.perform` 里调；smoke 用 `NSApp.postEvent` 发真的 ⌘Q 事件。
- 测试：`QuitFlushTests` 5 条（正文 + 未提交标题、想法、慢写入时等已发出的保存、高亮面板关面板后的保存、没有挂起时立即返回）；`make smoke-quit` 往真实正文编辑器里打一句、立即发 ⌘Q，进程退出后用 sqlite3 查库。

**N3-01 本文笔记抽屉**
- 阅读页顶栏「本文笔记」按钮（`highlighter`，macOS 11 起有），点开后抽屉与正文栏并排（宽 300pt，自带 52pt 顶栏「本文笔记 · N」和关闭），正文栏让出位置、不盖住正文。
- `ArticleNotesStore`（新）：本文摘录按文中先后排（段落顺序 + 段内偏移，段落定位不到的排最后再按创建时间）；`missingHighlightIds` 里的标红「找不到原句」，点它提示「原文已变更，找不到这段了」。点一条：正文滚到高亮（脉冲），这一条展开编辑——4 色、我的想法（停顿 500ms 自动保存，换一条 / 换文章 / 关抽屉时立即存，外面重读不冲掉正在写的）、已关联卡片胶囊（点开 / × 解除）、删除（§4.5 分级，纯高亮可撤销）。
- 数据流：`ReaderStore.open` → `articleChanged` 立即清空（不显示上一篇的）；每次画完高亮（打开、摘录增删改、抓全文重载）→ `highlightsDrawn` 带上找不到的 id，抽屉开着就重读。关着时不查询。
- 空状态：「选中打动你的句子，高亮或写下一句回应。」（与 §4.6「从没摘录过」同一句式）。
- 测试：`ArticleNotesStoreTests` 6 条；smoke-p3 5 项（条目 / 排序 / 找不到、正文栏真的让出 301pt、点击滚到高亮且在视口内、找不到时提示、抽屉里改想法和换色落库并重画、换文章跟着换）。

**N3-02 双语摘录联动**
- 划选原文（对照 / 只看译文模式下可见的原文）：`quoteTranslated` 自动带上**覆盖到的段落的整段译文**（多段按先后用空格拼）；选区本身拖过了这几段的译文时，用选中的那部分。只看原文模式下不带（译文隐藏）。
- 划选译文：`quoteText` 自动带上**起止段落的整段原文**（偏移是整段，前后缀照常），之后按普通摘录锚定、画回、抓全文后重新定位。段落没有原文文字时退回旧行为（只存译文）。
- 只能按段对齐：没有句子级的原文↔译文对应（切段和译文缓存键都不能动），所以「对应的另一侧」一律取整段。
- **译文侧行内高亮：做了**（代价可控，约 120 行 JS）。`setHighlights` 的每项带上 `quoteTranslated`，在摘录所在段落的已译节点里找这段文字，找到就包 `<mark class="verso-hl-zh">`（复用 `buildText` / `paintHighlights`，多段译文拼接映射）；找不到不画、也不算「找不到原句」。译文整段重写（流式、重试、重新翻译）后 `apply()` 对涉及的段落补画。显示规则（CSS）：**只看译文模式下上色、可点**（原文看不见时高亮跟着译文走）；对照模式下透明、不可点、不显示想法圆点（避免原文、整段译文两处同时上色）；只有译文的旧摘录（`verso-hl-solo`）任何模式都显示。`scrollToHighlight` 在只看译文模式下优先滚到译文侧。
- 没改 `segmenter.ts`、译文缓存键、存储结构；Swift 侧只给 `HighlightAnchor` / `ReaderBridge.Highlight` 加了 `quoteTranslated`。
- 测试：Vitest +5（划原文带整段译文 / 跨段 / 无译文 / 原文模式；划译文带整段原文并两侧画回；译文重写后补画、新译文没有这句不画、清空后 DOM 还原；solo；点译文侧高亮与跳转），改写 2 条 N1-02 的旧断言（选区只在译文里 / LI 带译文时，现在会带上另一侧）；Swift `BilingualExcerptTests` 2 条；smoke-p3 3 项（往页面塞假译文，不写库）。

**N3-03 Markdown 导出**
- 渲染（`VersoModels/CardMarkdown.swift`，纯函数）+ 写文件（`VersoStorage/NoteExporter.swift`，经 `NoteService` 读，只抛 `VersoError`）；界面部分 `VersoApp/System/MarkdownExport.swift`。
- 文件格式：
  ```
  ---
  title: "标题"
  aliases: ["标题"]        # 只在文件名与标题不同时
  created: 2026-12-15T10:30:00+08:00
  updated: …
  excerpts: 2
  source: Verso
  ---

  正文（[[双链]] 保留）

  ## 摘录

  > 原文
  >
  > 译文

  想法

  — [文章标题](原文链接) · 订阅源 · 摘录日期
  ```
- **文件名处理**：文件名 = 卡片标题。`/ \ : * ? " < > | # ^` 换成外形相近的全角字符（`／ ＼ ： ＊ ？ ＂ ＜ ＞ ｜ ＃ ＾`；前几个文件系统 / Windows 同步不能用，`# ^ |` 在 Obsidian 链接里有特殊含义），换行和控制字符换成空格，开头的 `.`（隐藏文件）和结尾的 `.` 换成全角点，超过 240 字节截断；换完以后撞名（含只差大小写——APFS 默认不区分大小写）的，按创建先后，后建的加「 (2)」「 (3)」。**链接不失效**：正文里指向这类卡片的 `[[原标题]]` 改写成 `[[文件名|原标题]]`（Obsidian 别名写法：跳到文件、显示原标题），frontmatter 的 `aliases` 放原标题；文件名与标题相同的卡片链接原样不动。悬空链接按同样规则换字符。代码块、行内代码里的 `[[ ]]` 不动。卡片标题本来就不能含 `[ ]`。单张导出与全库导出用同一套文件名（按全部卡片分配），单张导出文件里的双链和全库导出的文件对得上。
- 单张：卡片顶栏删除按钮左边「导出 Markdown…」（`square.and.arrow.up`），保存面板默认 `<文件名>.md`。全库：文件菜单「导出全部卡片为 Markdown…」，保存面板给一个新文件夹名（默认「Verso 卡片 2026-12-15」），每张卡片一个 `.md` 写进去；文件夹已存在时面板先问替换，写入时同名文件覆盖、别的文件不动。导出前先存正在编辑的正文和标题。
- 测试：`NoteExportTests` 7 条（文件名规则、撞名、双链改写含代码、单张完整输出、空卡片、全库导出后每个双链都有对应文件且单张文件名一致、ISO 时间）；smoke-p3 2 项（`VERSO_SMOKE_MD_DIR` 绕过保存面板；往真实编辑器打字后立即导出，内容里有还没存的那句）。

**自行决定的事**
- 抽屉不记住开关状态（每次启动关着）；展开的那一条不提供「关联卡片 / 写成卡片」（点正文里的高亮有）；「找不到原句」用红色小字加图标。
- 双语联动按整段取另一侧（见上）；对照模式下译文侧高亮不上色。
- 导出的 frontmatter 字段：`title`、`aliases`（按需）、`created`、`updated`（带时区 ISO 8601）、`excerpts`、`source: Verso`；不导出卡片 id。出处链接里的空格、括号做百分号编码。全库导出写进新文件夹，而不是直接写进用户选的已有文件夹（避免覆盖 Obsidian 仓库里同名笔记）。
- `AppUpdater` 安装更新后的退出改到任务外面调用（为了 ⌘Q 修复，见上）。

**没能在真实界面里确认的（需要手动点一次）**
- 真手按 ⌘Q（smoke 用 `postEvent` 发同样的事件）；退出时系统注销 / 关机的路径。
- 抽屉里鼠标点行、在想法框里用中文输入法；抽屉打开时窗口很窄的表现；抽屉的深色模式。
- 鼠标真的划选译文（smoke 用 JS 造选区，译文是塞进页面的假译文，不是真实翻译流）；真实流式翻译过程中译文侧高亮的补画（Vitest 覆盖了 `applyBlock` 重写）。
- 导出 Markdown 的保存面板（单张 / 文件夹）本身没弹过；导出的文件没有真的放进 Obsidian 打开（链接规则按 Obsidian 的文件名解析和 `[[文件|别名]]` 语法写，测试模拟了「每个链接目标都有同名文件」）。
- 顶栏「导出 Markdown」按钮只在截图里看过（SwiftUI 按钮在无障碍树里取不到，没做程序化检查）。

**坑**
- `URL.path()` 默认返回百分号编码的路径：工作树路径里有中文（`RSS阅读器`），`FileManager.contentsOfDirectory(atPath: url.path())` 找不到目录。要写 `path(percentEncoded: false)`。
- 在主队列任务里同步 `NSApp.terminate` + `.terminateLater` 会卡死（见上）。

## Phase 2 / 3 Gemini 审查修复（2026-12-15）

审查原文：`.local/gemini/P2-review.md`（卡片盒，15 条）、`.local/gemini/P3-review.md`（抽屉、双语摘录、导出，13 条 + 3 条「不确定」）。逐条对照代码核实后处理。提交：`N2-fix`（Phase 2）、`N3-fix`（Phase 3 与本节）。

**自查**：`make build`、`make test`（VersoAppTests 72 条，VersoStorageTests 83 条）、`make test-js`（40 条）全过；`make smoke-cards`（17 项）、`smoke-quit`、`smoke-notes`（9 项）、`smoke-p3`（10 项）、`make smoke` 都在 `.local/work.db` 上跑通过。
`smoke-notes`「跳回原文没有滚到高亮处（y=0）」、`smoke-p3`「点抽屉里的摘录没有滚到高亮处」「造不出选区」在后台窗口被挡住时时过时不过（坑 30 同类），重跑能过；改动前的代码（`cac504b`）同样的几率出现同样的失败。`smoke-translate` 这次两项「译文显示」失败（`opacity:…:0`，淡入停在第一帧，坑 30），改动前的代码在同一环境下也一样失败，与本次改动无关。

**Phase 2（N2-fix）**
- #1 已修过（Phase 3）。核对：标题框每次按键就写 `titleDraft`，`hasPendingSaves` 含「标题改了没提交」，所以焦点还在标题框时 ⌘Q 也会等提交（`QuitFlushTests` 有「正文 + 未提交标题」）；关主窗口走 `applicationShouldTerminateAfterLastWindowClosed` → 同一条退出路径。没再改。标题框里输入法还在组字时按 ⌘Q，没上屏的字不算（与正文一致）。
- #2 修了：`completionEdit` 在光标不在 `[[` 之后 / 超出正文时返回 nil；异步「新建卡片并链接」回来后核对编辑器还在窗口里、没在组字、光标前仍是同一个 `[[词`，否则不替换。
- #3 修了：离开卡片时把排队的正文当场从共用的 `cardSaver` 取走（下一张卡片的编辑不会顶掉它）；改名和正文合成一次保存（改名失败时正文按原标题再存）；多次离开串成一条链，`loadCardDetail` 在有离开中的保存时先等它写完再读下一张（改名会改写别的卡片里的 `[[旧标题]]`）。`flushCardEdits` 先提交标题（连同正文）再 flush，不再存两次。
- #4 修了：所有卡片写入排成一队（`cardWriteTail`），自动保存的标题在轮到写库时才取，旧请求晚回来不会把「已存」的标题、正文改回去；同一标题正在提交时再次提交只等那次结果；标题回车先等提交完，成功才进正文（撞名时焦点留在标题上）。
- #5 修了：`textDidChange` 在组字中不同步草稿、不排自动保存（上屏 / 取消组字时还会再来一次）；`doCommandBy` 组字时一个键也不拦；组字时正文占位文字隐藏（草稿还是空的）。
- #6 修了：`[[ ]]` 正则改为不跨行（`[^\[\]\v]`，`CardLinkSyntax.linkRegex()`，存储层出链、改名同步、反链片段、预览共用）；预览跳过行内代码（`CardLinkSyntax.codeSpans`，按 CommonMark 配对反引号，配不上的按普通文字）。存储层出链仍会把代码里的 `[[ ]]` 算作链接（审查没提，行为没变）。
- #7 修了：编辑器设 `font` / `textColor`，`updateNSView` 整段换文字后重刷样式；焦点去了别的输入框（标题、搜索框）时补全收起（点补全列表本身不算，避免点行时先被收起）；补全浮层 x 钳在编辑器宽度内。
- #8 修了：⇧⌘N / ⌘S / ⌘E 的自动重复（`isARepeat`）吞掉但不执行。
- #9 修了：「新建卡片并链接」按全部卡片（含当前这张、不受 6 条限制）判断有没有同名；候选里同名的排第一；补全期间候选变少时选中行收回范围，回车不会误触发「新建」。
- #10 修了：点指向已删卡片的双链：提示「这张卡片已经删除了」并重读当前卡片（链接变悬空），不再白屏；存在与否问库，不看可能过期的列表；返回时跳过和当前相同的那张。
- #11 修了 1、2：切预览成功后才记偏好；等待提交 / 存正文期间换了卡片就不切。**跳过 3**：`showCard` 先改模式再加载新卡片，加载期间旧卡片会短暂换成另一种模式显示，不改数据（旧卡片已离开、编辑回调不再生效）；要消掉得把模式和详情一起原子切换，改动面大于收益。
- #12 修了：删卡前只作废排队的保存，删成功才清 `editingCardId`；删除失败时编辑照常，作废的正文重新排上。
- #13 不属实：`undo()` 只在摘录分段里用返回的 id 选中（Phase 1 界面层 #5 已修），卡片分段撤销不改选中。
- #14 修了：保存过后再改正文、改标题，「已自动保存」变回「正在编辑」。
- #15 修了（审查标「不确定」）：`MarkdownInlineText` 去掉只比较 `source` 的 `Equatable`，与同文件其他读环境的视图一致；是否真会漏刷新没能确认，改动代价很小。
- 测试：`CardReviewFixTests` 11 条、`CardLinkSyntaxReviewTests` 3 条；`FakeNoteService` 加 `failDeletes`。

**Phase 3（N3-fix）**
- #1 修了：划原文时，只有覆盖到的每个已译段落都出现在选区的译文里，才用选中的那部分译文，否则取整段译文（对照模式下 b0 原文拖到 b1 原文不再丢 b1 的译文）。Vitest +1。
- #2 **跳过**：现象属实（同一段的多条摘录在译文侧都对应整段译文，`<mark>` 嵌套，只看译文模式下只能点到最里层、颜色叠深），但这与原文侧重叠高亮是同一行为，建议的「一次性 paintHighlights」同样产生嵌套，解决不了；要真正解决得做「点到重叠高亮时选哪一条」的交互。对照模式下译文侧不上色、不可点，不受影响；每一条都能从抽屉 / 笔记页打开。
- #3 修了：抽屉排序第一位是「找不到原句」，一律排最后。`ArticleNotesStoreTests` +1。
- #4 修了：有想法正在写库时改回原值不算「删回」，照样排保存。同样的写法在 `NotesStore.noteEdited`、`ReaderNotesStore.highlightNoteEdited` 也有，一并改（后者用新加的 `Debouncer.isRunning`）。`ArticleNotesStoreTests` +1（改前最后库里是「新」）。
- #5 修了：单张 / 全库导出前调 `AppStore.flushBeforeQuit()`——卡片正文和标题、三处想法，排队的存掉并等已发出的保存（含离开卡片时的）写完。
- #6 修了：围栏按 CommonMark（≤3 空格缩进、≥3 个 ` 或 ~、` 围栏的 info 不含 `、收尾行同字符且不短于开头、后面只有空白）；行内代码改用 `CardLinkSyntax.replacingLinks`（与预览同一套配对规则），按段落（空行分隔）处理，代码可以跨行；CRLF 正文按 `\n` 切、`\r` 原样保留（原来 `split` 切不开 `\r\n`，整篇当成一行）。
- #7 前提不成立（译文按段整段到达，没有逐 chunk 的部分 HTML，每段只在 pending → done 时 apply 一次），但 pending / failed 的变化也会全篇重画：改为只在新旧状态有一边是 done 时重画。
- #8 修了：整串对不上时，逐段画出整段都出现在摘录译文里的那几段（存的时候中间某段还没译）。Vitest +1。
- #9 1 修了：保存面板返回的名字不是 .md、补上 .md 后撞上已有文件时不写，提示换名（面板只对它返回的名字问过替换）。2 的「0 张卡片」修了：不弹面板、不建空文件夹，直接提示。**跳过** 2 的「选中同名普通文件并替换」：`createDirectory` 失败、提示「建不了导出文件夹」，不丢数据；替用户删掉那个文件风险更大。
- #10 修了：先截断再处理首尾的点（换全角点后再确认不超长）；YAML 字符串转义 `\r`、其余控制字符、U+007F、U+2028 / U+2029（`\uXXXX`）。
- #11 修了：想法保存完成时这条已不在当前文章的列表里（换了文章），不再重画别的文章的高亮。
- #12 修了：点击处理里对照模式下的译文侧高亮（非 solo）直接忽略；改写原 Vitest：对照模式点击不发，只看译文模式点击才发。
- #13 修了：出处标题的换行折成空格，全是空白时写「未命名文章」。
- 「不确定」1 不属实：`Debouncer.schedule` 的定时任务在调 `flush()` 前已经 `self.task = nil`，`flush()` 取消不到自己。
- 「不确定」2 不属实：`CardLinkSyntax.key` 只折叠 ASCII，`Élan` / `élan` 是两个键，`byKey` 不会互相覆盖（`NoteExportTests` 的撞名用例正是这两个）。
- 「不确定」3 跳过：App 目标默认主线程隔离（坑 16），`QuitReply` 已在主线程隔离里，编译无告警；`send()` 只回复一次，计时器到点时 `sent` 为真什么也不做，而回复 true 后进程随即退出。
- 测试：`NoteExportReviewTests` 6 条（VersoStorageTests）、`ArticleNotesStoreTests` +2、Vitest +2（改 1）。

**没能在真实界面里确认的**
- 中文输入法在正文编辑器里组字（草稿不同步、占位隐藏、按键不拦）——逻辑按 `hasMarkedText()` 判断，smoke 没有输入法。
- 补全「失焦收起」只在焦点去了别的输入框时收起：鼠标点补全列表的行时第一响应者会不会变（会的话这里不收起，点行照常插入）没有真点过；浮层贴右边的钳制只在代码里算过。
- 异步「新建卡片并链接」期间移动光标 / 换卡片不再替换：编辑器若在两张卡片间复用、且新卡片同一位置恰好是同一个 `[[词`，仍会插入（极端情况）。
- 改名同步改写本卡正文后编辑器字体：设了 `font` / `textColor` 并重刷，没截图对比。
- 保存面板输入 `.txt` 后缀时 `NSSavePanel` 的实际返回（按 `allowedContentTypes` 可能已自动补 `.md`，这里的判断只是兜底）。
- `smoke-translate` 在本机后台环境下改动前后都过不了两项「译文显示」（坑 30），需要窗口可见时再跑一次。

## N2-01 补充：卡片标题可不填（2026-12-15）

**自查**：`make build`、`make test`（VersoAppTests 92 条，其中新增 `CardTitleRuleTests` 7 条、`CardTitleFlowTests` 9 条；其余目标不变）、`make test-js`（40 条）全过；`smoke-cards`（18 项，改 2 项、加 1 项）、`smoke-notes`（9 项）在工作树的 `.local/work.db` 上通过。跑 smoke 时用户的开发版（`local.verso.reader.dev`）开着，为了不和它抢同一个 Bundle ID（坑 37），把 `make app` 组装出的包拷到 `build/smoke-app/`、Bundle ID 改成 `local.verso.reader.smoketest`、ad-hoc 重签，带 `VERSO_NO_KEYCHAIN=1` 和 Makefile 里同样的环境变量直接执行；代码和 Makefile 目标是同一套。

**规则**（`VersoModels/CardTitle.swift`，纯函数）
- `derive(fromBody:)`：截到第一个 `。！？!?；;` 或换行（不要句末标点）→ `[[T]]` 换成 `T`、去掉其余 `[ ]` → 去掉行首 Markdown 标记 → 连续空白合成一个空格、去首尾空白 → 超过 40 个字符截断加 `…` → 空串返回 nil。
- `isAuto(_:body:)`：标题是「未命名卡片」/「未命名卡片 N」，或标题本身 / 去掉末尾「 N」后等于 `derive(body)`。
- `numbered(base, n)`：n = 1 是 base，之后「base 2」「base 3」。`NotesStore.withUniqueTitle` 用它逐个试、撞名（DUPLICATE）就试下一个，新建空白卡片的「未命名卡片 N」、写成卡片时派生的标题、跟着正文走的标题共用；`withCardTitle` 是「填了标题就用（撞名照常报错），没填就按正文派生 + 唯一」。

**写成卡片面板**：标签「卡片标题（可不填）」，占位「不填就取正文第一句」；按钮不再因标题为空置灰；「已有同名卡片 · 打开它」只在自己填了标题时出现。三个 store 入口（`ReaderNotesStore.writeCard`、`writeCardFromHighlight`、`NotesStore.writeCard(from:)`）都走 `withCardTitle`，关联选择器最后一行照旧把搜索词带成标题。

**卡片编辑器**
- 卡片写入队列里的标题从「写库时取的字符串」改成「写库时取的计划」`TitlePlan`：`.fixed(标题)`、`.follow`、`.derive`。`.follow` 在轮到写库时读库里这张卡片（上一次存的标题和正文），`isAuto` 为真就按新正文派生（唯一），否则用库里的标题；`.derive` 直接派生。仍是同一条串行队列，没有另起保存。
- 存正文（停顿 / 失焦 / ⌘S / 离开卡片 / 退出前）：这次打开后没在标题框里打过字（`titleTouched` 为假）→ `.follow`，否则 → `.fixed(已确认的标题)`（与原来相同）。标题框没动过时，存完把 `titleDraft` 换成库里的新标题。
- 提交标题时标题框为空 → `.derive`（不报「标题不能为空」），成功后标题框显示派生出的标题、`titleTouched` 复位，之后又跟着正文走。离开卡片时清空了没提交的标题也按 `.derive` 存。
- 新建空白卡片：光标放在正文（`FocusTarget.titleAll` 和标题框的焦点请求删掉了）；标题框占位「不填就取正文第一句」。

**自行决定的细节**
- 「这次没动过标题框」= 这张卡片这次打开后 `titleEdited` 收到过与草稿不同的文字；换卡片、清空标题提交成功后复位。打过字又改回原样也算动过（这次编辑期间不跟）。
- `isAuto` 用库里（上一次保存）的标题和正文判断，不用界面状态：离开卡片后才写库的保存、慢写入期间排队的保存也一样判断。代价是每次跟着正文走的保存多读一次这张卡片。
- `isAuto` 除了「去掉 ` N` 后相等」也认「标题本身相等」（正文第一句本身以「 数字」结尾时，如「第 2」）。比较不折叠大小写；「 N」前必须是一个空格。
- 第一句处理完是空的（正文开头的空行、只有 `#` 的行、`。。。`）就取下一句，而不是直接返回 nil。
- 行首标记：`#`（任意个）和 `>` 后面空格可有可无，`- * +`、`1.`、`1)` 后面要有空格（`-5 度`、`1.5 倍` 不动）；可以叠着出现（`> - 列表`）；任务列表 `- [ ] 待办` 去掉括号后得到「待办」。行内的 `**` 等强调标记不处理。
- 截断：保留前 40 个字符、去掉末尾空格后加 `…`（所以派生标题最长 41 个字符，加编号后更长）。
- 写成卡片面板打开时，标题为空仍先把焦点放在标题框（回车进正文），没改。
- 手动起了「苹果 2」这样的标题、正文第一句恰好是「苹果」时，按规则会被当成自动标题、跟着正文走（规则无状态，不加列）。
- 撞名编号最多试到 500。

**没能验证的**
- 中文输入法在卡片标题框、写成卡片面板里组字；鼠标真的点标题框、清空（smoke 用 `makeFirstResponder` + 字段编辑器 `insertText` + 回车事件）。
- 写成卡片面板（三个入口）本身的界面：标签、占位、空标题时按钮可点只在代码里改了，smoke 直接调 store 方法，没有打开面板截图。
- 跟着正文走时会频繁改名（每次停顿保存、第一句变了就改），别的卡片里指向它的 `[[旧标题]]` 跟着同步改写；在大库上的耗时没量。

## N4-01 / N4-02 笔记页改版与思维链连读（2026-12-15）

**自查**：`make build`、`make test`（VersoAppTests 106 条，新增 `CardChainTests` 8 条、`ChainStoreTests` 6 条；VersoStorageTests 86 条，`NoteServiceTests` +3）、`make test-js`（40 条）全过；`smoke-chain`（新增，7 项）、`smoke-cards`（18 项）、`smoke-notes`（9 项）在工作树的 `.local/work.db` 上通过。用户的开发版开着，smoke 照上次的办法：`make app` 组装出的包拷到 `build/smoke-app/`、Bundle ID 改成 `local.verso.reader.smoketest`、ad-hoc 重签，带 `VERSO_NO_KEYCHAIN=1` 和 Makefile 里同样的环境变量直接执行。截图 `build/smoke-chain-{card,card-edit,chain,inbox,card-dark,chain-dark,inbox-dark}.png`，已拷到主仓库 `docs/design/notes/previews/impl-*.png` 与改版稿对照。设计方案新增 §4.8，§4.3 的「反向链接」改为「被引用」。

**N4-01 视觉改版**（改版稿 NotesV2.dc.html，`Views/Notes/NoteTypography.swift` 收排版与配色）
- 卡片标题、正文、引文用衬线体：Charter + 宋体（Songti SC）级联，与阅读页的衬线选项一致；居中 620pt 窄栏（待整理详情 600pt），正文 17pt、行高约 1.8。
- 编辑 / 预览不跳：编辑器（NSTextView）用同一字体对象和行距、零内边距、去掉输入框外框，固定行高；预览段距 = 编辑器里一个空行的高度。smoke 截图对比两态第一段、第二段的位置差 1–2pt（基线，中文字体回退造成）。
- 中栏：浅灰底、无分隔线、选中行白底圆角细边；卡片行衬线粗体标题、摘要 `[[T]]` → T（截断留下的半个 `[[` 也去掉）、只列不为零的「N 条摘录」「链接 N」、日期靠右；摘录行引文衬线 + 2pt 竖线、来源左日期右。搜索框换成稿子的灰底无边框（聚焦时强调色描边）。
- 摘录统一为 `ExcerptQuote`：竖线 + 衬线引文 + 灰色译文（无标记）+ 想法 + 最下面的来源与日期（点击跳回原文）。卡片底部原来的「译文」展开按钮、「跳回原文」「解除关联」按钮去掉：译文直接显示，来源行就是跳回原文，「解除关联」悬停时出现在来源行右侧。
- 待整理详情：大号衬线引文、4 个 14pt 小色点、「我的想法」无边框直接书写 + 细线 + 右上「已保存」、没有关联卡片时一行浅灰字。顶栏「写成卡片」「标为已整理」去掉图标（稿子没有）。
- 卡片底部「摘录 · N」「被引用 · N」（原「反向链接」）；被引用一行里标题和句子连写，句子里的 `[[ ]]` 显示成纯文字。
- 代码里没有找到「〔译〕」字样（任务说明里提到的旧样式），译文按新样式直接显示。

**N4-02 思维链连读**
- 纯函数 `VersoModels/CardChain.swift`：`links(of:)`（按正文顺序取出链，代码之外、能解析到卡片的；复用 `CardMarkdown.rewriteLinksOutsideCode`——从原 `rewriteLinks` 抽出的围栏 / 行内代码判断，导出行为不变）、`start` / `more`（深度优先、出栈时才算读到、读过的跳过）、`shortName`。
- `NoteService` 新增 `allCards()`、`cards(ids:)`；`LiveNoteService`、`FakeNoteService` 实现。
- `NotesStore+Chain.swift`：读完卡片详情后算提示条（`chainPreview`，要能展开出 ≥1 张别的卡片）；`openChain()` 先存正在编辑的标题和正文再展开；`continueChain()`；`exitChain()`；`openChainLink()` 退出连读、按普通方式打开（起点进返回栈）。换卡片、换分段、`showCard` 都关掉连读页；连读页开着时 ⌘E 不可用（下面那张卡片看不见）。
- 视图 `CardChainView.swift`：提示条、顶栏、路线（`ScrollViewReader` 点击滚动，按各卡片在滚动区里的位置算「当前读到的那张」）、长文、分隔线、「还有 N 张没展开 · 继续展开 ↓」。

**自己决定的事**（稿子没覆盖或说明有两种读法的）
- 「最多 4 层」= 离起点最多 4 跳（起点第 0 层，最多 5 层卡片）；「最多 12 张」含起点。
- 提示条和顶栏的 N = 从起点能连读的全部张数（含起点和还没展开的），所以第一批之后写「12 / 15」，末尾「还有 3 张没展开」。
- 继续展开：再展开 12 张，层数上限再放宽 4 跳；先接上被层数截下的那支（深度优先里它们本来排在前面），再走栈里剩下的。
- 分隔线「经由『…』」写的是**链过来的那张**（深度优先的父卡片），不是序列里紧挨着的上一张：回溯后（A → B → C 之后回到 A 的下一个链接 D）写「经由 A」，因为 C 并不链到 D。直线链上两者一样。
- 提示条只在预览态显示（编辑时不出现）；简短名称取标题第一个分句、超过 8 个字截断（稿子里的「复述 / 回忆」是人工缩写，没法自动得到）。
- 提示条和路线的圆点用灰色（任务要求只有「连读 →」用强调色），路线里当前那张用强调色。
- 连读页 Esc = 退出连读；连读页只显示每张的第一条摘录，来源行写「文章标题 · 另有 N 条摘录」，只有一条时写「文章 · 订阅源 · 日期」。
- 连读页内容是打开时的快照：打开期间别处改了卡片不刷新（退出再进即可）。

**坑**
- **系统衬线（New York）打底 + 宋体级联时，CoreText 给中文标点加半个字宽**（17pt 的「，」宽 25.5，宋体本身 17），标题「工具，　不是」空得很开；换 Charter 打底就正常。
- **NSTextView 会按回退字体撑高行**：含中文的行用宋体的行高（17pt 时 24），SwiftUI `Text` 只按主字体算（21），编辑 / 预览对不齐。编辑器用固定行高（`minimumLineHeight = maximumLineHeight = ceil(ascender − descender + leading)`）。
- **SwiftUI 会拿别的宽度试探着调 `sizeThatFits`**：`CardTextView.height(forWidth:)` 改了文本容器宽度后不放回去，正文就按试探的宽度（实测 322pt）折行、框却是 602pt 宽，下面的「摘录」标题被正文压住。原来有 9pt 内边距时也有同样的隐患。现在量完把容器宽度放回当前宽度，smoke-chain 核对容器宽 = 框宽、框高 = 内容高。

**没能验证的**
- 鼠标真的点提示条、路线、连读页里的双链和「继续展开」（smoke 调 store 方法；路线点击后的滚动、滚动时「当前读到的那张」的高亮没有在真实界面里看过）。
- 中文输入法在无边框的「我的想法」和正文编辑器里组字。
- 悬停才出现的「解除关联」（后台截图看不到悬停态）。
- smoke-cards 的一张截图（`completion`）里卡片列表第一行画成了摘录行，像是 `cacheDisplay` 留下的旧画面（分段刚切换）；状态检查都过了，没在真实窗口里复现。
- macOS 14 上的字体效果（本机 macOS 27）：Charter、Songti SC 在 14 上都自带，但中文标点间距问题只在本机验证过。

## N4 Gemini 审查修复（2026-12-15）

审查原文：`.local/gemini/N4-review.md`（N4-01 / N4-02，12 条）。逐条对照代码核实，界面上的几条在 smoke 里实测后再定。提交：`N4-fix`。

**自查**：`make build`、`make test`（VersoAppTests 120 条，新增 `ChainReviewFixTests` 14 条；其余目标不变）、`make test-js`（40 条）全过；`smoke-chain`（11 项，新增 4 项）、`smoke-cards`（18 项）、`smoke-notes`（9 项）在工作树的 `.local/work.db` 上通过。用户的开发版开着，smoke 照上次的办法：`make app` 的包拷到 `build/smoke-app/`、Bundle ID 改成 `local.verso.reader.smoketest`、ad-hoc 重签，带 `VERSO_NO_KEYCHAIN=1` 和 Makefile 里同样的环境变量直接执行，跑完删掉拷贝。

- #1 属实（部分）：`TextEditor` 加 `.fixedSize` 并没有锁死在两行，但 smoke 实测 8 行想法时框高 238、文字高 262——`TextEditor` 按宋体的回退行高排字、按别的行高算理想高度，最后一行被藏进框内滚动（还关了滚动条）。组字也实测属实：`setMarkedText` 后草稿仍是空的，占位文字和拼音叠在一起。改为与卡片正文同一个 `CardTextView`（`ThoughtTextEditor`，最少两行高、随内容长高、固定行高、组字时不同步草稿），占位文字看 `NotesStore.showsNotePlaceholder`（草稿空且不在组字）。另外实测 **`NSTextView.setMarkedText` 不发 `textDidChange`**，Phase 2 #5 的「组字时正文占位隐藏」只靠 `textDidChange` 判断，其实不生效：`CardTextView` 改为在 `setMarkedText` / `unmarkText` 里回调组字状态，卡片正文和「我的想法」共用。smoke-chain 加两项：8 行时框高 = 文字高；组字时占位隐藏。
- #2 修了：`openChain` 入口记序号（`chainOpenSeq`），回来时核对；关连读页统一走 `exitChain()`（退出、换卡片、换分段、`showCard`、连读里点双链）并让序号 +1，在途的打开和「继续展开」作废；连点两次以最后一次为准。
- #3 属实，修了。实测（`.local/work.db` 副本上另造约 2 KB 的卡片，每张 3 个链接、含代码块）：读全部卡片 500 张 4 ms、3000 张 23 ms；**解析全部正文 500 张约 0.12 秒、3000 张 0.7–1.1 秒**（debug 和 release 差不多，正则和代码判断是大头），原来每次切卡片、每次自动保存后都在主线程上做一遍。改为：当前卡片正文里没有 `[[` 时不读全部卡片（大多数卡片）；解析放到 `CardChainIndex`（VersoModels 里的 actor，不占主线程），按正文缓存每张卡片解析出的标题键，正文没变不再解析，标题键到 id 每次现查（改名不用重新解析）。缓存后 500 张 3 ms、3000 张 17 ms（只在第一次全部解析）。没有改成按需取正文：总张数要数到全部可达的卡片，按需取在连成一片的库上同样要读全部。
- #4 属实，修了：标题框改为 `TextField(axis: .vertical)`，长标题和预览一样折行；回车照常提交（smoke-cards 的回车用例照过），粘贴进来的换行换成空格。`TextField` 不认 `lineSpacing`，多出的每一行比预览矮约 2pt（32pt 标题的行距），smoke-chain 新增一项按这个容差核对：短标题 39 / 39，三行标题 117 / 121。原来三行标题切编辑会塌成一行（差 82pt）。
- #5 1 属实，修了：「当前读到的那张」抽成 `ChainScrollSpy`：滚到底（或整篇不用滚）时末尾几张顶不到顶部，点过的那张还在视口里就是它，否则是最后一张；从底部往上滚开时忘掉点过的那张。2 的「窄窗口正文只剩 14pt」已不成立：窗口最小 1000pt、连读时中栏收起（`50188ff`），侧栏最宽 360 时正文仍有约 290pt，不再改。2 的「滚动区不铺满」实测属实（窗口 1280 时滚动区只有 640 宽、右边空白滚不动）：内容外面加 `.frame(maxWidth: .infinity, alignment: .leading)`，smoke-chain 新增一项核对滚动区右边到窗口右侧 48pt 处。
- #6 修了：`isEditingCard` 加 `chain == nil`（连读页开着时 ⌘S 不可用，退出后恢复）。
- #7 修了：序号按实际取到的卡片连续编号，「继续展开」接在已有张数后面；`ChainReading.total` 减去展开时已被删掉的；起点卡片已经删了就不打开连读页。
- #8 不属实：App 目标设了默认主线程隔离（`Package.swift` 的 `.defaultIsolation(MainActor.self)`，坑 16），`NoteType` 和 `MarkdownStyle.card` 都在主线程隔离里，非主线程调用编译不过。
- #9 修了：「解除关联」加 `.allowsHitTesting(hovered)`；去掉 `.accessibilityHidden(!hovered)`，VoiceOver / 键盘用户随时可用。
- #10 修了：来源行不能跳转时也挂上提示（有提示才挂）；卡片里的摘录跳不回去时传 `unavailableHelp`。
- #11 修了：新增 `CardLinkSyntax.plainSnippet`：先同 `plainText`，再只去掉截断留下的半个链接（末尾没闭合的 `[[` 连同它后面那一个 `]`、开头没配对的 `]]` 连同它前面那一个 `[`，保留片段首尾的「…」）；卡片列表摘要和「被引用」的句子共用。代码里成对的 `[[ ]]` 不动。
- #12 不属实：`openChainLink` 先确认是卡片链接才关连读页，`openCardLink` 对卡片链接总是返回 true；`followLink` 在目标就是当前卡片时不进返回栈。补了一条测试。
- smoke-notes：「卡片分段没有选中卡片」三次里出现一次。原因是 `showCard` 读详情时，标为已整理 / 撤销触发的重读还在路上，把这次读详情顶掉、再读一次，`showCard` 返回时详情还没上屏；本次 #3 让没有 `[[` 的卡片不再等「读全部卡片」，`showCard` 返回得更快，更容易撞上。界面上详情随后就上屏，不是缺陷；smoke 改为等详情上屏再核对，之后连跑三次都过。

**没能验证的**
- 真的中文输入法：smoke 直接调 `setMarkedText` / `unmarkText`，系统输入法走的是同一个方法，但候选窗、取消组字（Esc）的实际调用顺序没在真实输入法下看过。
- 连读页「当前读到的那张」：规则有单元测试，真实界面里滚到底、点路线最后几张的高亮没有用鼠标点过（smoke 不滚动）。
- 标题框改成多行后：鼠标点、输入法组字、⌥↩（多行 `TextField` 的换行键，这里会被换成空格）没有在真实界面里试过；粘贴多行文字只在代码里处理了。
- 「解除关联」悬停态、VoiceOver 下的可达性没有实测。

## N5-01 / N5-02 分享为图片（2026-12-15）

**自查**：`make build`、`make test`（VersoAppTests 141 条，新增 `ShareContentTests` 15 条、`ShareStoreTests` 6 条；其余目标不变）、`make test-js`（40 条）全过；`smoke-share`（新增，7 项）、`smoke-cards`（18 项）、`smoke-chain`（11 项）、`smoke-notes`（9 项）在工作树的 `.local/work.db` 上通过。用户的开发版开着，smoke 照上次的办法：`make app` 的包拷到 `build/smoke-app/`、Bundle ID 改成 `local.verso.reader.smoketest`、ad-hoc 重签，带 `VERSO_NO_KEYCHAIN=1` 和 Makefile 里同样的环境变量直接执行，跑完删掉拷贝。导出的图和两种面板截图在 `build/smoke-share/`，已拷到主仓库 `docs/design/notes/previews/impl-share-*.png` 与设计稿对照。设计方案新增 §4.9。

**N5-01 单张分享**（摘录、卡片）
- 纯函数 `VersoModels/ShareImage.swift`：选项（`ShareLook` / `ShareSize` / `ShareToggle` / `ShareOptions`）、配色（照抄设计稿）、`ShareLayout`（每种内容有哪些样式和开关、默认尺寸、记住的样式在卡片上没有时退回纸张、尺寸说明、默认文件名）、`ShareContent`（摘录图 / 卡片图里放什么：想法为空时不放色线和想法、译文只在原文和译文都有且打开时放、出处的两种写法、卡片正文按 Markdown 块拍平，双链换成下划线标记，行内代码原样）。
- 视图 `Views/Share/ShareImageViews.swift`：540pt 宽、ImageRenderer 2× 输出 1080 像素。CSS 的 line-height 换成 SwiftUI 行距、上下各补半份；设计稿上下留白 `flex .7 : 1` 用一个按权重分剩余高度的 `Layout`（`WeightedColumn`）。
- 面板 `Views/Share/SharePanel.swift`（sheet，920 × 760）+ `Stores/ShareStore.swift`：预览就是导出的那张图（选项一改就重画，长图在框里滚动）；拷贝写 `public.png` + TIFF；存储用 NSSavePanel（挂在分享面板上）；共享先写临时文件再弹 NSSharingServicePicker。⌘C（拷贝按钮的快捷键）、Esc（关闭按钮的 cancelAction）。
- 入口：卡片顶栏（先存掉正在编辑的标题和正文，再从库里读一遍；`NotesStore+Share.swift`）、待整理 / 摘录详情顶栏（想法取还没存的草稿）、阅读页高亮面板右下「分享为图片」（收起面板，想法取面板里正在写的）。
- **同图标的处理**：卡片顶栏原有「导出 Markdown…」用的就是 `square.and.arrow.up`。分享照要求用 `square.and.arrow.up`，导出 Markdown 改成 `arrow.up.doc`（「导出成文件」，2019 年起就有，macOS 14 可用）。帮助文字不变。

**N5-02 连读分享**
- `ShareContent.chain`：每张「k / N」；下一张的 `via` 不是上一张时连接处写「承接自『via 的标题』」，否则「↓」；节选时正文超过 3 行的淡出（行数由调用方量：界面层用 TextKit 按图片里的字体和宽度量，`ShareMeasure`；测试传假的）；「写于 X 至 Y」跨年时两头补年份。
- `ChainSection` 多带 `viaId`、`createdAt`（只加字段，连读的展开、保存流程没动）。连读页顶栏右侧加分享按钮。N = 当前已经展开的张数（图片里的「k / N」也按这个数），要更多先「继续展开」。

**自己决定的事**（设计稿没覆盖的）
- 面板用 sheet（macOS 的模态面板）而不是稿子上的居中浮层加暗色遮罩：Esc、⌘C 只作用于面板，连读页自己的 Esc（退出连读）不会被一起触发。主窗口的提示条被面板挡住，面板开着时在面板底部也显示（「已拷贝图片」）。拷贝后面板不关，可以接着换样式再拷。
- 「我的想法」开关在想法为空时、「译文」开关在没有译文（或只划在译文上，译文就是主引文）时变灰不可点；卡片的「来源」开关控制附带摘录的出处行。
- 卡片图和连读图里附的摘录用原文（只划在译文上时用译文），不附译文。
- 摘录色：黄色照抄稿子（底 #F6E7A6），绿 / 蓝 / 粉按同样的明度关系配了底色、墨色和细线色。
- 固定尺寸（竖版、方形）装不下时依次把字号缩到 0.88 / 0.76 / 0.66 / 0.6，最后一档再限制行数（原文 8 行、想法 6 行、译文 3 行）；卡片缩到 0.66 还装不下就截掉底部。
- 卡片正文里的标题、列表、引用、代码块、表格：标题加粗略大，列表带圆点或序号，引用左边一条淡线，代码块等宽字浅底，表格按行写成文字，分隔线不画。普通 Markdown 链接只留文字（不加下划线）。
- 「写于 X 至 Y」只在跨年时写年份（按任务说明），同一年但不是今年的也不写；同一天只写一个日期。日期和「至」之间加空格（「11 月 20 日至 12 月 11 日」）。
- 默认文件名取前 20 个字，文件名不能用的字符换成全角（同导出 Markdown 的规则），空的叫「Verso.png」。
- 记住的偏好：单张的样式共用一个键（卡片上记着「摘录色」时退回纸张）、尺寸按摘录 / 卡片分开记；连读另记样式和「节选 / 全文」。开关不记。
- 节选的「前几行」= 3 行（稿子 max-height 86px = 15.5px × 1.85 × 3），淡出从 55% 处开始（照稿子）。

**坑**
- **自定义 `Shape`、`Layout`、`LayoutValueKey` 在 App 目标里要写 `nonisolated`**（默认主线程隔离，坑 16 的同类），否则「conformance crosses into main actor-isolated code」编译不过。
- **`ChainSection` 的成员初始化器按声明顺序传参**：新字段要加在最后并给默认值，已有的构造调用才不用改顺序。

**没能验证的**
- 真的粘进微信（只核对了剪贴板里同时有 `public.png` 和 TIFF、像素宽 1080）。
- 「存储…」「共享…」两个系统面板没有在 smoke 里弹出（要用户点）；smoke 直接调 `write(to:)` 写 PNG。
- 真实窗口里鼠标点选项、按钮的手感；⌘C / Esc 是 smoke 给分享面板窗口发合成的按键事件验证的。
- smoke 里的卡片都是同一天建的，连读图的副标题是「写于 12 月 15 日」；跨年等日期写法只有单元测试。
- macOS 14 上的效果（本机 macOS 27）：ImageRenderer、`Text.LineStyle` 下划线颜色都是 macOS 13 / 12 起的 API。

## N5 Gemini 审查修复（2026-12-15）

审查原文：`.local/gemini/N5-review.md`（N5-01 / N5-02，11 条）。逐条对照代码核实，能写单测的补在 `ShareReviewFixTests`（新增 8 条）和 `ShareContentTests`（新增 2 条）。提交：`N5-fix`。

**自查**：`make build`、`make test`（VersoAppTests 151 条，连跑 3 次都过）、`make test-js`（40 条）全过；`smoke-share`（新增 2 项，共 9 项）、`smoke-cards`、`smoke-chain`、`smoke-notes` 在工作树的 `.local/work.db` 上通过。用户的开发版开着，smoke 照上次的办法（`build/smoke-app/` 拷贝、Bundle ID `local.verso.reader.smoketest`、ad-hoc 重签、`VERSO_NO_KEYCHAIN=1`），跑完删掉拷贝。极端内容的 4 张图拷到主仓库 `docs/design/notes/previews/impl-share-overflow-*.png`。

- #1 #2 属实，修了。竖版 / 方形在原来四档（摘录五档）字号之后，最后一档（0.6）不再固定限行（原来摘录 8 / 3 / 6 行，方形仍装不下；卡片没有兜底），改为按剩余高度削平：引文、译文、想法（卡片的标题、正文、附带摘录的引文）标成可压缩，`WeightedColumn` 总高超出时按 `ShareLayout.shrink`（纯函数：矮的不动，高的削到同一上限，总高正好装下）给它们更矮的高度，出处、页脚、色线照原高。文字给矮了就只排得下的行数、末尾「…」（`ShareText(truncates:)` 不再 `fixedSize`）；卡片正文是多段，截到给的高度、底部 48pt 渐隐到底色（`OverflowFadeLayout`，只在真的截了时显示渐隐）。固定尺寸下出处上方的弹性留白至少 24pt × 字号缩放，刚好装满时出处不再贴着想法。smoke-share 新增两项：超长摘录 + 超长想法 + 打开译文、超长卡片（长标题、8 节正文、挂超长摘录），竖版和方形都导出，按像素核对底部 30pt 全是底色、页脚处有字（`SmokeShare.footerIntact`，单元测试也用它）。
  - 先试过用 `ViewThatFits` 做正文的「装得下原样 / 装不下截断」：**`ViewThatFits` 量子视图理想尺寸时宽度也不给**（文字排成一行，总被判为装得下），截断不生效；改成自定义 `Layout`。
- #3 属实，修了。1：`ShareContent.plain` 改为按行内 Markdown 解析取显示文字（与视图同一套选项），普通链接的 URL、`**`、反引号不再计入。2：`ShareMeasure.lines` 按段落样式扣掉与 `ShareParagraphView` 相同的缩进（列表层级 18pt、引用 14pt、列表符号宽 + 8pt、代码块内边距 20pt），标题用 1.12 倍粗体、代码块用等宽字量。3：容器宽度至少 1pt。测试：刚好排满一行的文字，作为列表项 / 引用 / 标题量出 2 行；带 200 字 URL 的短段落量出 1 行；嵌套 30 层时不会量成 1 行。
- #4 属实，修了：卡片分享入口记序号（`cardShareSeq`），存盘、读库回来后核对序号、仍在卡片分段、没进连读页、还是同一张；连点两次只有最后一次打开面板。FakeNoteService 加了「读单张卡片时停住」（`holdCardReads` / `releaseCardReads`），测试用 yield 循环等请求真的停住再换分段 / 再点一次，不靠睡眠。
- #5 部分属实，修了（代价很小）：存储面板挂在分享面板之上时分享面板的控件点不到，「图片被换掉」实际触发不了；但改为弹面板前先拍下 PNG、写进文件的就是这份，挂靠窗口优先取「存储…」按钮所在的窗口（`ShareAnchor` 的视图），没有再退回 `NSApp.keyWindow`。没有单测（`NSSavePanel` 要用户点）。
- #6 不改：`ChainShareCard` 只从连读页的 `ChainSection` 来，`viaTitle` 取自展开时读出的全部卡片标题表（经由的卡片一定在表里），卡片标题不会为空（空标题存成「未命名卡片」）；`createdAt` 总是库里的创建时间。两种情况都造不出来，不加防御。
- #7 不属实：实测 `ImageRenderer` 在 2× 下画 1080 × 308288 像素（200 张全文卡片）也能出图，没有 16384 像素的纹理上限（画在 CPU 位图上）。不加提示。
- #8 属实，修了：共享的临时文件每次写进 `Verso-share/<UUID>/文件名`，文件名不变；一小时前的子目录顺手删掉（`ShareStore.writeShareFile`，有单测）。
- #9 修了三处：1 `.tint` 按面板当前深浅色取强调色（原来写死浅色）；2 预览在 `geo.size` 为 0 时宽高至少 1pt、图片宽为 0 时不画；3 面板高度 `min(760, max(560, 屏幕可用高度 − 60))`（`SharePanel.height`，有单测），矮屏上底部按钮不再出屏。小屏上的实际观感没看过。
- #10 不属实：1 原文全是空白时存储层入库前就存成空串（`NoteRepository`，与只划在译文上一致），`isEmpty` 判断已经够；2 `CardMarkdown.baseName` 截断后会去首尾空白、把开头的 `.` 换成全角点。
- #11 属实，修了：`SmokeShare.fail()` 在 `exit(1)` 前先把「上次的样式 / 尺寸」偏好改回去（开发版的偏好）。

**没能验证的**
- 小屏（可用高度不足 760pt）上缩矮的分享面板没在真的小屏上看过，只有高度规则的单测。
- 深色模式下面板里开关的强调色只改了代码，没有截深色面板核对（smoke 截的是浅色）。
- 「存储…」挂到按钮所在窗口：系统保存面板没有在 smoke 里弹出（要用户点）。

## N6-01 标签（2026-12-15）

**自查**：`make build`、`make test`（VersoAppTests 175 条，新增 `CardTagSyntaxTests` 18 条、`CardTagStoreTests` 4 条、`ShareContentTests` +1；VersoStorageTests 88 条，`NoteServiceTests` +1、`NoteExportTests` +1；连跑 3 次都过）、`make test-js`（40 条）全过；`smoke-cards`（新增 5 项，共 23 项）、`smoke-chain`（11 项）、`smoke-notes`（9 项）在工作树的 `.local/work.db` 上通过。`smoke-share` 第 3 项「⌘C 写进剪贴板」本机这次后台环境下过不了：用 `main`（`14f6d12`，没有本次改动）的包在同一环境下一样失败，属环境问题；临时跳过这一项后其余 9 项全过（跳过只在本地改、已还原）。用户的开发版开着，smoke 照上次的办法：`make app` 的包拷到 `build/smoke-app/`、Bundle ID 改成 `local.verso.reader.smoketest.a9ff`（别的会话同时在用 `…smoketest.n6`）、ad-hoc 重签，带 `VERSO_NO_KEYCHAIN=1` 和 Makefile 里同样的环境变量直接执行，跑完删掉。截图 `build/smoke-cards-tags-{completion,preview,search}.png`，已拷到主仓库 `docs/design/notes/previews/impl-tags-*.png`。

**规则**（`VersoModels/CardTagSyntax.swift`，纯函数，存储层和界面层共用；设计方案 §4.10）
- `#` 前面是行首或空白（含全角空格），后面紧跟标签文字才算；`# 标题`、`##`、`C#`、`网址#锚点`、`读完#读书`、`\#` 都不算。
- 标签文字：字母（含中日韩文字）、数字、`_`、`-`、`/`；空白、标点（中英文）、符号、emoji 结束标签。`/` 分层级，末尾的 `/` 不算，`/` 开头的不算。
- 纯数字不算：至少要有一个字符不是十进制数字（含全角）也不是 `/`，所以 `#1`、`#2024`、`#2026/12`、`#１２` 不算，`#1984年`、`#v1`、`#2026-12` 算（同 Obsidian）。汉字「一」「三」虽然 Unicode 里有数值，不算数字（`#一` 是标签）。
- 围栏代码块、行内代码（规则同导出和预览：`CardMarkdown.fenceRun`、`CardLinkSyntax.codeSpans`，按段落配对）、`[[双链]]` 里的不算。
- 比较不区分大小写，只折叠 ASCII（同双链），显示和导出用第一次出现的写法。

**存储：不加表，按正文现算**（理由）
- 迁移是纯 SQL 字符串，加 `card_tags` 表要在迁移里回填已有卡片就得在 SQL 外解析正文；而且派生数据存两份，任何改正文的路径（保存、改名同步改写别的卡片、以后的导入）都要记得同步。几千张卡片的量级不需要。
- 搜索在服务层：`NoteRepository.search(.cards)` 先 `CardTagSyntax.parseQuery` 拆出「整个词就是一个 #标签」的条件，每个标签加一条 `c.body LIKE '%#标签%'` 粗筛（LIKE 只折叠 ASCII，和标签比较一致），再对候选的完整正文按标签规则精确比对（含下级）；其余词照旧走 `cardMatch`，全部 AND。卡片分段之外 `#词` 不拆，按普通文字搜（原来的行为）。
- 补全：`NoteService.allCards()` + `CardTagIndex`（VersoModels 里的 actor，按正文缓存每张卡片的标签，参照 `CardChainIndex`）。正在编辑的这张不从库里算（自动保存可能存下半截的 `#读`），改用编辑器里的草稿、跳过光标处正在写的那个。进编辑态时就读一次，敲 `#` 时再刷新。
- 耗时（`.local/work.db` 副本另造 3000 张约 2.1 KB 的卡片，每张 3 个标签、一个行内代码、一个围栏代码块、一个双链——比真实卡片重；release / debug）：
  - 搜索 `#读书`（119 张命中）24 / 47 ms；`#读书/认知科学` 11 / 17 ms；`#主题7 #AI` 9 / 11 ms；`#读书 复述` 24 / 45 ms。对照：空搜索（列出 3000 张摘要）74 / 186 ms。
  - 补全弹出（读全部卡片 + 缓存后的标签用量）22 / 42 ms；候选排序 0.3 ms。
  - 第一次解析全部正文 361 / 948 ms（在 actor 上，不占主线程；进编辑态时就开始，通常敲 `#` 之前已经缓存好）。第一版逐字符扫描 + 每行建字符串要 2.5 秒（debug），改成按 UTF-8 字节找 `#` 和分行、只有真有像标签的 `#` 才去算代码和双链的范围、没有反引号和波浪线时跳过代码判断。

**界面**
- 补全（`CardBodyEditor`）：沿用 `[[` 补全的状态（`LinkCompletion` 加 `kind`）、按键和浮层位置；光标前有正在写的标签（可以只有一个 `#`）就弹。候选：同名 → 以词开头 → 某一级以词开头（`认知` 找到 `读书/认知科学`）→ 包含，同组按用到的卡片数多少，最多 6 个；列表 240pt 宽，「标签」小标题、`#名字`（命中部分强调色）、右边淡色卡片数、底部同样的按键提示。↩ / Tab 把 `#词`（连同光标后紧跟的标签字符）换成 `#标签`，后面不是空白时补一个空格。输入法组字时不弹、不拦键；`[[` 里不弹（那里是 `[[` 补全）；代码里不弹。
- 预览（`MarkdownView`）：`MarkdownStyle.tagColor` 不为 nil 时（卡片预览、连读页），行内文字先把标签换成 `[#标签](verso-tag:…)`，再换双链；显示成 13.5pt 无衬线、`NoteColors.faint` 的淡色小字。点击由 `openURL` 交给 `NotesStore.openCardLink` / `openChainLink`（连读页先退出连读）→ `filterByTag`：切到卡片分段、搜索框填 `#标签` 立即查；当前卡片还在结果里就留着选中。
- 导出：frontmatter 在 `aliases` 后面加 `tags: ["读书/认知科学", "AI"]`（与 `aliases` 一样的 YAML 行内列表写法、双引号转义，不带 #，去重、按第一次出现的顺序）；没有标签不写；正文原样。
- 分享图、卡片列表摘要：不改，`#标签` 本来就按普通文字显示（`ShareContentTests` 补了一条：行首的 `#标签` 不当标题、不变成链接）。

**自己定的事**
- `#` 前面必须是行首或空白（同 Obsidian），所以中文里紧贴着写的 `读完#读书`、`（#读书）`、`#读书、#写作` 的第二个都不算。全角 `＃` 不算（Obsidian 不认，导出后也不是标签）。
- 补全没有候选时不显示列表、不拦任何键（标签不像双链需要先有卡片，新标签直接打出来就是）；不提供「新建标签」行。
- 候选就是已经写完整的这个标签（选中行与词相同，不区分大小写）时，↩ 是换行而不是插入（标签常写在行尾，否则要按两次回车）；Tab 仍然插入。
- 刚敲下 `#` 就弹出（列用得最多的 6 个），写标题时敲 `#` 会闪一下，敲空格就收起。
- 搜索词里只有「整个词就是一个合规标签」才算标签条件：`#`、`#1`、`#AI,` 按普通文字搜；`#读书/` 也按普通文字（末尾的 `/` 不算进标签）。
- 标签的显示：只有标签的一行（如单独一行 `#AI`）用 13.5pt 字号，行高比编辑态的固定行高矮几个点，切换编辑 / 预览时这种行下面的内容会上移一点；和别的文字在同一行时不受影响。
- 编辑器空白时的占位文字没改（没加「# 加标签」的提示）。
- `CardEditingTests.danglingLinkCreatesCardInEditMode` 原来固定睡 100ms 等新建卡片，第 3 次连跑时偶发失败一次，改为 yield 循环等状态（测试意图不变）。
- `CardLinkSyntax.codeSpans` 加了 `Substring` 重载（返回原字符串里的位置），原 `String` 版本调它，行为不变。

**没能验证的**
- 中文输入法真的组字：smoke 用 `setMarkedText` / 上屏模拟，组字中不弹、上屏后按词弹。
- 鼠标真的点预览里的标签（smoke 直接调 `openCardLink`；与双链同一条路，N2-03 起双链的鼠标点击也一直没在后台验证）、点补全列表的行、悬停高亮。
- 深色模式下的标签颜色和补全浮层（只截了浅色）。
- 导出的 `tags` 没有真的放进 Obsidian 打开（按 Obsidian 的 YAML 列表写法写）。
- `smoke-share` 的「⌘C 写进剪贴板」这次没跑通（见上，main 同样失败）。

## N6-02 / N6-03 想法搬进卡片、右键菜单（2026-12-15）

**自查**：`make build`、`make test`（连跑 4 次：VersoAppTests 166 条，新增 `ThoughtMoveTests` 6 条、`NoteMenuTests` 8 条；`NoteServiceTests` +3；第 1 次 `CoordinatorTests` 几条翻译重试用例超时失败，与本次改动无关、之后 3 次全过，同机还有别的会话在跑测试）、`make test-js`（45 条，新增 5 条）全过。`smoke-notes`（新增 6 项，见下）、`smoke-cards`、`smoke-chain`、`smoke-p3` 在工作树的 `.local/work.db` 上通过；`smoke-share` 只有「⌘C 写剪贴板」一项不过，**改动前的代码（`14f6d12`）在同一环境下同样不过**（给后台窗口里的 sheet 发合成按键），临时跳过这一项后其余全过。用户的开发版开着，smoke 照上次的办法：`make app` 的包拷到 `build/smoke-app/`、Bundle ID 改成 `local.verso.reader.smoketest.n6`、ad-hoc 重签，带 `VERSO_NO_KEYCHAIN=1` 直接执行，跑完删掉拷贝。工作树的 work.db 副本里一篇未读都没有（`smoke-p3` 换文章要列表里有别的文章），把订阅源 13 最新 40 篇标成未读后再跑。

**N6-02 写成卡片 = 搬家，不复制**（§4.11）
- 服务层新增 `NoteService.writeCard(fromExcerpt:title:body:)`：建卡片 + 挂上摘录（变已整理）+ 清空摘录的想法，一个事务；撞名、摘录不存在、关联失败整体回滚（想法、状态都不变）。`createCard(excerptId:)` 不动（关联已有卡片、smoke 造数据仍用它）。没有加迁移。
- 四个入口：待整理顶栏（`NotesStore.writeCard(from:)`，关联选择器最后一行「以「词」为标题写成卡片」也走这里）、高亮面板（`ReaderNotesStore.writeCardFromHighlight`，面板里的选择器最后一行同样）改调新方法；划词浮层建的是新摘录，`newExcerpt()` 的 note 本来就是空串（想法只进卡片正文），没改，smoke 补了核对。
- **防抖竞态**：建卡片之前先 `AppStore.settleThoughtSaves()`——笔记页、高亮面板、本文笔记抽屉三个 `noteSaver` 都 `settle()`（排队的立即存、再等正在写的写完），之后在事务里清空；建好后 `AppStore.thoughtMoved(id)`：三处的想法草稿 / 想法框清空并作废排队的保存，摘录列表行、抽屉行里的想法清空，阅读页重画高亮（「有想法」小点消失）。写失败（如撞名）时想法已经存好，不丢。
- `smoke-cards` 原来用「待整理写成卡片的那条摘录的想法」核对「按摘录想法能搜到卡片」，搬家以后那条想法清空了：改成核对写成卡片后摘录想法为空，搜索改用另一条**关联**（不是写成卡片）进来的摘录的想法。
- 测试：`ThoughtMoveTests`——排队中的保存、**正在写的慢保存**（FakeNoteService 写入延迟，yield 循环等它真的开始写）都不会在清空后写回（去掉 settle 后这两条会失败，已验证）；想法为空照常写；撞名时想法保留；高亮面板入口；`thoughtMoved` 只动那一条。

**N6-03 右键菜单**
- 笔记页摘录行（待整理、摘录两段）：写成卡片、关联卡片…、标为已整理 / 移回待整理、跳回原文（原文章已删除时「在浏览器打开」，都没有时禁用）、分享为图片、删除（§4.5 分级：纯高亮直接删 + Toast 撤销，带想法或已关联卡片先确认）。卡片行：从这里连读（能连读时才出现）、分享为图片、导出 Markdown…、删除…（确认框同顶栏）。视图 `Views/Notes/NoteRowMenus.swift`，逻辑 `NotesStore+Menus.swift`。
- **复用顶栏**：「写成卡片」「关联卡片…」要用顶栏的弹出框（正文预填想法、选择器里的想法框都在那里），菜单先选中那一行，再发 `excerptToolbarRequest`，新建的 `ExcerptToolbar` 用 `onChange(initial:)` 接住、调用按钮同一个函数打开弹出框；其余项直接调用顶栏按钮用的 store 方法（`toggleProcessed`、`jumpToSource`、`shareExcerpt`、`requestDelete`、`exportCardMarkdown`）。
- **不改变选中**：除了上面两项和「从这里连读」（`openChain` 只从选中的卡片出发：先选中再打开），右键菜单都不动选中。卡片分享改成 `cardShareSource(rowId)`：传了行 id 时读那一张，不要求是选中的；删除卡片 `requestDeleteCard(id)` 先读出详情再走原来的确认。
- **能不能连读**：`NotesStore.chainableIds`，卡片分段每次重读后算——正文里有指向**别的**卡片的链接（与提示条的 `walk.total > 1` 等价）。「链接 N」全为 0 时不读全部卡片（`ChainReviewFixTests` 那条「不读全部卡片」照样成立），否则读全部卡片交给 `chainIndex`（按正文缓存）。
- **阅读页高亮**：`reader-bridge.js` 在 document 上（捕获阶段）听 `contextmenu`，落在可点的高亮上（规则与点击相同：链接里的不算、对照模式下的译文侧不算）就 `preventDefault()`，上报 `highlightContextMenu {excerptId, x, y, rect}`；Swift 读出这条摘录后在 WKWebView 上弹 `NSMenu`（`Views/Reader/HighlightContextMenu.swift`）：颜色（四色子菜单，当前色打勾）、记想法…（打开高亮面板、焦点进想法框）、写成卡片…（面板直接进写成卡片）、分享为图片、拷贝原文、删除高亮（分级同上，确认框与面板共用）。动作都在 `ReaderNotesStore.performHighlightMenu`，调用面板按钮的同一套方法；弹菜单前先 `settleThoughtSaves()`，分享和删除前再读一次摘录，按最新的想法分级。
- **为什么用 JS + NSMenu，不用 WKUIDelegate / willOpenMenu**：macOS 上 WKUIDelegate 没有公开的右键菜单回调；`willOpenMenu` 拿到的是 WebKit 已经建好的菜单，要知道「这次右键是不是落在高亮上」还得异步问网页，菜单已经在弹了，容易错位。JS 在 `contextmenu` 里判断并拦下，WebKit 就不弹自己的菜单，不在高亮上的右键完全走原来的路（`ReaderWKWebView.willOpenMenu` 去掉重新载入等项的逻辑不变）。
- **右键选词**：WebKit 在派发 `contextmenu` 之前会把右键处的词选中（Mac 的行为），不处理会弹出划词浮层。所以：mousedown（捕获）时记下当时的选区；contextmenu 时如果选区没变（右键落在自己选中的文字里，WebKit 不改选区）就**保留默认菜单**（能拷贝选中的文字）；否则清掉选区，之前上报过选区的补发 `selectionCleared`。
- 弹菜单放到 `RunLoop.main.perform` 里：菜单的跟踪循环不占着主队列（同 N3 的 terminate 坑）。

**smoke-notes 新增 6 项**（`System/SmokeMenus.swift`，卡片标题以「N6·」开头，开始和结束时删掉）：划词浮层写成卡片（摘录想法为空、正文是记想法里打的字）；高亮面板写成卡片（面板里改了想法还在防抖就写成卡片，等过防抖时间后摘录想法仍为空、正文是改过的、面板想法框清空、正文里这条高亮的想法小点消失）；待整理写成卡片（正文含还没存的草稿、摘录想法和草稿清空、打开新卡片编辑态）；摘录行菜单（写成卡片 / 关联卡片先选中那行并由真实的顶栏视图接住请求，标为已整理不改选中，分享为图片，纯高亮删除可撤销）；卡片行菜单（分享不改选中、导出 Markdown 写出文件、从这里连读只对能连读的、删除先确认且不改选中）；阅读页高亮右键（JS 派发 mousedown + contextmenu：高亮上被拦下、Swift 收到 excerptId、没弹出划词浮层；不在高亮上的不拦、Swift 收不到；菜单动作换成蓝色后库里和正文都变蓝；纯高亮直接删、带想法的先确认）。

**自己决定的事**
- 搬家只清空摘录的想法，不改原文、颜色；摘录已整理的照样能写成卡片（仍是已整理）。
- 高亮右键时，右键落在自己选中的文字里保留 WebKit 菜单（见上）；链接里的高亮按链接处理（右键出 WebKit 的链接菜单），与点击一致。
- 摘录行菜单的删除项写「删除」，卡片行写「删除…」（一定会弹确认）；高亮菜单的「删除高亮」没有标红（NSMenu 在 macOS 14 上没有破坏性样式）。
- 子菜单里的颜色带一个小色点（按当前浅 / 深色取面板的同一组颜色）。
- 「从这里连读」的判断用「链接 N」做预筛：链接 N 为 0 的卡片不可能连读，不用读全部卡片。

**没能验证的**
- 真正弹出的 `NSMenu`：smoke 里把弹出换成记下请求（`highlightMenuHook`），菜单的样子、在右键处出现的位置（WKWebView 坐标的翻转换算）、点菜单项都没有人手点过；SwiftUI `.contextMenu` 的两种行菜单也只调用了菜单项背后的方法，菜单本身没有弹出过。
- 真实鼠标右键时 WebKit 的事件顺序（mousedown → 选词 → contextmenu）是按 WebKit 源码的顺序在 JS 里模拟的；真机上右键后划词浮层确实不出现、在自己的选区里右键仍出默认菜单，需要手动点一次。Ctrl+点按（左键）没有单独试。
- 「拷贝原文」没有在测试里执行（会改用户的剪贴板）。
- 「记想法…」把焦点放进想法框（`FocusState`）、「写成卡片…」打开后的面板样子，只核对了状态，没有截图。
- 菜单项触发顶栏弹出框：smoke 核对了真实的 `ExcerptToolbar` 接住了请求，弹出框本身是否在后台窗口里弹出来没法确认。

## N6-02/03 Gemini 审查修复（2026-12-15）

审查原文：`.local/gemini/N6b-review.md`（N6-02 / N6-03，11 条）。逐条对照代码核实；凡是「异步任务回来时状态已被别处换掉」的条目，按确认框删除修复（`435457b`）的思路核对：动作发生那一刻同步取快照，或给请求加序号。提交：`N6-fix`。

**自查**：`make build`、`make test`（VersoAppTests 194 条，新增 `MenuReviewFixTests` 3 条；最后连跑 3 次都过）、`make test-js`（48 条，新增 3 条）全过；`smoke-notes`（新增 1 项，共 16 项，连跑 2 次）、`smoke-cards`（23 项）、`smoke-chain`（11 项）、`smoke-share`（9 项）在工作树的 `.local/work.db`（主仓库副本的 `.backup`）上通过。前两轮 `make test` 有 VersoTranslation 的几条计时用例（`TitleTests`、`CoordinatorTests`、`CoordinatorCoreTests`）失败，当时机器负载 20 以上（别的应用占满 CPU）；这个测试目标不依赖 VersoApp，本次没有改到它，负载降下来后连跑 3 次全过。smoke 照惯例：`make app` 的包拷到 `build/smoke-app-n6fix/`、Bundle ID 改成 `local.verso.reader.smoketest.n6fix`、ad-hoc 重签，带 `VERSO_NO_KEYCHAIN=1` 直接执行，跑完删掉。
每个修复都把修复临时去掉跑过一次，对应的测试 / smoke 项会失败。

- #1 不改：1b 不属实——换到另一条高亮时 `highlightClicked` 的异步分支先 `resetHighlightFields()` 再赋值，模式、卡片表单、选择器搜索词都清了。1a（同一条高亮、面板停在写成卡片 / 关联卡片时右键「记想法…」）界面上走不到：面板开着时 `OutsideEventMonitor` 也监听 `rightMouseDown`，在正文上右键先把面板收起，菜单项再打开面板走的是异步分支（同 1b）；右键点在面板上则不是 WebView 的右键。
- #2 不改：删除分级和分享都合并了想法草稿——`requestDelete(e)` 先 `withDraft(e)`，`shareExcerpt(e)` 用 `thought(of:)`，所以「刚在想法框打字就右键删除，被当纯高亮直接删」不会发生（`NoteMenuTests` 已有带想法先确认的用例）。菜单打开期间（NSMenu 跟踪循环）用户改不了这条的状态、关联；防抖保存落盘只改 `note`，而 `note` 已经按草稿合并。
- #3 不属实：`chainableIds` 不止在手动 `reload()` 时刷新——`LiveNoteService.observe()` 跟踪 `cards`、`card_links` 表，卡片保存、新建、改名、删除都会推送，`AppStore.observeNotes` 在笔记页时调 `notes.reload()`，卡片分段每次重读都会重算。切回卡片分段时旧集合只沿用到这次计算完（毫秒级），离开期间卡片和链接不会变（改卡片只能在卡片分段；从阅读页写成卡片会切到卡片分段并重读）。
- #4 属实，修了（`reader-bridge.js`）：保留默认菜单的条件改为「选区和按下时相同」**且**右键坐标落在选区的某个矩形里（容差 2px；没有 `Range.getClientRects` 的环境按落在里面算）；`contextmenu` 用完就把按下时记的选区清掉，没有 mousedown 的 contextmenu 不拿上一次的。Vitest 新增 3 条：别处有选区、在想法圆点上右键仍按高亮处理并清掉选区；坐标在选区矩形里保留默认菜单；第二次没有 mousedown 的 contextmenu 按高亮处理。
- #5 属实，修了（影响很小：写库只要几毫秒）：`writeCardFromHighlight` 写完后只在面板还是这条高亮时才清表单、关面板；写库期间点外面收起、又点开了 B，B 的面板和表单不动（之前 `closeHighlightPanel` 还会把 B 正在打开的请求作废）。写完照旧切到笔记页打开新卡片。测试 `writeCardFromHighlightLeavesLaterPanelAlone`（FakeNoteService 的 `writeCard(fromExcerpt:)` 加了写入延迟）。
- #6 属实，修了：`requestDeleteCard` 加序号 `deleteCardSeq`，读库回来核对还是最后一次点的、还在卡片分段才弹确认框。原来不会删错（确认框写着读出来的那张的标题），但换了分段后会在摘录分段弹出删卡片的确认框、先点的晚回来会顶掉后点的。测试 2 条：读卡片期间换到摘录分段不弹；A、B 先后点，A 的读取晚回来，确认框仍是 B 的（FakeNoteService 加了 `releaseLatestCardRead` 只放行后发的读取）。
- #7 不改：`NoteDetailColumn` 给 `ExcerptDetailView` 加了 `.id(e.id)`（第 3 点的前提不成立）；请求在 `select(id)` 之后同步发出，右栏总是显示选中摘录的顶栏，下一次渲染就由 `onChange(initial: true)` 接住并清掉，不会残留，所以也不会有「同值不触发」或之后左键选中时自动弹出。
- #8 部分属实：
  - 1 不属实：`thoughtMoved` 只清想法，但状态、关联卡片随后都会刷新——`app.thoughtMoved` 和 `observeNotes` 都会 `reader.refreshHighlights()` → `ArticleNotesStore.highlightsDrawn`，抽屉开着就重读；笔记页写成卡片后切到卡片分段并重读。`excerpts` 与 `excerptRows` 只在 `apply()` 里一起整体赋值（`setSegment` 一起清空），下标始终对齐，不会越界。
  - 2 属实（高亮面板这条路），修了：在本文笔记抽屉里改了想法（还在防抖）马上点开同一条高亮，`highlightClicked` 原来只存高亮面板自己的排队保存就去读库，读到旧想法；写成卡片的正文按旧想法预填，提交时 `settleThoughtSaves()` 把抽屉的新想法存进去，随即被搬家事务清空——丢了。现在点开高亮前先 `app.settleThoughtSaves()`（三处排队的存掉、等写完）再读。单元测试建不出 AppStore（要真实环境），改在 `smoke-notes` 新增一项：抽屉 `noteEdited` 后立刻点开同一条高亮进写成卡片，核对预填正文、卡片正文是抽屉里刚改的、摘录想法和抽屉都清空（去掉修复后这项失败：预填的是「抽屉前的想法」）。
  - 笔记页顶栏「写成卡片」也只读笔记页自己的草稿：要在阅读页抽屉里改完想法后 500ms 内切到笔记页、选中同一条并打开写成卡片才会丢（切页后抽屉的保存落盘会经 observe 推送刷新笔记页草稿），没改。
- #9 不改：本应用没有用 `WKWebView.pageZoom`（坐标不用换算）；外观由 `SystemIntegration` 设在 `NSApp.appearance` 上，`NSApp.effectiveAppearance` 就是窗口的外观。右键到弹菜单之间只有一次 settle 和一次读库（毫秒级）再加一轮 run loop，这期间切不到笔记页；`present` 弹出前已核对 WebView 还在窗口里。
- #10 不改：1 右键菜单这条路弹菜单前已 `settleThoughtSaves()`，抽屉排队的想法在选「删除高亮」之前就存掉了；面板这条路经 #8 的修复，点开面板前也存掉了；面板开着时点抽屉会先收起面板，两处不会同时编辑同一条。删除后 `refreshHighlights()` → 抽屉重读，不会残留。2 确认框取消时 `deleteTarget` 不清无害：它只在 `confirmDelete` 同时被置 true 时写入、只被确认框的「删除」读，取消后不会被用到。（另核对了：阅读页确认框的「删除」是 `Task { await confirmPendingDelete() }`，但 isPresented 的 setter 只改 `confirmDelete`，不清 `deleteTarget`，所以没有 `435457b` 那个问题。）
- #11 不改：WebKit 派发鼠标事件时 target 总是元素（文本节点会换成它的父元素），点击处理也是同样写法；只有脚本对文本节点 `dispatchEvent` 才会遇到。

**没能验证的**
- #4 的坐标判断用的是 `Range.getClientRects()`：jsdom 没有这个方法，Vitest 里是打桩的矩形；真机上「别处有选区时在想法圆点上右键」没有手点过（smoke 的右键是 JS 派发，不经过 WebKit 的选词）。
- #8 的修复让点开高亮前多等一次三处保存写完，正常情况下没有排队的保存，几乎不增加耗时；没有在慢盘上量过。


## N6-01 Gemini 审查修复（由 Gemini 自己修，2026-12-15）

用户要求 Gemini 审出的问题让 Gemini 自己修：在单独的工作树里用 agy 编辑模式改代码（提示里禁止运行终端命令，后台模式下命令会被自动拒绝），Claude 审 diff、编译、跑测试与 smoke 后合并。结果：一次编译通过，make test 连跑 3 次全过（VersoAppTests 202 条，新增 8 条），make test-js 48 条，smoke-notes / cards / chain / share 全过。以下为 Gemini 的修复报告原文：


对照当前工作树源码逐条核实 `.local/N6a-review.md` 中的 6 条审查意见，已完成修复并补充单元测试（未运行终端编译/测试，待本地验证）。

## 逐条处理结果

### 1. 行内代码里的 `[[` / `]]` 跨片段误匹配双链（已修复）
- **核实结果**：属实。`excludedRanges` 的 `flushPara()` 对整段文本分别跑 `codeSpans` 与 `linkRegex()`，导致形如 ``用 `[[` 开始、加 #读书 标签、用 `]]` 结束`` 时 `#读书` 被误排除。
- **修改文件**：`Sources/VersoModels/CardTagSyntax.swift`
- **改法**：在 `flushPara()` 中先算出 `codes = CardLinkSyntax.codeSpans(in: p)`，再只对 `codes` 之外的切片扫描 `CardLinkSyntax.linkRegex()`，与 `CardLinkSyntax.replacingLinks` 的语义保持一致。

### 2. `excludedRanges` 块边界未与 `MarkdownBlockParser` 对齐（已修复）
- **核实结果**：属实。`excludedRanges` 原来只在空行与围栏代码块处切段，遇到紧邻的 ATX 标题、列表项、引用块或分隔线时，未闭合反引号会跨块配对，导致 `tags(in:)` 与预览渲染分裂。
- **修改文件**：`Sources/VersoModels/CardTagSyntax.swift`
- **改法**：在 `excludedRanges` 中对齐 `MarkdownBlockParser` 的块起始边界（基于 UTF-8 字节扫描，避免逐行建字符串）：
  - 识别引用块层级 `stripBlockquote`（支持引用块内的围栏代码块与内部块起始行）；
  - 识别 ATX 标题 `isATXHeading`（单行独立 flush，不与下一行合并）；
  - 识别分隔线 `isThematicBreak`（在列表标记前判断）；
  - 识别无序/有序列表项 `listMarkerIndent` 及其缩进续行边界 `measureIndent`（缩进续行保留在同一列表项块内，无缩进后续普通行切开）。

### 3. `previewInline` 改写 Markdown 链接/图片中的 `#标签` 破坏渲染（已修复）
- **核实结果**：属实。`[关于 #AI 的文章](https://example.com)`、`[文章](https://example.com "主题 #AI")`、`![说明 #AI](img.png)` 在预览改写后会产生嵌套链接或提前闭合外层括号。
- **修改文件**：`Sources/VersoModels/CardTagSyntax.swift`
- **改法**：保持标签解析规则（`excludedRanges` / `tags(in:)`）不变；仅在 `previewInline(_:)` 中新增 `inlineLinkRanges(in:)` 跳过完整 Markdown 行内链接 `[...](...)` 与图片 `![...](...)` 范围（跳过行内代码与反斜杠转义，支持嵌套括号、`<...>` 目标与空白后引号标题，避免网址中的撇号误判）。

### 4. `loadTagPool()` 并发乱序与切入编辑态刷新（部分属实，已修复）
- **核实结果**：
  1. 并发乱序问题属实：`loadTagPool()` 无序号校验且在 `await service.allCards()` 后才读 `editingCardId`，乱序返回会覆盖 `tagPool` 并把 `CardTagIndex.cache` 回滚为旧正文。
  2. 原审查中对 `setCardMode(.edit)` 的猜测**不属实**：`NotesStore+Cards.swift` 的 `setCardMode(.edit)` 实际已调用 `await loadTagPool()`；但核查发现，当偏好为编辑态且用户从卡片列表点击切换卡片（`NotesStore.select(_:)`）时，确实没有刷新 `tagPool`。
- **修改文件**：`Sources/VersoApp/Stores/NotesStore.swift`、`Sources/VersoApp/Stores/NotesStore+Tags.swift`
- **改法**：
  - 在 `NotesStore` 增加 `tagPoolSeq`，`loadTagPool()` 进入时递增序号并捕获 `editingCardId`；在 `await service.allCards()` 之后、`await tagIndex.usage(...)` 之前以及回写 `tagPool` 之前均校验 `seq == tagPoolSeq && editingCardId == cardId`，防止旧快照回滚缓存或覆盖状态。
  - 在 `NotesStore.select(_:)` 的异步详情加载后，若仍处于卡片分段编辑态且选中该卡片，补充调用 `await loadTagPool()`。

### 5. `openCardLink` / `filterByTag` 并发竞态与搜索框重复触发（部分属实，已修复）
- **核实结果**：
  1. 视图层 `.onChange(of: notes.query)` 导致二次防抖的担忧**不属实**：`NotesListColumn.swift` 直接绑定 `$notes.query`，防抖在 `NotesStore.query` 的 `didSet` 中同步调度，并由 `filterByTag` 下一行 `searchTask?.cancel()` 同步取消，无二次触发。
  2. 并发竞态属实：`openCardLink` 未追踪/取消前一次任务，且 `filterByTag` 在非卡片分段时先 `await setSegment(.cards)`（触发一次多余的无词 `reload()`）再改 `query`，连续点击标签或与双链跳转交叉时会互相覆盖。
- **修改文件**：`Sources/VersoApp/Stores/NotesStore.swift`、`Sources/VersoApp/Stores/NotesStore+Tags.swift`、`Sources/VersoApp/Stores/NotesStore+Cards.swift`
- **改法**：
  - 从 `setSegment(_:)` 抽出同步的 `resetForSegment(_:)`，让 `filterByTag(_:)` 在切换分段、写入 `query`、取消 `searchTask` 之间不再有 `await` 挂起点，只执行一次 `await reload()`。
  - 在 `NotesStore` 增加 `cardLinkTask`，`openCardLink(_:)` 每次点击先取消上一次任务并在新任务入口及 `followLink` / `createLinkedCard` / `selectCard` / `showCard` 挂起点后检查 `Task.isCancelled`，防止旧跳转覆盖新标签筛选。

### 6. 键帽 Emoji 误判与 `isValidName` 斜杠规则不一致（已修复）
- **核实结果**：属实。`isTagChar` 用 `ch.isNumber`（只看首标量）而 `isDigit` 要求全标量为 `.decimal`，导致 `#1️⃣`、`#2︎` 被当成合法标签；`isValidName` 未禁止末尾 `/` 和连续 `//`，导致 `verso-tag:读书/` 通过校验但搜索退化、`#读书//认知` 生成空层级。
- **修改文件**：`Sources/VersoModels/CardTagSyntax.swift`
- **改法**：
  - `isTagChar` 改用 `isDigit(ch)` 匹配数字，并在 `ch.isLetter` 上排除 `U+FE0E`、`U+FE0F` 与 `.enclosingMark`（保留 NFD 组合音标字母）。
  - `isValidName` 增加 `name.last != "/"` 与 `name.range(of: "//") == nil`；`tag(at:in:)` 遇到连续 `//` 截断并裁去末尾 `/`；`openTag(in:caret:)` 同步禁止含 `//` 时弹补全。

---

## 新增测试

- **`Tests/VersoAppTests/FakeNoteService.swift`**：新增 `holdAllCards` / `releaseLatestAllCards` / `releaseAllCards` 与 `holdSearches` / `releaseLatestSearch` / `releaseSearches` 屏障，用于无 `sleep` 确定性并发测试。
- **`Tests/VersoAppTests/CardTagTests.swift`**：
  - 纯函数测试（`CardTagSyntaxTests`）：
    - `wikiLinksDoNotCrossInlineCodeSpans`：验证行内代码里的 `[[` / `]]` 不跨片段吞掉中间 `#标签`（含提取、预览、补全），且真双链仍排除标签。
    - `unclosedBacktickDoesNotCrossBlockBoundaries`：验证未闭合反引号不跨无序/有序列表、ATX 标题、引用块、引用内围栏、分隔线、列表后普通段配对，同时保留列表项缩进续行的跨行行内代码。
    - `previewInlineSkipsMarkdownLinksAndImages`：验证预览改写跳过 Markdown 链接文字、带引号标题、图片及含撇号 URL，不误跳过非链接方括号和代码里的括号。
    - `keycapEmojiAndInvalidSlashes`：验证 `#1️⃣`、`#2︎`、`#1⃣` 不当标签，`#读书1️⃣` 正确截断，以及尾 `/` 与连续 `//` 在 `isValidName`、`name(of:)`、`tags(in:)`、`parseQuery`、`openTag` 中的一致性。
  - Store 流程测试（`CardTagStoreTests`，均使用 `yieldUntil`）：
    - `loadTagPoolIgnoresStaleOutOfOrderSnapshot`：验证 `loadTagPool()` 乱序返回时旧快照既不覆盖 `tagPool`，也不回滚 `CardTagIndex` 缓存。
    - `loadTagPoolIgnoresSnapshotAfterLeavingAndRefreshesOnEditSwitch`：验证离开卡片后旧 `loadTagPool()` 不再误回写，且 `setCardMode(.edit)` 与编辑态偏好下的 `select(_:)` 均正确刷新 `tagPool`。
    - `concurrentFilterByTagKeepsLatestQuery`：验证从非卡片分段并发调用 `filterByTag` 且乱序返回时，保留最新标签条件和列表结果。
    - `openCardLinkCancelsPreviousLinkBeforeFilteringByTag`：验证点击双链尚未返回时再点 `#标签`，前一次双链导航被取消，不会清空或覆盖新的标签筛选。

## N7-01 去掉「待整理」：摘录 → 升级为卡片两层（2026-12-17）

- **为什么**：笔记页「待整理 / 卡片 / 摘录」三段，待整理只是摘录的一个状态，用起来像三层东西、和摘录分不清。改成两层：摘录是原材料，加工后升级为卡片。
- **改动**：
  - `NoteSegment` 只剩 `.excerpts`、`.cards`，笔记页默认摘录分段；`NoteTotals` 去掉 `inbox`。
  - 去掉「标为已整理 / 移回待整理」（摘录详情顶栏、摘录行右键菜单）和 `NotesStore.toggleProcessed`；摘录行不再显示「已整理」。
  - 关联卡片后摘录留在列表里、仍然选中，行上的卡片数 +1。删除后选下一条的逻辑保留。
  - 界面上「写成卡片」全部改叫「升级为卡片」（划词浮层、高亮面板与右键菜单、摘录详情、摘录行菜单、关联选择器最后一行）。
  - 数据库不动：`excerpts.status` 照旧维护（挂进过卡片 = `archived`），只是界面不再读它。
- **测试**：`make test` 全过。原来基于「标为已整理」的流转测试改成基于删除（选下一条、退到上一条、撤销选回）；关联后改为断言摘录留在列表里；搜索断言改为摘录分段搜全部。smoke 脚本同步去掉待整理分段和标为已整理。
- **设计文档**：`docs/笔记与卡片库设计方案.md` 文首加修订说明，§4.1–§4.7、§4.11、§7 第 3 条按两层改写。

## N7-02 阅读页只产生摘录，卡片只在笔记页出现（2026-12-17）

- **为什么**：读的时候只记，不用想「这句该进哪张卡」；关联、升级都放到整理阶段，在笔记页的摘录里做。
- **改动**：
  - 划词浮层只剩「高亮」「记想法」；去掉「关联卡片」「升级为卡片」两个面板（`ReaderNotesStore.Panel` 只剩 `.none` / `.thought`，草稿只存想法）。
  - 点已有高亮的面板：去掉已关联卡片胶囊和「+ 关联卡片」「+ 升级为卡片」，只剩换色、删除、想法、分享为图片（去掉 `HighlightMode` 及相关方法）。
  - 高亮右键菜单去掉「升级为卡片…」。
  - 「本文笔记」抽屉：行上不再标已关联卡片，展开后不再有卡片胶囊（去掉 `ArticleNotesStore.unlink` / `openCard`、行模型的 `cards`）。
  - 笔记页不变：摘录详情和摘录行菜单照常关联、升级；「+ 新建卡片」和 `⇧⌘N` 保留（纯想法、汇总索引卡、悬空双链）。
  - 删除分级照旧把「已关联卡片」算作要确认（数据上仍有关联）。
- **测试**：`make test` 全过；删掉只测阅读页关联 / 升级的单测（ThoughtToCard 的两条、MenuReviewFix #5、ThoughtMove 高亮面板搬家、CardTitle 高亮面板空标题、高亮面板关联等保存）；`make smoke-notes`、`make smoke-cards` 通过（相应去掉阅读页升级 / 关联的步骤，改从笔记页摘录升级）。

## N7-03 升级为卡片直接进卡片编辑页（2026-12-17）

- **为什么**：点「升级为卡片」原来弹一个小浮窗（标题 + 几行正文），用户觉得不正式；而且写完还要再跳到卡片编辑页，同一件事经过两个地方。
- **改动**：
  - `NotesStore.upgradeToCard`：直接建卡（正文 = 想法，含未存草稿；标题按正文第一句派生），进卡片编辑态、光标在正文末尾。摘录详情顶栏、摘录行右键菜单、关联选择器最后一行都走它。
  - 撤销：Toast「已升级为卡片 · 撤销」→ 不再编辑这张卡片、删卡、想法和状态放回摘录、回到摘录分段选中它（`revertUpgrade`）。
  - 空卡自动撤掉：离开升级来的卡片时正文空、没打过标题 → 撤掉这次升级（`leaveCard` 里判断；离开笔记页时 `leavePageDiscardingBlankUpgrade`）。
  - 卡片顶栏「← 回到摘录」（`upgradeOrigin` 指向当前卡片时出现）：正文照存，回到摘录分段选中那一条。
  - 删掉不再使用的 `WriteCardPanel` 小浮窗；`ExcerptToolbarRequest.Action` 只剩 `.linkCard`；`writeCard(from:)` 返回新卡片 id。
- **测试**：新增 `UpgradeToCardTests`（6 条：进编辑页、撤销、空卡撤掉、有内容保留、回到摘录、撞名不建）；`make test` 全过；`make smoke-notes`（摘录升级 → 回到摘录 → 撤销）、`make smoke-cards` 通过。

## N7-04 摘录记住划在哪一侧（2026-12-17）

- **问题**：① 在文章里划译文，实际标上的是整段英文（N3-02 把整段原文存成摘录原文、按原文画高亮，译文侧高亮在对照模式下故意透明）；② 笔记页摘录列表永远显示原文（英文），不跟「对照 / 译文 / 原文」开关。
- **改动**：
  - `Migrations.v6`：`excerpts` 加 `quote_side TEXT NOT NULL DEFAULT 'original'`，`quote_text = ''` 的旧摘录回填 `translation`。`ExcerptAnchor.side`（`QuoteSide`），存取跟着摘录走；没有原文文字的一定是译文侧，划译文却没有译文的按原文。
  - `reader-bridge.js`：`selectionPayload` 上报 `side`；`setHighlights` 对 `side = translation` 的只在译文上画（solo，任何模式都上色、可点），原文不画；段落先按整段原文找（抓全文后序号会变），找不到再用段落锚点，都没有算找不到原句。
  - 显示：`Excerpt.mainQuote` 改为划的那一侧（笔记页列表、本文笔记抽屉、拷贝原文、关联选择器）；`BilingualText.blocks` 加 `leadTranslation`，对照模式下划译文的译文在上（摘录详情、卡片底部、连读页、分享图），「译文 / 原文」模式照旧按语言。草稿键按划的那句译文区分（同一段里划不同的字不串草稿）。
- **限制**：文章重新翻译后译文变了，中文高亮可能找不到、不画（摘录照常，跳回原文定位到段落）；只看原文模式下划译文的高亮看不见。
- **测试**：`make test` 全过（+ v5→v6 升级回填、side 存取、划译文的显示与高亮项）；`make test-js` 51 条全过（+ 上报 side、只画译文、段落序号变了仍能画、找不到算缺失）；`make smoke-notes` / `smoke-p3`（改：划译文的对照模式也上色、原文不画，抽屉显示划的那句）/ `smoke-share` 通过。

## N7-05 本轮（N7-01 ~ N7-04）代码审查修复（2026-12-17）

- 空卡撤销更严格：离开升级来的卡片时，先重读卡片，只有「只挂着升级那条摘录、没有出链 / 手动关联 / 反链」才撤掉（`NotesStore.isBareUpgrade`），挂了别的摘录或关联了卡片的保留。离开笔记页时同样判断。
- 撤销升级前先等已经发出的正文 / 改名保存写完（`leavingTask`、`cardWriteTail`、`cardSavesInFlight`），再删卡片，不再冒出写到已删卡片的报错。
- ⌘Q 时停在空的升级卡片上：和离开时一样撤掉（`flushBeforeQuit`）。
- 摘录详情的长摘录字号按当前语言模式下大字显示的那段算（`Excerpt.isLongQuote(_:)` / `primaryText(_:)`）：划译文的摘录切到「原文」时整段英文不再用 24pt。
- 阅读页高亮右键「拷贝原文」拷原文（划译文的摘录也是），没有原文文字时拷译文。
- Markdown 导出：划在译文上的摘录译文在前、整段原文在后。
- 测试：`UpgradeToCardTests` +4（挂了摘录 / 关联卡片的不撤、退出时撤空卡、撤销等保存写完、长摘录按显示文字）、`NoteExportReviewTests` +1；`make test` 全过，`smoke-notes` / `smoke-cards` / `smoke-p3` 通过。

## N7-06 Gemini 审查 N7 的修复（2026-12-17）

审查稿：`.local/gemini/N7-review.md`（7 条，逐条核对：前 6 条属实，第 7 条属实但窗口窄；附注 3 条不成立——切预览不清 `editingCardId`、`planTranslation` 找不到译文不算缺失、`CardTopBar.body` 未超 50 行）。

- **自动撤空卡只针对「建出来就是空卡」**：`UpgradeOrigin.startedBlank`（没有想法、也没在选择器里给标题）。「以『词』为标题升级为卡片」建的卡、带着想法升级来的卡清空正文再离开，都不再被撤掉。
- **按库里最新的想法建卡**：`upgradeToCard` 先 `settleThoughtSaves()`，再重读这条摘录取想法和关联（列表里的、笔记页草稿里的可能是旧值，用它建卡会把阅读页刚存进库的新想法清掉）。
- **连点只建一张**：`upgrading` 标志，按钮和菜单项执行中置灰。
- **卡片还没打开就离开**：建卡后 `editingCardId` 已不是它时，空卡按库里的正文判断后撤掉，不留 `upgradeOrigin`。
- **离开笔记页**：不是空卡就不再跟踪这次升级（清 `upgradeOrigin`）。
- **撤销与空卡撤销的竞态**：空卡撤销排进 `leavingTask`；同一次升级只撤一次（`revertedUpgrades`）；只清自己那次的撤销（`upgradeUndoCardId`）；「← 回到摘录」等 `leavingTask` 再重读列表。
- **撤销时作废回到摘录后打的想法**：取消 `noteSaver`、等在写的写完，再放回原想法并同步草稿。
- **测试**：`UpgradeToCardTests` +6；`make test` 211 条全过；`smoke-notes` / `smoke-cards` / `smoke-p3` 通过。

## 手机端 M0 · iOS 工程地基（2026-12-18）

分支 `claude/ios-m0-foundation-1c60c2`。Xcode 27.2，iOS 27.2 模拟器（iPhone 18 Pro）。

- **M0-01**：`Package.swift` 加 `.iOS(.v17)` 和 `VersoModels / VersoStorage / VersoDOM / VersoFeeds / VersoTranslation` 五个 library product。五个模块**不用改代码**就能为 iOS 模拟器编译（`xcodebuild -scheme VersoFeeds|VersoTranslation -destination 'generic/platform=iOS Simulator'` 成功）；Mac 版 `make build`、`make test`（211 条）照样通过。
- **M0-02**：`ios/project.yml`（XcodeGen，用户同意后 `brew install xcodegen` 2.49.1；生成的 `.xcodeproj` 按 `.gitignore` 不入库）。App 目标 `VersoPhone`（显示名 Verso，Bundle ID `local.verso.reader.ios`，Debug 为 `.dev`），模拟器 ad-hoc 签名，不配 iCloud。`dom-worker.js` 和 `reader/` 直接引用 `Sources/` 下的文件拷进 bundle。`PhoneEnvironment` 在沙盒 `Application Support/Verso/rss.db` 打开库并装配 FeedsKit / 设置 / 翻译 / 用量 / 笔记服务。骨架：`Route` 枚举 + `Router`，订阅源页（根）→ 文章列表 → 阅读页，另有笔记列表、设置，各为占位 View。
- **M0-03**：`make ios-project / ios-build / ios-test / ios-run`。`make ios-test` 3 条（资源在 bundle 里、库能打开且服务齐全、路由 push/pop）通过。
- **验收**：在 iOS 27.2 模拟器上编译、安装、启动，无启动错误横幅；订阅 → 未读 → 文章 #1 → 返回 → 笔记 → 摘录（阅读页显示「文章 #1，摘录 #1」）→ 返回 → 设置，逐页截图 / 无障碍树确认。
- **给 M1/M2/M3 的分工**：见 `ios/VersoPhone/App/Route.swift` 的注释；M1 改 `Feeds/` 和 `Settings/SubscriptionSettingsSection.swift`，M2 改 `Articles/`，M3 改 `Reader/` 和 `Settings/TranslationSettingsSection.swift`，M4 改 `Notes/`。`App/` 下的文件（路由、环境、RootView）要改时在说明里写清楚，避免并行冲突。


## 手机端 M3 · 阅读页与翻译（2026-12-18）

分支 `claude/ios-m3-reader-b7ba2e`（从 M0 切出）。iPhone Air 模拟器（iOS 27.2），库副本是 `.local/work.db`（文章 113 改成 id 1 以接上 M0 的占位链接），翻译走 `Scripts/mock-deepseek.py`（端口 8766，假 Key）。

- **M3-01**：`Reader/ReaderBridge.swift`（iOS 版桥，消息解析拆成 `ReaderBridge.parse` 便于单测）、`ReaderSchemeHandler.swift`（`verso-reader://`，坑 6）、`ReaderAnchors.swift`（BlockHashMap，照搬 Mac）、`ReaderWebView.swift`。**共享的 `reader.css` / `reader-bridge.js` 没改**：手机版式在 `Reader/reader-phone.css`（进 bundle 根目录），由 WKUserScript 在页面末尾挂上，并给 `<html>` 加 `.verso-phone`；选择器都多一级 `.verso-phone`，Mac 不加载。正文 17px、译文 15.5px（`0.912em`）、译文不带左竖线（`setAppearance` 的 `quoteStyle` 恒为 false，CSS 再兜一层），上下留白由 Swift 按窗口 safe area 给 `--phone-top / --phone-bottom`（`contentInsetAdjustmentBehavior = .never`，栏收起时正文不跳）。
- **M3-02**：`ReaderStore`：打开即标已读（用户「标为未读」后本次不再标）、头部（标题、译文标题、源 · 「12 月 15 日」· 约 N 分钟）、直接订阅 EventBus 的翻译事件（只认本篇）。**手机没有「翻译」按钮**：可译、当前模式是对照 / 译文、还没译完时打开就自动翻（超 15000 词仍先确认），切到原文不翻；离开导航栈时停翻译（被设置页盖住不停）。没 Key / Key 不对 / 余额不足 → 顶部横幅（文案同 Mac，「去设置」进设置页，回来自动接着翻）；离线、超时等 → 一行提示带「重试」；逐段失败的「重试」在网页里（同 Mac）；翻译中 / 有失败段落时底部胶囊（停止 / 重试失败段落）。excerptId 入口：画好本文高亮后滚到那一句（找不到提示「原文已变更」）。
- **M3-03**：系统顶栏（返回、源名、⋯：在 Safari 中打开 / 标为未读 / 重新翻译（确认）/ 翻译中换成停止翻译 / 分享…）+ 系统底栏（星标、对照 / 译文 / 原文分段控件、Aa）。往下读收起两栏、往上滑或回到顶部出现（`BarAutoHide`：阈值同设计稿，只认手指拖动和惯性，切模式对齐之类的程序滚动不触发），尊重系统和设置里的「减弱动态效果」；收起时状态栏下面垫一条模糊底。Aa 面板：字号（设置 15–18，手机显示 +1）、无衬线 / 衬线、行距，写回同一组阅读设置。
- **M3-04**：`Settings/TranslationSettingsSection.swift`：DeepSeek Key（`SecureField`，`SettingsService.setApiKey` 存钥匙串，显示掩码，可更换 / 清除），保存后自动测连接（校验），翻译风格、自动翻译列表标题、列表标题显示，「高级」里接口地址和模型。没放译文引用样式（手机固定不用）。
- **M3-05 / 06**：测试；打开中转圈、进度胶囊移到底部（不压标题）；顶栏隐藏时 UIKit 会停掉右滑返回，`ReaderWebView.Container` 在阅读页上屏期间接管返回手势的 delegate（只剩根页面时不响应），离开时还原。
- **选区接口（给 M4）**：`ReaderStore.selection: ReaderBridge.Selection?`（JS 防抖 150ms 上报；含 `startBlockId/startOffset/endBlockId/endOffset`、`quoteText`、`quoteTranslated`、`prefixText/suffixText`、`side`（`quoteSide` 取枚举）、`rect`（视口 pt））；收起、滚动、换文章时为 nil。存库前用 `store.blockHashMap.hash(ofBlock:)` 换成段落 hash。另有 `onSelection` 回调、`clickedHighlight`（点已有高亮）、`clearSelection()`（存完清网页选区）、`refreshHighlights()`（摘录增删改后重画）。有选区时栏不收起；底栏换摘录栏的位置在 `ReaderToolbar` 的 `.bottomBar`（按 `store.selection` 分支）。长按的系统菜单（拷贝 / 查询 / 翻译）照常。
- **验证**：`make ios-test IOS_SIM='iPhone Air'` 24 条全过（+21：栏收起、外观映射、日期 / 时长、消息解析含译文侧选区、scheme 只放行 reader/ 和手机样式；真 WKWebView 里手机样式生效（译文 0 竖线、17 / 15.5px）、三种模式的 class、JS 选区回传到 Swift；假服务下打开标已读并自动翻、原文模式不翻切回再翻、没 Key 横幅与回来续翻、离线提示、选区进 Store 且栏不收、只认本篇事件；设置页存 Key 掩码 + 自动校验、空 Key、401 文案与清除、设置写库）。模拟器里截图确认：没 Key 横幅 → 设置页填假 Key（掩码显示）→ 返回自动流式对照翻译（进度胶囊）→ 译文 / 原文切换保持位置 → 下滑收栏、上滑出现 → ⋯ 菜单与重新翻译确认 → Aa 改衬线 18pt → 星标写库 → 长按选中出系统菜单 → 笔记占位进入 excerptId=1 滚到绿色高亮 → 收栏状态下右滑返回。
- **限制 / 没做**：设计稿里单语模式下每段的「原文 / 译文」小胶囊（点开看另一种语言）没做，切模式用底部分段控件；没有看图器（点图片用浏览器打开原图）；「测试连接」对 `mock-deepseek.py` 会报网络错误（模拟器只处理翻译请求），真 Key 未测；头部仍是 Mac 的样式（带作者、图标）。

## 手机端 M4 · 摘录、想法与笔记列表（2026-12-18）

分支 `claude/ios-m4-notes-6b540d`（从 M3 切出，含 M0 + M3，不含 M1 / M2）。iPhone Air 模拟器，库是 M3 留下的 `work.db` 副本（文章 1 已有 mock 译文）。存储沿用核心模块的 `NoteService` 与 Mac 同一张 `excerpts` 表：块 id 经 `ReaderStore.blockHashMap` 换成段落 hash，`quote_side` 记划在哪一侧，划译文时 `quote_text` 是整段原文、`quote_translated` 是选中的译文（与 Mac `ReaderNotesStore.newExcerpt` 相同映射）。

- **M4-01**：`Notes/ReaderExcerptStore.swift`（阅读页摘录状态，移植自 Mac `ReaderNotesStore`）+ `Reader/ReaderExcerptViews.swift`。选中文字 → 底栏换成摘录栏：四个颜色圆点（点了直接存为该色高亮、清除选区）+「记想法」，没有「拷贝」，系统编辑菜单照常。「记想法」先存成默认色高亮再打开面板（底部 sheet：引用主侧 3 行 / 另一侧 2 行、「我的想法 · 自动保存」、占位「写下想法…」、右上只有「完成」），停顿 500ms 自动保存、「完成」或下拉关掉时立即保存；什么都不写就只留高亮（想法为空，阅读页不画想法圆点）。面板内容放在 ScrollView 里，键盘弹起时 sheet 升到大号、输入框不被挤没。点已有高亮 → 同一条摘录栏：当前色带选中环、点别的色即改色，「记想法 / 改想法」，「删除」；有想法时栏上方是想法预览卡片（点了进编辑）。删除分级同 Mac `NotesStore.deleteLevel`：有想法或已挂进卡片的先确认（「删除这条摘录？」「写过的想法会一起删除。」），否则直接删。
  - 摘录栏**不放进系统底栏**：iOS 26 会把一个 ToolbarItem 里的整组控件压成一个图标。有摘录栏时 `ReaderToolbar` 不给底栏项（系统底栏随之消失），`ReaderView` 在同一位置浮出 Liquid Glass 胶囊（iOS 17–25 用材质）。
  - **改了 M3 的文件**：`ReaderStore.swift`（`clickedHighlight` 的含义改为「点开着的高亮」：再点同一条收起、手指滚动 / 新选区 / 换文章时置 nil，点开时栏出现、开着时栏不收；加 `noteService` 只读属性）、`ReaderToolbar.swift`（多一个 `excerpts` 参数，有摘录栏时不放底栏项）、`ReaderView.swift`（`ReaderScreen` 持有 `ReaderExcerptStore`，挂摘录栏浮层与 `ExcerptDialogs`）。
- **M4-02**：`reader-phone.css` 修一处共享样式的问题：划原文的摘录在译文侧会画一层整段的非 solo 高亮（对照模式下不上色、`pointer-events: none`、藏想法圆点），同一段里划在译文上的摘录（solo）嵌在它里面，跟着不可点、圆点被后代选择器藏掉。手机上给 solo 恢复 `pointer-events: auto` 和自己的圆点。**Mac 版同样有这个问题**（共享 `reader.css` 第 1265–1273 行），没改共享文件，留作后续。
- **M4-03**：`Notes/NotesListView.swift` + `NotesListStore.swift`：大标题「笔记」、常显搜索框「搜索摘录和想法」（`NoteService.search(.excerpts, …)`，与 Mac 同样搜原文 / 译文 / 想法 / 文章标题，停顿 200ms）、分段「全部 / 有想法」、「N 条摘录，M 条有想法」（筛有想法时只说「M 条有想法」）。每行：颜色圆点、主引文 3 行（划译文的显示译文）、另一侧 2 行、想法块、「源 · 文章标题」、相对时间（同 Mac `TimeText`）。点一条 push `.reader(articleId:excerptId:)`（文章已删的不可点），左滑删除（同样的确认规则）。订阅 `NoteService.observe()`，阅读页里改了回来列表就是新的。没做卡片。
- **M4-04**：`ios/VersoPhoneTests/ExcerptTests.swift` 10 条（共 34 条全过）：颜色圆点存高亮（hash、偏移、side、译文、颜色）并收起；译文侧记想法（默认色、主 / 副引文、自动保存、「完成」立即存）；空想法只留高亮；点高亮改色、改想法；删除分级（纯高亮直接删、有想法先确认）；高亮栏在再点同一条 / 手指滚动 / 新选区时收起、点开时栏出现；列表计数 / 筛选 / 搜索 / 行模型；左滑删除分级；相对时间；真 WKWebView 里嵌套的 solo 高亮可点、圆点 `inline-block`。
- **模拟器里走过的流程**（截图在会话笔记目录 `M4-screens/`）：笔记列表 → 点一条跳回原文并滚到那一句 → 点有想法的高亮出摘录栏 + 预览卡片 → 改成蓝色 → 改想法（键盘实打，停顿后库里已更新）→ 长按选中出摘录栏 + 系统菜单 → 点粉色存高亮 → 在译文上选中 → 记想法 → 完成（库里 `quote_side = translation`）→ 列表实时多出两条 → 有想法筛选、搜索「测试」→ 左滑删除有想法的一条（确认框）→ 阅读页点有想法的高亮删除（确认框）→ 译文模式下点无想法的高亮直接删除。
- **踩的坑**：`.alert(isPresented:presenting:)` 点按钮时系统先把绑定置回 nil 再执行动作，动作里再读 `confirmingDelete` 已经是 nil（第一次实测「删除」没删掉）；改成用 `presenting` 传进来的那条。模拟器面板的「输入文字」走无障碍直接设值，不触发 SwiftUI 绑定，测自动保存要点键盘或候选词。
- **限制 / 没做**：点正文空白处不会收起高亮的摘录栏（JS 不上报普通点击；再点同一条、滚动、选别处都会收起）；没有删除后的「撤销」（Mac 纯高亮删除有 Toast 撤销，手机设计稿没有）；没有分享为图片、卡片。

- **Gemini 审查修复（M4-06）**：WebView 内容进程被回收后重放正文、译文、外观、留白与高亮；离开阅读页后不再启动或继续翻译，等待 ready 的续体都会被唤醒；想法写库串行、关闭面板不闪白；窄屏摘录栏不溢出；笔记列表占位与重复查库；删除确认区分想法与卡片、防连点；多层阅读页的返回手势代理与 leave；设置页草稿先提交再测连接、测试结果防过期、Key 输入框不触发密码自动填充；外部链接只允许 http(s)；安全区变化异步更新；余额不足从设置返回续翻。iOS 测试 51 条全过。

## 手机端 M1 · 订阅源页与导入（2026-12-18）

分支 `claude/ios-m1-feeds-e94199`（从 M0 切出）。只改了 `ios/VersoPhone/Feeds/`、`ios/VersoPhone/Settings/SubscriptionSettingsSection.swift`、`ios/VersoPhoneTests/FeedsTests.swift`；**没改 `App/` 下的共享文件**，也没改核心模块。

- **M1-01**：`FeedsMapper`（纯函数）把订阅树 + 计数 + 展开状态 + 排序设置映射成行（文件夹在前、展开的文件夹下面跟它的源、再是顶层源；排序规则同 Mac 侧栏，只在文件夹内排）；`FeedsStore` 用 `observeTree / counts.observe / settings.observe / notes.observe / events` 订阅，写操作后不手动刷新。定时刷新用核心的 `RefreshScheduler`：回到前台时按「距上次更新还差多久」计时，进后台停。
- **M1-02**：订阅源页（根）：大标题「订阅」，右上角设置 + 添加菜单（添加订阅源 / 新建文件夹 / 导入 OPML）；2×2 入口（全部 / 未读数 / 星标数 / 笔记=摘录数）；文件夹点箭头展开、点名字进 `.articles(.folder)`；源进 `.articles(.feed)`；出错源名字下红字「更新失败：……」，点红色图标弹操作单「重试更新 / 编辑订阅源 / 取消订阅」（取消订阅二次确认，文案同 Mac）；长按：源「重命名 / 移动到文件夹（含新建文件夹并移入）/ 编辑订阅源 / 重试更新 / 取消订阅」，文件夹「重命名 / 解散文件夹」；下拉刷新全部；底部「N 分钟前更新」/「正在更新 x/y」；刷新结果用底部短提示。编辑订阅源表单（名称、文件夹、总是抓取全文、订阅地址、上次更新）。
- **M1-03**：空状态（「还没有订阅」+ 导入 OPML 主按钮 + 添加订阅源；没填 Key 时「还没填 DeepSeek API Key」卡片，「去填写」push `.settings`，Key 状态用 `SettingsService.get()` 的 `ApiKeyStatus`，页面出现时重查）。导入 OPML：系统文件选择器 → `LiveOPMLService.importFile`，进度卡片可取消，完成后提示「导入了 N 个订阅源、M 个文件夹，跳过 K 个（已订阅或网址无效）」，刷新由导入服务自动开始，失败的源标红并提示几个失败。添加订阅源：系统表单，粘贴网址 → 查找（自动发现，多个候选可选）→ 名称 / 文件夹 / 总是抓取全文；网址不合法、找不到订阅源、已订阅都有提示。
- **M1-04**：设置页「订阅」一节：导入 / 导出 OPML（`fileExporter`）、自动刷新间隔、订阅源排序、显示未读数（Dock 角标、隐藏已读的源等不适合手机的不放）。
- **M1-05（模拟器验收修正）**：`.opml` 没有 App 声明类型，`UTType(filenameExtension:conformingTo: .xml)` 生成的动态类型和「文件」里的对不上，文件是灰的；改成不带 conformingTo，并允许 `.data`。行里的按钮从 `.borderless` 改 `.plain`，否则文字被染成强调色。
- **测试**：`make ios-test` 10 条（新增 7 条：折叠 / 展开 / 计数覆盖 / 错误文字 / 排序 / 文案，以及空库导入一份 OPML → 树 → 自动刷新失败标红 → 再导入全部跳过；刷新只连 127.0.0.1:9，不联网）；Mac `make test` 211 条通过。
- **验收（iPhone 18 Pro 模拟器）**：空库 → 空状态 → 从「文件」导入 6 个源 2 个文件夹 → 订阅源树、未读数、文件夹展开、404 源红字 → 操作单 → 取消订阅确认 → 长按菜单移动到文件夹 → 设置页导出 OPML（「文件」里得到 Verso.opml）→ 添加订阅源校验提示。截图在 `build/m1/`（不入库）。
- **踩坑**：iOS 26 起 `confirmationDialog` 挂在整页上时显示为指向页面顶部的气泡，不是底部操作单；功能正常。模拟器里文件选择器 / 导出面板第一次弹出要 3–5 秒，期间是白屏。
- **还剩**：笔记入口 push `.notes`、Key 填写都归 M3/M4；文件夹拖动排序、「全部标为已读」没做（Mac 有，设计稿没要求）。

- **Gemini 审查修复（M1-07）**：返回订阅源页后定时刷新复用同一个 scheduler 并重新排期（进子页面阅读时不停，只在进后台时停）；设置页导入/导出与进度浮层挂到外层 Form；编辑页「取消订阅」等 sheet 关完再弹确认；刷新状态用 defer 兜底；只手动刷新时停定时器、时间回拨夹紧；新建文件夹清空旧文本、发现订阅源的过期结果丢弃、空标题不能添加；文件选择失败给提示。iOS 测试 15 条全过。

## 手机端 M2 · 文章列表与速览（2026-12-18）

分支 `claude/ios-m2-articles-3fabf2`（从 M0 切出）。只改了 `ios/VersoPhone/Articles/` 和新增 `ios/VersoPhoneTests/ArticleListStoreTests.swift`，没动 `App/` 下的共享文件。

- **M2-01 Store**（`ArticleListStore.swift` / `ArticleListModels.swift`，逻辑照 Mac 版 `ArticleListStore` 移植）：每页 50 条游标分页，滚到底部附近取下一页；按「今天 / 昨天 / 更早」分组；行数据 `ArticleRowModel`（Equatable 值类型）在 Store 里算好；「未读」范围只查未读，点开 / 滑动标已读的行就地变灰、留到离开页面（Store 放在页面的 `@State`，push 阅读页再回来还在）；监听 `observeTree`（源名、图标、更新时间）、计数（标题下「N 篇 · X 分钟前更新」）、事件（`.titleTranslated` / `.translationStatus` 就地更新，`.refreshDone` 合并新文章）。全部标为已读不弹确认，底部提示条「已将 N 篇标为已读 · 撤销」10 秒；撤销调 `ArticleService.undo` 并把那几行恢复成未读。速览进入时把已加载的非中文、没译文的标题交给 `TranslationService.translateTitles`，翻页后接着翻；没 Key 时静默停下、显示原标题，其他错误出提示条。
- **M2-02 界面**（`ArticleListView.swift` / `ArticleRowViews.swift`，设计稿 `List.dc.html`、`Skim.dc.html` 方案二）：`List(.plain)`，系统大标题 + 小字副标题，组名吸顶（实底色）；行：未读圆点、源图标（加载不到用首字 + 固定底色）、源名 · 相对时间 · 已翻译、星标、原标题 3 行（未读加粗）、译文 2 行、64pt 缩略图。速览：小标题「未读 / 速览 · N 篇」，一行一条（译文标题，没有就原标题）+ 星标 + 时间。右上角 速览切换 + 全部标为已读（两种模式按钮位置不变，没照设计稿在速览里调换顺序）。左滑加/去星标，右滑切换已读/未读；下拉刷新当前范围（单源 / 文件夹里的源 / 全部）；空状态（没有未读文章 / 还没有星标文章 / 这里还没有文章）。
- **M2-03 测试**：`ArticleListStoreTests` 11 条（分组边界含未来时间、空组省略、行映射含无标题/播客封面/中文源、分页不重不漏、未读范围保留刚读的行并写库、全部已读+撤销只影响本范围、没有未读时的提示、空范围、速览只送非中文标题、没 Key 不报错、事件更新标题），内存库 + 真实 FeedsKit。`make ios-test` 14 条全过，`make ios-build`、Mac `make test` 通过。
- **模拟器验收**（iPhone 18 Pro Max，`work.db` 副本 18840 篇）：未读 / 全部 / 不存在的源（空状态）、速览（无 Key 显示原标题）、全部已读 → 撤销、左右滑、连续翻页、下拉刷新（新增文章进「今天」、「刚刚更新」）逐项截图确认。
- **踩到的坑**：① App 目标默认主线程隔离，`UIColor { trait in … }` 动态颜色的闭包会被 SwiftUI 在渲染线程上调用，继承主线程隔离直接 `dispatch_assert_queue` 崩溃——放颜色的类型要标 `nonisolated`（`ArticleListPalette`）。② 页面先显示 `Color.clear` 再换成 List 时，导航栏一直是小标题；占位也要用 `List`。③ 提示条整条加 `onTapGesture` 会吃掉「撤销」按钮的点击。④ Mac 的 `make test` 偶发失败（`TitleTests` 的请求次数断言、`VersoStorageTests`），本分支没改 `Sources/`，重跑即过。
- **没做 / 留给后面**：列表标题的 `listTitleMode`（只显示译文）没接；速览标题没有 Mac 那样「严格从上到下逐条出现」的缓冲；从阅读页「标为未读」后返回，列表要靠 M3 发事件或下次进入才更新（目前只在点开时本地标已读）；缩略图用 `AsyncImage`，没有额外缓存。

- **Gemini 审查修复（M2-05）**：空列表下拉刷新后能继续翻页；从阅读页返回按 id 核对刚打开和屏幕内各行的已读/星标/译文标题；速览快速开关不再卡死标题翻译；翻页失败显示「重试」；全部已读后翻页再撤销恢复分页游标。iOS 测试 19 条全过。

## 手机端 M5 · 合并与整体点测（2026-12-19）

M1 / M2 / M3+M4（各含 Gemini 审查修复）合并进本地 main，再在 `ios-integration` 上整理。

- **M5-01 统一重复实现**：三份相对时间合成 `App/PhoneTime.swift`，两套订阅源图标合成 `App/FeedIcon.swift`（同一个源在各页颜色相同），删掉占位页。
- **M5-02 点测修正**：强调色改成 Verso 靛蓝（资源目录 `AccentColor` / `OnAccent`）并加上 App 图标；开发语言改成中文，系统选字菜单不再是英文；设置「自动翻译列表标题」「列表标题：只看译文」接到文章列表；更新失败的操作单从红色图标处弹出；笔记页计数文字加深。
- **模拟器点测**（新建的 iPhone 17e，390pt 宽，空库 + 本地订阅源 + 模拟 DeepSeek）：空状态 → 导入 OPML → 404 源标红 → 填 Key → 未读列表 → 阅读页流式翻译 → 选中记想法 → 点已有高亮 → 标为未读后返回列表圆点恢复 → 速览 → 全部已读与撤销 → 笔记跳回原文 → 删除确认 → 编辑页取消订阅的确认框；浅色和深色都看过。
- **测试**：iOS 80 条、Mac 211 条、JS 51 条全过。
- **没做**：真机还没装过；真实 DeepSeek Key 没试过；单语模式段尾的「原文 / 译文」小标签；阅读页点空白处收起摘录栏；图片加载失败走本地代理（Mac 端正在做，手机的 scheme handler 没有对应实现）。
- **M5-03 订阅源页改紧凑**（真机试用反馈）：系统列表默认的上下边距叠在 44pt 的行上，一行约 74pt，改成正好 44pt；顶部四块改成一行式；出错原因只留一行（完整内容在操作单里）；展开的文件夹重开 App 后保持（同 Mac）。6.9 寸屏展开文件夹后一屏从约 8 行变成 14 行。iOS 测试 81 条全过。
- **M5-04 订阅源页两端对齐**（真机试用反馈）：文件夹行和订阅源行共用「箭头 | 图标 | 名字 …… 数字」一套列，名字和分隔线左对齐；数字右对齐并和顶部四块一致，出错图标移到数字左边，不再把数字顶歪。源不再比文件夹名多缩进，层级靠箭头和粗体区分。
- **M5-06 下一篇**：文末加「下一篇」卡片（标题、译文标题跟着阅读模式显示，源名），顺序由进来的列表决定（`ReadingSequence`，列表打开文章时交给 `Router`）；「未读」里跳过已读，翻到页尾自动再取一页，最后一篇显示「已经是最后一篇」；从笔记列表进来不显示。点了原地替换导航栈里的这一层，返回直接回列表。列表改由阅读页真正退出时通知核对状态：换篇瞬间系统会让列表短暂出现，原来按「出现」核对会把刚打开的文章改回未读。另修：链接后的「↗」在 iOS 上被画成 emoji。iOS 测试 84 条全过。
- **M5-07 常用按钮放底部**：订阅源页的设置 / 添加、文章列表的速览 / 全部已读、阅读页的「⋯」都从右上角移到底栏。阅读页底栏只放三组（星标、对照切换、「⋯」）：390pt 宽放不下第四组，系统会把多出来的折成嵌套菜单，所以「Aa」改成「⋯」里的「字号与字体」（从底部弹出时离手指最近）。
- **M5-08 划线分享**：摘录栏加分享按钮（选中文字、点开已有高亮都有），笔记列表左滑也能分享；选中文字直接分享不会存成高亮。面板里预览分享图，选样式、尺寸、对照 / 译文 / 原文、想法、来源，再交给系统分享面板。内容规则用 `VersoModels.ShareContent`，排版视图直接引用 Mac 的 `ShareImageViews.swift`（字体差异在 `Share/ShareImageSupport.swift` 补，**改那份文件要两端都编译**）。iOS 不带宋体，图里的中文是苹方，和 Mac 版不同。存到相册需要 `NSPhotoLibraryAddUsageDescription`。
- **M5-09 订阅源页顶部四块圆角一致**：原来放在列表行里，系统按分组的大圆角再裁一次，最外面四个角更圆；改放到分组标题里（标题会把层级色变灰，文字颜色要写死成 `label` / `secondaryLabel`）。
- **M5-10 对照时译文比原文深**（用户要求，只改手机 `reader-phone.css`）：译文用最深的标题墨色（先用过正文墨色，用户要求再深一点）、原文用原来译文的灰，小标题和加粗同样处理；大标题不变，只加深它的译文。文中没有译文（中文文章、没翻译）或只看原文时，原文仍是正文墨色。Mac 没改。

## 只看译文重新排版（2026-12-19，Mac + 手机）

- **原因**：只看译文时，原文段落被隐藏、译文是跟在后面的附加块，拿不到标题、图注、列表等元素自己的样式；各级标题变成同样大小，图注变正文，列表项挤在一起，手机上列表项译文字号算成 0（看不见），段落里的图片跟着原文一起消失。
- **改法**：只看译文时译文住进原文元素里（`reader-bridge.js` 的 `fillWithTranslation` / `place`），原文文字包进 `[data-verso-orig]` 隐藏，图片和音视频留着；切回对照 / 原文完全还原。`reader.css` 删掉原来给译文单独写的一套标题样式。译文缓存键不受影响。
- **检查**：真实库副本 29 篇已译文章、1571 段，译文与对应原文元素的字号、字重、颜色、对齐、字体全部一致。JS、Mac、iOS 测试全过。`make smoke-translate` 有两项「译文透明」失败，改动前的资源同样失败（坑 30）。

## 「总是抓取全文」默认全开（2026-12-19，Mac + 手机）

- **原因**：OPML 不带这个开关，导入一律写成关；手动添加 Mac、手机规则又不同。手机端还没有「打开文章自动抓全文」。
- **改法**：手动添加（两端）和 OPML 导入都默认打开。导入后的第一轮刷新不给刚导入的源抓历史文章的网页（`refreshAfterImport`，37 个源约 1500 篇），旧文章打开时再抓，之后的新文章在刷新时抓。
- **手机打开文章自动抓**：判断同 Mac（`FullTextPolicy.shouldAutoFetchOnOpen`），抓完再开始自动翻译，最多等 6 秒，抓不到就按原文翻译、不提示；已有译文的不抓；每篇每次运行只试一次。
- **手机已有的源**：升级后第一次启动统一打开一次（`enableFullTextOnce`），之后手动关掉的不再动。Mac 已有的源不改。

## 图床拒绝空 Referer 的图片（2026-12-19，Mac + 手机）

- **原因**：少数派图床（`cdnfile.sspai.com`）对不带 Referer 的请求返回 403；阅读页是 `no-referrer`，手机列表的 `AsyncImage` 也不带。
- **改法**：正文图片加载失败时 `reader-bridge.js` 改走 `verso-reader://app/image-proxy?url=…`（只认 http / https），由 App 先不带、遇到 401 / 403 再补同源 Referer。Mac 复用 `VersoImagePipeline`；手机是 `App/PhoneImages.swift`，列表缩略图和源图标也换成它（`RemoteImage`，解码时缩到 400 像素）。
- **检查**：模拟器里用真实的少数派图片确认阅读页和缩略图都能加载。正文图片是懒加载的，测试时 WKWebView 要有尺寸、放进窗口，否则既不加载也不报错。
- **没做**：手机上点图片是用系统浏览器打开原图，少数派的图在那里仍是 403。

## 手机订阅源页去掉箭头列（2026-12-20，M5-13）

- **原因**：M5-04 让文件夹和源共用「箭头 | 图标 | 名字 …… 数字」，但箭头列只有文件夹用，源的左边空一格，左边缘一进一出。
- **改法**：箭头移到文件夹名后面，列变成「图标 | 名字 …… 数字」。点箭头（44pt 宽）展开，行内其他地方都进文件夹；名字太长时先截断名字，箭头和数字保留。
- **检查**：iPhone 17e 模拟器看过收起、展开、出错源、超长文件夹名，点击展开和进文件夹正常；iOS 测试 95 条全过。
- **没做**：展开的文件夹里的源和后面没分类的源样子相同，没有额外区分。

## 审查后的修复（2026-12-22，FIX-01 ~ FIX-04）

- **FIX-01 中文网页乱码**：响应体原来一律按 UTF-8 解码。现在合法 UTF-8 直接用，否则按 BOM、响应头、XML 声明 / `<meta>` 里的编码解码（`BodyDecoder`；GB2312 / GBK 按 GB18030）。没有声明编码的非 UTF-8 网页仍会乱码。
- **FIX-02 更新包校验**：拿不到校验值（校验文件下载失败、Release 里没有）时按失败处理。没有检查签名者是谁。
- **FIX-03 自动备份**（只有 Mac）：升级表结构前备份到 `backups/rss.db.migrate-<时间>-v<旧版本>.bak`（留 3 份，备份失败就不升级）；启动 10 秒后和之后每小时检查，当天没有就写 `rss.db.daily-<日期>.bak`（留 7 份）。备份做完整性检查后才改名、才清理旧的。备份和库在同一块硬盘上，防不了硬盘损坏。
- **FIX-04 阅读页**：段落 id 按位置编号，正文换了就不能按 id 对齐。翻译途中抓到全文时，先停下翻译，收到结束事件后整篇重新加载，再接着翻（已译段落走缓存）；Mac 和手机都改了。Mac 的网页进程退出后自动重画当前文章（同一篇 10 秒内再退出就不再重画）。
- **检查**：Mac 471 条、JS 55 条、iOS 96 条全过；`make smoke-fulltext` 在旧代码上失败、新代码上通过。

## 0.10.0 发版（2026-12-22）

- **FIX-05**：打包时 SDK 版本取不到却照样成功（包里是 `sdk n/a`），改为 `--sdk macosx`，取不到就中止；关掉系统的窗口状态恢复，换签名证书后不再出现没有窗口的情况。
- **试打包**（临时副本，自建证书「Verso Local Dev」签名）：包内没有邮箱；迁移、覆盖安装、自检、zip / dmg 签名和校验值都通过；Mac 测试 471 条全过。
- **签名**：`package-dmg.sh` 默认改用「Verso Local Dev」，证书名里有邮箱就中止。代价是没有 Team ID，更新后第一次读 Key 可能弹授权框（坑 13）。
- **没做**：没有从界面点「更新」走一遍 0.9.0 → 0.10.0。

## 阅读位置、上一篇 / 下一篇、缩略图开关（2026-12-26，RK-01 ~ RK-08，未发版）

- **来历**：「把 RSS 做成书」的方向放弃，从 main 重新开始，只搬这三项（只有 Mac）。侧栏、未读数、Dock 角标、启动页都和 v0.10.0 一样。
- **阅读位置**：滚动停下、切换文章、去笔记、进速览、退出时保存；重新打开先按段落内容找，找不到按百分比；读到末尾或手动标已读后清掉。停在 10%–85% 的在所有文章列表里标「读到 40%」。数据库升到 v7，只加 `article_progress` 一张表。
- **上一篇 / 下一篇**：只在单个订阅源的列表里读时出现在文末，顺序和列表一致。
- **缩略图开关**：设置 → 外观 → 文章列表，默认开；已读文章的缩略图变淡。
- **顺带修的**：窗口窄、侧栏宽时三栏被裁；换范围后没滚到选中的文章；列表加载途中改的已读会被旧数据盖回去；侧栏按钮的无障碍名称都读成「订阅」。
- **检查**：真实库副本 v6 → v7 后原有 12 张表逐行内容不变，译文缓存对账 100%；浅色、深色、1000 宽窗口、退出重开都在真实界面走过。
- **取舍**：「全部标为已读」不清阅读位置（它可以撤销）。
- **没做**：手机端的阅读位置和上一篇 / 下一篇。

## 专注模式、正文不能伪造按钮（2026-12-26，FM-01 ~ FM-08，未发版）

- **专注模式（只有 Mac）**：读文章时按 F、点工具栏的「专注阅读」或用「显示」菜单进入，只剩正文和底部 2pt 进度线。鼠标移到窗口顶部（或按 Tab）出工具栏，旁白打开时一直显示。F、Esc、「退出专注」退出；Esc 先收浮层、笔记抽屉、Tab 叫出的工具栏。前 3 次进入有提示。F 可在设置里改；以前把别的操作改成 F 的，保留用户的，专注另找一个键。
- **正在读的那段不动**：先通知网页记下位置，再改布局，网页按窗口底对齐；窄窗口重新换行、翻译途中、系统全屏、惯性滚动没停时都一样，容差 1px，不误存阅读位置，WKWebView 不重建。
- **文末**：专注时任何文章列表都有上一篇 / 下一篇并标出订阅；离已加载的末尾不到 10 篇就自动取下一页，真的没有了才显示「后面没有了」。平时不变。
- **安全修复（Mac + 手机）**：订阅源正文能用 `data-verso-action`、`data-verso-retry` + `data-verso-for`、`data-verso-toc-idx` 冒充 App 的按钮（抓全文、打开订阅源、打开音频、花钱重试翻译、跳目录），还能用 `data-verso-orig-src` 谎报大图地址。改成点击动作登记在节点上（WeakMap），不看属性；`<label>` 会替用户点里面的按钮，净化时去掉标签、留下文字。
- **取舍**：抽屉宽 300、文末显示「3 天前」都沿用现有界面（设计稿是 340 和「约 6 分钟」，列表里没有字数）；翻译横幅在专注时放底部，不和工具栏抢位置；换范围、去笔记、进速览会退出专注；Dock 角标不受影响。
- **没做**：App 里没有查找功能，没有对应的 Esc 处理；手机端没有专注模式。

## 0.11.0 发版（2026-12-26）

- **内容**：专注模式（FM-01…09）、阅读位置、文末上一篇 / 下一篇、缩略图开关（RK-01…08）、正文伪造按钮的安全修复。
- **FM-09**：手动标为已读时，网页在作废之前刚好发出的位置上报会把位置又存回去；作废期间的上报不要。`make smoke-reading` 会稳定复现旧问题。
- **检查**：Mac 498 条、JS 93 条全过，`smoke-reading` 15 项、`smoke-focus` 47 项全过；iOS 96 条在 FM-08 时全过；安装包签名、校验值、v6 → v7 迁移、覆盖安装通过。
- **没做**：没有从界面点「更新」走一遍 0.10.0 → 0.11.0。

## 电子书第一期（2026-12-27，EB1 ~ EB3，未发版）

- **范围**：只有 Mac；EPUB 和 TXT，不解 DRM；单窗口。规格见本地 `docs/电子书第一期方案.md`。
- **地基（EB1）**：新模块 `VersoBooks`；数据库 v8 只新增 `books`、`book_chapters`、`book_toc`、`book_progress`、`book_excerpts`、`chapter_translations`。章节正文不进主库，从 `books/<uid>/` 里的原文件按需取。
- **界面（EB2A / 2B / 2C）**：书架、侧栏、导入、首次打开；图书阅读视图；笔记按书、按章整理。
- **联调（EB3）**
  - 离开书回到打开它的地方，左上角写「书架 / 订阅 / 笔记」；⌘1 / ⌘2 各自停在原处，重新启动只回到书架、不自动打开书。
  - 目录里列着的书末注释改成附属内容：名字正好是「注释 / 尾注 / Notes」这类，并且至少六成的段落或字数是一条条注释，两个条件都满足才算。按章分的小节跟着它，不多出章。
  - 顺带修的：从书架回订阅时列表滚回顶上；从一章中间开始翻译会推走正在读的那段（只改书，文章不变）；读书时弹出订阅刷新失败的提示；封面有三种画法、百分比有两种取整；没有 BOM 的 UTF-16 中文 TXT 会认反字节序，读不出来。
- **检查**：Swift 608 条（57 + 106 + 91 + 14 + 35 + 305）、JS 115 条、iOS 96 条全过；18 项 `make smoke*` 全过，其中 `smoke-books` 44 项、`smoke-book-reader` 69 项（浅色、深色）、`smoke-shelf` 42 项、`smoke-book-notes` 34 项。`smoke-system` 去掉了一条过期的检查（系统工具栏早已换成自绘顶栏）。v6、v7 真实库副本升到 v8 后原有各表逐行不变，译文缓存对账 1560 / 1560。
- **速度**（发布版，186 万字、396 章的 EPUB，在真窗口里量）：解析预览 846 ms，确认到上架 30 ms；第一次打开 567 ms，再次打开 173 ms；呼出目录（411 行）39 ms；换章中位 15 ms、最长 27 ms。
- **取舍**：⌘2 回到的是「读到的地方」，只是跳去看一眼的位置（注释、摘录）不算；注释用短语而不是编号开头、书里也没标明的，仍算正文。
- **审查后修的（EB3-08）**：在书架期间刷新出超过一页的新文章，回订阅时列表中间会缺一段；一两个字的章名误判成正文里已有标题；没关上的 `<embed>` 吞掉后面的正文。
- **书文件备份（EB3-09）**：每小时看一次，新导入的书备份到 `backups/books/<uid>/`（同一块盘上是 APFS 克隆，几乎不占空间；坏文件不备份）；打开书时文件不见了自动拿回来，备份也没有就让用户重新选原文件，内容一模一样才接上。书删掉后备份再留 7 天。和数据库备份在同一块硬盘上，防不了硬盘损坏。
- **注释和想法放在正文旁边（EB4-01，设计稿 ⑲–㉔）**：右边空白够 262px（窗口约 1184 宽以上）时，写了的想法一直在旁边，注释点了才出现、再点收起、滚出屏幕自动收；挤在一起的往下让，长的想法只露两行。不够宽时注释就地弹出、想法是圆点。改想法的面板盖在那条旁注上。看双语时注释也给译文（`translateNote`，单独一次请求，和那一章共用缓存；这一章没翻过就不翻）。开笔记抽屉时正文尽量停在原处：窗口 1428 以上完全不动，1280 往左让 71px。
- **没做**：开新窗口、MOBI / AZW3、手机端。
- **没验证**：没有用真的鼠标从访达拖文件、在系统的选文件窗口里点选、把鼠标悬停到窗口边上（自查里走的是同一段代码、造出来的事件）；没有开旁白听过。

## 图书双页版式（2026-12-27，EB4-02 ~ EB4-05，未发版，设计稿 ㉕–㉘）

- **怎么用**：读书时“⋯ → 版式”选滚动或双页，默认滚动，对所有书生效，存在原有设置里（`bookLayout`），没动数据库结构。
- **翻页**：空格 / ⇧空格、← →、PageUp / PageDown、触控板、滚轮、两边的按钮。章末先看到“下一章”，再翻才换；章首往回翻到上一章的末页。
- **排版**：网页宽 1000 起放两页，每页最多 540，窄了是单页。中文段首缩进两字、两端对齐、段间不空，图和表下面补到整数行，左右两页的行对齐。
- **对照**：左页原文、右页译文，一对不拆开，超过一页高的接到下一页；译文陆续到达时，正在读的那段一直在页首（前面垫一截空白，往回翻时撤掉）。窄了退回上下对照。
- **位置**：仍按段落 hash 存。切换版式、改字号和窗口、专注、抽屉、换章、重开、网页进程被杀，都回到同一段；跨几页的长段回到那一页。
- **检查**：Swift 624 条、JS 135 条全过，`make ios-build` 通过；`smoke-book-spread` 63 项，`smoke-book-reader` 79、`smoke-books` 44、`smoke-book-notes` 34、`smoke-reading` 15、`smoke-focus` 47、`smoke-translate` 11、`smoke-book` 10 项全过。
- **速度**（发布版，16 万字、232 页的一章）：打开并首次分页 111 ms；翻一页的脚本耗时最长 1 ms，动画 0.2 秒；改窗口大小到排好 55 ~ 217 ms（连窗口本身的布局）。
- **审查后修的（EB4-06）**：用 8 本真实的 EPUB、70 章逐行量过，没有字和图被切或出页。修了四处：夹着长网址的中文段落不再两端对齐（字距会被拉开）；章名里带注释号时认不出、画了两遍（滚动版式也有）；翻译时看不到的段落攒 0.4 秒一起排，原来每来一段整章重排一次（长章 30–139 ms）；注释开着时滚一下先收起，原来没反应。新增 `make book-spread`。
- **和 Gemini 对过两轮后改的（EB4-07）**：章首往回翻只算回看；“从头开始读”能撤销；“移出在读”改成“暂时不读（保留进度）”，书架上写“停在 40%”；“回到刚才读的地方”的 × 改成“留在这里”；专注时旁边的想法收起来、留圆点；双页表格的短单元格不折行；“⋯”和侧栏去掉重复、灰掉的项。版式仍是所有书共用一个（Gemini 主张按书记，等用出需要再改）。
- **划译文时说明原文也存了（EB4-08，书和 RSS）**：整段原文本来就一起存，现在头三次会说一声。
- **代码审查后修的（EB4-11）**：翻页时收起高亮面板；滚轮连着拨到章末就停；很长的一章翻完马上关书也记得住；弹出的注释不再跳到左上角；长注释分批翻、译好一段存一段。
- **选中后标出对应段落：做了又去掉（EB4-08 ~ EB4-10）**：只能标到整段，选几个字却标出一大片，试用时觉得多余；左右对照本来就逐段对齐。译文常拆句、并句，按句序对会标错，没做到句子。
- **取舍**：双页里代码折行、表格压进页宽，不能左右滚，因为横扫是翻页；英文左对齐，不两端对齐；太宽的独立公式会被截住。对照时译文在网页结构里排在原文前面，旁白先读译文。
- **没验证**：没有用真的触控板和鼠标试过手感（自查用的是造出来的手势和按键）；没有开旁白听过，只确认了系统要露出后面的内容时会翻到那一页。

## 文章搜索、正文查找、存下网页（2026-12-28，SF-01 ~ SF-04，0.13.0）

- **文章搜索**（⇧⌘F，或列表顶上的放大镜）：搜标题、译文标题、作者、摘要、正文、译文，几个词用空格隔开、都要有。搜当前范围，「未读」里搜全部（找的多半是读过的）；搜不到时可以改搜全部。标题看不出原因时，摘要换成命中的那一句。打开后标出命中的词、停在第一处。换范围就结束搜索。
- **正文查找**（⌘F，⌘G / ⇧⌘G 或回车 / ⇧回车，Esc 收起）：文章和书都有，换章接着找，双页会翻到那一页。跳过去不算读到那儿；上面的图片后载入时，那一处留在原位。
- **存下网页**（⌘V、⇧⌘L、「+」菜单、添加订阅没找到订阅源时）：存进「存下的网页」，存过才在侧栏出现；同一个网页只存一次；能单独删除，划线和想法留在笔记里。列表按存下的时间排，原来的日期写在作者后面。
- **公众号**：参考了 HengOpenSkills 的 wechat-article-reader-skill（直读、只取 `#js_content`、区分原因），没用它把链接发给第三方的备用通道。另外支持没有 `#js_content` 的图片消息和短文字。试了 7 个真实链接，全部取到。
- **速度**（发布版）：真实库 1472 篇，搜不到时最慢 110 ms；2 万篇、650 MB 的库 2.2 秒。
- **取舍**：搜索不建索引，库不变大；以后文章多了嫌慢再加。macOS 14.0–14.1 没有自定义高亮，跳到哪一段就闪一下哪一段。
- **没做**：跨全书搜索；手机端；X 等要运行脚本才有正文的网页（会提示没找到正文）；公众号里的视频、语音。
- **没验证**：macOS 14 真机上的查找；没有用真的鼠标和输入法试过。
- **审查后修的（SF-03）**：查找后换模式、换章正文不再跳走；正文里没有命中、或很快换了文章时，网页的查找也停掉；存网页时去看别的了，只提示并给「打开」；公众号抓全文变短就算失败，不覆盖；回车不会留到下一次搜索才打开文章；短文字的标题按完整字符截断，不再因为切开 emoji 存不下来。
- **更新时核对签名者（SF-04）**：新包要满足正在运行的 App 的签名要求（同一个 Bundle ID、同一张证书），否则不安装。从源码构建、ad-hoc 签名的没有证书，不核对。

## 书的排版对齐微信读书（2026-12-31，BR-01，0.14.0）

- **起因**：书一直用文章的样式排（段间空一大行、右边不齐），书自带的居中、楷体、图宽全丢了；生僻字的小图被当成大图，把句子切断。
- **做法**：参数在微信读书网页版上量的（18px 字、行高约 1.9、段间半行、两端对齐、灰底白卡片双页）。书的 CSS 按白名单认几样带过来；首行缩进按用户要求默认关，留开关。
- **Mac**：默认双页，正文放在卡片上；顶栏新增「Aa」面板：字号 14–30（和文章分开）、背景（跟随 / 白 / 米黄 / 浅绿 / 深色）、字体、行距、版式、首行缩进。「⋯」里的版式挪到这里。
- **顺带修了**：开头就是题图的章不再多画一个章名；没有章名时上面不再空一截；写在小图标 alt 里的注释点得开。
- **检查**：Swift 测试、JS 测试全过；7 本真实的书（中英文、带表格和生僻字图）双页没有出页、被切、空白页；书的各套自查和搜索、阅读位置、专注的自查通过。
- **放弃的**：左右两页的行逐行对齐（和段间半行冲突，微信读书也不对齐）。
- **没做**：更多字体（要打包字体文件）。写在图标 alt 里的注释只有解析测试，手头没有这样的真书。

## 书里的图文环绕、边框和底色块（2026-12-31，BR-02，0.14.0）

- **环绕**：书里写了靠左、靠右的图和图文块照样环绕，宽度跟书走，最多占一半多一点；旁边放不下 8 个字（手机、大字号）时改成上下排；对照阅读时不环绕，右边留给译文。
- **边框和底色**：认各种写法，粗细分两档；白底不算；挨着的几段同样的框连成一块；底色按背景调过，深底调淡、字仍用正文颜色；整章套在一个壳里的不画。
- **顺带修了**：手机大字号时越往后翻正文越往左偏；旁白、系统查找跳去章末附近停在半路。
- **检查**：Swift、JS、iOS 测试和书的自查全过；7 本真实的书没有出页、被切、空白页；《沟通的艺术》的环绕图、Show Your Work 的黄线引文框、《童年的消逝》的灰底标题在真的界面里看过。
- **没做**：圆角、虚线等线型（一律画成实线）；首字下沉。
- **留着的**：旁白跳到正好在一页最顶上的标题，会停在前一屏（WebKit 的限制）；`make smoke-book-spread` 在窗口被压矮时，「系统要露出后面的内容」一条可能因此失败。

- **选区和高亮的整块范围（BR-03）**：阅读页脚本的 `selectionChanged` / `highlightClicked` 多带一个 `bounds`，手机端用；Mac 不读，表现不变。

## 选中文字的操作条（Mac）（2026-12-31，BR-04，0.14.0）

- **样子和手机一致**：选中文字后，深色操作条贴着整段选区的下方弹出（放不下到上方，选了大半屏停在底部）：四种颜色直接划线、拷贝、写想法、查询（系统词典，24 字以内才有）、翻译（系统翻译面板，macOS 14.4 起）、分享为图片。文章和书一样，原来各写一份的两套浮层合成一份。
- **不变的**：写想法的输入框、草稿、Esc、点外面收起；点开已有高亮的面板；右键菜单。
- **顺带修了**：拷贝不带注释号（两端）。
- **检查**：Swift、JS、iOS 测试和笔记、书的自查全过；真窗口里看过文章、书、跨两页、深色，点过写想法、翻译，查询能弹出。

## 划线的样式、操作条改小（2026-12-31，BR-05，0.14.0）

- **操作条**：改成一行小条，松开鼠标才出现，先放文字上方。点「划线」后留在原处，上面叠一排样式（涂色、横线、波浪线）和颜色，「划线」换成「取消划线」；照微信读书的样子。改 BR-04 里「先放下方、直接点颜色」的做法。
- **库**：`excerpts` 加一列 `mark_style`（v9），以前的划线都是涂色；旧版本打开新库不受影响，只是都画成涂色。
- **点已有高亮**：没写想法的出操作条，写了的仍打开面板；面板里也能换样式。
- **检查**：Swift、JS、iOS 测试全过（含 v8 → v9 升级）；笔记、书、搜索、分享的自查通过；真窗口里看过书和文章。

- **代码审查后的修正（BR-05）**：拷贝代码留缩进和空行、表格用制表符分格、外链的字不再丢；笔记页和文章笔记栏撤销删除时带回划线样式；书里隐藏的段落不翻译、不露出译文；书的 CSS 认 `!important`、`inherit`、带空格的 `rgb()`，规则数量有上限；底色块里有生僻字小图时底色不断开；开头的图有图注或 alt 是别的描述时，照样写章名（没有 alt 的照片仍认不出来：手头 9 本书里以图开头的章，图里都写着章名）。

## 0.14.0 发版（2026-12-31）

- **内容**：书的排版对齐微信读书、「Aa」面板、选中文字的操作条、划线样式（BR-01 ~ BR-05）。
- **检查**：Swift 671 条、JS 151 条、iOS 135 条全过；11 项 `make smoke*` 全过；真实库副本 v8 → v9 后除新列外各表逐行不变，译文缓存对账 2115 / 2115；安装包签名和 0.13.0 是同一张证书，包内没有邮箱；覆盖安装通过。
- **没做**：没有从界面点「更新」走一遍 0.13.0 → 0.14.0；官网的双页截图还是旧版式。

## 阅读页：上面后到的译文不推走正在读的那段（2027-01-02，MB-01，0.15.0）

- `loadArticle` 多一个可选的 `steady`：从文章中间接着读时，标题译文、上面段落的译文后到，眼前这段不动。书原来就这样；文章不带时和原来一样，Mac 没有带。
- **检查**：Mac 测试、JS 测试全过。**没做**：没有跑 `make smoke-*`。

## 整理订阅（2027-01-02，MB-06，0.15.0）

- 文件菜单和侧栏「+」里的「整理订阅…」：每个源最近 60 天发了几篇、打开过几篇，从没打开过的排最前，可以全选、一次退订几个，先确认。
- **取舍**：只有退订，没有「静音」（要改表，先看退订够不够用）。
- **检查**：`make smoke-feed-review` 在真实库副本上走过：37 个源里 15 个一篇都没打开过；浅色、深色都看过。勾选框没有用真的鼠标点。

## 应用内更新走通（2027-01-02，MB-07，0.15.0）

- `make smoke-update ONLINE=1`：0.1.0 → 99.0.0 检查、下载、校验、替换、自动重启、清理都对，重启后还是原来的库；换一张证书签的包被拒绝，旧版本没动；线上的 v0.14.0 能查到、能下载、校验值对，和本机这张「Verso Local Dev」对得上。以前几次发版都没走过这条路。
- **没覆盖**：正式的 Bundle ID 用 `open` 重启（自查用的开发版是直接启动的，正式版一启动就会打开真实的库，不能拿来试）；按钮是程序调的，不是鼠标点的。

## 同步的核心（2027-01-02，MB-08，没有接到界面，用户感觉不到）

- 两台设备之间同步：订阅（名称、文件夹、总是抓全文）、已读（最近 60 天）、星标、文章读到哪、文章里的划线和想法。传输是接口，现在只有测试里的假服务器，接 iCloud 要付费账号。
- **规则**（先按「不丢用户写的字」定的，可以改，都在 `SyncMerge`）：只有一边改过的听那一边；同一条想法两边都改，两段都留、新的在前；一边删划线一边改想法，留下改过的；一边退订一边改名，后做的算数；刚加入的设备不会因为别处退订过而被删订阅；挂在卡片上的划线不会被别的设备删掉。
- **检查**：14 组测试，其中三台设备随机操作 120 步再同步，25 组全部一致（临时跑过 400 组）。真实库核对一次：第一次 1.2 秒，之后 0.2 秒（调试版）。
- **没做**：书和书里的划线、卡片、存下的网页、译文、设置、文件夹顺序；iCloud 传输；界面和开关；什么时候自动核对、同步。

## 改订阅地址（2027-01-02，MB-09，0.15.0）

- 起因：阮一峰的源订的是 FeedBurner（Google 的转发），经代理连过去 61 次里断了 14 次；博客官方源 15 次都通。两边的文章编号（guid）不同，重新订阅会重复。
- 「编辑订阅」里的地址可以改：先抓一次新地址，抓不到、是网页、已经订阅过就报错、什么都不改。按文章链接认出旧文章（不计 http / https、www.、末尾斜杠、utm_ 参数），只换它的 guid，已读、星标、划线、译文、阅读位置都跟着原来那一行。
- **取舍**：几篇文章共用一个链接时分不清，不认，可能重复；正在刷新的源要等刷新完才能改。
- **检查**：5 条新测试；真实库副本里从面板把阮一峰的源换成官方源：前后都是 10 篇、9 篇已读，没有重复（那个源没有星标和划线，这两样由测试覆盖）。
- **没做**：同步（MB-08）用订阅地址认源，换地址在别的设备上会被当成退订加新订阅，接 iCloud 之前要处理。

## 审查后的修正（2027-01-02，MB-10，0.15.0）

- **整理订阅**：打开记录是 0.8.0 才有的，之前读过的源会被列进「一篇都没打开过」，还能一键全选退订。改成从有记录那天算起，面板上写明哪天；记录不到两周时不劝退。分组改叫「这段时间没打开过」。
- 恢复备份时可以指定几项设置照现在的、不跟着备份回去（`LibraryDatabase.keepSettings`）。
- **检查**：Mac 测试全过（新增 3 条）；`make smoke-feed-review` 在真实库副本上走过：从 12 月 15 日算起，没打开过的由 15 个变成 12 个，浅色看过。

## 0.15.0 发版（2027-01-02）

- **内容**：整理订阅（MB-06、MB-10）、改订阅地址（MB-09）；同步的核心（MB-08）随代码带上，没有接到界面。表结构没有变（仍是 v9）。
- **检查**：Swift 698 条、JS 151 条全过；11 项 `make smoke*` 全过；`make smoke-update ONLINE=1` 通过。
- **没做**：没有从界面点「更新」走一遍 0.14.0 → 0.15.0。
