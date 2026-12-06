# S3-2 · 提示词与请求 body 的 TS 基准（make golden）+ PromptGoldenTests

你的任务：让 `make golden` 用 TS 版原始代码生成「完整请求 body」基准文件，再写 Swift 测试逐字节比对。对应验收条目 S3-04（「请求 body、提示词（两种风格、正文、标题）与 TS 版基准逐字相同」）。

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

## 背景细节

DeepSeek 有前缀缓存，所以提示词和请求 body 必须与 TS 版**逐字节**相同。TS 版在 `src/main/services/translation/deepseek.ts` 的 `chat()` 里用 `JSON.stringify({ model, temperature: 0.3, messages, ...response_format, ...stream/stream_options, ...max_tokens })` 生成 body 并交给注入的 `fetch`。Swift 版对应的是 `macos/Sources/VersoTranslation/DeepSeekClient.swift` 的 `DeepSeekClient.requestBody(_ req: ChatRequest) -> Data`（Claude 已实现，按同样的键顺序手工拼接）。提示词在 `macos/Sources/VersoTranslation/Prompt.swift`（S0 已逐字移植，有一个小基准 `Tests/Golden/prompts/s0-probe.json`）。

**基准必须是真正的 TS 输出**：在 Node 里 import TS 源码的 `chat()`，传一个假的 `fetch`，在假 fetch 里把 `init.body`（字符串）原样记下来，再返回一个合法响应让 `chat()` 正常结束。不要在脚本里自己拼 body。

## 先读这些文件

1. `docs/Swift接口与验收.md` §5（DeepSeek 请求格式）、§8.1（基准文件）、§7 的 S3-04。
2. `src/main/services/translation/deepseek.ts`（`chat`、`ChatRequest`）、`src/main/services/translation/prompt.ts`（`buildMessages`、`buildTitleMessages`）。
3. `macos/Scripts/make-golden.mjs`（**要改**：看 `writeGolden()` 里 `prompts` 那段；注意文件开头必须先 `await import('./ts-hooks.mjs')` 再动态 import `src/` 的 TS）。
4. `macos/Sources/VersoTranslation/DeepSeekClient.swift`（`ChatRequest`、`ChatMessage`、`requestBody`，只读）、`macos/Sources/VersoTranslation/Prompt.swift`（只读）。
5. `macos/Tests/VersoTranslationTests/ScannerTests.swift` 末尾读 `s0-probe.json` 的写法（定位基准文件用 `#filePath`）。
6. 调用方怎么组请求：`macos/Sources/VersoTranslation/TranslationCoordinator.swift` 里 `runBatch`（正文：json + stream，timeout 不进 body）、`requestWithRetry`（标题：json，非流式）、`testConnection`（json: false，maxTokens: 1，messages 只有 user「ping」）。TS 对应 `translator.ts` 的 `runBatch`、`requestWithRetry`、`testConnection`。

## 要新建或修改的文件（只有这些）

- 修改 `macos/Scripts/make-golden.mjs`：在现有 `s0-probe.json` 之后，**另外**写 `Tests/Golden/prompts/bodies.json`（保留 s0-probe.json 不变）。内容是一个数组，每项 `{ name, request: { baseUrl, model, json, stream, maxTokens, messages }, body }`，其中 `body` 是假 fetch 收到的原始字符串。至少覆盖这些用例：
  1. `body-fluent`：fluent 风格正文批次，有上文（prevContext），json + stream，含标题条目 `{id:"t"}` 和带 `<a data-i="0">`、`<strong>`、`<code>` 的段落；
  2. `body-literal`：literal 风格正文批次，没有上文（null），json + stream；
  3. `titles-fluent`、`titles-literal`：列表标题批次（`buildTitleMessages`，id 是数字字符串），json、非流式；
  4. `test-connection`：`messages: [{role:'user', content:'ping'}]`，json 不传，`maxTokens: 1`，非流式；
  5. `escapes`：文本里含 `"`、`\`、`\n`、`\t`、`\u0001`、`/`、中文、emoji `👋`、` `，模型名含 `/`。
  `make golden` 会重写整个 `Tests/Golden` 目录（segment、restore、readability、prompts 等）。跑之前先把 `macos/Tests/Golden` 复制到 `/tmp/golden-before`，跑完用 `diff -r /tmp/golden-before macos/Tests/Golden` 确认除新增的 `prompts/bodies.json` 外没有任何变化；如有变化，在汇报里列出（不要用 git 查看）。
- 新建 `macos/Tests/VersoTranslationTests/PromptGoldenTests.swift`：`@Suite("提示词与请求 body（S3-04）")`，读 `bodies.json`，对每一项用 Swift 构造同样的 `ChatRequest`（`messages` 用 `Prompt.messages(...)` / `Prompt.titleMessages(...)` 从**原始输入**重新生成，不要直接用基准里的 messages），断言 `String(decoding: DeepSeekClient.requestBody(req), as: UTF8.self) == item.body`。为此基准里还要存原始输入：每项加 `input: { kind: "body"|"titles"|"ping", style, title, prevContext, items }`。用参数化测试（`@Test(arguments:)`）或循环都可以，失败时要能看出是哪一项。

## 完成标准

在 `macos/` 目录下（新工作树已有 `node_modules`；Node 版本 26，可直接跑）：
1. `make golden` 成功，生成 `Tests/Golden/prompts/bodies.json`；其他基准内容不变。
2. `make build` 零错误零警告。
3. `make test FILTER=PromptGoldenTests` 全过；`make test` 全过。
4. 如果 Swift 的 `requestBody` 与 TS 有任何不同，**不要改 DeepSeekClient.swift**，把差异（哪一项、哪个字符）写进汇报，由 Claude 修。

## 最后汇报

- 改了 / 新建了哪些文件；`bodies.json` 里有哪几项。
- 四条完成标准各自的结果（贴输出最后几行）；其他基准是否有变化。
- 发现的 Swift / TS 差异（如有）和没把握的地方。
