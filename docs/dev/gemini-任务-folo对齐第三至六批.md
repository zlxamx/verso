# Gemini 任务：界面对齐 Folo（第三～六批）

工作目录 `.worktrees/gemini-folo2`，分支 `gemini/folo-align-2`。四批**按顺序**做，每批做完跑 `npm run typecheck` 和 `npm test`，不要 commit，汇报后停下等下一条指令。
通用规则同 `docs/dev/界面分工.md`：不新增依赖、不写 any、只用 index.css 里的语义色。数值来自 Folo 源码。

## 第三批：正文标题与排版（只改 `features/reader/Reader.tsx` 标题区、`features/reader/BilingualBody.tsx`、`index.css` 的 `.verso-article*` 规则）

1. 标题：去掉 `font-serif`，改无衬线 `text-[27px] font-bold leading-normal`（Folo `text-[1.7rem]`）。中文标题 `titleZh` 保持在下面。
2. 元信息行改成 Folo 样式：`flex flex-wrap items-center gap-4 text-xs text-faint`，每项「16px 图标 + 文字」，间距 `gap-1.5`：
   - 源：`FeedIcon size={16}` + 源名（`font-medium`）
   - 作者（有才显示）：`lucide` 的 `User` + 作者名，过长截断 `max-w-[280px] truncate`
   - 日期：`CalendarClock` + 相对时间（`lib/format` 的 `relativeTime`，悬停 `title` 显示完整日期）
   - 播客：`Clock` + 时长（`lib/format` 里已有时长格式化函数就用它）；非播客：`Clock` + 「预计阅读 N 分钟」
3. 正文 `.verso-article`：字体改 `var(--font-sans)`，`font-size: 16px; line-height: 1.75`（Folo 默认），颜色 `--color-ink`。段距保持 18px。标题 h1–h4 跟随无衬线。
4. 链接：去下划线，`color: var(--color-accent); font-weight: 500`，悬停加下划线。
5. 译文要和原文区分开（原文也是无衬线了）：`.verso-zh` 改为 `font-size: 15px; line-height: 1.7; color: var(--color-zh); padding-left: 12px; border-left: 2px solid var(--color-line)`，`margin-top: 8px`。失败态、等待态的样式不要被左边框打乱（这两态去掉左边框）。
6. `BilingualBody` 不再写死 `lang="en"`：加一个可选 prop `lang?: string`，Reader 里在 `translatable` 为真时传 `'en'`，否则不传。

## 第四批：播客正文播放器（只改 `features/player/InlinePlayer.tsx`、`features/player/controls.tsx`）

7. 外框照 Folo：淡强调色卡片 `rounded-2xl border border-accent/15 bg-accent-soft/60 px-4 py-3`。
8. 控件顺序：后退 10 秒 · 大播放钮（`size-12` 圆形 `bg-accent text-on-accent`）· 前进 10 秒 · 进度条（占满剩余宽度）· 时间「0:00 / 45:46」合并成一处放进度条右边（`tabular-nums text-xs text-muted`）· 倍速 · 音量。
9. 音量滑杆收进音量按钮的悬停弹出层（点按钮仍是静音切换），不再常驻。
10. 拖动进度条时的预览时间、倍速菜单、出错重试条都要保留且正常。窗口很窄时不换行错位（时间可以隐藏）。

## 第五批：列表缩略图（跨主进程，风险最高）

11. 主进程解析文章首图：在 `src/main/services/feeds/parser.ts` 里给每个条目算一个 `imageUrl`（顺序：`media:content`/`media:thumbnail` → `enclosure` 里的 image/* → 正文 HTML 第一个 `<img src>`，都转绝对地址；忽略 1×1 追踪图和 `.gif`）。
12. 存库：`articles` 表的 `cover_url` 现在只给播客用。非播客条目也把 `imageUrl` 写进 `cover_url`（`refresh.ts` 的插入语句里 `item.audio?.coverUrl ?? item.imageUrl ?? null`），不加新列、不加迁移。已入库的旧文章不回填。
13. 接口：`src/shared/api.ts` 的 `ArticleListItem` 加 `imageUrl: string | null`；`articles.ts` 的 `mapArticleListItem` 里非播客时 `imageUrl = row.cover_url`，播客时为 null（封面已在 audio 里）。
14. 列表（`features/list/ArticleList.tsx`）：非播客且有 `imageUrl` 时，右侧 `ml-2 size-20 rounded object-cover` 的缩略图，`loading="lazy"`、`referrerPolicy="no-referrer"`，加载失败就隐藏。
15. 给 parser 补单元测试（`tests/` 里对应文件），覆盖三种取图来源和追踪图过滤。

## 第六批：设置弹窗（只改 `features/settings/SettingsDialog.tsx`，外加第 19 条列出的文件）

16. 左侧导航每项加 16px 图标（通用 `Settings`、外观 `Palette`、订阅 `Rss`、翻译 `Languages`、关于 `Info`），图标用强调色。
17. 右侧顶部标题前也加同一个图标，去掉标题下方横线。
18. 通用 / 外观页改成 Folo 的行布局：分节小标题（`text-xs font-medium text-faint`），每行左边「名称（13px font-medium）+ 灰色说明（12px text-faint）」，右边控件。主题改成三段分段控件（跟随系统 / 亮色 / 深色，带 `Monitor` `Sun` `Moon` 小图标）。翻译页保持现有表单布局。
19. 外观页加「正文字体」：无衬线（默认）/ 衬线。需要：`Settings` 加 `readerFont: 'sans' | 'serif'`（`src/shared/api.ts`、`src/main/services/settings.ts` 默认 `'sans'`），App 根据它给 `<html>` 加 `verso-serif` 类，`index.css` 末尾加 `.verso-serif .verso-article { font-family: var(--font-serif) }` 及正文标题 `.verso-serif article h1`。
