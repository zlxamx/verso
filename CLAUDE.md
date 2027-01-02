# Verso 原生版（Swift + SwiftUI）

参考本地 `docs/Swift重写方案.md`（为什么）和 `docs/Swift接口与验收.md`（契约 + 验收条目）。每个阶段的结果追加到 `PROGRESS.md`。

## 命令

| 命令 | 作用 |
|---|---|
| `make build` / `make test [FILTER=…]` | 编译 / 跑测试（不联网、不读真实库，约 4 秒） |
| `make test-js` | `reader-bridge.js` 的 Vitest（jsdom）；新工作树先 `npm install` |
| `make dev [DEV_DB=…]` | 组装 `build/debug/Verso.app`、签名、启动，日志打到终端；默认读 `.local/work.db`，给用户点测时用 `DEV_DB=.local/s2.db` 之类的真实库副本 |
| `make smoke` | 启动 → 打开第一篇 → 截图 `build/smoke.png` → 退出 |
| `make smoke-translate` | 用本地模拟 DeepSeek（`Scripts/mock-deepseek.py`，假 Key、不读钥匙串）跑流式翻译：首段时间与视口、中途停止后 DOM、模式切换锚点、切回直接显示；不过退出码 1 |
| `make smoke-fulltext` | 翻译途中自动抓到全文时译文不错位、网页进程被杀后正文自动恢复（临时库 + 本地模拟网页，不联网） |
| `make smoke-reading` | 文末上一篇 / 下一篇；阅读位置在切走、去笔记、进速览、杀网页进程、退出前都不丢，读完和手动标已读后清掉；缩略图开关（改 `.local/work.db`，不读钥匙串） |
| `make smoke-search [PAGE=<网址>]` | 文章搜索、正文查找（文章和书，滚动和双页）、⌘V 存网页；改的是真实库的临时副本，默认不联网，带 `PAGE` 时存那个真实网页；截图在 `build/smoke-search/`（要录屏权限） |
| `make smoke-feed-review` | 整理订阅的面板：分组、全选、退订后侧栏里没有了（改的是真实库的临时副本）；截图在 `build/smoke-feed-review/`（要录屏权限） |
| `make smoke-update [ONLINE=1]` | 应用内更新：检查、下载、校验、替换、重启、清理，别的证书签的要拒绝；都在 `.local/smoke-update/` 里，不碰装好的 Verso。`ONLINE=1` 再去 GitHub 检查下载一次、核对证书。**发版前、改更新相关代码后跑** |
| `make smoke-focus` | 专注模式：平时 / 窄窗口 / 系统全屏 / 翻译途中进出时正在读的那段不动、不误存位置，工具栏、文末、自动取下一页、最后一篇（改 `.local/work.db`，本地模拟翻译，不读钥匙串；会短暂切到系统全屏） |
| `make smoke-book` | 真的 WebKit 里核对书内图片通道、CSP、书内链接、章内定位、按章翻译 |
| `make smoke-shelf` | 书架、侧栏、导入（EPUB / TXT / 重复 / 损坏）、首次打开、拖放、重启回到书架；截图在 `build/smoke-shelf/`（要录屏权限） |
| `make smoke-book-reader` | 图书阅读视图走一遍；`VERSO_SMOKE_SCREENCAPTURE=1` 用系统截图（能拍到目录和浮层），`VERSO_SMOKE_SCHEME=dark` 拍深色 |
| `make smoke-book-spread [PART=zh\|en]` | 双页版式：分页、翻页、位置、划线、注释、左原文右译文、很长的一章的速度；两个进程同时跑，约 40 秒，浅色和深色截图在 `build/smoke-book-spread/`（要录屏权限） |
| `make book-spread F=<目录>` | 真实的书排成双页有没有字被切、出页、空白页，并量译文到达时重排多久；只读，导入到临时库，截图在 `build/book-spread/` |
| `make smoke-book-notes` | 笔记按书、按章整理；`CLICK=1` 再加真实鼠标点击（抢一两秒前台） |
| `make smoke-books` | 电子书整条主流程：没有书 → 导入 → 读 → 划线、翻译 → ⌘1 / ⌘2 → 笔记页 → 读完 → 重启 → 删除 → 笔记还在 |
| `make book F=<epub/txt/目录>` | 解析并打印章目录、字数、耗时、警告；只读，不入库 |
| `make book-ui-perf F=<epub/txt>` | 真窗口里量导入、打开、目录、换章；量 release 加 `SMOKE_APP=build/release/Verso.app` |
| `make verify` | `codesign --verify --deep --strict` + `--self-check`（从 Contents/Resources 读资源） |
| `make reconcile` | 真实库副本上的译文缓存对账 |
| `make dom-worker` | 重新打包 `dom-worker.js`（需要 Node，改 `js/dom-worker/` 或升级 `linkedom` / `readability` 时用） |
| `make copy-db` / `make work-db` | 只读备份真实库到 `.local/rss.db` / 生成灌到 2 万篇的工作库 `.local/work.db` |
| `make bump V=0.5.0` | 按 SemVer 2.0 更新 `Config/Info.plist` 版本号，并让 Build 号单调 +1 |
| `make dmg` | release 编译并打包 `dist/Verso-arm64.dmg`、`dist/Verso-arm64.zip`、`dist/SHA256SUMS.txt` |
| `make ios-project` | 由 `ios/project.yml` 用 XcodeGen 生成 `ios/VersoPhone.xcodeproj`（不入库；加删文件后重跑，下面三个命令会自动跑） |
| `make ios-build` | 为 iOS 模拟器编译 `build/ios/Build/Products/Debug-iphonesimulator/VersoPhone.app`（不需要开发者账号） |
| `make ios-test [IOS_SIM=…]` | 在模拟器上跑 `VersoPhoneTests`（宿主是 App），默认 `iPhone 18 Pro` |
| `make ios-run [IOS_SIM=…]` | 启动模拟器、安装并启动 App（Bundle ID `local.verso.reader.ios.dev`） |
| `make setup-cert` | 生成并信任「Verso Local Dev」备用签名证书（只在没有 Apple Development 证书时用） |

## 项目规则

- **依赖方向**：`VersoApp → Feeds/Translation/DOM/Books → Storage → Models`。只有 `VersoApp`（Mac）和 `ios/VersoPhone`（iPhone）这两个 App 目标能 `import SwiftUI / AppKit / UIKit / WebKit`；六个核心模块要同时能为 macOS 14 和 iOS 17 编译，只在 macOS 上有的 API 用 `#if os(macOS)` 包起来。
- **手机端（`ios/`）**：不在这个仓库里，是放在 `ios/` 目录的另一个仓库（已忽略），规则和进度见 `ios/CLAUDE.md`、`ios/PROGRESS.md`；没有它时 `make ios-*` 用不了，其余不受影响。手机端的代码、规则、进度都不要提交到这里。它引用六个核心模块，以及 `ShareImageViews.swift`、`ShelfModels.swift`、`BookImportStore.swift`、`dom-worker.js`、`reader/`，改这些要两端都编译。
- **单个 View 的 `body` 不超过 50 行**，复杂分支拆子视图；数据映射在 Store 里预先算好（行视图只接收值类型、实现 `Equatable`），避免「编译器无法在合理时间内检查类型」。
- **不要 `swift run` 启动界面**：没有 `.app` 包裹时焦点、输入法、钥匙串都不正常。界面一律 `make dev`。命令行工具 `verso-tool` 没有界面，可以 `swift run`。
- **资源走 `Bundle.main`**：`dom-worker.js`、`reader/*` 由 `Scripts/assemble-app.sh` 拷进 `Contents/Resources`。**不要用 SwiftPM 资源 / `Bundle.module`**（target 里用 `exclude: ["Resources"]`）。测试用 `#filePath` 定位文件。
- **核心服务只抛 `VersoError`**（typed throws），GRDB 等错误包成 `INTERNAL`。
- **译文缓存键不能动**：切段、还原、Readability 都在 JavaScriptCore 里跑 `js/dom-worker/` 打包出的 `dom-worker.js`。改 `js/dom-worker/segmenter.ts` 或升级 linkedom / readability 后必须 `make dom-worker && make test`。
- **阅读位置**：表 `article_progress`（v7），只经 `ReadingProgressService` 读写；Mac 上存和清都走 `ReaderStore.setPosition` 排队，别处不要直接写。段落按内容 hash 存，不存「b12」。程序滚动（恢复位置、跳回原文）不算读到那儿，新加的程序滚动要先调 `ignorePositionAt`。
- **阅读页新行为由 Mac 端开启**：`loadArticle` 的 `nav` 手机端读文章时不传，表现不变；`track` / `restore` / `reload` 两端都传。`steady`（上面后到的译文不推走眼前这段）读文章时只有手机端传，书总是这样。专注（`setFocus`）也只有 Mac 端用。
- **专注模式**：状态只在 `FocusStore`，不改侧栏的收起状态，也不存盘。进出要先由 `ReaderBridge.setFocus` 当场通知网页、再改布局，网页靠 `resize` 对位；布局变化不要加动画（每帧都会重新换行）。浮在正文上的动画只挂在叠加层上。自动冒出来的提示条在专注时不弹（看 `app.focus.isActive`），用户操作的结果照常弹。
- **电子书和 RSS 分开**：书和章不写进 `feeds` / `articles`，用自己的表（v8，只新增）。文章和章共用的翻译、位置、摘录用 `ContentID`（`.article` / `.chapter`）区分，两种 id 会撞号。没有书时 RSS 界面和行为不能有任何变化；读书时不弹订阅的自动提示（看 `app.bookReader`）。
- **图书阅读的状态**：都在 `BookReaderStore`（每本书一个，自己有一个网页），`AppStore` 只有 `bookWindow`，不要写成全局单例。读书时原来的界面留在视图树里，由 `ParkedWhileReadingBook` 挪出窗口，所以离开书只要 `leaveBook()` 就回到打开它的地方（`BookOrigin`）。换到别处一律走 `select`，它会先 `closeBook()`；问「现在专注吗」用 `app.isFocused`。
- **⌘1 / ⌘2**：`showSubscriptions()` / `switchToShelf()`。`resumeId` 记着离开时还开着的书，只在内存里；点「书架」这样明确离开的不记。
- **书的进度**：全书百分比一律用 `ShelfText.percent`（往下取整），读到章末存 100%、不清掉。`linear = false` 的章（书末注释）列在目录里、能打开，但不计章数、进度，也不改读到哪。
- **书的内容不可信**：HTML 走 `BookMarkup` 白名单和阅读页净化，图片只取这本书的，解压有上限。删除书把副本移到废纸篓、摘录保留；自查用 `VERSO_TRASH_DIR`，不要往用户的废纸篓里放东西。
- **书的旁注**：画在网页的 `#verso-margin`（在 `#verso-page` 外面，不影响正文高度和阅读位置），排布只在 `layoutMargin`。会让正文挪动的新操作要跟着调 `scheduleMargin`。开关抽屉先由 `ReaderBridge.setSide` 当场通知网页、再改布局；正文停在哪的算法有两份，`reader.css` 的 `.verso-book #verso-page` 和 `BookColumn.shift`，要一起改。
- **书的排版对齐微信读书**：和文章分开，样式在 `reader.css`「读书」一节：两端对齐、段间空半行（`--book-gap`）、行距 1.85、首行缩进默认关（`bookIndent`）。字号 `bookFontSize`、背景 `bookTheme` 是书自己的设置，带了 `bookTheme` 的 `setAppearance` 才用书的行距。背景色有两份，`BookTheme.page / desk` 和 `reader.css` 的 `--color-bg / --book-desk`，要一起改。
- **选中文字的操作条**：文章和书共用 `SelectionBar.swift`，松开鼠标才出现（`reader-bridge.js` 里 `mouseHeld` 时不上报），先放文字上方，位置在 `SelectionPlace` 算，坐标是网页报来的 `bounds`。划线照上次的样子存；划了线的上面叠一排样式（涂色 / 横线 / 波浪线）和颜色，「划线」换成「取消划线」。点已有高亮：没写想法的出这一条（`marked`），写了的打开面板。拷贝走 `VersoReader.selectedText()`（一段一行，不带注释号）。手机端有一份样子相同的 `ExcerptMenu`，加减操作两边一起改。
- **划线样式**：`excerpts.mark_style`（v9，fill / line / wave，只新增一列）；撤销删除、重建摘录时要带上 `style`。
- **书自带的样式**：`BookStyle.swift` 只认对齐、缩进、楷体仿宋、字号、粗斜体、颜色、隐藏、图宽、环绕、边框、底色，写成 `data-verso-*` 属性，CSS 原文不进网页。只能加属性或套 `span`，不要改段落结构和段内文字，否则译文缓存键和划线位置会变。正文多数用的字体、字号、颜色当作普通。正文是打开时现解析的，改了这里不用重新导入。
- **双页版式**：设置 `bookLayout`（所有书共用，默认双页），经 `Appearance.paged` 传给网页，文章和手机端不带。网页里 `pg` 不为空就是按页显示，算法都在 `reader-bridge.js` 的「书：双页」一节：CSS 多栏，一栏一页；位置用 `boxOf` 换成「接起来的坐标」，不要直接拿 `getBoundingClientRect` 和 `innerHeight` 比。会让正文重排的新操作要套在 `repage(change, hold)` 里，才会停在原处。
- **双页的尺寸**：网页宽 1000 起放两页，窄了是单页（仍翻页）；行距、边距、外面的卡片都是 `layoutPages` 算好写进 `--pg-*`。左右两页的行不强求对齐（段间是半行）；图连上下留白不能超过一页，不然多出空白页。
- **双页的翻页**：按键在 `bookKey`，触控板和滚轮在 `ReaderWKWebView.onSwipe` → `PageSwipe`（网页拿不到手势阶段，分不出惯性）；换不换章由 `BookReaderStore` 收到 `pageEdge` 后定。
- **书文件的备份**：只在 `BookBackup.swift`，`backups/books/<uid>/` 一本一份、不重复备份。库里没有的先做标记、过 7 天才删，不要改成马上清理：库被换成旧的或空的时会把备份清光。重新选文件按 sha256 核对，不能放宽（章的位置都按原文件记）。
- **整理订阅**：`FeedReviewStore` + `ArticleRepository.feedReview`，文件菜单和「+」菜单进。只看这台机器上打开过的文章；打开记录（`article_opens`，v3）不满 60 天时从 `firstRecordedOpen` 算起，记录不到两周谁都不算「没打开过」；加过星标、划过线的算读过；订阅不到两周或没有新文章的单独放，不劝退。
- **改订阅地址**：只走 `FeedPatch.feedUrl` → `RefreshCoordinator.changeAddress`，抓取成功后在 `storeRefresh` 的同一个事务里换地址、按链接（`linkKey`）给旧文章换 guid。不要直接 `UPDATE feed_url`，会重复入库。
- **同步**（`VersoStorage/Sync/`，还没接到界面和 iCloud）：合并规则只在 `SyncMerge`（纯计算），读写库在 `SyncEngine`，传输是 `SyncTransport`。本机改了什么靠和上次一致时的样子比出来，写数据的地方不用管；`sync_*` 两张表第一次同步时才建，不进 `Migrations`。行号会被重用，认行要同时看 `local_mark`。改规则后跑 `SyncTests`（含三台设备随机操作）。
- **文章搜索**：`ListQuery.search`，在 `ArticleSearch` 里用 SQLite 函数 `verso_has` 只比看得见的文字，不建索引、不改表。新开数据库连接的地方要注册这个函数。搜索时列表里是搜到的文章，管整个范围的按钮（全部已读等）都不显示。
- **正文查找**：在 `reader-bridge.js`「正文查找」，用 CSS 自定义高亮画，不改正文结构；会换掉正文节点的新操作要跟着调 `refindSoon`。大小写、弯引号的规则和 `ArticleSearch.bytes` 要一致。
- **存下的网页**：存在 `feed_url = verso://saved` 的特殊源里，第一次存时才建；凡是遍历源去联网、导出、编辑的新代码都要排除它（`Feed.isSavedPages`）。抓取和解析在 `LivePageService` 和 `js/dom-worker/page.ts`（公众号单独处理）。只有用户自己粘贴的链接才用浏览器身份请求；遇到验证页就停下，不绕过。
- **拖文件进窗口**：只能用 `BookDropArea` 这层 AppKit 视图接，WKWebView 会先截走文件，SwiftUI 的 `dropDestination` 收不到。
- **阅读页里的点击**：会触发 App 动作的按钮用 `reader-bridge.js` 的 `onTap(node, …)` 登记，按节点本身认；不要按属性、class 或选择器判断，那些订阅源都能抄。这份脚本手机端也在用。
- **API Key**：只在 `KeychainSecretStore` 和 `DeepSeekClient` 请求头里出现明文；日志过滤 `sk-`；**不要读 Electron 版存的 Key**，也不要打印 Key。
- **真实库只读**：开发和测试只用 `.local/` 里的副本（已在 `.gitignore`）。`AppEnvironment` 拒绝打开 `~/Library/Application Support/Verso/rss.db`；`verso-tool fill` 只允许写 `.local/`。
- **版本号规范（SemVer 2.0）**：`Config/Info.plist` 是唯一真源。`CFBundleShortVersionString` 遵循 `MAJOR.MINOR.PATCH`（与 Git tag `vX.Y.Z` 对应，修 Bug 升 PATCH，新功能升 MINOR，不兼容变更升 MAJOR），`CFBundleVersion` 只增不减（用 `make bump V=…` 更新）。升版本时同时改 `Sources/VersoApp/Resources/whats-new.md`（第一行 `# 版本号`，只写新增 / 改进 / 修复，关于页离线显示），没改 `make dmg` 会中止。发 GitHub Release 时一并上传 `dist/Verso-arm64.zip`、`dist/Verso-arm64.dmg` 和 `dist/SHA256SUMS.txt` 供应用内更新校验。
- **更新的签名核对**（0.13.0 起，`UpdateSigner`）：新包必须和正在运行的版本是同一张证书签的，发布一律用「Verso Local Dev」。这张证书丢了或换了，旧版本就拒绝自动更新，用户只能手动下载，所以要备份好，不要重新生成。
- 每完成一条验收就提交，提交信息以条目编号开头（如 `S1-06: …`）。

## 踩过的坑（S0）

1. **Electron 版开着时，同 Bundle ID 的原生版启动不了窗口**：直接执行 `Verso.app/Contents/MacOS/Verso`，进程起来了但完不成 LaunchServices 登记（`lsappinfo` 显示 `!signalled`），SwiftUI 一个窗口都不建。所以**开发构建的 Bundle ID 是 `local.verso.reader.dev`**（`assemble-app.sh` 在 debug 时改写），正式包仍是 `local.verso.reader`。两个版本不能同时开。Keychain 的 service 写死为 `local.verso.reader`，不受影响。
2. **`swift build --show-bin-path` 不编译**，只打印路径。组装脚本必须先 `swift build` 再取路径，否则拿到的是旧二进制（S0 因此误判过一轮）。
3. **JavaScriptCore 没有 `atob`**，linkedom 依赖的 entities 库在初始化时要用它。`build-dom-worker.mjs` 在 banner 里注入了纯计算的 polyfill。
4. **`segmenter.ts` 的 hash**：打包时用 esbuild 插件把 `hashOf` 换成原样返回，JS 只给 `hashInput`，Swift 用 CryptoKit 算 `sha256(UTF-8).hex` 前 16 位。插件会校验原句还在，`segmenter.ts` 改了这一行会让打包失败——这是故意的。
5. **Node 26 能直接跑 `.ts`**（类型擦除），`make-golden.mjs` 直接 import `src/` 下的 TS 源码生成基准，不经过打包，所以基准是真正的「TS 版输出」。
6. **WKWebView 资源用自定义 scheme `verso-reader://`**（`ReaderSchemeHandler`），不用 `file://`：CSP 的 `'self'` 才能匹配，也不用给 WebView 开目录读权限。
7. **`callAsyncJavaScript` 只收 plist 类型**：入参统一 JSON 编码成字符串，JS 里 `JSON.parse`。
8. **`cacheDisplay` 画不出 WKWebView**：`make smoke` 另用 `takeSnapshot` 叠上去；工具栏区域仍是黑条，属截图方式的限制，不是界面问题。
9. **`webView.pdf()` 输出的是长页**（WebKit 按 14400pt 切成几张），不是 A4 分页。S4 做导出 PDF 时要改用打印操作分页。
10. **SwiftUI `List` 换范围**：查询只要 2–6 ms，但替换 50 行到下一帧要 50–135 ms（release）；给 List 换 `.id` 强制重建更慢（~200 ms）；去掉缩略图影响不大。S2 若手感不够，按方案把文章列表换成 `NSTableView` 封装。
11. **SwiftPM 的 `swift test` 不能套 `sandbox-exec`**（它自己用沙盒，不能嵌套）；直接跑测试包又会被 SIP 清掉 `DYLD_*`。测试不联网靠构造保证：HTTP 一律走 `MockURLProtocol`。
12. **S3 起会话不再调用 Gemini**：要交给 Gemini 的工作写成 `macos/gemini-prompts/S<阶段>-<序号>-<名称>.md`，由用户自己让 Gemini 做，做完后 Claude 审查 diff。（旧做法：）**Gemini CLI（`agy`）**：用户已在设置里允许 `Bash(~/.local/bin/agy:*)`，命令开头必须原样写 `~/.local/bin/agy`。后台模式下它调用 `read_file` 等工具会被自动拒绝、输出为空：提示词开头写明「不要调用任何工具」，把所需内容全部贴进去。所有 Gemini 模型共用一个额度，用完要等几小时。
13. **签名证书决定钥匙串弹不弹框**：自建证书（Verso Local Dev）没有 Team ID，登录钥匙串按程序哈希分区，每次重编后读 Key 都弹框，把条目设成「允许所有应用」也没用。**用 Apple Development 证书**（有 Team ID）签名，点一次「始终允许」后重编不再弹框。`assemble-app.sh` 默认按证书 SHA-1 自动选 Apple Development 证书（证书名含邮箱，不要写进仓库），可用 `VERSO_SIGN_IDENTITY` 覆盖。用 `Verso --keychain-check` 看耗时判断是否弹了框（几秒以上 = 弹了）。
14. **用户在 Claude Code 输入框里用 `!` 执行的命令在仓库根目录跑**，要写 `make -C macos …`；给用户的命令里都带上目录。
15. **别在用户开着原型时重新组装同一个 `build/debug/Verso.app`**：会替换正在运行的程序和签名。
16. App 目标开了默认主线程隔离：在 App 里写给网络线程回调用的小类型要显式 `nonisolated`（如 `SeenIds`）。

## 踩过的坑（S1）

17. **JavaScriptCore 没有 `URL`**：`dom-worker.js` 开头的垫片用 DOMWorker 注入的 `__versoParseURL`（Swift 的 `WHATWGURL`）实现。改 `WHATWGURL` 要跑 `make test`（`url/whatwg.json` 基准）和 `make compare-db`。
18. **Node 直接跑 `src/` 下的 TS**：`opml.ts`、`articles.ts` 用了构造函数参数属性，Node 自带的类型擦除不支持；`make-golden*.mjs` 先 `await import('./ts-hooks.mjs')`（esbuild 去类型 + `@shared` 别名 + 补 `.ts` 扩展名），再动态 import `src/` 模块。
19. **async 测试里直接 `db.writer.read { }` 会选中 GRDB 的异步重载**，要写 `try await`；`#expect(try …)` 放在 GRDB 闭包里会报「errors thrown from here are not handled」，先取值再断言。
20. **订阅源 XML 不能直接交给 XMLParser**：TS 版的 sax 认 HTML 命名实体、不规范化 `\r`，`XMLObjectTree.prepare` 做了对应的输入处理；body 先按 UTF-8 解码成字符串，再把 XML 声明里的 encoding 改成 UTF-8（与 `Response.text()` 一致）。
21. **`node_modules` 不在仓库里**：新工作树里 `make dom-worker` / `make test-js` 前先 `npm ci`（或从别的工作树拷贝 `node_modules`）。

## 踩过的坑（S2）

22. **App 访问 http 被 ATS 拦下**：http 的订阅源（如 `feeds.feedburner.com`）和图片在 `.app` 里报 `NSURLErrorDomain -1022`；命令行工具 `verso-tool` 没有 Info.plist，不受限制，所以 S1 的真实刷新没暴露。`Config/Info.plist` 已设 `NSAllowsArbitraryLoads`，别删。
23. **SwiftUI `List` 行加了 `.draggable` 后 `.help()` 不显示**：侧栏出错源的悬停原因改成把原生 `toolTip` 挂到所属 `NSTableCellView`（`SidebarRows.swift` 的 `RowToolTip`）。
24. **NSTableView 委托回调里不要同步改表格**：否则 AppKit 报「reentrant operation in its NSTableView delegate」（以后会变成断言）。`ArticleTableView` 往外的回调都推迟一拍，回调进行中收到的更新也推迟。
25. **`Settings` 重名**：SwiftUI 有 `Settings` 场景，App 里用模型要写 `VersoModels.Settings`。
26. **`make smoke` 的截图**：`cacheDisplay` 画不出 SwiftUI 的列表文字和材质背景，截图里侧栏发黑、列表只有图标是正常的；要看真实界面，用 computer-use 的窗口截图。
27. **Vitest 不能用 linkedom**：DOMPurify 在 linkedom 下 `isSupported` 为假，`sanitize` 原样返回输入（测试会假通过）。用 jsdom。净化会去掉 `id` 属性，测试里别按 id 找元素。
28. **`package.json` 的 esbuild 固定 0.25.12**（`dom-worker.js` 打包用，换版本可能改变输出）；vitest 5 要求 esbuild ≥ 0.27，所以用 vitest 3。
29. **`do { } catch` 在 `Task {}` 里**：闭包推断成 `throws(any Error)`，`catch` 里拿不到 `error.message`，要写 `do throws(VersoError) { … }`。

## 踩过的坑（S3）

30. **WKWebView 所在窗口被完全遮住时，WebKit 暂停 CSS 动画**：新上屏的译文停在淡入第一帧（透明），后台截图看起来像「译文消失、只剩空白」。窗口可见后恢复。判断真假用 `make smoke-translate` 里的 DOM 检查（`Smoke.zhNodes`），不要只看后台截图。
31. **grouped `Form` 里 `TextField("标题", text:)` 的标题会显示成第二个标签**：要用 `TextField("无障碍名", text:, prompt: Text("占位"))` + `.labelsHidden()`。
32. **`async let` 遇到 typed throws**：`try await` 一个 `async let` 得到的是 `any Error`，在 `do throws(VersoError)` 里编译不过；改成顺序调用或单独的函数。
33. **async 测试里从 GRDB 读出 `Row` 返回到闭包外会报「Row 不是 Sendable」**：直接取值（如 `Int64?.fetchAll`）。
34. **`sqlite3 … ".backup"` 出来的 WAL 库没有 -wal/-shm**，只读打开（`make reconcile`）会报 SQLite error 14；先用 `sqlite3 <库> "select 1"` 打开一次。
35. **Gemini 报告「已全部完成」不代表能编译**：审查时先 `swift build --build-tests`，再逐条对照 TS 断言有没有被放宽。
36. 3 批并发流式翻译时，屏幕外的短批次可能先上屏；有视口优先段时其余批次要等第一批（`TranslationCoordinator.Job.holdOthers`）。

## 踩过的坑（S4）

37. **开发版崩溃过一次后，下次启动会弹「是否重新打开窗口」的系统对话框**，主线程卡在 `NSPersistentUIRestorer`，`make smoke*` 看起来像挂住（只到「阅读页 ready」）。杀掉进程、删 `~/Library/Saved Application State/local.verso.reader.dev.savedState`（如果有）再跑。另外**同一个 Bundle ID 的开发版同时开两个会互相卡住**（坑 1 的变种）：跑 smoke 前先 `pgrep -fl Verso` 看看有没有自己留下的进程（别的会话的进程不要杀）。
38. **`NSPrintOperation.runModal(for:delegate:didRun:)` 的回调在打印线程上**：App 目标默认主线程隔离，回调对象要 `nonisolated`，否则 `_checkExpectedExecutor` 断言崩溃。WKWebView 打印要用 `runModal(for:)`、并给 `op.view` 设 frame（`PDFExport.swift`）。
39. **不要用 `open --env` 启动正式包做测试**：实测环境变量没有传到 App，而正式包（`local.verso.reader`）没有 `VERSO_DATA_DIR` / `VERSO_DB` 时会打开正在使用的库。S5 的脚本一律直接执行 `Verso.app/Contents/MacOS/Verso` 并带上 `VERSO_DATA_DIR`、`VERSO_NO_KEYCHAIN`。
40. **smoke 带 `VERSO_MOCK_DEEPSEEK` 时，打开文章后会进入翻译流程并先 `clear` 当前文章的译文**：只想打开文章（如 `VERSO_SMOKE_OPEN_IDS`）的模式要自己 `exit`，否则会把副本里的译文清掉。
41. **内存里 IOSurface 约 140 MB 是窗口显示缓冲**（2× 屏），去掉 WKWebView 也不变；量内存时看 `footprint -p` 的分类，别把它当泄漏。

## 踩过的坑（S5 正式切换）

42. **Electron 版正常退出后，真实库没有 -wal / -shm**：首次启动的备份原来用只读连接做在线备份，打不开（SQLite error 14，同坑 34），于是按设计拒绝打开库。现在没有 -wal 时直接复制主文件；有 -wal 时仍用在线备份。S5 的演练副本恰好带着 -shm，所以没暴露。
43. **SwiftPM 把二进制里的 SDK 版本写成和最低系统版本相同**（`vtool -show-build` 显示 `minos 14.0 / sdk 14.0`）。新系统按 SDK 版本决定兼容行为，sdk 14 的 App 在 macOS 26+ 上会按旧 SDK 模式运行（例如不用新外观）。`assemble-app.sh` 用 `vtool -set-build-version` 把 sdk 改回 `xcrun --show-sdk-version`，minos 取自 `Info.plist` 的 `LSMinimumSystemVersion`。改最低系统时 `Package.swift` 和 `Info.plist` 两处要一起改。
44. **最低系统是 macOS 14**：编译器只检查 API 可用性，**不检查 SF Symbol 名字和阅读页的 CSS/JS**。新加图标时用 `/System/Library/CoreServices/CoreGlyphs.bundle/Contents/Resources/name_availability.plist` 查它从哪个系统开始有；阅读页要能在 Safari 17 的 WebKit 上跑（`scrollbar-width` 这类要留 `::-webkit-scrollbar` 回退）。

## 踩过的坑（换签名）

- **换签名证书后，同一个 Bundle ID 的 App 会一个窗口都不开**：系统读不出旧签名存下的窗口状态。`Main.main` 里注册了 `ApplePersistenceIgnoreState`，别删。换证书后要用正式 Bundle ID 跑 `s5-migrate-check.sh` / `s5-install-check.sh`，开发版 Bundle ID 测不出来。
- **`xcrun --show-sdk-version` 必须带 `--sdk macosx`**：否则命令行工具的 SDK 链接失效时返回空，打出来的包是 `sdk n/a`。发版前用 `vtool -show-build` 看一眼。

## 踩过的坑（电子书）

- **`WKWebView` 只能停在整像素上**：连续插入译文、每次都重新量一遍再补偿，误差会累积到十几像素。`keepReading` 一直对着最初那个位置，用户滚动后才重新定。
- **文章列表的行高是估的**：表格重建后同一行的绝对高度会变，记「最上面是哪一行、露出多少」（`ArticleListStore.topRow`），不要记 `contentOffset`。
- **`pgrep -f` 查不全开发版进程**：用 `ps -axo pid,command | grep Verso.app/Contents/MacOS`。

## 踩过的坑（双页）

- **WebKit 的多栏不认 `break-after: avoid`**：标题会单独留在页底，由 `keepHeadings` 给它加 `data-verso-pin`（`break-before: column`）。`tr` 的 `break-inside: avoid` 也不认，所以整张表不拆开，比一页还高的才拆。
- **段首全角空格退回行首**用的是负缩进，那几个空格的矩形会落在页外：量「有没有出页」时要跳过行首空白。
- **画在盒子外面的描边会漏到上一页的底边**（`box-shadow`）：书里的图不描边。
- **手机上一页的左右边距不能取整**：栏宽差 1px，每翻一页就偏 1px，越往后越歪（`layoutPages` 的 `p.left`）。
- **旁白、系统查找自己滚出来的位置**：WebKit 算的可滚宽度少一截，靠 `#verso-page::before` 撑开；目标正好在一页最顶上时它仍会报成前一页，网页分不出来，没有解。
- **翻页的 `#verso-flow` 自成一层**，里面的 `mix-blend-mode` 混不到页面底色，要给那一段自己的底色。
- **量发布版要带 `VERSO_DEV_ID=1`**：`Scripts/assemble-app.sh release` 默认是正式的 Bundle ID，跑自查会改到正式版的窗口大小等偏好。

## 踩过的坑（iOS）

45. **XcodeGen 按目标名找测试宿主**：`TEST_HOST` 是 `<目标名>.app/<目标名>`，所以 `PRODUCT_NAME` 必须和目标名一样（`VersoPhone`），桌面上显示的名字用 `INFOPLIST_KEY_CFBundleDisplayName: Verso`。改了 `PRODUCT_NAME` 会报「Could not find test host」。
46. **Xcode 27 不带 `Simulator.app`**（`open -a Simulator` 找不到）：`make ios-run` 只用 `xcrun simctl` 在后台启动；要看画面用 Claude 的 iOS 模拟器面板或截图（`xcrun simctl io <设备> screenshot x.png`）。
47. **`xcodebuild … -quiet test` 不打印测试结果**：`make ios-test` 不加 `-quiet`，只过滤出 ✔/✘ 和结论行（`set -o pipefail` 保住退出码）。
48. **并行会话共用模拟器会互相覆盖**：同一台模拟器上同一个 Bundle ID 只能装一份，各会话用 `IOS_SIM=<另一台的名字或 UDID>`（`xcrun simctl list devices available`）。
49. 五个核心模块不改代码就能为 iOS 编译（`Security` 钥匙串、JavaScriptCore、GRDB 在 iOS 上都有）；钥匙串 service 仍是 `local.verso.reader`，iOS 上每个 App 的钥匙串天然隔离，不会读到 Mac 的 Key。
50. **动态颜色要 `nonisolated`**：App 目标默认主线程隔离，`UIColor { trait in … }` 的闭包会在渲染线程上调用，放它的类型不标 `nonisolated` 会直接崩溃。能用资源目录的颜色（`Color(.onAccent)`）就不用动态闭包。
51. **开发语言必须是 `zh-Hans`**（`project.yml` 的 `developmentLanguage`）：否则中文 iPhone 上选字菜单、分享面板等系统界面在 App 里显示英文。
52. **`confirmationDialog` 在新系统上是带箭头的弹窗**，指向它挂着的视图：要挂在触发它的按钮上，挂在整页上箭头会指着空白处。
53. **模拟器里自动输入文字前先换成英文键盘**（`simctl spawn <设备> defaults write -g AppleKeyboards -array "en_US@sw=QWERTY;hw=Automatic"` 后重启设备），拼音键盘会把字母和数字当候选词。
