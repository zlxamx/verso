// 播客播放器（Gemini 实现，见 docs/dev/界面分工.md「播放器」）。
// 现在是占位实现：接口固定，界面暂不显示。主线代码只通过下面这些导出使用播放器。

import { create } from 'zustand'
import type { AudioInfo } from '@shared/api'

export interface Episode {
  articleId: number
  title: string
  feedTitle: string
  audio: AudioInfo
}

export type PlayerStatus = 'idle' | 'loading' | 'playing' | 'paused' | 'error'

export interface PlayerState {
  episode: Episode | null
  status: PlayerStatus
  currentTime: number
  duration: number
  rate: number
  volume: number
  muted: boolean
  /** 播放某一集；已经是当前集就切换播放/暂停 */
  toggle(episode: Episode): void
  pause(): void
  seek(sec: number): void
  skip(deltaSec: number): void
  setRate(rate: number): void
  setVolume(v: number): void
  toggleMute(): void
  /** 停止播放并关闭角落播放器（记住进度） */
  close(): void
}

export const usePlayer = create<PlayerState>(() => ({
  episode: null,
  status: 'idle',
  currentTime: 0,
  duration: 0,
  rate: 1,
  volume: 1,
  muted: false,
  toggle: () => {},
  pause: () => {},
  seek: () => {},
  skip: () => {},
  setRate: () => {},
  setVolume: () => {},
  toggleMute: () => {},
  close: () => {}
}))

/** 在 App 根部挂一次，持有唯一的 <audio> 元素 */
export function PlayerHost(): React.JSX.Element | null {
  return null
}

/** 侧栏底部的角落播放器；没有正在播放的节目时不渲染 */
export function CornerPlayer(): React.JSX.Element | null {
  return null
}

/** 正文顶部的内嵌播放器 */
export function InlinePlayer(_props: { episode: Episode }): React.JSX.Element | null {
  return null
}

/** 列表里的节目封面 + 播放按钮（64×64） */
export function EpisodeCover(_props: { episode: Episode }): React.JSX.Element | null {
  return null
}
