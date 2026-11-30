import type { AudioInfo } from '@shared/api'

export interface Episode {
  articleId: number
  title: string
  feedTitle: string
  audio: AudioInfo
}

export interface SavedPosition {
  time: number
  updatedAt: number
}

export interface PersistedPlayerData {
  episode: Episode | null
  currentTime: number
  duration: number
  rate: number
  volume: number
  muted: boolean
  positions: Record<number, SavedPosition>
}

export const STORAGE_KEY = 'verso.player'
export const MAX_POSITIONS = 200
export const PLAYBACK_RATES = [0.75, 1, 1.25, 1.5, 1.75, 2] as const
export const DEFAULT_RATE = 1
export const DEFAULT_VOLUME = 1

export function clamp(value: number, min: number, max: number): number {
  if (!Number.isFinite(value)) return min
  return Math.min(Math.max(value, min), max)
}

export function sanitizeTime(sec: number): number {
  return Number.isFinite(sec) && sec > 0 ? sec : 0
}

export function isValidAudioUrl(url: string): boolean {
  if (!url.trim()) return false
  try {
    const parsed = new URL(url)
    return parsed.protocol === 'https:' || parsed.protocol === 'http:'
  } catch {
    return false
  }
}

/** 1 → "1.0"，1.25 → "1.25"，2 → "2.0" */
export function formatRateNumber(rate: number): string {
  return Number.isInteger(rate) ? rate.toFixed(1) : String(rate)
}

/** 1 → "1.0×"，1.25 → "1.25×" */
export function formatRate(rate: number): string {
  return `${formatRateNumber(rate)}×`
}

/** 秒 → 「12 分 40 秒」或「1 小时 2 分 15 秒」 */
export function formatAriaTime(sec: number): string {
  const total = Math.max(0, Math.floor(sanitizeTime(sec)))
  const h = Math.floor(total / 3600)
  const m = Math.floor((total % 3600) / 60)
  const s = total % 60
  if (h > 0) return `${h} 小时 ${m} 分 ${s} 秒`
  if (m > 0) return `${m} 分 ${s} 秒`
  return `${s} 秒`
}

/** 「12 分 40 秒，共 32 分 15 秒」 */
export function formatAriaProgress(currentSec: number, durationSec: number): string {
  const cur = formatAriaTime(currentSec)
  if (durationSec > 0 && Number.isFinite(durationSec)) {
    return `${cur}，共 ${formatAriaTime(durationSec)}`
  }
  return cur
}

export function prunePositions(positions: Record<number, SavedPosition>, max = MAX_POSITIONS): Record<number, SavedPosition> {
  const entries = Object.entries(positions)
  if (entries.length <= max) return positions
  entries.sort((a, b) => b[1].updatedAt - a[1].updatedAt)
  const next: Record<number, SavedPosition> = {}
  for (let i = 0; i < max; i++) {
    const entry = entries[i]
    if (!entry) continue
    const id = Number(entry[0])
    if (Number.isInteger(id)) next[id] = entry[1]
  }
  return next
}

function isRecord(v: unknown): v is Record<string, unknown> {
  return typeof v === 'object' && v !== null && !Array.isArray(v)
}

function parseEpisode(raw: unknown): Episode | null {
  if (!isRecord(raw)) return null
  const { articleId, title, feedTitle, audio } = raw
  if (typeof articleId !== 'number' || !Number.isInteger(articleId)) return null
  if (typeof title !== 'string' || typeof feedTitle !== 'string') return null
  if (!isRecord(audio)) return null
  const { url, durationSec, coverUrl } = audio
  if (typeof url !== 'string' || !url.trim()) return null
  const parsedDuration = typeof durationSec === 'number' && Number.isFinite(durationSec) && durationSec >= 0 ? durationSec : null
  const parsedCover = typeof coverUrl === 'string' && coverUrl.trim() ? coverUrl : null
  return {
    articleId,
    title,
    feedTitle,
    audio: { url, durationSec: parsedDuration, coverUrl: parsedCover }
  }
}

function parsePositions(raw: unknown): Record<number, SavedPosition> {
  if (!isRecord(raw)) return {}
  const out: Record<number, SavedPosition> = {}
  for (const [key, val] of Object.entries(raw)) {
    const id = Number(key)
    if (!Number.isInteger(id)) continue
    if (typeof val === 'number' && Number.isFinite(val) && val >= 0) {
      out[id] = { time: val, updatedAt: 0 }
    } else if (isRecord(val)) {
      const t = val.time
      const u = val.updatedAt
      if (typeof t === 'number' && Number.isFinite(t) && t >= 0) {
        out[id] = { time: t, updatedAt: typeof u === 'number' && Number.isFinite(u) ? u : 0 }
      }
    }
  }
  return prunePositions(out)
}

export function defaultPersistedPlayer(): PersistedPlayerData {
  return {
    episode: null,
    currentTime: 0,
    duration: 0,
    rate: DEFAULT_RATE,
    volume: DEFAULT_VOLUME,
    muted: false,
    positions: {}
  }
}

export function loadPersistedPlayer(): PersistedPlayerData {
  if (typeof localStorage === 'undefined') return defaultPersistedPlayer()
  try {
    const raw = localStorage.getItem(STORAGE_KEY)
    if (!raw) return defaultPersistedPlayer()
    const parsed: unknown = JSON.parse(raw)
    if (!isRecord(parsed)) return defaultPersistedPlayer()

    const episode = parseEpisode(parsed.episode)
    const rate = typeof parsed.rate === 'number' && Number.isFinite(parsed.rate) ? clamp(parsed.rate, 0.5, 4) : DEFAULT_RATE
    const volume = typeof parsed.volume === 'number' && Number.isFinite(parsed.volume) ? clamp(parsed.volume, 0, 1) : DEFAULT_VOLUME
    const muted = typeof parsed.muted === 'boolean' ? parsed.muted : false
    const positions = parsePositions(parsed.positions)

    const fallbackDuration = episode?.audio.durationSec ?? 0
    const duration = episode
      ? typeof parsed.duration === 'number' && Number.isFinite(parsed.duration) && parsed.duration > 0
        ? parsed.duration
        : fallbackDuration
      : 0
    const rawTime = episode && typeof parsed.currentTime === 'number' ? sanitizeTime(parsed.currentTime) : 0
    const currentTime = duration > 0 ? clamp(rawTime, 0, duration) : rawTime

    return { episode, currentTime, duration, rate, volume, muted, positions }
  } catch {
    return defaultPersistedPlayer()
  }
}

export function savePersistedPlayer(data: PersistedPlayerData): void {
  if (typeof localStorage === 'undefined') return
  try {
    const payload: PersistedPlayerData = {
      episode: data.episode,
      currentTime: sanitizeTime(data.currentTime),
      duration: sanitizeTime(data.duration),
      rate: clamp(data.rate, 0.5, 4),
      volume: clamp(data.volume, 0, 1),
      muted: data.muted,
      positions: prunePositions(data.positions)
    }
    localStorage.setItem(STORAGE_KEY, JSON.stringify(payload))
  } catch {
    // 忽略存储配额或隐私模式异常
  }
}
