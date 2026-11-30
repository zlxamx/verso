import { useState } from 'react'
import { cx } from './ui'

const PALETTE = ['#5B3FD1', '#C2410C', '#0B57B8', '#B4232C', '#374151', '#A16207', '#0F766E', '#7C2D12', '#1F3A5F', '#9D174D']

function colorFor(seed: string): string {
  let h = 0
  for (const ch of seed) h = (h * 31 + ch.charCodeAt(0)) >>> 0
  return PALETTE[h % PALETTE.length]!
}

/** 订阅源图标：有 favicon 用图片，加载失败或没有时用首字母色块 */
export function FeedIcon({ title, iconUrl, size = 16, className }: { title: string; iconUrl: string | null; size?: number; className?: string }): React.JSX.Element {
  const [broken, setBroken] = useState(false)
  if (iconUrl && !broken) {
    return (
      <img
        src={iconUrl}
        alt=""
        referrerPolicy="no-referrer"
        onError={() => setBroken(true)}
        className={cx('shrink-0 rounded object-cover', className)}
        style={{ width: size, height: size }}
      />
    )
  }
  const letter = (title.trim()[0] ?? '?').toUpperCase()
  return (
    <span
      aria-hidden
      className={cx('flex shrink-0 items-center justify-center rounded font-bold text-white', className)}
      style={{ width: size, height: size, background: colorFor(title), fontSize: Math.round(size * 0.62) }}
    >
      {letter}
    </span>
  )
}
