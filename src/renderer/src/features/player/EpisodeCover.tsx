import { Pause, Play } from 'lucide-react'
import { cx, Spinner } from '../../components/ui'
import { minutes } from '../../lib/format'
import { CoverArtwork } from './controls'
import type { Episode } from './storage'
import { usePlayer } from './store'

/** 列表里的节目封面 + 悬停播放按钮 + 悬停时长角标（对齐 Folo AudioCover） */
export function EpisodeCover({ episode, size = 64, className }: { episode: Episode; size?: number; className?: string }): React.JSX.Element {
  const isCurrent = usePlayer((s) => s.episode?.articleId === episode.articleId)
  const status = usePlayer((s) => s.status)
  const toggle = usePlayer((s) => s.toggle)

  const isPlaying = isCurrent && status === 'playing'
  const isLoading = isCurrent && status === 'loading'
  const isError = isCurrent && status === 'error'
  const showOverlay = isPlaying || isLoading || isError
  const label = `${isPlaying || isLoading ? '暂停' : '播放'} ${episode.title}`
  const sizeClass = size === 80 ? 'size-20' : size === 64 ? 'size-16' : undefined
  const durationSec = episode.audio.durationSec

  return (
    <button
      type="button"
      aria-label={label}
      title={label}
      onClick={(e) => {
        e.stopPropagation()
        toggle(episode)
      }}
      onKeyDown={(e) => {
        if (e.key === 'Enter' || e.key === ' ') {
          e.stopPropagation()
        }
      }}
      style={sizeClass ? undefined : { width: size, height: size }}
      className={cx(
        'group/ep relative shrink-0 cursor-pointer overflow-hidden rounded border-0 p-0',
        sizeClass,
        isError && 'ring-2 ring-danger',
        className
      )}
    >
      <CoverArtwork coverUrl={episode.audio.coverUrl} feedTitle={episode.feedTitle} size="md" />
      <span
        aria-hidden
        className={cx(
          'absolute inset-0 flex items-center justify-center bg-backdrop/35 transition-opacity duration-150',
          showOverlay ? 'opacity-100' : 'opacity-0 group-hover:opacity-100 group-focus-within/ep:opacity-100 group-hover/ep:opacity-100'
        )}
      >
        <span className="flex size-10 items-center justify-center rounded-full bg-bg/92 text-ink shadow-xs transition-colors group-hover/ep:bg-accent group-hover/ep:text-on-accent">
          {isLoading ? (
            <Spinner size={20} />
          ) : isPlaying ? (
            <Pause size={20} fill="currentColor" />
          ) : (
            <Play size={20} fill="currentColor" className="translate-x-[1px]" />
          )}
        </span>
      </span>
      {durationSec != null && durationSec > 0 && (
        <span
          aria-hidden
          className="pointer-events-none absolute inset-x-0 bottom-0 bg-bg/85 py-0.5 text-center text-[10px] font-medium tabular-nums text-ink opacity-0 backdrop-blur-xs transition-opacity duration-150 group-hover:opacity-100"
        >
          {minutes(durationSec)}
        </span>
      )}
    </button>
  )
}
