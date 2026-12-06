# S3-1 · PricingCalculator（峰谷计价）+ PricingTests

你的任务：把 TS 版的 DeepSeek 峰谷计价移植成 Swift，并把 `tests/translation/pricing.test.ts` 的用例逐条移植成 Swift 测试。对应验收条目 S3-21（「峰谷计价通过 pricing.test.ts 的全部用例；没填单价时显示「—」」）。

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

1. `docs/Swift接口与验收.md` 的 §1（`Price`、`MonthUsage`）、§2.6（`UsageService.month()`：按北京时间峰谷分别计价，对应单价没填时 `estimatedCost == nil`）、§7 的 S3-21。
2. `src/main/services/translation/pricing.ts`（要移植的源码，25 行）。
3. `tests/translation/pricing.test.ts`（要移植的测试，34 行）。
4. `macos/Sources/VersoTranslation/Pricing.swift`（现在是占位，签名已定，**你来实现**）。
5. `macos/Sources/VersoTranslation/UsageService.swift`（调用方，只读）、`macos/Sources/VersoStorage/TranslationRepository.swift` 里的 `UsageRow`（只读）、`macos/Sources/VersoModels/Models.swift` 里的 `Price`、`EpochMillis`（只读）。
6. 参考风格：`macos/Tests/VersoTranslationTests/ScannerTests.swift`。

## 要新建或修改的文件（只有这两个）

- 修改 `macos/Sources/VersoTranslation/Pricing.swift`：实现两个函数，**签名不许改**：
  ```swift
  public enum Pricing {
    /// 北京时间周一至周五 9:00–12:00、14:00–18:00 是高峰
    public static func isPeak(_ at: EpochMillis) -> Bool
    /// 按每条记录所在时段分别计价，四舍五入到分；任一单价没填返回 nil
    public static func estimateCost(_ rows: [UsageRow], _ price: Price) -> Double?
  }
  ```
  去掉文件头的 TODO 注释，换成「移植自 src/main/services/translation/pricing.ts」的说明（保留 TS 里关于节假日不维护的那句说明）。
- 新建 `macos/Tests/VersoTranslationTests/PricingTests.swift`：`@Suite("DeepSeek 峰谷定价")`，三个 `@Test`，对应 pricing.test.ts 的三个 `it`，断言逐条照搬（9 个时间点、15 元、nil）。

## 实现要求

- 北京时间换算与 TS 相同：`at + 8 小时` 后按 **UTC** 读星期和小时（不要用本机时区）。可以用 `Calendar(identifier: .gregorian)` + `TimeZone(identifier: "Asia/Shanghai")`，或 `TimeZone(secondsFromGMT: 8*3600)`，结果必须相同。
- 计价：每行 `input * (高峰 ? inputPerM : offPeakInputPerM) + output * (高峰 ? outputPerM : offPeakOutputPerM)`，总和 `/ 1e6`，再按 JS 的 `Math.round(x * 100) / 100` 取两位（金额非负，`(x * 100).rounded() / 100` 即可）。
- 四个单价任何一个是 nil → 返回 nil（行为与 TS 的 `=== null` 判断相同）。
- 测试里的北京时间：写一个小工具把 `"2026-11-30T09:00:00"` 按 +08:00 解析成毫秒（例如 `ISO8601DateFormatter` 解析 `"2026-11-30T09:00:00+08:00"`）。`UsageRow(articleId: nil, input:, output:, at:)` 构造测试数据。

## 完成标准

在 `macos/` 目录下：
1. `make build` → `Build complete!`，没有 `warning:`。
2. `make test FILTER=PricingTests` → 3 个测试全部通过。
3. `make test` → 全部通过（不能弄坏别的测试）。

## 最后汇报

- 改了 / 新建了哪些文件（完整路径）。
- 上面三条命令的结果（贴最后几行输出）。
- 没把握的地方（例如时区处理、取整）。
