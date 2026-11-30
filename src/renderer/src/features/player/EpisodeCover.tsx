import { Pause, Play } from 'lucide-react'
import { cx, Spinner } from '../../components/ui'
import { CoverArtwork } from './controls'
import type { Episode } from './storage'
import { usePlayer } from './store'

/** 列表里的节目封面 + 播放按钮（64×64） */
export function EpisodeCover({ episode }: { episode: Episode }): React.JSX.Element {
  const isCurrent = usePlayer((s) => s.episode?.articleId === episode.articleId)
  const status = usePlayer((s) => s.status)
  const toggle = usePlayer((s) => s.toggle)

  const isPlaying = isCurrent && status === 'playing'
  const isLoading = isCurrent && status === 'loading'
  const isError = isCurrent && status === 'error'
  const label = `${isPlaying || isLoading ? '暂停' : '播放'} ${episode.title}`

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
      className={cx(
        'group/ep relative size-16 shrink-0 cursor-pointer overflow-hidden rounded-[10px] border-0 p-0',
        isError && 'ring-2 ring-danger'
      )}
    >
      <CoverArtwork coverUrl={episode.audio.coverUrl} feedTitle={episode.feedTitle} size="md" />
      <span
        aria-hidden
        className="absolute inset-0 flex items-center justify-center bg-backdrop/25 transition-colors group-hover/ep:bg-backdrop/40"
      >
        <span className="flex size-7 items-center justify-center rounded-full bg-bg/92 text-ink shadow-xs transition-transform group-hover/ep:scale-105">
          {isLoading ? (
            <Spinner size={12} />
          ) : isPlaying ? (
            <Pause size={12} fill="currentColor" />
          ) : (
            <Play size={12} fill="currentColor" className="translate-x-[1px]" />
          )}
        </span>
      </span>
    </button>
  )
}
