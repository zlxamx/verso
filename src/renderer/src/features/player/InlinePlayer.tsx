import { AlertCircle, Pause, Play, RotateCcw, RotateCw } from 'lucide-react'
import { useState } from 'react'
import { IconButton, Spinner } from '../../components/ui'
import { clock } from '../../lib/format'
import { ProgressSlider, SpeedMenu, VolumeControl } from './controls'
import { clamp, sanitizeTime, type Episode } from './storage'
import { playEpisodeAt, usePlayer, usePlayerMeta } from './store'

/** 正文顶部的内嵌播放器 */
export function InlinePlayer({ episode }: { episode: Episode }): React.JSX.Element {
  const currentEpisode = usePlayer((s) => s.episode)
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

  const errorMessage = usePlayerMeta((s) => s.errorMessage)
  const savedPos = usePlayerMeta((s) => s.positions[episode.articleId])

  const [previewTime, setPreviewTime] = useState<number | null>(null)

  const isCurrent = currentEpisode?.articleId === episode.articleId
  const isPlaying = isCurrent && status === 'playing'
  const isLoading = isCurrent && status === 'loading'
  const isError = isCurrent && status === 'error'

  const effectiveDuration = isCurrent && duration > 0 ? duration : (episode.audio.durationSec ?? 0)
  const activeTime = isCurrent ? currentTime : sanitizeTime(savedPos?.time ?? 0)
  const displayTime = sanitizeTime(previewTime ?? activeTime)

  const playLabel = isPlaying || isLoading ? '暂停' : isError ? '重试播放' : '播放'

  const handleSeek = (sec: number): void => {
    if (isCurrent) {
      seek(sec)
    } else {
      playEpisodeAt(episode, sec)
    }
  }

  const handleSkip = (deltaSec: number): void => {
    if (isCurrent) {
      skip(deltaSec)
    } else {
      const target = effectiveDuration > 0 ? clamp(activeTime + deltaSec, 0, effectiveDuration) : sanitizeTime(activeTime + deltaSec)
      playEpisodeAt(episode, target)
    }
  }

  return (
    <div
      role="region"
      aria-label="播客播放器"
      className="@container rounded-2xl border border-accent/15 bg-accent-soft/60 px-4 py-3"
    >
      <div className="flex items-center gap-2.5">
        {/* 后退 10 秒 · 播放 / 暂停主按钮 · 前进 10 秒 */}
        <div className="flex shrink-0 items-center gap-1">
          <IconButton label="后退 10 秒" onClick={() => handleSkip(-10)} className="relative size-[34px]">
            <RotateCcw size={20} strokeWidth={1.8} aria-hidden />
            <span aria-hidden className="pointer-events-none absolute text-[8px] font-semibold leading-none">
              10
            </span>
          </IconButton>

          <button
            type="button"
            aria-label={playLabel}
            title={playLabel}
            onClick={() => toggle(episode)}
            className="flex size-12 shrink-0 cursor-pointer items-center justify-center rounded-full border-0 bg-accent text-on-accent transition-opacity hover:opacity-90"
          >
            {isLoading ? (
              <Spinner size={20} />
            ) : isPlaying ? (
              <Pause size={18} fill="currentColor" aria-hidden />
            ) : (
              <Play size={18} fill="currentColor" className="translate-x-[1px]" aria-hidden />
            )}
          </button>

          <IconButton label="前进 10 秒" onClick={() => handleSkip(10)} className="relative size-[34px]">
            <RotateCw size={20} strokeWidth={1.8} aria-hidden />
            <span aria-hidden className="pointer-events-none absolute text-[8px] font-semibold leading-none">
              10
            </span>
          </IconButton>
        </div>

        {/* 进度条 */}
        <div className="min-w-[60px] flex-1">
          <ProgressSlider
            currentTime={activeTime}
            duration={effectiveDuration}
            onSeek={handleSeek}
            onPreviewTime={setPreviewTime}
          />
        </div>

        {/* 合并时间（窄窗口自动隐藏避免换行错位） */}
        <span className="hidden shrink-0 whitespace-nowrap text-xs tabular-nums text-muted @[440px]:inline">
          {clock(displayTime)} / {effectiveDuration > 0 ? clock(effectiveDuration) : '--:--'}
        </span>

        {/* 倍速 + 音量 */}
        <div className="flex shrink-0 items-center gap-0.5">
          <SpeedMenu rate={rate} onSelect={setRate} side="bottom" />
          <VolumeControl volume={volume} muted={muted} onToggleMute={toggleMute} onChangeVolume={setVolume} />
        </div>
      </div>

      {/* 音频加载失败提示（AC-M3-14） */}
      {isError && (
        <div
          role="alert"
          className="mt-2.5 flex items-center justify-between gap-3 rounded-lg bg-danger-soft px-3 py-2 text-xs text-danger"
        >
          <div className="flex min-w-0 items-center gap-1.5">
            <AlertCircle size={14} className="shrink-0" aria-hidden />
            <span className="truncate">{errorMessage ?? '音频加载失败，请重试'}</span>
          </div>
          <button
            type="button"
            onClick={() => toggle(episode)}
            className="shrink-0 cursor-pointer font-medium underline-offset-2 hover:underline"
          >
            重试
          </button>
        </div>
      )}
    </div>
  )
}
