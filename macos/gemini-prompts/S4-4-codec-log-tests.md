# S4-4 · 播放器持久化编解码、JSONL 日志轮转的测试（Swift Testing）

你的任务：给两块已经写好的代码补测试——播放器 `playerState` / `playerPositions` 的编解码（`PlayerCodec`），和 JSONL 文件日志（`JSONLLogFile` 轮转、`VersoLog` 脱敏与行格式）。对应验收条目 S4-09、S4-10、S4-19 的自动部分。**只写测试，不改被测代码**；测试暴露出被测代码的问题时，在汇报里写清楚（输入、期望、实际），不要自己修。

## 背景

Verso 是一个 macOS 本地 RSS 阅读器，正在把 Electron + React + TypeScript 版（仓库根目录 `src/`，行为基准提交 `bcd1ad0`）用 Swift + SwiftUI 重写，新代码在 `macos/`（纯 SwiftPM + Makefile，GRDB，Swift Testing）。现在是 S4 阶段。

**工作树绝对路径**：`/Users/zhangluxi/Documents/Vibe coding/RSS阅读器/.claude/worktrees/swift-s4-ab8d7c`
（下文的相对路径都相对于它；`macos/` 是 Swift 包根目录，命令都在 `macos/` 里跑。你可以直接读写这个目录里的文件。）

## 通用规则（务必遵守）

- **只新建「要新建的文件」清单里的文件**，别的文件一律只读。
- **不要执行任何 git 命令**。
- **不要改** `src/`、`docs/`、`tests/`、`macos/Package.swift`、`macos/Makefile`、`macos/Sources/` 下的任何文件。
- **不要碰任何数据库文件**；日志测试只写到临时目录（`FileManager.default.temporaryDirectory.appending(path: "verso-log-test-\(UUID())")`），测试结束删掉；**不要调用 `VersoLog.configure`**（它是全局的，会影响别的测试），轮转测试直接 new `JSONLLogFile`。
- 代码风格按 `macos/CLAUDE.md`：2 空格缩进；中文注释，文件开头一行说明测什么、对应哪个 TS 文件；Swift Testing（`import Testing`、`@Suite("中文")`、`@Test("中文描述")`、`#expect`）；`@testable import`。
- **不要放宽断言**：每条断言写确切的期望值（不要用 `>=`、`contains` 代替相等，除非确实只能这样），参考 `macos/CLAUDE.md` 坑 35。
- `make build` / `swift build --build-tests` 零错误、**零警告**。

## 先读这些文件

1. `docs/Swift接口与验收.md`：§2.8、§6.2、§6.3、§7 的 S4-09、S4-10、S4-19。
2. 被测代码（只读）：
   - `macos/Sources/VersoPlayer/PlayerModels.swift`：`PlayerCodec.decode(state:positions:)`、`decodePositions`、`encodeState`、`encodePositions`、`prune`、`sanitize`、`clamp`、`isValidAudioURL`、`formatRate`、`rates`、`rateRange`。
   - `macos/Sources/VersoStorage/FileLog.swift`：`JSONLLogFile(url:maxBytes:keep:)`、`append`、`rotatedURL`；`VersoLog.redact`、`VersoLog.line(_:_:_:date:)`。
3. TS 对照（解析规则照它）：`src/renderer/src/features/player/storage.ts`（`loadPersistedPlayer`、`parseEpisode`、`parsePositions`、`prunePositions`、`clamp`、`sanitizeTime`、`isValidAudioUrl`、`formatRate`）。注意 Swift 版的 `Episode` 字段是扁平的（`audioUrl`、`coverUrl`、`durationSec`，不是 TS 的 `audio: {…}`），持久化 JSON 格式以 `PlayerModels.swift` 为准。
4. 已有测试的写法：`macos/Tests/VersoPlayerTests/PlayerControllerTests.swift`、`Support/FakePlayer.swift`；`macos/Tests/VersoStorageTests/SettingsTests.swift`。

## 要新建的文件（只有这些）

- `macos/Tests/VersoPlayerTests/PlayerCodecTests.swift`，至少覆盖：
  1. 往返：`encodeState` + `encodePositions` 后 `decode` 得到完全相同的 `PlayerSnapshot`（含 `coverUrl`、`durationSec` 为 nil 的情况）。
  2. 空 / 非 JSON / 非对象（数组、字符串）→ 默认值（无当前集、0、1×、音量 1、不静音、无进度）。
  3. `episode` 缺字段或类型不对（`articleId` 非整数如 `1.5`、`audioUrl` 为空白、`title` 不是字符串）→ 没有当前集，但倍速、音量等仍按其他字段解析。
  4. 倍速夹到 0.5…4、音量夹到 0…1；`muted` 不是布尔（如 `1`）→ false；`rate` 是布尔 → 默认 1。
  5. 有当前集时：`duration` 缺失或 ≤ 0 → 用 `durationSec`；`currentTime` 负数 → 0，超过时长 → 等于时长；没有当前集时 `currentTime` 与 `duration` 都是 0。
  6. `positions`：旧格式「`{"12": 34.5}`」（`updatedAt` 记 0）和新格式「`{"12": {"time": 34.5, "updatedAt": 99}}`」都能读；键不是整数、值为负数、值不是数字的条目丢弃；超过 200 条只留 `updatedAt` 最大的 200 条。
  7. `isValidAudioURL`：http / https 通过；ftp、`javascript:`、空串、纯空白、没有主机的 `https://` 不通过。
  8. `formatRate`：`1 → "1.0×"`、`2 → "2.0×"`、`1.25 → "1.25×"`、`0.75 → "0.75×"`、`1.5 → "1.5×"`。
- `macos/Tests/VersoStorageTests/FileLogTests.swift`，至少覆盖：
  1. 每行都是合法 JSON，键为 `cat`、`level`、`msg`、`ts`（`JSONSerialization` 解析后断言值）；`ts` 是 ISO 8601（含毫秒）。
  2. 脱敏：`sk-abc123`、`Bearer sk-ABC_def-456`、掩码 `sk-••••••••8f2a` 都换成 `[key]`，整行里没有 `sk-`；不含 Key 的文本原样保留（含中文、引号、换行在 JSON 里正确转义）。
  3. 轮转：`maxBytes` 设小（如 200 字节）、`keep: 3`，写入足够多行后：目录里只有 `verso.log`、`verso.1.log`、`verso.2.log` 三个文件；`verso.2.log` 里的内容比 `verso.1.log` 旧（按写入的序号判断）；最早的行已经被丢掉；每个文件大小不超过 `maxBytes + 单行长度`。
  4. `keep: 1`：超过上限后旧内容被删掉，只剩 `verso.log`。
  5. 目录不存在时 `append` 会自动创建目录。
  6. 重新 new 一个指向同一文件的 `JSONLLogFile` 继续写：接在原内容后面（不覆盖），并且按已有大小计算轮转。

## 完成标准

在 `macos/` 目录下：
1. `swift build --build-tests` 零错误零警告。
2. `make test FILTER=PlayerCodecTests`、`make test FILTER=FileLogTests` 全过；`make test` 全过。
3. 汇报里贴出 `git status --short`（只读命令，可以跑）。

## 最后汇报

- 新建了哪些文件，各有几个 `@Test`，每个测试一句话说明测什么；
- 对照 `storage.ts`，哪些 TS 规则在 Swift 版里不同（如果有），你的测试按哪个写的；
- 发现的被测代码问题（输入、期望、实际）——没有就写「没有」；
- `make test` 的最后几行输出。
