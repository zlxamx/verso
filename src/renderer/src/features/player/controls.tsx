import * as DropdownMenu from '@radix-ui/react-dropdown-menu'
import { Check, Headphones, Volume1, Volume2, VolumeX } from 'lucide-react'
import { Slider } from '@heroui/react'
import { useEffect, useState } from 'react'
import { cx, IconButton } from '../../components/ui'
import { clamp, formatRate, formatRateNumber, PLAYBACK_RATES, sanitizeTime } from './storage'

export function CoverArtwork({ coverUrl, feedTitle, size }: { coverUrl: string | null; feedTitle: string; size: 'sm' | 'md' }): React.JSX.Element {
  const [failed, setFailed] = useState(false)

  useEffect(() => {
    setFailed(false)
  }, [coverUrl])

  if (coverUrl && !failed) {
    return (
      <img
        src={coverUrl}
        alt=""
        referrerPolicy="no-referrer"
        onError={() => setFailed(true)}
        className="size-full object-cover"
      />
    )
  }

  const initial = feedTitle.trim().charAt(0).toUpperCase()
  return (
    <span
      aria-hidden
      className={cx(
        'flex size-full select-none items-center justify-center bg-accent font-semibold text-on-accent',
        size === 'sm' ? 'text-sm' : 'text-xl'
      )}
    >
      {initial || <Headphones size={size === 'sm' ? 16 : 22} />}
    </span>
  )
}

export interface ProgressSliderProps {
  currentTime: number
  duration: number
  onSeek(sec: number): void
  onPreviewTime?(sec: number | null): void
  compact?: boolean
  disabled?: boolean
}

export function ProgressSlider({ currentTime, duration, onSeek, onPreviewTime, compact = false, disabled = false }: ProgressSliderProps): React.JSX.Element {
  const [dragTime, setDragTime] = useState<number | null>(null)

  const safeDuration = sanitizeTime(duration)
  const safeCurrent = safeDuration > 0 ? clamp(currentTime, 0, safeDuration) : sanitizeTime(currentTime)
  const shownTime = dragTime !== null ? dragTime : safeCurrent
  const isDisabled = disabled || safeDuration <= 0

  // HeroUI Slider：拖动时只预览，松手（或键盘调整）才跳转
  return (
    <Slider
      aria-label="播放进度"
      minValue={0}
      maxValue={Math.max(safeDuration, 1)}
      step={1}
      value={shownTime}
      isDisabled={isDisabled}
      onChange={(v) => {
        const next = Array.isArray(v) ? v[0]! : v
        setDragTime(next)
        onPreviewTime?.(next)
      }}
      onChangeEnd={(v) => {
        const next = Array.isArray(v) ? v[0]! : v
        setDragTime(null)
        onPreviewTime?.(null)
        onSeek(next)
      }}
      className={cx(compact ? 'py-1' : 'py-1.5')}
    >
      <Slider.Track className={compact ? 'h-[3px]' : 'h-1'}>
        <Slider.Fill />
        <Slider.Thumb className="size-3 rounded-full after:hidden" />
      </Slider.Track>
    </Slider>
  )
}

export function SpeedMenu({
  rate,
  onSelect,
  compact = false,
  side = 'top',
  onOpenChange
}: {
  rate: number
  onSelect(rate: number): void
  compact?: boolean
  side?: 'top' | 'bottom'
  onOpenChange?(open: boolean): void
}): React.JSX.Element {
  return (
    <DropdownMenu.Root onOpenChange={onOpenChange}>
      <DropdownMenu.Trigger asChild>
        <button
          type="button"
          aria-label={`播放速度：${formatRateNumber(rate)} 倍`}
          title="播放速度"
          className={cx(
            'inline-flex shrink-0 items-center justify-center font-semibold tabular-nums text-muted transition-colors hover:bg-sel/60 hover:text-ink',
            compact ? 'h-7 rounded-md px-1.5 text-[11px]' : 'h-[30px] rounded-lg border border-line bg-transparent px-2 text-xs'
          )}
        >
          {formatRate(rate)}
        </button>
      </DropdownMenu.Trigger>
      <DropdownMenu.Portal>
        <DropdownMenu.Content
          side={side}
          sideOffset={6}
          align="end"
          className="z-50 min-w-[96px] rounded-[10px] border border-line bg-bg p-1 text-ink shadow-[0_12px_32px_rgba(0,0,0,.18)] outline-none"
        >
          <DropdownMenu.RadioGroup
            value={String(rate)}
            onValueChange={(val) => {
              const parsed = Number(val)
              if (Number.isFinite(parsed)) onSelect(parsed)
            }}
          >
            {PLAYBACK_RATES.map((option) => (
              <DropdownMenu.RadioItem
                key={option}
                value={String(option)}
                className="flex cursor-pointer items-center justify-between rounded-md px-2.5 py-1.5 text-xs font-medium tabular-nums text-ink outline-none data-[highlighted]:bg-sel/70"
              >
                <span>{formatRate(option)}</span>
                <DropdownMenu.ItemIndicator>
                  <Check size={13} className="text-accent" aria-hidden />
                </DropdownMenu.ItemIndicator>
              </DropdownMenu.RadioItem>
            ))}
          </DropdownMenu.RadioGroup>
        </DropdownMenu.Content>
      </DropdownMenu.Portal>
    </DropdownMenu.Root>
  )
}

export function VolumeGlyph({ volume, muted, size = 16 }: { volume: number; muted: boolean; size?: number }): React.JSX.Element {
  if (muted || volume <= 0) return <VolumeX size={size} aria-hidden />
  if (volume < 0.5) return <Volume1 size={size} aria-hidden />
  return <Volume2 size={size} aria-hidden />
}

export function VolumeControl({
  volume,
  muted,
  onToggleMute,
  onChangeVolume,
  compact = false
}: {
  volume: number
  muted: boolean
  onToggleMute(): void
  onChangeVolume(v: number): void
  compact?: boolean
}): React.JSX.Element {
  const effectiveVolume = muted ? 0 : clamp(volume, 0, 1)
  const percent = Math.round(effectiveVolume * 100)
  const muteLabel = muted || volume <= 0 ? '取消静音' : '静音'

  return (
    <div className="group/vol relative flex items-center">
      <IconButton label={muteLabel} onClick={onToggleMute} className={compact ? 'size-7 rounded-md' : 'size-[34px]'}>
        <VolumeGlyph volume={volume} muted={muted} size={compact ? 14 : 16} />
      </IconButton>
      <div className="pointer-events-none invisible absolute bottom-full right-0 z-40 pb-2 opacity-0 transition-[opacity,visibility] duration-150 group-hover/vol:pointer-events-auto group-hover/vol:visible group-hover/vol:opacity-100 group-focus-within/vol:pointer-events-auto group-focus-within/vol:visible group-focus-within/vol:opacity-100">
        <div className="flex items-center gap-2 rounded-lg border border-line bg-bg px-3 py-2 shadow-[0_12px_32px_rgba(0,0,0,.18)]">
          <Slider
            aria-label="音量"
            minValue={0}
            maxValue={1}
            step={0.01}
            value={effectiveVolume}
            onChange={(v) => onChangeVolume(Array.isArray(v) ? v[0]! : v)}
            className="w-24"
          >
            <Slider.Track className="h-1">
              <Slider.Fill />
              <Slider.Thumb className="size-3 rounded-full after:hidden" />
            </Slider.Track>
          </Slider>
          <span className="w-7 text-right text-[11px] tabular-nums text-faint">{percent}%</span>
        </div>
      </div>
    </div>
  )
}
