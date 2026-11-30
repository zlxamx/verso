/** 「刚刚 / 5 分钟前 / 3 小时前 / 2 天前 / 1 周前 / 2026 年 11 月 28 日」 */
export function relativeTime(ts: number, now = Date.now()): string {
  const s = Math.max(0, Math.round((now - ts) / 1000))
  if (s < 60) return '刚刚'
  const m = Math.round(s / 60)
  if (m < 60) return `${m} 分钟前`
  const h = Math.round(m / 60)
  if (h < 24) return `${h} 小时前`
  const d = Math.round(h / 24)
  if (d < 7) return `${d} 天前`
  if (d < 28) return `${Math.round(d / 7)} 周前`
  return fullDate(ts)
}

export function fullDate(ts: number): string {
  const d = new Date(ts)
  return `${d.getFullYear()} 年 ${d.getMonth() + 1} 月 ${d.getDate()} 日`
}

/** 秒 → 「12:40」或「1:02:15」 */
export function clock(sec: number): string {
  const t = Math.max(0, Math.floor(sec))
  const h = Math.floor(t / 3600)
  const m = Math.floor((t % 3600) / 60)
  const s = t % 60
  const mm = h ? String(m).padStart(2, '0') : String(m)
  return `${h ? `${h}:` : ''}${mm}:${String(s).padStart(2, '0')}`
}

/** 秒 → 「32 分钟」 */
export function minutes(sec: number): string {
  return `${Math.max(1, Math.round(sec / 60))} 分钟`
}

/** 「约 3,100 tokens」 */
export function tokens(n: number): string {
  return n.toLocaleString('en-US')
}

/** 预计阅读时间：中文约 400 字/分钟，英文约 230 词/分钟；wordCount 已统一成「词」 */
export function readingMinutes(wordCount: number): number {
  return Math.max(1, Math.round(wordCount / 230))
}
