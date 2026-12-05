# S4-1 · 播放器控件 + 侧栏底部角落播放器（SwiftUI）

你的任务：写播客播放器共用的控件（进度条、倍速菜单、音量、封面图、时间格式化）和侧栏底部的**角落播放器**。对应验收条目 S4-06、S4-07、S4-09、S4-11、S4-13（界面部分）。播放器的状态机、AVPlayer、系统媒体中心、持久化都已由 Claude 写好并测试过，你只写视图。

## 背景

Verso 是一个 macOS 本地 RSS 阅读器，正在把 Electron + React + TypeScript 版（仓库根目录 `src/`，行为基准提交 `bcd1ad0`）用 Swift + SwiftUI 重写，新代码在 `macos/`（纯 SwiftPM + Makefile，GRDB，Swift Testing）。现在是 S4「全文、播客、系统集成」阶段。

**工作树绝对路径**：`/Users/zhangluxi/Documents/Vibe coding/RSS阅读器/.claude/worktrees/swift-s4-ab8d7c`
（下文的相对路径都相对于它；`macos/` 是 Swift 包根目录，命令都在 `macos/` 里跑。你可以直接读写这个目录里的文件。）

## 通用规则（务必遵守）

- **只改「要新建或修改的文件」清单里的文件**。别的文件只读不改；如果你认为别处必须改，停下来在汇报里说明，不要自己改。
- **不要执行任何 git 命令**（不 add、不 commit、不 checkout、不 stash）。
- **不要改** `src/`、`docs/`、`tests/`（仓库根目录的 TS 代码和测试）、`macos/Package.swift`、`macos/Makefile`、`macos/Sources/VersoPlayer/` 下的任何文件。
- **不要碰任何数据库文件**（`macos/.local/`、`~/Library/Application Support/Verso/`），不要读取或打印任何 API Key。
- **不要运行 `make dev` / `make smoke*`**（会启动 App；本机可能有别的会话开着同一个开发版 App，同时启动会互相卡住）。界面由 Claude 和用户点测。
- 代码风格按 `macos/CLAUDE.md`：2 空格缩进；中文注释，文件开头一两行说明这个文件做什么、对应哪个 TS 文件；SwiftUI 单个 View 的 `body` 不超过 50 行，复杂部分拆成子视图或计算属性；App 目标默认主线程隔离；只用系统 SF Symbols，不引入新依赖（图片用已有的 `NukeUI.LazyImage`，参考 `Views/ArticleList/ArticleRowView.swift` 里的 `ArticleThumbnailView`）。
- 所有只有图标的按钮都要有 `.help("…")` 和无障碍标签（`Label` 或 `.accessibilityLabel`），文案照 TS 版。
- `make build` 必须零错误、**零警告**。

## 先读这些文件

1. `docs/Swift接口与验收.md`：§2.8（播放器接口）、§7 的 S4-06 至 S4-13。
2. Electron 版（照着做，文案逐字沿用）：
   - `src/renderer/src/features/player/NOTES.md`（尤其第 1 点：浮出控制栏不撑高卡片、不能被裁掉）
   - `src/renderer/src/features/player/CornerPlayer.tsx`（角落播放器全部行为）
   - `src/renderer/src/features/player/controls.tsx`（`CoverArtwork`、`ProgressSlider`、`SpeedMenu`、`VolumeControl`、`VolumeGlyph`）
   - `src/renderer/src/features/player/storage.ts`（`formatRate`、`PLAYBACK_RATES`）
   - `src/renderer/src/lib/format.ts` 的 `clock()`（`1:02:03` / `2:03`）
   - 设计稿 `docs/design/Podcast.dc.html`、`docs/design/Sidebar.dc.html`（角落播放器的位置、尺寸、配色）
3. Swift 侧接口（只读）：
   - `macos/Sources/VersoPlayer/PlayerController.swift`：`@MainActor @Observable`。只读属性 `episode: Episode?`、`phase: PlaybackPhase`（`.idle / .loading / .playing / .paused / .failed(String)`，`isFailed`）、`currentTime`、`duration: Double?`、`effectiveDuration: Double?`（优先用播放器拿到的时长，否则用订阅源里的）、`rate: Float`、`volume: Float`、`isMuted`；方法 `play(_ ep:)`（同一集 = 继续；失败后再调 = 重试）、`togglePlayPause()`、`pause()`、`seek(to:)`、`skip(by:)`（±10）、`setRate(_:)`、`setVolume(_:)`（拖到 0 自动静音）、`setMuted(_:)`、`close()`（停止、收起、记住进度）、`savedPosition(for:)`、`isCurrent(_:)`。
   - `macos/Sources/VersoPlayer/PlayerModels.swift`：`Episode`（`articleId, audioUrl, title, feedTitle, coverUrl?, durationSec?`）、`PlayerCodec.rates`（`[0.75, 1, 1.25, 1.5, 1.75, 2]`）、`PlayerCodec.formatRate(_:)`（`1.0×`、`1.25×`）。
   - `macos/Sources/VersoApp/Stores/AppStore.swift`：`app.player`（就是那个 `PlayerController`）、`app.settings.reduceMotion`、`app.settings.accentColor`。
   - `macos/Sources/VersoApp/Stores/AppStore+Articles.swift`：`app.showEpisode(_ articleId:)`（点标题 / ↗ 回到节目，S4-07）。
   - `macos/Sources/VersoApp/Views/Sidebar/SidebarView.swift`（角落播放器挂在这里）。
4. `macos/CLAUDE.md`（项目规则；坑 23、25、29）。

## 要新建或修改的文件（只有这些）

- 新建 `macos/Sources/VersoApp/Views/Player/PlayerControls.swift`：共用控件，供本提示词和下一份（S4-2：正文顶部播放器、列表封面）使用，**名字和参数照下面写，不要改**：
  - `enum PlayerFormat { static func clock(_ sec: Double) -> String }`：与 `format.ts` 的 `clock` 完全相同（负数按 0，向下取整；有小时时分钟补两位）。
  - `struct CoverArtwork: View { let coverURL: URL?; let feedTitle: String; var size: CGFloat }`：有封面显示图片（填满、裁切），加载失败或没有封面时用强调色底 + 源名首字母（大写；没有字时用 `headphones` 图标）。
  - `struct ProgressSlider: View { let currentTime: Double; let duration: Double?; let onSeek: (Double) -> Void; var onPreview: ((Double?) -> Void)? = nil; var compact = false }`：拖动时只预览（调 `onPreview(秒)`），松手才 `onSeek`（再 `onPreview(nil)`）；时长未知或 ≤ 0 时禁用；无障碍标签「播放进度」。compact 是角落播放器用的细条（3pt 轨道），否则 4pt。可以用 SwiftUI `Slider` 加 `onEditingChanged`，也可以自己画。
  - `struct SpeedMenu: View { let rate: Float; let onSelect: (Float) -> Void; var compact = false; var onOpenChange: ((Bool) -> Void)? = nil }`：按钮文字 `PlayerCodec.formatRate(rate)`，菜单列出 `PlayerCodec.rates`，当前项打勾；无障碍标签「播放速度：1.0 倍」。
  - `struct VolumeControl: View { let volume: Float; let muted: Bool; let onToggleMute: () -> Void; let onChange: (Float) -> Void; var compact = false }`：图标按 `VolumeGlyph` 规则（静音或 0 → `speaker.slash.fill`，< 0.5 → `speaker.wave.1.fill`，否则 `speaker.wave.2.fill`），点按切静音（标签「静音」/「取消静音」）；悬停或键盘聚焦时浮出音量滑块 + 百分比（可以用 `.popover`，或 overlay 浮层；浮层不能撑高父视图）。
- 新建 `macos/Sources/VersoApp/Views/Player/CornerPlayerView.swift`：`struct CornerPlayerView: View { let app: AppStore }`，**结构体名和 `init(app:)` 不许改**。`app.player.episode == nil` 时什么都不显示。
- 修改 `macos/Sources/VersoApp/Views/Sidebar/SidebarView.swift`：只加一处——在侧栏底部挂上 `CornerPlayerView(app: app)`（推荐 `.safeAreaInset(edge: .bottom, spacing: 0) { CornerPlayerView(app: app) }`，这样订阅列表滚动时它固定在底部）。别的不动。

## 角落播放器要有（照 CornerPlayer.tsx）

1. 通栏卡片：顶部一条分隔线，背景用侧栏材质 / 半透明背景；左边 40pt 封面（`CoverArtwork`），封面上叠圆形按钮：加载中转圈、播放中显示暂停、否则显示播放；点封面 = `togglePlayPause()`（失败时 = 重试：`play(episode)`）；标签「暂停」/「重试播放」/「播放」。
2. 右边两行：第一行节目标题（单行截断，悬停显示全名，点它 = `app.showEpisode(episode.articleId)`，悬停变强调色）；第二行默认显示副标题（`加载中` → 「播客名 · 加载中…」，`paused` → 「播客名 · 已暂停」，其他 → 「播客名」），悬停 / 聚焦时**原地**换成「当前时间 …… -剩余时间」（时长未知显示 `--:--`）。
3. 底部紧凑进度条（`ProgressSlider(compact: true)`），拖动时第二行显示预览时间。
4. **悬停或键盘聚焦时，从卡片顶部向上浮出一条 36pt 高的控制栏，浮在卡片上方、不撑高卡片**（S4-11）：左边「×」（标签「停止播放并关闭」，悬停提示「停止播放并关闭（会记住进度）」→ `close()`）和「↗」（`arrow.up.right`，标签「定位到正在播放的节目」→ `app.showEpisode`）；右边倍速菜单、音量、后退 10 秒（`gobackward.10`）、前进 10 秒（`goforward.10`）。倍速菜单打开、或正在拖进度条时控制栏保持显示。实现提示：用 `.overlay(alignment: .top) { 控制栏.alignmentGuide(.top) { $0[.bottom] } }` 或 `.offset(y: -36)` 放到卡片上方，**不要**放在会撑高卡片的 `VStack` 里；确认它不会被侧栏裁掉（不要给卡片外层加 `.clipped()`）。出现 / 消失用 150ms 淡入 + 轻微上移，`app.settings.reduceMotion` 为真时不加动画。键盘聚焦：用 `@FocusState` 或 `.onHover` + 焦点状态，Tab 能把焦点移到控制栏里的按钮上，且移进去时控制栏不消失。
5. 失败（`phase.isFailed`）：卡片里多一行红色小字提示（`failed` 里的文字）+「重试」按钮（`play(episode)`）；封面外圈不转圈（S4-13）。
6. 全部只有图标的按钮都有 `.help` 和无障碍标签；`body` 不超过 50 行。

## 完成标准

在 `macos/` 目录下：
1. `make build` 零错误零警告。
2. `make test` 全过（你不改测试，但不能弄坏）。
3. 在汇报里贴出 `git status --short` 的结果（只读命令，可以跑），确认只动了清单里的 3 个文件。

## 最后汇报

- 新建 / 修改了哪些文件，每个文件几行；
- 每个公开控件的签名（确认与上面一致）；
- 浮出控制栏怎么实现的、怎么保证不撑高卡片和不被裁掉；
- 哪些 TS 行为没做或做法不同，为什么；
- `make build`、`make test` 的最后几行输出。
