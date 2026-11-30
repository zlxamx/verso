import { create } from 'zustand'
import {
  clamp,
  isValidAudioUrl,
  loadPersistedPlayer,
  prunePositions,
  sanitizeTime,
  savePersistedPlayer,
  type Episode,
  type SavedPosition
} from './storage'

export type { Episode } from './storage'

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

interface PlayerMetaState {
  errorMessage: string | null
  positions: Record<number, SavedPosition>
}

const SAVE_INTERVAL_MS = 5000
const END_THRESHOLD_SEC = 1.5

const initial = loadPersistedPlayer()

let audioEl: HTMLAudioElement | null = null
let loadedArticleId: number | null = null
let loadedUrl: string | null = null
let pendingSeek: number | null = null
let loadSeq = 0
let suppressError = false
let lastSavedAt = 0
let lastNonZeroVolume = initial.volume > 0 ? initial.volume : 1

export const usePlayerMeta = create<PlayerMetaState>(() => ({
  errorMessage: null,
  positions: initial.positions
}))

function recordPosition(articleId: number, sec: number, duration: number): Record<number, SavedPosition> {
  const finished = duration > 0 && sec >= duration - END_THRESHOLD_SEC
  const time = finished ? 0 : sanitizeTime(sec)
  const prev = usePlayerMeta.getState().positions
  const next = prunePositions({
    ...prev,
    [articleId]: { time, updatedAt: Date.now() }
  })
  usePlayerMeta.setState({ positions: next })
  return next
}

export function flushPersist(): void {
  const state = usePlayer.getState()
  let positions = usePlayerMeta.getState().positions
  if (state.episode) {
    positions = recordPosition(state.episode.articleId, state.currentTime, state.duration)
  }
  savePersistedPlayer({
    episode: state.episode,
    currentTime: state.currentTime,
    duration: state.duration,
    rate: state.rate,
    volume: state.volume,
    muted: state.muted,
    positions
  })
  lastSavedAt = Date.now()
}

function failPlayback(message: string): void {
  usePlayer.setState({ status: 'error' })
  usePlayerMeta.setState({ errorMessage: message })
  syncMediaSessionPlayback()
}

export function syncMediaSessionPosition(): void {
  if (typeof navigator === 'undefined' || !('mediaSession' in navigator) || !navigator.mediaSession) return
  const ms = navigator.mediaSession
  if (typeof ms.setPositionState !== 'function') return
  const { episode, duration, currentTime, rate } = usePlayer.getState()
  try {
    if (!episode || !Number.isFinite(duration) || duration <= 0 || rate <= 0) {
      ms.setPositionState()
      return
    }
    ms.setPositionState({
      duration,
      playbackRate: rate,
      position: clamp(currentTime, 0, duration)
    })
  } catch {
    // 某些环境对位置状态校验严格，忽略非致命异常
  }
}

export function syncMediaSessionPlayback(): void {
  if (typeof navigator === 'undefined' || !('mediaSession' in navigator) || !navigator.mediaSession) return
  const ms = navigator.mediaSession
  const { episode, status } = usePlayer.getState()
  if (!episode || status === 'idle' || status === 'error') {
    ms.playbackState = 'none'
  } else if (status === 'playing') {
    ms.playbackState = 'playing'
  } else {
    ms.playbackState = 'paused'
  }
}

export function syncMediaSessionMetadata(): void {
  if (typeof navigator === 'undefined' || !('mediaSession' in navigator) || !navigator.mediaSession) return
  const ms = navigator.mediaSession
  const { episode } = usePlayer.getState()
  if (!episode) {
    ms.metadata = null
    return
  }
  if (typeof MediaMetadata !== 'undefined') {
    ms.metadata = new MediaMetadata({
      title: episode.title,
      artist: episode.feedTitle,
      album: episode.feedTitle,
      artwork: episode.audio.coverUrl ? [{ src: episode.audio.coverUrl }] : []
    })
  }
}

function startPlayback(episode: Episode, startSec: number, forceReload: boolean): void {
  const prevState = usePlayer.getState()
  const sameEpisode = prevState.episode?.articleId === episode.articleId
  const duration = sameEpisode && prevState.duration > 0 ? prevState.duration : (episode.audio.durationSec ?? 0)
  const cleanStart = duration > 0 ? clamp(startSec, 0, duration) : sanitizeTime(startSec)

  if (!isValidAudioUrl(episode.audio.url)) {
    usePlayer.setState({
      episode,
      status: 'error',
      currentTime: cleanStart,
      duration
    })
    usePlayerMeta.setState({ errorMessage: '音频地址无效' })
    syncMediaSessionMetadata()
    syncMediaSessionPlayback()
    flushPersist()
    return
  }

  const seq = ++loadSeq
  suppressError = false

  usePlayer.setState({
    episode,
    status: 'loading',
    currentTime: cleanStart,
    duration
  })
  usePlayerMeta.setState({ errorMessage: null })
  syncMediaSessionMetadata()
  syncMediaSessionPlayback()
  flushPersist()

  if (!audioEl) return

  const el = audioEl
  const { rate, volume, muted } = usePlayer.getState()
  el.playbackRate = rate
  el.volume = volume
  el.muted = muted

  const needsLoad = forceReload || loadedArticleId !== episode.articleId || loadedUrl !== episode.audio.url || !el.getAttribute('src')
  if (needsLoad) {
    loadedArticleId = episode.articleId
    loadedUrl = episode.audio.url
    pendingSeek = cleanStart > 0 ? cleanStart : null
    el.src = episode.audio.url
    el.load()
  } else if (el.readyState >= 1) {
    if (el.ended || Math.abs(el.currentTime - cleanStart) > 0.5) {
      el.currentTime = cleanStart
    }
    pendingSeek = null
  } else {
    pendingSeek = cleanStart > 0 ? cleanStart : null
  }

  const playResult = el.play()
  if (playResult && typeof playResult.then === 'function') {
    playResult
      .then(() => {
        if (seq !== loadSeq) return
        if (audioEl === el && !el.paused && usePlayer.getState().status === 'loading') {
          usePlayer.setState({ status: 'playing' })
          syncMediaSessionPlayback()
          syncMediaSessionPosition()
        }
      })
      .catch((err: unknown) => {
        if (seq !== loadSeq) return
        if (err instanceof DOMException) {
          if (err.name === 'AbortError') return
          if (err.name === 'NotAllowedError') {
            usePlayer.setState({ status: 'paused' })
            syncMediaSessionPlayback()
            return
          }
          if (err.name === 'NotSupportedError') {
            failPlayback('无法播放此音频，格式不受支持或地址无效')
            return
          }
        }
        if (usePlayer.getState().status !== 'error') {
          failPlayback('音频加载失败，请检查网络后重试')
        }
      })
  }
}

/** 从指定时间点加载并播放某一集（供内嵌播放器在未激活剧集上拖动/快进时调用） */
export function playEpisodeAt(episode: Episode, sec: number): void {
  const prev = usePlayer.getState()
  if (prev.episode && prev.episode.articleId !== episode.articleId) {
    recordPosition(prev.episode.articleId, prev.currentTime, prev.duration)
  }
  const forceReload = prev.episode?.articleId !== episode.articleId || prev.status === 'error'
  startPlayback(episode, sec, forceReload)
}

function mediaErrorMessage(code: number | undefined): string {
  switch (code) {
    case 1:
      return '音频加载已中止'
    case 2:
      return '网络异常，音频加载失败'
    case 3:
      return '音频解码失败'
    case 4:
      return '无法加载音频，地址无效或格式不支持'
    default:
      return '音频加载失败，请重试'
  }
}

export function bindAudioElement(el: HTMLAudioElement): () => void {
  audioEl = el
  const initState = usePlayer.getState()
  el.playbackRate = initState.rate
  el.volume = initState.volume
  el.muted = initState.muted

  const onLoadedMetadata = (): void => {
    if (suppressError || !usePlayer.getState().episode) return
    const dur = Number.isFinite(el.duration) && el.duration > 0 ? el.duration : usePlayer.getState().duration
    if (dur > 0) {
      usePlayer.setState({ duration: dur })
    }
    if (pendingSeek !== null) {
      const target = dur > 0 ? clamp(pendingSeek, 0, dur) : sanitizeTime(pendingSeek)
      el.currentTime = target
      usePlayer.setState({ currentTime: target })
      pendingSeek = null
    }
    syncMediaSessionPosition()
  }

  const onDurationChange = (): void => {
    if (!usePlayer.getState().episode) return
    if (Number.isFinite(el.duration) && el.duration > 0) {
      usePlayer.setState({ duration: el.duration })
      syncMediaSessionPosition()
    }
  }

  const onPlaying = (): void => {
    if (!usePlayer.getState().episode) return
    usePlayer.setState({ status: 'playing' })
    usePlayerMeta.setState({ errorMessage: null })
    syncMediaSessionPlayback()
    syncMediaSessionPosition()
  }

  const onCanPlay = (): void => {
    if (!usePlayer.getState().episode) return
    if (!el.paused && usePlayer.getState().status === 'loading') {
      usePlayer.setState({ status: 'playing' })
      syncMediaSessionPlayback()
    }
  }

  const onWaiting = (): void => {
    if (!usePlayer.getState().episode) return
    if (!el.paused && usePlayer.getState().status === 'playing') {
      usePlayer.setState({ status: 'loading' })
      syncMediaSessionPlayback()
    }
  }

  const onPause = (): void => {
    if (el.ended) return
    const { episode, status } = usePlayer.getState()
    if (!episode || status === 'idle' || status === 'error') return
    usePlayer.setState({ status: 'paused' })
    syncMediaSessionPlayback()
    flushPersist()
  }

  const onTimeUpdate = (): void => {
    if (pendingSeek !== null) return
    const state = usePlayer.getState()
    if (!state.episode) return
    const t = sanitizeTime(el.currentTime)
    const d = Number.isFinite(el.duration) && el.duration > 0 ? el.duration : state.duration
    usePlayer.setState({ currentTime: t, duration: d })
    if (Date.now() - lastSavedAt >= SAVE_INTERVAL_MS) {
      flushPersist()
    }
  }

  const onEnded = (): void => {
    const state = usePlayer.getState()
    if (!state.episode) return
    recordPosition(state.episode.articleId, 0, state.duration)
    usePlayer.setState({ status: 'paused', currentTime: 0 })
    syncMediaSessionPlayback()
    syncMediaSessionPosition()
    flushPersist()
  }

  const onError = (): void => {
    if (suppressError) {
      suppressError = false
      return
    }
    if (!usePlayer.getState().episode || !el.getAttribute('src')) return
    failPlayback(mediaErrorMessage(el.error?.code))
  }

  el.addEventListener('loadedmetadata', onLoadedMetadata)
  el.addEventListener('durationchange', onDurationChange)
  el.addEventListener('playing', onPlaying)
  el.addEventListener('canplay', onCanPlay)
  el.addEventListener('waiting', onWaiting)
  el.addEventListener('pause', onPause)
  el.addEventListener('timeupdate', onTimeUpdate)
  el.addEventListener('ended', onEnded)
  el.addEventListener('error', onError)

  // 如果在挂接前已经触发了播放请求（loading），立即开始加载
  if (initState.episode && initState.status === 'loading') {
    startPlayback(initState.episode, initState.currentTime, true)
  }

  return () => {
    el.removeEventListener('loadedmetadata', onLoadedMetadata)
    el.removeEventListener('durationchange', onDurationChange)
    el.removeEventListener('playing', onPlaying)
    el.removeEventListener('canplay', onCanPlay)
    el.removeEventListener('waiting', onWaiting)
    el.removeEventListener('pause', onPause)
    el.removeEventListener('timeupdate', onTimeUpdate)
    el.removeEventListener('ended', onEnded)
    el.removeEventListener('error', onError)
    if (audioEl === el) {
      audioEl = null
      loadedArticleId = null
      loadedUrl = null
    }
  }
}

export const usePlayer = create<PlayerState>((set, get) => ({
  episode: initial.episode,
  status: initial.episode ? 'paused' : 'idle',
  currentTime: initial.currentTime,
  duration: initial.duration,
  rate: initial.rate,
  volume: initial.volume,
  muted: initial.muted,

  toggle(episode) {
    const state = get()
    if (state.episode?.articleId === episode.articleId) {
      if (state.status === 'playing' || state.status === 'loading') {
        state.pause()
        return
      }
      const atEnd = state.duration > 0 && state.currentTime >= state.duration - END_THRESHOLD_SEC
      const resumeSec = atEnd ? 0 : state.currentTime
      startPlayback(episode, resumeSec, state.status === 'error')
      return
    }

    if (state.episode) {
      recordPosition(state.episode.articleId, state.currentTime, state.duration)
    }
    const saved = usePlayerMeta.getState().positions[episode.articleId]
    const rawSaved = saved ? sanitizeTime(saved.time) : 0
    const knownDur = episode.audio.durationSec ?? 0
    const resumeSec = knownDur > 0 && rawSaved >= knownDur - END_THRESHOLD_SEC ? 0 : rawSaved
    startPlayback(episode, resumeSec, true)
  },

  pause() {
    const state = get()
    loadSeq++
    if (audioEl && !audioEl.paused) {
      audioEl.pause()
    }
    if (state.episode && (state.status === 'playing' || state.status === 'loading')) {
      set({ status: 'paused' })
      syncMediaSessionPlayback()
      flushPersist()
    }
  },

  seek(sec) {
    const state = get()
    if (!state.episode) return
    const maxDur = state.duration > 0 ? state.duration : (state.episode.audio.durationSec ?? 0)
    const target = maxDur > 0 ? clamp(sec, 0, maxDur) : sanitizeTime(sec)
    set({ currentTime: target })
    if (audioEl && loadedArticleId === state.episode.articleId && loadedUrl === state.episode.audio.url && audioEl.readyState >= 1) {
      audioEl.currentTime = target
      pendingSeek = null
    } else {
      pendingSeek = target
    }
    syncMediaSessionPosition()
    flushPersist()
  },

  skip(deltaSec) {
    const state = get()
    if (!state.episode) return
    state.seek(state.currentTime + deltaSec)
  },

  setRate(rate) {
    const next = clamp(rate, 0.5, 4)
    set({ rate: next })
    if (audioEl) {
      audioEl.playbackRate = next
    }
    syncMediaSessionPosition()
    flushPersist()
  },

  setVolume(v) {
    const next = clamp(v, 0, 1)
    if (next > 0) {
      lastNonZeroVolume = next
    }
    const nextMuted = next === 0
    set({ volume: next, muted: nextMuted })
    if (audioEl) {
      audioEl.volume = next
      audioEl.muted = nextMuted
    }
    flushPersist()
  },

  toggleMute() {
    const state = get()
    const currentlySilent = state.muted || state.volume === 0
    if (currentlySilent) {
      const restoredVol = state.volume > 0 ? state.volume : lastNonZeroVolume
      set({ muted: false, volume: restoredVol })
      if (audioEl) {
        audioEl.volume = restoredVol
        audioEl.muted = false
      }
    } else {
      set({ muted: true })
      if (audioEl) {
        audioEl.muted = true
      }
    }
    flushPersist()
  },

  close() {
    const state = get()
    loadSeq++
    if (state.episode) {
      recordPosition(state.episode.articleId, state.currentTime, state.duration)
    }
    if (audioEl) {
      suppressError = true
      audioEl.pause()
      audioEl.removeAttribute('src')
      audioEl.load()
    }
    loadedArticleId = null
    loadedUrl = null
    pendingSeek = null
    set({ episode: null, status: 'idle', currentTime: 0, duration: 0 })
    usePlayerMeta.setState({ errorMessage: null })
    syncMediaSessionMetadata()
    syncMediaSessionPlayback()
    syncMediaSessionPosition()
    flushPersist()
  }
}))
