import { Pause, Play, RotateCcw, RotateCw, X } from 'lucide-react'
import { useState } from 'react'
import { cx, IconButton, Spinner } from '../../components/ui'
import { clock } from '../../lib/format'
import { useUi } from '../../stores/ui'
import { CoverArtwork, ProgressSlider, SpeedMenu, VolumeGlyph } from './controls'
import { sanitizeTime } from './storage'
import { usePlayer, usePlayerMeta } from './store'

/** 侧栏底部的角落播放器；没有正在播放的节目时不渲染 */
export function CornerPlayer(): React.JSX.Element | null {
  const episode = usePlayer((s) => s.episode)
  const status = usePlayer((s) => s.status)
  const currentTime = usePlayer((s) => s.currentTime)
  const duration = usePlayer((s) => s.duration)
  const rate = usePlayer((s) => s.rate)
  const volume = usePlayer((s) => s.volume)
  const muted = usePlayer((s) => s.muted)
  const toggle = usePlayer((s) => s.toggle)
  const seek = usePlayer((s) => s.seek)
  const skip = usePlayer((s) => s.skip)
  const setRate = usePlayer((s) => s.setRate)
  const toggleMute = usePlayer((s) => s.toggleMute)
  const close = usePlayer((s) => s.close)
  const errorMessage = usePlayerMeta((s) => s.errorMessage)

  const [hovered, setHovered] = useState(false)
  const [focused, setFocused] = useState(false)
  const [speedOpen, setSpeedOpen] = useState(false)
  const [previewTime, setPreviewTime] = useState<number | null>(null)

  if (!episode) return null

  const isPlaying = status === 'playing'
  const isLoading = status === 'loading'
  const isError = status === 'error'
  const showControls = hovered || focused || speedOpen

  const effectiveDuration = duration > 0 ? duration : (episode.audio.durationSec ?? 0)
  const displayTime = sanitizeTime(previewTime ?? currentTime)
  const playLabel = isPlaying || isLoading ? '暂停' : isError ? '重试播放' : '播放'
  const muteLabel = muted || volume <= 0 ? '取消静音' : '静音'

  const subtitle =
    status === 'paused'
      ? `${episode.feedTitle} · 已暂停`
      : status === 'loading'
        ? `${episode.feedTitle} · 加载中…`
        : episode.feedTitle

  return (
    <div
      className="relative mx-2 mb-2 mt-2 shrink-0 rounded-xl border border-line bg-bg"
      onMouseEnter={() => setHovered(true)}
      onMouseLeave={() => setHovered(false)}
      onFocus={() => setFocused(true)}
      onBlur={(e) => {
        if (!e.currentTarget.contains(e.relatedTarget)) {
          setFocused(false)
        }
      }}
    >
      {/* 悬停或键盘聚焦时浮在卡片上方的控制栏，不撑高卡片 */}
      <div
        role="toolbar"
        aria-label="播放控制"
        className={cx(
          'absolute -left-px -right-px bottom-full z-20 pb-1 transition-[opacity,transform] duration-150',
          showControls ? 'pointer-events-auto translate-y-0 opacity-100' : 'pointer-events-none translate-y-1 opacity-0'
        )}
      >
        <div className="flex h-9 items-center justify-between rounded-[10px] border border-line bg-bg px-1.5 shadow-[0_6px_20px_rgba(0,0,0,.10)]">
          <IconButton
            label="停止播放并关闭"
            title="停止播放并关闭（会记住进度）"
            onClick={close}
            className="size-7 rounded-md"
          >
            <X size={14} aria-hidden />
          </IconButton>

          <div className="flex items-center gap-0.5">
            <SpeedMenu rate={rate} onSelect={setRate} compact side="top" onOpenChange={setSpeedOpen} />
            <IconButton label={muteLabel} onClick={toggleMute} className="size-7 rounded-md">
              <VolumeGlyph volume={volume} muted={muted} size={14} />
            </IconButton>
            <IconButton label="后退 10 秒" onClick={() => skip(-10)} className="size-7 rounded-md">
              <RotateCcw size={14} aria-hidden />
            </IconButton>
            <IconButton label="前进 10 秒" onClick={() => skip(10)} className="size-7 rounded-md">
              <RotateCw size={14} aria-hidden />
            </IconButton>
          </div>
        </div>
      </div>

      {/* 封面 + 标题 / 播客名 */}
      <div className="flex items-center gap-2.5 p-2.5">
        <button
          type="button"
          aria-label={playLabel}
          title={playLabel}
          onClick={() => toggle(episode)}
          className="group/cover relative size-10 shrink-0 cursor-pointer overflow-hidden rounded-lg border-0 p-0"
        >
          <CoverArtwork coverUrl={episode.audio.coverUrl} feedTitle={episode.feedTitle} size="sm" />
          <span
            aria-hidden
            className="absolute inset-0 flex items-center justify-center bg-backdrop/40 transition-colors group-hover/cover:bg-backdrop/55"
          >
            <span className="flex size-6 items-center justify-center rounded-full bg-bg/92 text-ink shadow-xs transition-transform group-hover/cover:scale-105">
              {isLoading ? (
                <Spinner size={12} />
              ) : isPlaying ? (
                <Pause size={12} fill="currentColor" />
              ) : (
                <Play size={12} fill="currentColor" className="translate-x-[0.5px]" />
              )}
            </span>
          </span>
        </button>

        <button
          type="button"
          title="回到正在播放的节目"
          onClick={() => useUi.getState().selectArticle(episode.articleId)}
          className="min-w-0 flex-1 cursor-pointer rounded border-0 bg-transparent p-0 text-left hover:opacity-85"
        >
          <div className="truncate text-[13px] font-medium leading-[18px] text-ink">{episode.title}</div>
          <div className="mt-0.5 truncate text-xs leading-4 text-faint">{subtitle}</div>
        </button>
      </div>

      {/* 加载错误提示 */}
      {isError && (
        <div
          role="alert"
          className="mx-2.5 mb-1.5 flex items-center justify-between gap-2 rounded-md bg-danger-soft px-2 py-1 text-[11px] leading-4 text-danger"
        >
          <span className="min-w-0 truncate">{errorMessage ?? '音频加载失败'}</span>
          <button
            type="button"
            onClick={() => toggle(episode)}
            className="shrink-0 cursor-pointer font-medium underline-offset-2 hover:underline"
          >
            重试
          </button>
        </div>
      )}

      {/* 进度条与时间 */}
      <div className="px-2.5 pb-2.5">
        <ProgressSlider
          compact
          currentTime={currentTime}
          duration={effectiveDuration}
          onSeek={seek}
          onPreviewTime={setPreviewTime}
        />
        <div className="mt-0.5 flex justify-between text-[11px] leading-none tabular-nums text-faint">
          <span>{clock(displayTime)}</span>
          <span>{effectiveDuration > 0 ? clock(effectiveDuration) : '--:--'}</span>
        </div>
      </div>
    </div>
  )
}
