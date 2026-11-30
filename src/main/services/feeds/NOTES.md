# Feeds 主进程服务实现说明（NOTES）

## 已实现范围
在 `src/main/services/feeds/` 下拆分为以下模块并接入 `createFeedHandlers(deps)`：
- `types.ts`：常量、内部解析类型与数据库行类型
- `http.ts`：网址规范化与校验、`deps.fetch` 15 秒超时封装与错误映射
- `html.ts`：`linkedom` 相对路径补全（`src/href/poster/srcset`）、纯文本提取、200 字摘要截断与中英文词数估算
- `parser.ts`：RSS 2.0 / RSS 1.0 / Atom / JSON Feed 统一解析、正文优先级、三级 guid 回退、播客 `audio/*` enclosure 与时长/封面提取
- `discover.ts`：`feeds.discover`（直连解析 → HTML `<link rel="alternate">` → 6 个常见路径兜底、`summaryOnly`、`alreadySubscribedFeedId`）
- `fulltext.ts`：`linkedom` + `@mozilla/readability` 全文抓取与短内容校验
- `refresh.ts`：单源抓取（ETag/Last-Modified/304、去重、`always_full_text` 自动抓全文、坏源 `last_error` 隔离）与最多 4 并发刷新池
- `articles.ts`：`articles.*`（5 种 Scope + `unreadOnly` 游标分页、已读/星标、`markAllRead` + 10 秒 `undo`、`fetchFullText`）与 `counts.get`
- `opml.ts`：`opml.import`（单层文件夹、跳过已订阅、进度事件、取消、导入后触发全量刷新）与 `opml.export`（标准 OPML 2.0）
- `index.ts`：`feeds.*` / `folders.*` 与全部处理器组装

## 拿不准或待对齐的细节
1. **`feeds.add` 首次抓取失败时的行为**：当前先入库再抓取，抓取失败时把错误写入 `feeds.last_error` 并返回该 `Feed`（不回滚删除），以兼容 AC-M1-05（添加一个无效源地址后刷新全部，在侧栏标红该源）。如果界面侧希望 `feeds.add` 首次抓取失败时直接报错不入库，可在 `index.ts` 的 `feeds.add` 里检查 `outcome.error` 后回滚并抛错。
2. **`opml.export` 取消保存框**：`src/shared/api.ts` 里 `opml.export()` 返回类型为 `{ path: string }`（非可空），因此用户取消保存框时抛出 `VersoFailure('CANCELLED', '已取消导出。')`，与错误码表里 `CANCELLED` 的约定一致。
3. **OPML 嵌套与空文件夹**：导入时只保留最外层一层文件夹（更深层嵌套会被拍平到外层文件夹）；导出时只输出含订阅源的文件夹，空文件夹不会写入 OPML。
4. **定时自动刷新（AC-M3-03）**：`createFeedHandlers` 只接收 `MainDeps`、不持有 `SettingsService`，因此按 `refreshIntervalMin` 驱动的定时器需要在主进程入口层协调（定时调用 `feeds.refresh()`）。
5. **未做真实网络联调**：按边界要求，全部测试使用本地 mock 与自写 fixture（`tests/fixtures/feeds/`），未访问真实网络源；合并后在 M1/M3 阶段建议用真实订阅源再做一次手工验收。
