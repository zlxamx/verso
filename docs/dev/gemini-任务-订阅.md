# 任务：实现订阅 / 文章 / OPML / 全文抓取的主进程服务

负责人：Gemini（分支 `gemini/feeds`，工作目录 `.worktrees/gemini`）
审查与合并：Claude

## 先读这些
1. `docs/接口与验收.md`：第 0、1 节是接口契约，第 3 节是验收条目
2. `docs/方案.md`：§3 数据表，§6 风险
3. `src/shared/api.ts`：类型契约（**只读，不要改**）
4. `src/main/deps.ts`、`src/main/db/migrations.ts`、`src/main/services/settings.ts`：现有代码的写法
5. `tests/helpers.ts`、`tests/settings.test.ts`：测试的写法

## 要做的
把 `src/main/services/feeds/index.ts` 里的占位实现换成真实实现：`createFeedHandlers(deps)` 返回 `feeds.* / folders.* / articles.* / counts.* / opml.*` 全部方法。

### 边界（必须遵守）
- **只能改或新增这些路径**：`src/main/services/feeds/**`、`tests/feeds/**`、`tests/fixtures/feeds/**`
- 不改 `src/shared/**`、`src/main/db/**`、`package.json`。如果发现契约或表结构不够用，把问题写进 `src/main/services/feeds/NOTES.md`，并在实现里用最接近的方案先绕过去
- 不新增依赖。可以用的库：`rss-parser`、`fast-xml-parser`、`linkedom`、`@mozilla/readability`（都已经安装）
- 网络请求**只能**用 `deps.fetch`，时间只能用 `deps.now()`，事件只能用 `deps.emit`。不能直接用全局 `fetch`、`Date.now()`、`electron`
- 不写 `any`；TypeScript 开了 strict 和 `noUncheckedIndexedAccess`
- 可预期的失败一律 `throw new VersoFailure(code, 中文提示)`（见 `src/shared/errors.ts`），提示要能直接给用户看。错误码对照 `docs/接口与验收.md` 第 0 节
- `articles.title_zh` 和 `translation_state` 由翻译模块写入。你这边只读、在列表里返回，不要改它们

### 实现要点
**发现（`feeds.discover`）**
- 网址格式不对 → `VALIDATION`。没写协议的（如 `theverge.com`）自动补 `https://`
- 先当作订阅源解析；不是的话当 HTML 页面，找 `<link rel="alternate" type="application/rss+xml|atom+xml|feed+json">`；还没有就依次试 `/feed`、`/rss`、`/feed.xml`、`/rss.xml`、`/atom.xml`、`/index.xml`
- 全都找不到 → `FEED_NOT_FOUND`；超时 15 秒 → `TIMEOUT`；网络错误 → `NETWORK`
- `summaryOnly`：样本文章正文的平均词数 < 80；`alreadySubscribedFeedId`：查 `feeds.feed_url`

**抓取与入库（`feeds.add` / `feeds.refresh`）**
- 支持 RSS 2.0、Atom、JSON Feed
- 发请求时带上 `If-None-Match`（etag）和 `If-Modified-Since`（last_modified）；返回 304 时不解析、不写库，只更新 `last_fetched_at`
- 去重键 guid：依次取 `guid/id` → `link` → `sha256(title + 日期)`。已存在的 `(feed_id, guid)` 不重复插入（已读、星标状态不动）
- 正文优先级：`content:encoded` > `content` > `summary/description`；用 linkedom 把 `src/href` 的相对路径补成绝对路径（基准是文章链接，其次是站点地址）
- `snippet`：纯文本，最多 200 个字符；`word_count`：英文按空格分词，中文按字数 ÷ 2 估算
- 播客：取第一个 `audio/*` 的 enclosure；`itunes:duration` 支持 `秒`、`mm:ss`、`hh:mm:ss` 三种格式；封面依次取 `itunes:image` → 频道图片
- `feeds.add` 之后立即抓一次；同一个 `feed_url` 已经订阅 → `DUPLICATE`
- `feeds.refresh(id?)`：不传 id 就刷新全部，最多同时抓 4 个源；每完成一个源 emit `feeds:refresh-progress`，全部结束后 emit `feeds:refresh-done`。单个源失败只写它的 `last_error`（VersoError 的 JSON），不影响其他源；成功后清空 `last_error`。这个方法本身立即返回，不等抓完
- `always_full_text = 1` 的源：新入库的文章自动走一遍全文抓取（见下）；失败就保留原内容，不报错

**全文抓取（`articles.fetchFullText`）**
- 用 `deps.fetch` 取网页，用 linkedom + `@mozilla/readability` 提取正文，补全相对路径，更新 `content_html`、`is_full_text = 1`、`word_count`
- 失败或提取出的正文比原来还短 → `FULLTEXT_FAILED`（提示：「没能抓取到全文，可能需要登录或付费。可以在浏览器中打开原文。」）

**文章（`articles.*`）**
- `list`：按 `published_at DESC, id DESC` 排序，游标分页（游标里编码最后一条的 `published_at` 和 `id`），默认 50 条；支持 `Scope` 的 5 种范围和 `unreadOnly`
- `markAllRead(scope)`：返回 `undoToken`，在内存里记住被改的文章 id；10 秒内（按 `deps.now()` 计算）可以 `undo`，过期后 `undo` 什么都不做
- `get` 返回完整的 `Article`；`markRead` / `star` 按字面意思实现

**文件夹与计数**
- `folders.remove`：文件夹里的源变为不放入文件夹（`folder_id = NULL`，表上已经设置了 `ON DELETE SET NULL`）
- `counts.get`：`unread` 必须等于 `byFeed` 各项之和；`byFolder` 是文件夹内各源未读数之和

**OPML（`opml.*`）**
- `import()`：用 `deps.dialogs.openFile([{ name: 'OPML', extensions: ['opml', 'xml'] }])` 选文件（取消就返回全 0），用 `fast-xml-parser` 解析，保留一层文件夹结构；已订阅的源计入 `skipped`；每处理一个源 emit `opml:progress`；`opml.cancel()` 能中途停止。导入时只建订阅、不抓取，完成后调用一次全量 refresh
- `export()`：用 `deps.dialogs.saveFile('Verso 订阅.opml')` 选位置，写出标准 OPML 2.0（文件夹 → outline 嵌套）

## 测试（Vitest，放在 `tests/feeds/`）
- 用 `tests/helpers.ts` 里的 `makeDeps({ fetch: 你的 mock })`；**不能发真实网络请求**
- 自己写最小的 XML / HTML 样本，放在 `tests/fixtures/feeds/`（不要复制真实网站的文章内容）
- 至少覆盖：
  - 发现：站点首页 → `<link rel=alternate>`；直接填 RSS 地址；常见路径兜底；找不到；超时
  - RSS / Atom / JSON Feed 各解析一份；相对路径补全；播客 enclosure 和时长
  - 连续刷新两次不重复（AC-M1-03）；304 不写库（AC-M1-04）；坏源隔离，并写入 `last_error`（AC-M1-05）；重复订阅（AC-M1-06）
  - 已读、星标；`markAllRead` + `undo`，以及过期后 undo 无效（AC-M1-10）
  - `counts.unread` = 各源之和（AC-M1-11）；删除文件夹后源保留（AC-M1-12）
  - 分页：60 篇文章分两页，不重不漏
  - OPML 导入（含文件夹、跳过已订阅的源、取消）和导出后再导入，结果一致（AC-M3-01/02）
  - 全文抓取的成功和失败（AC-M3-04/05）；`always_full_text` 的源刷新时自动抓全文

## 完成标准
1. `npm run typecheck` 和 `npm test` 全部通过（工作目录 `.worktrees/gemini`）
2. 在 `gemini/feeds` 分支上提交，标题用 Conventional Commits + 简体中文，正文列出覆盖的 AC 编号
3. 最后用几句话汇报：做了什么、有哪些没做或拿不准的地方（同时写进 NOTES.md）
