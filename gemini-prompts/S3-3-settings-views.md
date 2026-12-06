# S3-3 · 设置窗口「翻译」「用量」两页（SwiftUI）

你的任务：写设置窗口里「翻译」和「用量」两页的 SwiftUI 视图。对应验收条目 S3-01、S3-02、S3-20、S3-21（界面部分）。数据和操作接口 Claude 已经写好，你只写视图。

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

1. `docs/Swift接口与验收.md`：§1 的 `Settings`、`ApiKeyStatus`、`ConnectionTest`、`MonthUsage`、`Price`；§2.6；§7 的 S3-01、S3-02、S3-20、S3-21。
2. Electron 版的界面（照着做，文案逐字沿用）：`src/renderer/src/features/settings/SettingsDialog.tsx` 的 `Translation` 函数（第 324–634 行左右，含 Key、接口地址、模型、测试连接、风格、引用样式、预计 tokens、列表标题、本月用量、单价）和 `SettingGroup` / `SettingRow`（第 32–70 行）。
3. Swift 侧接口（只读）：
   - `macos/Sources/VersoApp/Stores/AppStore+Translation.swift`：`apiKeyStatus()`、`setApiKey(_:)`、`clearApiKey()`、`testConnection()`、`listModels()`、`usageMonth()`，都是 `async throws(VersoError)`，错误的 `message` 可以直接显示给用户。
   - `macos/Sources/VersoApp/Stores/AppStore.swift`：`app.settings`（当前 `VersoModels.Settings`，改动后经 observe 自动刷新）、`app.updateSettings { $0.xxx = … }`（写回设置；校验失败时它自己弹提示条）。
   - `macos/Sources/VersoModels/Models.swift`：`TranslationStyle`（fluent / literal）、`ListTitleMode`（bilingual / translationOnly）、`Price`（四个可选单价，元 / 百万 tokens）。
4. 现有设置页的写法（照这个风格）：`macos/Sources/VersoApp/Views/Settings/GeneralSettingsView.swift`、`AppearanceSettingsView.swift`、`SettingsView.swift`（Tab 已经挂好，value 分别是 "translation"、"usage"，你不用改它）。
5. `macos/CLAUDE.md`（项目规则、坑 25、29）。

## 要新建或修改的文件（只有这些）

- 修改 `macos/Sources/VersoApp/Views/Settings/TranslationSettingsView.swift`（现在是占位）：`struct TranslationSettingsView: View { let app: AppStore … }`，**结构体名和 `init(app:)` 不许改**。
- 修改 `macos/Sources/VersoApp/Views/Settings/UsageSettingsView.swift`（现在是占位）：`struct UsageSettingsView: View { let app: AppStore … }`，同上。
- 可以新建 `macos/Sources/VersoApp/Views/Settings/TranslationSettingsParts.swift` 放拆出来的子视图（为了让每个 `body` 不超过 50 行）。

## 「翻译」页要有

用 `Form { Section … }.formStyle(.grouped)`（与现有两页一致）：
1. **API Key**：显示状态——已设置时显示掩码（`ApiKeyStatus.masked`，如 `sk-••••••••8f2a`），未设置时显示「未设置」；`SecureField` 输入 + 「保存」按钮（空串时显示服务返回的错误文案）；已设置时有「清除」按钮。保存成功后清空输入框。**Key 明文只存在输入框的 `@State` 里，保存后立刻清空，不许打印、不许写日志、不许放进别的状态。** 页面出现时（`.task`）调 `apiKeyStatus()`。
2. **测试连接**按钮（S3-01）：测试期间按钮禁用并显示转圈；成功显示「连接正常 · {latencyMs} ms」（TS 版的确切文案以 SettingsDialog.tsx 为准）；失败就地显示 `error.message`（401 时是「API Key 未通过验证。请到设置里检查 API Key 和接口地址。」）。
3. **接口地址**（`baseUrl`）：TextField，回车或失焦时写回（`app.updateSettings { $0.baseUrl = … }`）。
4. **模型**（S3-02）：可手动输入的文本框（回车 / 失焦写回 `model`）+「刷新模型列表」按钮（调 `listModels()`，期间禁用）；拉到列表后可以从菜单里选（选中即写回）。失败就地显示错误文案。
5. **翻译风格**：fluent / literal 两项，带 TS 版的说明文字。
6. **译文引用样式**（`translationQuoteStyle`）、**显示预计 tokens**（`showTokenEstimate`）两个开关，改了立即写回（S3-20：阅读页会即时生效，Claude 已接好）。
7. **列表标题**：「自动翻译列表标题」开关（`autoTranslateTitles`）和「列表标题显示」选择（双语 / 只看译文 → `listTitleMode`），文案照 TS。

## 「用量」页要有

1. **本月用量**：翻译篇数、输入 / 输出 tokens（千分位逗号，与 TS 的 `toLocaleString('en-US')` 相同）、估算费用（`¥` + 两位小数；`estimatedCost == nil` 时显示「—」）。页面出现时调 `usageMonth()`，并提供「刷新」按钮。
2. **单价**（元 / 百万 tokens）：高峰输入、高峰输出、非高峰输入、非高峰输出四个输入框（TS 的 `priceDraft` / 校验规则照搬：空 = 不填 = nil；非数字或负数不接受），提交时 `app.updateSettings { $0.price = … }`；旁边说明高峰时段（北京时间工作日 9–12、14–18 点）。改完单价后重新取一次用量。

## 完成标准

在 `macos/` 目录下：
1. `make build` 零错误零警告（注意 `body` 不超过 50 行；类型检查太慢时拆子视图）。
2. `make test` 全过（你不改测试，但不能弄坏）。
3. **不要**运行 `make dev` / `make smoke`（会启动 App 并可能读取钥匙串里的真实 Key），界面由 Claude 和用户点测。

## 最后汇报

- 改了 / 新建了哪些文件，每个文件里有哪些视图。
- `make build`、`make test` 的结果。
- 和 TS 版界面不同的地方、你自己定的文案（逐条列出），以及没把握的地方。
