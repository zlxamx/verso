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
