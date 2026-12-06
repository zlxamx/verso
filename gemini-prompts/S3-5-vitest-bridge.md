# S3-5 · reader-bridge.js 的 Vitest 补充（S3-22 等）

你的任务：给阅读页脚本 `reader-bridge.js` 补 Vitest 用例。对应验收条目 S3-22（「插入译文后再去掉所有译文节点，DOM 与插入前完全相同；`li` 带子列表时译文在子列表之前」），以及 S3 新加的桥接函数。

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

1. `docs/Swift接口与验收.md` §4（阅读页桥接：`loadArticle`、`applyBlock`、`setRunning`、`setMode` 等，译文插入位置规则在 §4.3 最后一条）、§7 的 S3-22。
2. 被测脚本（只读）：`macos/Sources/VersoApp/Resources/reader/reader-bridge.js`。S3 新加了 `setTitleZh(text)`（只重画文章头部的标题译文）；`setRunning(true)` 现在给**所有**待翻（pending）段落显示骨架；`setMode` 同时给文章头部切 `verso-hide-zh` / `verso-only-zh`。
3. 插入规则的原版：`src/renderer/src/features/reader/BilingualBody.tsx`；切段规则（`data-verso-lead` 是怎么来的）：`src/main/services/translation/segmenter.ts` 和 `tests/translation/segmenter.test.ts` 里带嵌套列表的用例。
4. 现有测试（**要改的文件**）：`macos/js/reader-bridge.test.mjs`，配置 `macos/js/vitest.config.mjs`。注意 `macos/CLAUDE.md` 坑 27：只能用 jsdom；DOMPurify 净化会去掉 `id` 属性，测试里别按 id 找元素。

## 要修改的文件（只有这一个）

- `macos/js/reader-bridge.test.mjs`：在现有用例后面追加，不删改现有用例。至少新增：
  1. **S3-22 `li` 带子列表**：用切段器真实产出的结构（`<li data-block-id="bN"><span data-verso-lead="">父项文字</span><ul><li data-block-id="bM">子项</li></ul></li>`，具体以 segmenter 的输出为准，可以参考 `macos/Tests/Golden/segment/` 里含嵌套列表的基准文件拿真实的 segmentedHtml），给父项 `applyBlock` 一个 done 译文后，断言译文节点紧跟在 lead 的 `span` 后面、在子列表 `ul` **之前**；子项的译文在子 `li` 内部末尾。
  2. **S3-22 还原**：对上面这种嵌套结构 + 标题 + 普通段落全部插入译文（done、failed、running 下的 pending 各有），再全部改回 pending 且 `setRunning(false)`，断言文章根节点的 `innerHTML` 与插入前**完全相同**（现有用例只测了简单段落，这里测嵌套）。
  3. `setRunning(true)`：没插入过任何节点的 pending 段落也出现骨架；`setRunning(false)` 后骨架全部消失；done 的不受影响。
  4. `setTitleZh`：`loadArticle` 带 header（有 title、无 titleZh）后调用 `setTitleZh('中文标题')`，头部出现 `.verso-title-zh` 且文本正确（textContent，不解析 HTML：传 `<b>x</b>` 时显示原文字符）；再调 `setTitleZh('')` 后消失。
  5. `setMode('zh')` / `('original')`：文章头部节点上的 class 同步切换。

## 完成标准

在 `macos/` 目录下（`node_modules` 已就绪）：
1. `make test-js` 全部通过（原有 11 个 + 你新增的）。
2. 如果某条你认为是脚本本身的问题导致失败，**不要改 reader-bridge.js**，把用例标成 `it.fails(...)` 或 `it.todo`，在汇报里写清现象和判断，由 Claude 修。

## 最后汇报

- 新增了哪些用例（描述）。
- `make test-js` 的输出最后几行。
- 发现的脚本问题、没把握的地方。
