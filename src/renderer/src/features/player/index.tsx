// 播客播放器（见 docs/dev/界面分工.md「播放器」）。
// 对外只暴露固定接口，供主线侧栏、列表、正文和 App 根部调用。

export { CornerPlayer } from './CornerPlayer'
export { EpisodeCover } from './EpisodeCover'
export { InlinePlayer } from './InlinePlayer'
export { PlayerHost } from './PlayerHost'
export { usePlayer } from './store'
export type { Episode, PlayerState, PlayerStatus } from './store'
