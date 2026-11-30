# Gemini 任务：界面对齐 Folo（第一批 去噪 + 第二批 列表与底色）

负责人：Gemini（分支 `gemini/folo-align`，工作目录 `.worktrees/gemini-folo`）
审查：Claude

背景：用户要求 Verso 的界面细节照搬 Folo 桌面端。完整方案见 `docs/dev/folo设计对齐方案.md`，对比截图见 `docs/草稿/folo对比截图/`（folo-* 是 Folo，verso-* 是 Verso 现状）。下面的数值都是 Claude 从 Folo 源码（`apps/desktop/layer/renderer/src/modules/entry-column/templates/list-item-template.tsx`、`subscription-column/FeedItem.tsx`、`entry-content/components/EntryTitle.tsx`、`packages/internal/components/assets/colors.css`）里查出来的，照做即可。

**本次只改样式和布局，不改任何数据、接口、主进程、翻译逻辑、播放逻辑。**

## 允许修改的文件

- `src/renderer/src/features/list/ArticleList.tsx`
- `src/renderer/src/features/sidebar/Sidebar.tsx`
- `src/renderer/src/features/reader/Reader.tsx`（只动顶栏 `<header>` 和两处空状态顶栏，标题区、正文、翻译逻辑一律不动）
- `src/renderer/src/features/player/EpisodeCover.tsx`
- `src/renderer/src/index.css`（只改 `@theme` 和 `.dark` 里的颜色值，不新增、不删除变量名）

别的文件都不要改。需要改别处时写进 `docs/dev/folo对齐-gemini备注.md`。

## 一、正文顶栏（Reader.tsx）

1. 三处 `h-[52px]` 顶栏（第 67、85、132 行附近）都去掉 `border-b border-line`。翻译进度条（`absolute -bottom-px` 那条）保留。
2. 顶栏左侧不再显示源名和作者（删掉那个 `div` 里的文字，但保留一个 `flex-1` 的空占位，让右侧按钮仍然靠右、整条顶栏仍可拖动窗口）。
3. 翻译按钮：当 `v` 已加载且 `!translatable`（中文文章等没有可译段落）时，不渲染「翻译」按钮和 tokens 估算，也不渲染它右边那条竖分隔线。`v` 还没加载时保持现状。其余翻译状态（进行中、部分、失败、双语切换）完全不动。

## 二、文章列表（ArticleList.tsx + EpisodeCover.tsx）

### 栏顶部
4. 去掉标题下面的「N 篇未读 / N 篇星标」副标题；标题改 `text-lg font-bold`，单行截断。`scopeUnread` 如果因此不再使用就删掉。
5. 「只看未读」按钮不要灰底激活态（不传 `active`）。改成换图标：关闭时 `Circle`，打开时 `CircleDot` 且 `text-accent`。`aria-pressed` 保留。

### 条目（照 Folo 的 list-item-template）
6. 结构从左到右：
   - 左：订阅源图标 `FeedIcon`（`components/FeedIcon.tsx`，`size={24}`），所有范围都显示（包括单个订阅源里）。
   - 中：
     - 第一行：`源名 · 相对时间`，`text-[10px] font-bold text-faint`，源名过长截断，「·」和时间不截断。翻译徽标（已翻译 / 部分已译，带 `Languages` 小图标）跟在时间后面，同样 10px。
     - 第二行：标题，`text-sm font-medium leading-tight`，最多 2 行（`line-clamp-2`）；上下 `my-0.5`。已加星标时标题右上角放一个 12px 的实心 `Star`（`text-accent`），标题区右侧留 `pr-5` 防重叠；原来 meta 行里的「★」删掉。
     - `titleZh`（中文标题）保留在标题下面，样式不变，最多 2 行。
     - 第三行：摘要，`text-[13px] text-muted line-clamp-2`。**播客条目也显示摘要**（现在播客不显示）。
   - 右：播客条目的封面（`EpisodeCover`）放到**右侧**，`ml-2`，尺寸改成 80×80（`size-20`），圆角 `rounded`（4px）。
7. 未读圆点：不再占一列宽度。改成条目左侧内边距里的绝对定位小圆点：距条目左边 8px、距顶 20px，`size-2 rounded-full bg-accent`，已读时不渲染。
8. 已读条目：标题用 `text-muted`（现状保留）。
9. 条目内边距 `py-3.5 pl-5 pr-4`，图标与文字间距 `gap-2`。去掉圆角和外边距：滚动容器去掉 `px-2`，条目去掉 `rounded-[10px]`，选中 `bg-sel`、悬停 `hover:bg-sel/50`，都是通栏。虚拟列表外层的 `pb-0.5` 去掉。`estimateSize` 改成 96。

### EpisodeCover
10. 接受一个可选的 `size` 属性（默认保持 64，列表里传 80）。播放按钮遮罩改成 Folo 的方式：平时透明，悬停条目（用父元素的 `group`）或当前节目正在播放/加载/出错时才显示；按钮直径 40px（`size-10`），图标 20px；悬停按钮时底色变 `bg-accent text-on-accent`。点击仍然只切换播放、不打开文章（现有的 `stopPropagation` 保留）。

## 三、侧栏（Sidebar.tsx）

11. 订阅源行高 `h-[30px]` 改 `h-[26px]`；字号保持 13px，加 `font-medium`；选中态去掉 `font-semibold`（选中只靠 `bg-sel`）。
12. 未读数：`text-[10px] tabular-nums text-faint`（订阅源、文件夹、全部/未读/星标都一样）。
13. 刷新失败：照 Folo，**源名保持红色**（`text-danger`），把右侧的红点换成源名后面紧跟的一个 14px `XCircle` 实心图标（`text-danger`，`ml-1 shrink-0`），未读数照常显示在最右边。悬停提示保持现在的 `title`。
14. 文件夹标题：现在是灰色 12px 小字，改成和订阅源同级的 `text-[13px] font-medium text-ink`；折叠箭头保持。文件夹行高也改 26px。
15. 「订阅」分区小标题（`text-xs font-semibold text-faint` 那行）保持不变。

## 四、颜色（index.css）

照 Folo 改成中性灰、列表与正文同为纯白。只改值：

浅色 `@theme`：
| 变量 | 现在 | 改成 |
| --- | --- | --- |
| `--color-side` | #f6f5f3 | #f4f4f5 |
| `--color-list` | #fbfaf9 | #ffffff |
| `--color-line` | #e8e6e3 | #e4e4e7 |
| `--color-ink` | #1c1917 | #1a1a1a |
| `--color-muted` | #57534e | #525252 |
| `--color-faint` | #6b6560 | #737373 |
| `--color-zh` | #4a4540 | #404040 |
| `--color-sel` | #e6e3df | #e4e4e7 |
| `--color-skel` | #eceae7 | #ececee |
| `--color-code` | #f4f3f1 | #f4f4f5 |
| `--color-backdrop` | rgb(28 25 23 / 0.45) | rgb(0 0 0 / 0.4) |

深色 `.dark`：`--color-list` 改成和 `--color-bg` 一样（#1a1a1c），其余不动。

强调色 `--color-accent*` 不动（用户还没定是否换 Folo 橙）。

## 验收

1. 在 `.worktrees/gemini-folo` 里 `npm run typecheck` 和 `npm test` 全部通过。
2. 不新增依赖，不写 `any`，不改上面列表以外的文件。
3. **不要提交（不要 git commit）**，改完停下，在回复里列出每个文件改了什么、哪些条目没做到以及原因。Claude 审查后提交。
