# S3-4 · translator.test.ts / titles.test.ts 的 Swift 移植（CoordinatorTests、TitleTests）

你的任务：把 `tests/translation/translator.test.ts`（约 30 个用例）和 `tests/translation/titles.test.ts`（7 个用例 + isMostlyChinese 参数表）逐条移植成 Swift 测试。对应验收条目 S3-23（原 `tests/translation/*` 每个用例都有对应的 Swift 测试），同时覆盖 S3-03、S3-05、S3-08、S3-09、S3-11、S3-12、S3-13、S3-14、S3-21。**建议在 S3-1（Pricing）完成之后再做**，因为有两个用例断言费用。

## 背景

Verso 是一个 macOS 本地 RSS 阅读器，正在把 Electron + React + TypeScript 版（仓库根目录 `src/`，行为基准提交 `bcd1ad0`）用 Swift + SwiftUI 重写，新代码在 `macos/`（纯 SwiftPM + Makefile，GRDB，Swift Testing）。现在是 S3「翻译」阶段：用用户自己的 DeepSeek Key 把英文文章逐段翻成中文对照。翻译核心（`TranslationCoordinator`、`DeepSeekClient`、事件分发、阅读页桥接）已经由 Claude 写好并提交，你负责下面这一块。

**工作树绝对路径**：`/Users/zhangluxi/Documents/Vibe coding/RSS阅读器/.claude/worktrees/swift-s3-6a4f28`
（下文的相对路径都相对于它；`macos/` 是 Swift 包根目录，命令都在 `macos/` 里跑。你可以直接读写这个目录里的文件。）

## 通用规则（务必遵守）

- **只改「要新建或修改的文件」清单里的文件**。别的文件只读不改；如果你认为别处必须改，停下来在汇报里说明，不要自己改。
- **不要执行任何 git 命令**（不 add、不 commit、不 checkout、不 stash）。
- **不要改** `src/`、`docs/`、`tests/`（仓库根目录的 TS 代码和测试）、`macos/Package.swift`、`macos/Makefile`。
- **不要碰任何数据库文件**（`macos/.local/`、`~/Library/Application Support/Verso/`），不要读取或打印任何 API Key，不要访问真实的 DeepSeek 接口。
- 代码风格按 `macos/CLAUDE.md`：2 空格缩进；中文注释，文件开头一两行说明这个文件做什么、对应哪个 TS 文件；核心服务只抛 `VersoError`（typed throws：`throws(VersoError)`）；SwiftUI 单个 View 的 `body` 不超过 50 行，复杂部分拆成子视图或计算属性；App 里引用设置模型要写 `VersoModels.Settings`（与 SwiftUI 的 `Settings` 重名）；`Task {}` 里的 do/catch 要写 `do throws(VersoError) { … }`。
- 测试用 Swift Testing（`import Testing`、`@Suite`、`@Test("中文描述")`、`#expect`），测试名和描述沿用原 TS 用例的中文描述。
- `make build` 必须零错误、**零警告**。

## 先读这些文件

1. `docs/Swift接口与验收.md` §2.5（`TranslationService`）、§5（DeepSeek 行为）、§7 的 S3 条目、§8.3–8.4。
2. 要移植的测试：`tests/translation/translator.test.ts`、`tests/translation/titles.test.ts`、它们用的 `tests/mocks/deepseek.ts`、`tests/helpers.ts`（`makeDeps` 的时钟固定在 `Date.UTC(2026, 10, 30, 8, 0, 0)`，即北京时间周一 16:00，高峰）。
3. 被测代码（只读）：`macos/Sources/VersoTranslation/TranslationCoordinator.swift`（`TranslationCoordinator` 就是 `TranslationService` 的实现；还有 `TitleFilter`）、`UsageService.swift`（`LiveUsageService`）、`BatchPlanner.swift`、`macos/Sources/VersoStorage/TranslationRepository.swift`。
4. 测试工具（只读，**直接用，不要改**）：
   - `macos/Tests/VersoTranslationTests/Support/TestEnv.swift`：`TestEnv(key:html:title:batchMaxItems:concurrency:timeout:clock:)` 建内存库 + 文章 1 + DeepSeekMock + `RecordingBus` + `TranslationCoordinator`（默认 concurrency 1、每批 2 条、超时 0.03 秒、退避不等待，与 TS 的 setup 相同）；`insertArticle(id:title:html:)`、`row(sql, args)`、`settings`（`LiveSettingsService`）、`secrets`。`RecordingBus` 有 `events`、`statuses`、`blocks`、`fatal`。
   - `macos/Tests/VersoTranslationTests/Support/DeepSeekMock.swift`：`Behavior`（`.ok / .hang / .network / .status(Int) / .badjson / .fence / .drop([id]) / .mangle([id]) / .sse([...], gateAfter:)`），`ds.queue`、`ds.fallback`、`ds.calls`（每次请求的 id 列表）、`ds.authHeaders`、`ds.delayMs`、`ds.peakInFlight`、`ds.models`、`openGate()`。
   - `macos/Tests/VersoTranslationTests/CoordinatorCoreTests.swift`：Claude 写的关键路径测试，**看它的写法**（怎么 start、idle、等待异步、断言）。
5. `macos/CLAUDE.md` 坑 19（async 测试里 GRDB 读要 `try await`，`#expect(try …)` 别放在 GRDB 闭包里）。

## 要新建的文件（只有这两个）

- `macos/Tests/VersoTranslationTests/CoordinatorTests.swift`：`translator.test.ts` 的移植，按原文件的 `describe` 分成几个 `@Suite`，每个 `it` 一个 `@Test`，描述沿用原中文描述。
- `macos/Tests/VersoTranslationTests/TitleTests.swift`：`titles.test.ts` 的移植；`isMostlyChinese` 的表用参数化测试，调 `TitleFilter.isMostlyChinese`。

## 对照规则

| TS | Swift |
|---|---|
| `c.t.get(1)` | `try await c.t.view(1)` |
| `c.t.start(1, 'continue', ids?)` | `try await c.t.start(1, mode: .continue, priorityBlockIds: ids ?? [])`；`'retry_failed'` → `.retryFailed`，`'retranslate'` → `.retranslate` |
| `c.t.idle()` / `stop` / `clear` / `retryBlock` / `estimate` / `translateTitles` / `testConnection` / `listModels` | 同名 async 方法 |
| `c.t.usageMonth()` | `try await LiveUsageService(db: c.db, settings: { () throws(VersoError) in try c.settings.settings() }, clock: FixedClock(ms: …)).month()`，时钟用 TS 的 `Date.UTC(2026, 10, 30, 8, 0, 0)`；**TestEnv 的 `clock:` 也要传同一个值**，因为用量记录的时间来自 coordinator 的时钟 |
| `c.deps.events` 里的 `translation:block / status / fatal` | `c.bus.blocks / statuses / fatal` |
| `expect(() => …).toThrow({code})` | `await #expect(throws: …)` 或 do/catch 断言 `error.code` |
| `await new Promise(r => setTimeout(r, 5)); c.t.stop(1)` | 轮询等到 `c.ds.calls.count` 达到预期再 `await c.t.stop(1)`（见 CoordinatorCoreTests 的 `stopAndContinue`），不要用固定 sleep 赌时序 |
| 自己包一层 fetch 统计并发 | `TestEnv(concurrency: 2)` + `c.ds.delayMs = 5` + `c.ds.peakInFlight` |
| SSE 用例（ReadableStream + restGate） | `.sse([DeepSeekMock.sseLine(...)…], gateAfter:)` + `openGate()`（见 CoordinatorCoreTests 的 `streamingThenStop`） |
| `c.settings.update({ price: … })` | `try await c.settings.update { $0.price = … }`（Swift 的 Price 是整个结构体，TS 的 update 对 price 是部分合并——见 `macos/Sources/VersoStorage/SettingsStore.swift` 的 merge，按 TS 实际语义写，结果对不上就在汇报里说明） |
| titles.test 的多篇文章 | `TestEnv(html: "", title: titles[0])` 后 `insertArticle(id:title:)` 插其余的 |

`CoordinatorCoreTests` 已经覆盖了几条（翻完整篇、没有 Key、停止续翻、SSE、视口优先、401、一批超时）。如果原 TS 用例断言的内容比 Core 里的多（例如超时用例后面还有 retry_failed、401 用例还断言 fatal 的 articleId），在 CoordinatorTests 里完整写一遍；完全相同的可以不重复，但在汇报的对照表里写明对应到哪个 Core 测试。

## 完成标准

在 `macos/` 目录下：
1. `make build` 零错误零警告（`swift build --build-tests` 也要零警告）。
2. `make test FILTER=VersoTranslationTests` 全过，连续跑 3 次都过（不能有时序导致的偶发失败）。
3. `make test` 全过。
4. **如果某个用例失败，而你认为是被测代码（Sources/ 下）的问题，不要改被测代码，也不要把断言改成迁就现状**：保留原断言，用 `withKnownIssue("原因") { … }` 包起来，并在汇报里详细写出失败现象和你的判断，由 Claude 修。

## 最后汇报

- 新建的文件、各有几个测试。
- 完成标准各条结果（贴输出最后几行）。
- **一张完整对照表**：原 TS 文件 → 每个 `it` 的中文描述 → 对应的 Swift 测试（`套件名.函数名`），一行都不能空（S3-23 要用）。
- 用了 `withKnownIssue` 的用例及原因；没把握的地方。
