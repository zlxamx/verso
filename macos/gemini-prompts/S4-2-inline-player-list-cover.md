# S4-2 · 正文顶部播放器 + 列表封面播放键与进度条（SwiftUI）

你的任务：写正文顶部的**内嵌播放器**，以及文章列表里播客条目的**封面播放键**和**已听进度条**。对应验收条目 S4-06、S4-07、S4-13（界面部分）。**先做完 S4-1 再做这一份**：这里要用 S4-1 写好的 `Views/Player/PlayerControls.swift`（`CoverArtwork`、`ProgressSlider`、`SpeedMenu`、`VolumeControl`、`PlayerFormat.clock`）。

## 背景

Verso 是一个 macOS 本地 RSS 阅读器，正在把 Electron + React + TypeScript 版（仓库根目录 `src/`，行为基准提交 `bcd1ad0`）用 Swift + SwiftUI 重写，新代码在 `macos/`（纯 SwiftPM + Makefile，GRDB，Swift Testing）。现在是 S4「全文、播客、系统集成」阶段。播放器状态机已由 Claude 写好并测试过，你只写视图。

**工作树绝对路径**：`/Users/zhangluxi/Documents/Vibe coding/RSS阅读器/.claude/worktrees/swift-s4-ab8d7c`
（下文的相对路径都相对于它；`macos/` 是 Swift 包根目录，命令都在 `macos/` 里跑。你可以直接读写这个目录里的文件。）

## 通用规则（务必遵守）

- **只改「要新建或修改的文件」清单里的文件**。别的文件只读不改（包括 S4-1 的 `PlayerControls.swift`：发现问题在汇报里说，不要改）；如果你认为别处必须改，停下来在汇报里说明。
- **不要执行任何 git 命令**（不 add、不 commit、不 checkout、不 stash）。
- **不要改** `src/`、`docs/`、`tests/`、`macos/Package.swift`、`macos/Makefile`、`macos/Sources/VersoPlayer/` 下的任何文件。
- **不要碰任何数据库文件**（`macos/.local/`、`~/Library/Application Support/Verso/`），不要读取或打印任何 API Key。
- **不要运行 `make dev` / `make smoke*`**（会启动 App；本机可能有别的会话开着同一个开发版 App）。界面由 Claude 和用户点测。
- 代码风格按 `macos/CLAUDE.md`：2 空格缩进；中文注释，文件开头一两行说明这个文件做什么、对应哪个 TS 文件；SwiftUI 单个 View 的 `body` 不超过 50 行；App 目标默认主线程隔离；只用 SF Symbols，不引入新依赖。
- **列表性能要求**：文章列表是 `NSTableView` 里复用的 `NSHostingView`（`Views/ArticleList/ArticleTableView.swift`），行视图 `ArticleRowView` 只在 `row` / `selected` 变化时重画。**读播放器状态（是否当前集、phase、进度）的代码必须放在单独的子视图里**（子视图接收 `player` 和 `episode`，在它自己的 `body` 里读 `player.xxx`），这样播放进度每 0.5 秒变化时只重画封面和进度条，不重画整行。不要把播放器状态加进 `ArticleRowModel`。
- 所有只有图标的按钮都要有 `.help("…")` 和无障碍标签，文案照 TS 版。
- `make build` 必须零错误、**零警告**。

## 先读这些文件

1. `docs/Swift接口与验收.md`：§2.8、§7 的 S4-06、S4-07、S4-13。
2. Electron 版（照着做，文案逐字沿用）：
   - `src/renderer/src/features/player/InlinePlayer.tsx`（正文顶部播放器：没在播的那一集上拖进度 / 快进时，从那个位置开始播）
   - `src/renderer/src/features/player/EpisodeCover.tsx`（列表封面：悬停显示播放键，当前在播 / 加载 / 失败时常显；悬停时底部显示时长「N 分钟」；失败时红色外框）
   - `src/renderer/src/features/player/NOTES.md` 第 2 点（列表里已听过一部分的节目显示一条 2px 进度条）
   - 设计稿 `docs/design/Podcast.dc.html`（内嵌播放器、列表封面和进度条的样子）
3. Swift 侧接口（只读）：
   - `macos/Sources/VersoPlayer/PlayerController.swift`：`episode`、`phase`（`.idle / .loading / .playing / .paused / .failed(String)`）、`currentTime`、`effectiveDuration`、`rate`、`volume`、`isMuted`；`play(_ ep:)`（同一集 = 继续，失败后 = 重试）、`play(_ ep:, at:)`（从指定秒数开始播这一集，用于在没在播的那一集上拖进度 / ±10 秒）、`togglePlayPause()`、`pause()`、`seek(to:)`、`skip(by:)`、`setRate`、`setVolume`、`setMuted`、`savedPosition(for:)`（当前集返回实时进度，别的集返回记住的进度，没听过返回 nil）、`isCurrent(_:)`。
   - `macos/Sources/VersoPlayer/PlayerModels.swift`：`Episode`（`durationSec` 可能为 nil）、`PlaybackPhase.isFailed`、`PlayerCodec`。
   - `macos/Sources/VersoApp/Stores/ReaderStore.swift`：`reader.episode: Episode?`（当前文章是播客时有值）。
   - `macos/Sources/VersoApp/Stores/ViewModels.swift`：`ArticleRowModel.episode: Episode?`、`thumbnailURL`。
   - `macos/Sources/VersoApp/Views/Player/PlayerControls.swift`（S4-1 写的共用控件）。
   - `macos/Sources/VersoApp/Views/ArticleList/ArticleRowView.swift`（列表行，已有 `var player: PlayerController?`）、`ArticleTableView.swift`（只读，了解行视图怎么被复用）。
   - `macos/Sources/VersoApp/Views/Reader/ReaderColumn.swift`（正文栏）。
4. `macos/CLAUDE.md`。

## 要新建或修改的文件（只有这些）

- 新建 `macos/Sources/VersoApp/Views/Player/InlinePlayerView.swift`：`struct InlinePlayerView: View { let player: PlayerController; let episode: Episode }`（名字和参数不许改）。
- 新建 `macos/Sources/VersoApp/Views/Player/EpisodeCoverButton.swift`：
  - `struct EpisodeCoverButton: View { let player: PlayerController; let episode: Episode; let coverURL: URL?; var size: CGFloat = 64 }`
  - `struct EpisodeProgressBar: View { let player: PlayerController; let episode: Episode }`：听过一部分（`savedPosition(for:) > 0` 且已知时长）时显示 2pt 高的进度条（强调色填充、浅灰底、圆角），否则不占空间（`EmptyView`）。
- 修改 `macos/Sources/VersoApp/Views/ArticleList/ArticleRowView.swift`：只改常规行 `ArticleRowView`（不改速览行 `SkimRowView`）：`row.episode != nil && player != nil` 时，右侧缩略图换成 `EpisodeCoverButton(player:episode:coverURL: row.thumbnailURL)`，并在中间列（标题、摘要）下方加 `EpisodeProgressBar`；不是播客时保持原样。**不要改** `ArticleRowView` 的属性和 `==`。
- 修改 `macos/Sources/VersoApp/Views/Reader/ReaderColumn.swift`：只加一处——`reader.episode` 有值时，在正文（`ZStack` 里的 WebView）上方显示 `InlinePlayerView(player: app.player, episode: ep)`（左右 16pt、上下 10pt 边距），下面一条 `Divider()`。别的不动。

## 内嵌播放器要有（照 InlinePlayer.tsx）

- 圆角卡片（强调色很淡的底 + 淡边框）。一行：后退 10 秒（`gobackward.10`）、48pt 圆形强调色主按钮（加载中转圈 / 播放中暂停 / 否则播放；标签「暂停」/「重试播放」/「播放」）、前进 10 秒（`goforward.10`）；进度条（`ProgressSlider`）；「当前 / 总长」时间（宽度不够时隐藏，可用 `ViewThatFits`）；倍速菜单；音量。
- 是不是当前集：`player.isCurrent(episode.articleId)`。是当前集时用 `player.currentTime`、`player.effectiveDuration`，按钮调 `seek` / `skip` / `togglePlayPause`；不是当前集时进度用 `player.savedPosition(for:) ?? 0`、时长用 `episode.durationSec`，点主按钮 = `player.play(episode)`，拖进度 / ±10 秒 = `player.play(episode, at: 目标秒数)`（目标秒数在 0…时长之间）。
- 失败（当前集且 `phase.isFailed`）：卡片下方红色提示条，图标 `exclamationmark.circle` + 失败原因 + 「重试」（`player.play(episode)`）。不一直转圈（S4-13）。
- 正文和播放器分开：播放器固定在正文上方，不随正文滚动（这一点与 Electron 版不同，是有意的）。

## 列表封面要有（照 EpisodeCover.tsx）

- 64pt 圆角封面（`CoverArtwork`），点它 = 当前集在播 / 加载中就暂停，否则 `player.play(episode)`（**点封面只控制播放，不能同时选中这一行**：用 `Button` + `.buttonStyle(.plain)`）。
- 半透明遮罩 + 40pt 圆形按钮（转圈 / 暂停 / 播放）：当前集在播、加载中、失败时常显；否则只在悬停时显示。
- 悬停时封面底部显示时长「N 分钟」（`max(1, round(秒 / 60))`，没有时长不显示）。
- 失败时 2pt 红色外框。
- 标签：「暂停 <标题>」/「播放 <标题>」。

## 完成标准

在 `macos/` 目录下：
1. `make build` 零错误零警告。
2. `make test` 全过。
3. 汇报里贴出 `git status --short`（只读命令，可以跑）。

## 最后汇报

- 新建 / 修改了哪些文件，每个文件几行；
- 列表行里读播放器状态的代码在哪些子视图里（确认没有让整行随播放进度重画）；
- 封面按钮点击时怎么避免选中这一行；
- 哪些 TS 行为没做或做法不同，为什么；
- `make build`、`make test` 的最后几行输出。
