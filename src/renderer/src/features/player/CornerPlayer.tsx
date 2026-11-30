import { ArrowUpRight, Pause, Play, RotateCcw, RotateCw, X } from 'lucide-react'
import { useState } from 'react'
import { cx, IconButton, Spinner } from '../../components/ui'
import { clock } from '../../lib/format'
import { useUi } from '../../stores/ui'
import { CoverArtwork, ProgressSlider, SpeedMenu, VolumeControl } from './controls'
import { sanitizeTime } from './storage'
import { usePlayer, usePlayerMeta } from './store'

/** 侧栏底部的通栏角落播放器（对齐 Folo corner-player：平时极简，悬停浮现控制条与倒计时） */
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
  const setVolume = usePlayer((s) => s.setVolume)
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
  const showControls = hovered || focused || speedOpen || previewTime !== null

  const effectiveDuration = duration > 0 ? duration : (episode.audio.durationSec ?? 0)
  const displayTime = sanitizeTime(previewTime ?? currentTime)
  const remaining = effectiveDuration > 0 ? Math.max(0, effectiveDuration - displayTime) : 0
  const playLabel = isPlaying || isLoading ? '暂停' : isError ? '重试播放' : '播放'

  const subtitle =
    status === 'loading'
      ? `${episode.feedTitle} · 加载中…`
      : status === 'paused'
        ? `${episode.feedTitle} · 已暂停`
        : episode.feedTitle

  return (
    <div
      className="verso-slide-up relative z-10 shrink-0 border-t border-line bg-side/95"
      onMouseEnter={() => setHovered(true)}
      onMouseLeave={() => setHovered(false)}
      onFocus={() => setFocused(true)}
      onBlur={(e) => {
        if (!e.currentTarget.contains(e.relatedTarget)) {
          setFocused(false)
        }
      }}
    >
      {/* 悬停或聚焦时从顶部滑出的控制条（不撑高卡片） */}
      <div
        role="toolbar"
        aria-label="播放控制"
        className={cx(
          'absolute inset-x-0 bottom-full z-20 flex h-9 items-center justify-between border-t border-line bg-bg/95 px-2 backdrop-blur-md transition-[opacity,transform] duration-150',
          showControls ? 'pointer-events-auto translate-y-0 opacity-100' : 'pointer-events-none translate-y-1.5 opacity-0'
        )}
      >
        <div className="flex items-center gap-0.5">
          <IconButton
            label="停止播放并关闭"
            title="停止播放并关闭（会记住进度）"
            onClick={close}
            className="size-7 rounded-md"
          >
            <X size={14} aria-hidden />
          </IconButton>
          <IconButton
            label="定位到正在播放的节目"
            onClick={() => useUi.getState().selectArticle(episode.articleId)}
            className="size-7 rounded-md"
          >
            <ArrowUpRight size={14} aria-hidden />
          </IconButton>
        </div>

        <div className="flex items-center gap-0.5">
          <SpeedMenu rate={rate} onSelect={setRate} compact side="top" onOpenChange={setSpeedOpen} />
          <VolumeControl compact volume={volume} muted={muted} onToggleMute={toggleMute} onChangeVolume={setVolume} />
          <IconButton label="后退 10 秒" onClick={() => skip(-10)} className="size-7 rounded-md">
            <RotateCcw size={14} aria-hidden />
          </IconButton>
          <IconButton label="前进 10 秒" onClick={() => skip(10)} className="size-7 rounded-md">
            <RotateCw size={14} aria-hidden />
          </IconButton>
        </div>
      </div>

      {/* 封面 + 标题 + 悬停原地切换时间 / 剩余时长 */}
      <div className="flex items-center gap-2.5 px-3 pt-2.5 pb-1">
        <button
          type="button"
          aria-label={playLabel}
          title={playLabel}
          onClick={() => toggle(episode)}
          className="group/cover relative size-10 shrink-0 cursor-pointer overflow-hidden rounded-md border-0 p-0"
        >
          <CoverArtwork coverUrl={episode.audio.coverUrl} feedTitle={episode.feedTitle} size="sm" />
          <span
            aria-hidden
            className={cx(
              'absolute inset-0 flex items-center justify-center bg-backdrop/35 transition-opacity',
              isPlaying || isLoading || isError ? 'opacity-100' : 'opacity-85 group-hover/cover:opacity-100'
            )}
          >
            <span className="flex size-6 items-center justify-center rounded-full bg-bg/92 text-ink shadow-xs transition-colors group-hover/cover:bg-accent group-hover/cover:text-on-accent">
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

        <div className="min-w-0 flex-1">
          <button
            type="button"
            title={episode.title}
            onClick={() => useUi.getState().selectArticle(episode.articleId)}
            className="block w-full truncate rounded border-0 bg-transparent p-0 text-left text-xs font-medium leading-4 text-ink hover:text-accent"
          >
            {episode.title}
          </button>

          <div className="relative mt-0.5 h-4 text-[11px] leading-4">
            <div
              className={cx(
                'truncate text-faint transition-opacity duration-150',
                showControls ? 'opacity-0' : 'opacity-100'
              )}
            >
              {subtitle}
            </div>
            <div
              aria-hidden={!showControls}
              className={cx(
                'pointer-events-none absolute inset-0 flex items-center justify-between tabular-nums text-faint transition-opacity duration-150',
                showControls ? 'opacity-100' : 'opacity-0'
              )}
            >
              <span>{clock(displayTime)}</span>
              <span>{effectiveDuration > 0 ? `-${clock(remaining)}` : '--:--'}</span>
            </div>
          </div>
        </div>
      </div>

      {/* 加载错误提示 */}
      {isError && (
        <div
          role="alert"
          className="mx-3 mb-1 flex items-center justify-between gap-2 rounded-md bg-danger-soft px-2 py-1 text-[11px] leading-4 text-danger"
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

      {/* 底部紧凑进度条 */}
      <div className="px-3 pb-2">
        <ProgressSlider
          compact
          currentTime={currentTime}
          duration={effectiveDuration}
          onSeek={seek}
          onPreviewTime={setPreviewTime}
        />
      </div>
    </div>
  )
}
