# Verso 原生版进度

每个阶段一节，记录验收结论和证据。条目定义见 `docs/Swift接口与验收.md` §7。

## S0 · 风险原型

分支 `claude/swift-s0-07cb1d`（基于 `f17f1e8`）。工具链：Swift 6.4.2 / Xcode SDK 27.2 / macOS 27.2，Node 26.13。

### 结论总览

| 编号 | 结论 | 关键证据 |
|---|---|---|
| S0-01 | ⏳ 待用户核对 | `make dev` 能出窗口（自测：`make smoke` 截图正常）；中文输入法需要用户本人试 |
| S0-02 | ⏳ 待用户核对 | 需先 `make setup-cert` |
| S0-03 | ✅ 通过 | `make verify`：`codesign --verify --deep --strict` 通过；`--self-check` 从 `Contents/Resources` 读到 5 个资源并用 DOMWorker 切段成功 |
| S0-04 | ✅ 通过 | 26 个切段基准（内联用例 18 + 自拟复杂文章 8）、11 个还原基准与 TS 版逐字节相同 |
| S0-05 | ✅ 通过 | 真实库副本 15 篇有译文的文章、830 条 `translations`，**命中 830/830 = 100%**；另：整库 745 篇 / 77,562 段与 TS 版逐篇比对 **0 篇不一致** |
| S0-06 | ✅ 自动部分通过；手动部分见下 | 2 个 Readability 基准逐字节相同；selfh.st 周刊页 TS 与 Swift 抽出的正文逐字节相同（26,671 字符，65 个段落） |
| S0-07 | ⏳ 待用户核对（自测处在边缘） | 2 万篇工作库；切换范围查询 1–10 ms，到下一帧：全部/未读/星标 2–60 ms，按源 93–135 ms（release） |
| S0-08 | ⏳ 待用户用真实 Key 核对 | 本地模拟服务器：首段 0.53 秒（含 0.4 秒模拟延迟），277 段全部流式到位；切换模式锚点位移 ≤ 1 px；深色外观下导出的 PDF 是浅色 |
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
证书建好后签名身份会从 ad-hoc 变为 `Verso Local Dev`（待 `make setup-cert` 后复核）。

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

- S0-07 列表切换处在 100 ms 边缘（见上），S2 复测；不达标就把文章列表换成 `NSTableView` 封装（方案 §5.3 的回退）。
- 导出 PDF 是 WebKit 长页，S4 改成按 A4 分页。
- 原型不写库：翻译结果、全文抓取结果都只在内存里（S3、S1 实现）。
- 单段重试、停止后续翻、缺 id 补发、退避重试在原型里没有实现（S3）。
- 原生图片查看层没做（S2）。
