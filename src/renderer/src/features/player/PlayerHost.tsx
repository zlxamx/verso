import { useEffect, useRef } from 'react'
import {
  bindAudioElement,
  flushPersist,
  syncMediaSessionMetadata,
  syncMediaSessionPlayback,
  syncMediaSessionPosition,
  usePlayer
} from './store'

function registerMediaAction(action: MediaSessionAction, handler: MediaSessionActionHandler | null): void {
  if (typeof navigator === 'undefined' || !('mediaSession' in navigator) || !navigator.mediaSession) return
  try {
    navigator.mediaSession.setActionHandler(action, handler)
  } catch {
    // 忽略当前平台不支持的媒体键动作
  }
}

/** 在 App 根部挂一次，持有唯一的 <audio> 元素 */
export function PlayerHost(): React.JSX.Element {
  const audioRef = useRef<HTMLAudioElement>(null)
  const episode = usePlayer((s) => s.episode)
  const status = usePlayer((s) => s.status)

  useEffect(() => {
    const el = audioRef.current
    if (!el) return
    return bindAudioElement(el)
  }, [])

  useEffect(() => {
    syncMediaSessionMetadata()
    syncMediaSessionPlayback()
    syncMediaSessionPosition()
  }, [episode, status])

  useEffect(() => {
    registerMediaAction('play', () => {
      const state = usePlayer.getState()
      if (state.episode && state.status !== 'playing' && state.status !== 'loading') {
        state.toggle(state.episode)
      }
    })
    registerMediaAction('pause', () => {
      usePlayer.getState().pause()
    })
    registerMediaAction('seekbackward', (details) => {
      const offset = details.seekOffset && details.seekOffset > 0 ? details.seekOffset : 10
      usePlayer.getState().skip(-offset)
    })
    registerMediaAction('seekforward', (details) => {
      const offset = details.seekOffset && details.seekOffset > 0 ? details.seekOffset : 10
      usePlayer.getState().skip(offset)
    })
    registerMediaAction('seekto', (details) => {
      if (typeof details.seekTime === 'number' && Number.isFinite(details.seekTime)) {
        usePlayer.getState().seek(details.seekTime)
      }
    })
    // 系统发来的「停止」只暂停，不关闭播放器（会话被打断时 macOS 也会发 stop）
    registerMediaAction('stop', () => {
      usePlayer.getState().pause()
    })

    return () => {
      registerMediaAction('play', null)
      registerMediaAction('pause', null)
      registerMediaAction('seekbackward', null)
      registerMediaAction('seekforward', null)
      registerMediaAction('seekto', null)
      registerMediaAction('stop', null)
    }
  }, [])

  useEffect(() => {
    const onExit = (): void => {
      flushPersist()
    }
    window.addEventListener('beforeunload', onExit)
    window.addEventListener('pagehide', onExit)
    return () => {
      window.removeEventListener('beforeunload', onExit)
      window.removeEventListener('pagehide', onExit)
    }
  }, [])

  return <audio ref={audioRef} preload="metadata" className="hidden" />
}
