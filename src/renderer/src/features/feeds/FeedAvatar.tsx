import { useEffect, useState } from 'react'
import { cx } from '../../components/ui'

export interface FeedAvatarProps {
  title: string
  iconUrl: string | null
  className?: string
}

function getInitial(title: string): string {
  const trimmed = title.trim()
  if (!trimmed) return '?'
  return Array.from(trimmed)[0] ?? '?'
}

/** 订阅源图标：优先显示 iconUrl，加载失败或缺失时退回首字母色块 */
export function FeedAvatar({ title, iconUrl, className }: FeedAvatarProps): React.JSX.Element {
  const [failed, setFailed] = useState(false)

  useEffect(() => {
    setFailed(false)
  }, [iconUrl])

  if (iconUrl && !failed) {
    return (
      <img
        src={iconUrl}
        alt=""
        aria-hidden
        onError={() => setFailed(true)}
        className={cx('size-8 shrink-0 rounded-lg border border-line bg-bg object-cover', className)}
      />
    )
  }

  return (
    <span
      aria-hidden
      className={cx(
        'flex size-8 shrink-0 items-center justify-center rounded-lg bg-ink text-sm font-bold text-bg',
        className
      )}
    >
      {getInitial(title)}
    </span>
  )
}
