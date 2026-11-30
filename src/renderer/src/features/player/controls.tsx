import * as DropdownMenu from '@radix-ui/react-dropdown-menu'
import { Check, Headphones, Volume1, Volume2, VolumeX } from 'lucide-react'
import { useEffect, useRef, useState, type KeyboardEvent, type PointerEvent } from 'react'
import { cx, IconButton } from '../../components/ui'
import { clamp, formatAriaProgress, formatRate, formatRateNumber, PLAYBACK_RATES, sanitizeTime } from './storage'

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
  const trackRef = useRef<HTMLDivElement>(null)
  const [dragTime, setDragTime] = useState<number | null>(null)
  const dragTimeRef = useRef<number | null>(null)

  const safeDuration = sanitizeTime(duration)
  const safeCurrent = safeDuration > 0 ? clamp(currentTime, 0, safeDuration) : sanitizeTime(currentTime)
  const shownTime = dragTime !== null ? dragTime : safeCurrent
  const isDisabled = disabled || safeDuration <= 0
  const percent = safeDuration > 0 ? clamp((shownTime / safeDuration) * 100, 0, 100) : 0

  const timeFromClientX = (clientX: number): number => {
    const el = trackRef.current
    if (!el || safeDuration <= 0) return 0
    const rect = el.getBoundingClientRect()
    if (rect.width <= 0) return 0
    const ratio = clamp((clientX - rect.left) / rect.width, 0, 1)
    return ratio * safeDuration
  }

  const handlePointerDown = (e: PointerEvent<HTMLDivElement>): void => {
    if (isDisabled || e.button !== 0) return
    e.preventDefault()
    e.currentTarget.focus()
    e.currentTarget.setPointerCapture(e.pointerId)
    const next = timeFromClientX(e.clientX)
    dragTimeRef.current = next
    setDragTime(next)
    onPreviewTime?.(next)
  }

  const handlePointerMove = (e: PointerEvent<HTMLDivElement>): void => {
    if (dragTimeRef.current === null || isDisabled) return
    const next = timeFromClientX(e.clientX)
    dragTimeRef.current = next
    setDragTime(next)
    onPreviewTime?.(next)
  }

  const finishDrag = (e: PointerEvent<HTMLDivElement>, commit: boolean): void => {
    if (dragTimeRef.current === null) return
    const target = dragTimeRef.current
    dragTimeRef.current = null
    setDragTime(null)
    onPreviewTime?.(null)
    if (e.currentTarget.hasPointerCapture(e.pointerId)) {
      e.currentTarget.releasePointerCapture(e.pointerId)
    }
    if (commit && !isDisabled) {
      onSeek(target)
    }
  }

  const handleKeyDown = (e: KeyboardEvent<HTMLDivElement>): void => {
    if (isDisabled) return
    let next: number | null = null
    switch (e.key) {
      case 'ArrowLeft':
      case 'ArrowDown':
        next = clamp(safeCurrent - 5, 0, safeDuration)
        break
      case 'ArrowRight':
      case 'ArrowUp':
        next = clamp(safeCurrent + 5, 0, safeDuration)
        break
      case 'PageDown':
        next = clamp(safeCurrent - 15, 0, safeDuration)
        break
      case 'PageUp':
        next = clamp(safeCurrent + 15, 0, safeDuration)
        break
      case 'Home':
        next = 0
        break
      case 'End':
        next = safeDuration
        break
      default:
        return
    }
    e.preventDefault()
    onSeek(next)
  }

  return (
    <div
      ref={trackRef}
      role="slider"
      tabIndex={0}
      aria-label="播放进度"
      aria-valuemin={0}
      aria-valuemax={Math.round(safeDuration)}
      aria-valuenow={Math.round(shownTime)}
      aria-valuetext={formatAriaProgress(shownTime, safeDuration)}
      aria-disabled={isDisabled || undefined}
      onPointerDown={handlePointerDown}
      onPointerMove={handlePointerMove}
      onPointerUp={(e) => finishDrag(e, true)}
      onPointerCancel={(e) => finishDrag(e, false)}
      onKeyDown={handleKeyDown}
      className={cx(
        'group/slider select-none touch-none rounded-sm',
        compact ? 'py-1.5' : 'py-[7px]',
        isDisabled ? 'cursor-default opacity-60' : 'cursor-pointer'
      )}
    >
      <div className={cx('relative rounded-full bg-skel', compact ? 'h-[3px]' : 'h-1')}>
        <div
          className={cx('rounded-full bg-accent', compact ? 'h-[3px]' : 'h-1')}
          style={{ width: `${percent}%` }}
        />
        <div
          aria-hidden
          className={cx(
            'absolute rounded-full bg-accent transition-transform group-hover/slider:scale-110',
            compact ? '-top-1 -ml-[5.5px] size-[11px]' : '-top-1 -ml-1.5 size-3'
          )}
          style={{ left: `${percent}%` }}
        />
      </div>
    </div>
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
          <div className="relative flex h-5 w-20 items-center rounded-sm has-[:focus-visible]:outline-2 has-[:focus-visible]:outline-offset-2 has-[:focus-visible]:outline-accent">
            <div aria-hidden className="pointer-events-none relative h-1 w-full rounded-full bg-skel">
              <div className="h-1 rounded-full bg-accent" style={{ width: `${percent}%` }} />
              <div
                className="absolute -top-[3px] -ml-[5px] size-2.5 rounded-full bg-accent"
                style={{ left: `${percent}%` }}
              />
            </div>
            <input
              type="range"
              min={0}
              max={1}
              step={0.01}
              value={effectiveVolume}
              aria-label="音量"
              aria-valuetext={`${percent}%`}
              onChange={(e) => onChangeVolume(Number(e.target.value))}
              className="absolute inset-0 size-full cursor-pointer opacity-0"
            />
          </div>
          <span className="w-7 text-right text-[11px] tabular-nums text-faint">{percent}%</span>
        </div>
      </div>
    </div>
  )
}
