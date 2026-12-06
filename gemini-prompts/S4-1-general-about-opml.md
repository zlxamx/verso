# S4-1 · 设置「通用」页新增项、「关于」页、OPML 导入进度面板（SwiftUI）

你的任务：给设置窗口「通用」页补上自动刷新间隔、Dock 角标、登录时启动；新增「关于」页（版本号、快捷键、打开数据目录）；在主窗口上做 OPML 导入的进度和取消面板。对应验收条目 S4-01、S4-02、S4-15、S4-16、S4-17（界面部分）。背后的逻辑（定时刷新调度、`SMAppService` 登录项、Dock 角标、OPML 导入与取消）都已由 Claude 写好，你只写视图。

## 背景

Verso 是一个 macOS 本地 RSS 阅读器，正在把 Electron + React + TypeScript 版（仓库根目录 `src/`，行为基准提交 `bcd1ad0`）用 Swift + SwiftUI 重写，新代码在 `macos/`（纯 SwiftPM + Makefile，GRDB，Swift Testing）。现在是 S4「全文、播客、系统集成」阶段。

**工作树绝对路径**：`/Users/zhangluxi/Documents/Vibe coding/RSS阅读器/.claude/worktrees/swift-s4-ab8d7c`
（下文的相对路径都相对于它；`macos/` 是 Swift 包根目录，命令都在 `macos/` 里跑。你可以直接读写这个目录里的文件。）

## 通用规则（务必遵守）

- **只改「要新建或修改的文件」清单里的文件**。别的文件只读不改；如果你认为别处必须改，停下来在汇报里说明。
- **不要执行任何 git 命令**（不 add、不 commit、不 checkout、不 stash）。
- **不要改** `src/`、`docs/`、`tests/`、`macos/Package.swift`、`macos/Makefile`。
- **不要碰任何数据库文件**（`macos/.local/`、`~/Library/Application Support/Verso/`），不要读取或打印任何 API Key。
- **不要运行 `make dev` / `make smoke*`**，**不要调用** `SMAppService` 或真的去改登录项（界面只调 `app.setLaunchAtLogin(_:)`，由用户点测）。
- 代码风格按 `macos/CLAUDE.md`：2 空格缩进；中文注释，文件开头一两行说明这个文件做什么、对应哪个 TS 文件；SwiftUI 单个 View 的 `body` 不超过 50 行；App 里引用设置模型要写 `VersoModels.Settings`（坑 25）；grouped `Form` 里文本框标题的坑（坑 31）。
- `make build` 必须零错误、**零警告**。

## 先读这些文件

1. `docs/Swift接口与验收.md`：§1 的 `Settings`（`refreshIntervalMin`、`showDockBadge`、`launchAtLogin`）、§2.7、§6.3、§7 的 S4-01、S4-02、S4-15、S4-16、S4-17。
2. Electron 版（照着做，文案逐字沿用）：`src/renderer/src/features/settings/SettingsDialog.tsx`——「通用」页（第 70–330 行左右：开机时启动、订阅与刷新的「自动刷新间隔」四个选项、Dock 图标显示未读数、OPML 迁移里导入进度「正在导入 N / M」和「取消」的写法）、「关于」页（第 620–665 行左右：应用信息、快捷键、本地存储）。
3. Swift 侧接口（只读）：
   - `macos/Sources/VersoApp/Stores/AppStore.swift`：`app.settings`（`VersoModels.Settings`）、`app.updateSettings { $0.refreshIntervalMin = 30 }`（写回；改间隔后定时刷新自动重新计时）、`app.opmlProgress: (done: Int, total: Int)?`（nil = 没在导入；`total == 0` = 还在读文件）、`app.importingOPML`。
   - `macos/Sources/VersoApp/Stores/AppStore+System.swift`：`app.importOPML()`（弹打开面板并开始导入）、`app.cancelOPMLImport()`（取消，已导入的保留，结果由提示条显示）、`app.exportOPML()`、`app.setLaunchAtLogin(_ on: Bool)`（以系统登录项为准，失败时自己弹提示、并把开关改回系统的真实状态）、`app.versionText`（如「0.4.0（1）」）、`app.openDataDir()`、`app.env.dataDir: URL?`（数据目录，可显示路径）。
   - Dock 角标：`showDockBadge` 写回设置后 `AppStore` 会自动更新角标（`System/SystemIntegration.swift` 的 `DockBadge`），界面只改设置。
   - 现有设置页写法：`macos/Sources/VersoApp/Views/Settings/GeneralSettingsView.swift`（现在只有「侧栏」和「订阅」两组）、`AppearanceSettingsView.swift`、`SettingsView.swift`（`TabView`，tab 的 value 是字符串）。
   - 已有的快捷键：`macos/Sources/VersoApp/System/KeyboardShortcuts.swift` 和 `macos/Sources/VersoApp/VersoApp.swift` 里的 `AppCommands`（关于页的快捷键列表**只列这两处真实存在的快捷键**，文案参考 TS 版 `SHORTCUTS`）。
   - 主窗口：`macos/Sources/VersoApp/Views/MainView.swift`（面板都挂在这里）。

## 要新建或修改的文件（只有这些）

- 修改 `macos/Sources/VersoApp/Views/Settings/GeneralSettingsView.swift`：改成 `struct GeneralSettingsView: View { let app: AppStore }`（`init(app:)`），保留现有「侧栏」组；加：
  1. 「启动」组：**登录时启动**开关（`app.settings.launchAtLogin`，改动调 `app.setLaunchAtLogin(v)`，说明「登录 macOS 时自动打开 Verso。」）；**Dock 图标显示未读数**开关（`showDockBadge`，改动 `app.updateSettings`）。
  2. 「订阅与刷新」组：**自动刷新间隔**选择（0「只手动刷新」/ 15「每 15 分钟」/ 30「每 30 分钟」/ 60「每 60 分钟」；当前值不在这四个里时也要能显示，比如「每 N 分钟」），说明「App 打开时按这个间隔刷新全部订阅。刷新不会自动翻译。」
  3. 「OPML 迁移」组（替换现在的「订阅」组）：导入（说明照 TS；导入中按钮禁用、显示「正在导入 N / M」并有「取消」按钮调 `app.cancelOPMLImport()`）、导出（说明照 TS）。
- 新建 `macos/Sources/VersoApp/Views/Settings/AboutSettingsView.swift`：`struct AboutSettingsView: View { let app: AppStore }`：「应用信息」（Verso + TS 的说明文字 + 版本号 `app.versionText`，可选中复制）、「快捷键」（键位用等宽小字）、「本地存储」（说明「订阅、文章和译文缓存都保存在数据目录的 rss.db 文件中，直接备份该文件即可。」+ 数据目录路径（`app.env.dataDir?.path`，可选中）+「打开数据目录」按钮 → `app.openDataDir()`）。
- 修改 `macos/Sources/VersoApp/Views/Settings/SettingsView.swift`：「通用」页改用 `GeneralSettingsView(app: app)`；在「用量」后面加 `Tab("关于", systemImage: "info.circle", value: "about") { AboutSettingsView(app: app) }`。别的不动。
- 新建 `macos/Sources/VersoApp/Views/Feeds/OPMLImportPanel.swift`：`struct OPMLImportPanel: View { let app: AppStore }`：导入进行中（`app.opmlProgress != nil`）时显示的小面板：标题「正在导入 OPML」、进度条（`total == 0` 时不确定进度，否则 `done / total`）、文字「已处理 N / M 个订阅」（`total == 0` 时「正在读取文件…」）、「取消」按钮（`app.cancelOPMLImport()`，按 Esc 也能取消）。宽约 320pt。
- 修改 `macos/Sources/VersoApp/Views/MainView.swift`：只加一处——用 `.sheet(isPresented:)` 在主窗口上显示 `OPMLImportPanel(app: app)`（`isPresented` 用 `Binding(get: { app.opmlProgress != nil }, set: { if !$0 { app.cancelOPMLImport() } })`），别的不动。

## 完成标准

在 `macos/` 目录下：
1. `make build` 零错误零警告。
2. `make test` 全过。
3. 汇报里贴出 `git status --short`（只读命令，可以跑）。

## 最后汇报

- 新建 / 修改了哪些文件，每个文件几行；
- 设置页各项与 TS 文案的对照（逐条列出）；
- 关于页列出的快捷键各来自哪个文件的哪一行；
- 哪些 TS 行为没做或做法不同，为什么；
- `make build`、`make test` 的最后几行输出。
