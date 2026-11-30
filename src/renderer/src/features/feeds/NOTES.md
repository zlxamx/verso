# 订阅弹窗实现说明（NOTES）

## 已实现文件
- `AddFeedDialog.tsx`：添加订阅弹窗（`useUi.addFeedOpen` 控制），覆盖 AC-M1-01、AC-M1-06、AC-M3-04
- `EditFeedDialog.tsx`：编辑订阅弹窗（`useUi.editFeedId` 控制），覆盖 AC-M1-12（编辑、换文件夹、新建文件夹、单源刷新、二次确认删除）
- `FolderPicker.tsx`：文件夹下拉框（首项「不放入文件夹」）+ 原地「+」新建文件夹（`folders.create`）
- `FeedAvatar.tsx`：订阅源图标展示与无图/加载失败时的语义色首字母兜底

## 拿不准或待联调的细节
1. **原地新建文件夹时按 Esc**：`components/ui.tsx` 的 `Dialog` 未透出 `onEscapeKeyDown`，目前在 `FolderPicker` 输入框里通过 `e.preventDefault()` + `e.stopPropagation()` + `e.nativeEvent.stopPropagation()` 拦截 Esc 退出新建态。如果在 Electron 实测中 Radix `DismissableLayer` 仍直接关掉外层弹窗，建议后续在 `components/ui.tsx` 给 `Dialog` 增加可选的 `onEscapeKeyDown` prop。
2. **编辑弹窗「立即刷新」完成判定**：`feeds.refresh(id)` 异步运行并通过 `feeds:refresh-done` 广播完成，载荷不含本次刷新的 `feedId` 列表。目前在 `EditFeedDialog` 处于 `refreshing` 状态时监听到下一次 `feeds:refresh-done` 即重新拉取 `feeds.list()` 更新 `lastError` / `lastFetchedAt` 并调用 `invalidate()`。若恰好与全量刷新并发，可能提前结束按钮转圈，但数据会在重拉后保持一致。
3. **重复订阅时的表单显隐**：在 `AddFeedDialog` 中选中 `alreadySubscribedFeedId !== null` 的候选源时，卡片会显示「你已经订阅了这个源」、主按钮变为「查看」，同时隐藏名称/文件夹/「总是抓取全文」三个新建配置项；若切换到未订阅的其他候选源，配置项立即恢复显示。
4. **手工 UI 验收**：当前分支侧栏尚未接入打开弹窗的入口，已完成 `npm run typecheck`、`npm test`、`npx electron-vite build` 验证，待合并主线后在 Electron 窗口内做实际点测与深浅色视觉核对。
