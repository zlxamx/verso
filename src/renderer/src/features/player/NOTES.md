# 播放器实现说明（NOTES）

## 与主线衔接需要注意的点

1. **角落播放器浮出控制栏的裁切**：`CornerPlayer` 的浮出控制栏使用 `position: absolute; bottom: 100%` 浮在卡片上方，不撑高卡片本身。侧栏把 `overflow-y: auto` 放在中间的订阅列表容器上即可（与 `Sidebar.dc.html` 一致），不要给 `CornerPlayer` 紧邻的外层套 `overflow-hidden`，否则浮出控制栏会被裁掉。
2. **列表条目里的 2px 进度条**：`Podcast.dc.html` 中已听过一部分的节目在列表里有一条 2px 进度条。因规则要求不改动 `features/player/index.tsx` 的导出和 `PlayerState` 签名，按 `articleId` 记住的历史进度（最多 200 条）目前存在内部 `usePlayerMeta` 及 `localStorage['verso.player'].positions` 中；主线后续如需在列表里画这条进度条，可合并后再从 `features/player` 补导出一个只读 selector。
3. **重启恢复与惰性加载**：启动时若 `verso.player` 里有上次节目，状态恢复为 `paused`（角落播放器副标题显示「播客名 · 已暂停」及上次进度），此时不主动发起音频请求；用户点击播放时才加载 `<audio>` 并 seek 到上次进度，避免离线启动报错或拖慢冷启动。
4. **单元测试位置**：`vitest.config.ts` 只扫描 `tests/**/*.test.ts`；因分工规则只改 `src/renderer/src/features/player/`，未在 `tests/` 新增测试文件。
