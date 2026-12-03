// 共用的基础组件。所有界面都用这些，保证和设计稿及 Folo 交互规范一致。

import { Button as HButton, Toast, Tooltip } from '@heroui/react'
import * as RDialog from '@radix-ui/react-dialog'
import { Loader2, X } from 'lucide-react'
import {
  forwardRef,
  useLayoutEffect,
  useRef,
  useState,
  type ButtonHTMLAttributes,
  type InputHTMLAttributes,
  type KeyboardEvent,
  type ReactNode,
  type SelectHTMLAttributes
} from 'react'

export function cx(...parts: Array<string | false | null | undefined>): string {
  return parts.filter(Boolean).join(' ')
}

// ---------- 浮层菜单通用样式（对齐 Folo 毛玻璃与紧凑分组） ----------

export const MENU_CLS =
  'verso-menu z-50 min-w-[196px] rounded-lg border border-line/90 bg-bg/96 p-1 text-[13px] text-ink shadow-[0_10px_30px_rgba(0,0,0,.12),0_2px_8px_rgba(0,0,0,.06)] backdrop-blur-xl outline-none'

export const MENU_ITEM_CLS =
  'flex h-7 cursor-default select-none items-center justify-between gap-4 rounded-[6px] px-2.5 text-[13px] outline-none transition-colors data-[highlighted]:bg-sel data-[state=open]:bg-sel data-[disabled]:pointer-events-none data-[disabled]:opacity-40'

export const MENU_SEP_CLS = 'my-1 h-px bg-line/80'

export function MenuKbd({ children }: { children: ReactNode }): React.JSX.Element {
  return <kbd className="ml-auto pl-3 font-sans text-[11px] font-normal tracking-wide text-faint">{children}</kbd>
}

// ---------- 按钮 ----------

type ButtonVariant = 'primary' | 'soft' | 'secondary' | 'ghost' | 'danger'

// 全应用统一用 HeroUI 胶囊按钮。Verso 的 secondary（中性次要）对应 HeroUI 的 tertiary；soft 是浅强调色底
const HERO_VARIANT = { primary: 'primary', soft: 'tertiary', secondary: 'tertiary', ghost: 'ghost', danger: 'danger' } as const

export interface ButtonProps {
  variant?: ButtonVariant
  size?: 'sm' | 'md'
  loading?: boolean
  icon?: ReactNode
  disabled?: boolean
  onClick?: () => void
  className?: string
  /** 悬停提示（禁用时也会显示，用来说明原因） */
  title?: string
  'aria-label'?: string
  children?: ReactNode
}

export function Button({ variant = 'secondary', size = 'md', loading, icon, disabled, onClick, className, title, children, ...aria }: ButtonProps): React.JSX.Element {
  const button = (
    <HButton
      variant={HERO_VARIANT[variant]}
      size="sm"
      isPending={loading}
      isDisabled={disabled}
      onPress={onClick}
      className={cx(
        'shrink-0 gap-1.5',
        size === 'sm' ? 'h-[26px] px-2.5 text-xs' : 'h-8 px-3.5 text-[13px]',
        variant === 'soft' && 'bg-accent-soft text-accent-strong hover:bg-accent/15',
        className
      )}
      {...aria}
    >
      {loading ? <Spinner /> : icon}
      {children}
    </HButton>
  )
  if (!title) return button
  return (
    <Tooltip delay={400} closeDelay={0}>
      <Tooltip.Trigger tabIndex={-1} role="presentation" className="inline-flex shrink-0">
        {button}
      </Tooltip.Trigger>
      <Tooltip.Content placement="bottom" className="px-2 py-1 text-xs">
        {title}
      </Tooltip.Content>
    </Tooltip>
  )
}

export interface IconButtonProps extends ButtonHTMLAttributes<HTMLButtonElement> {
  /** 必填：既是 aria-label 也是悬停提示 */
  label: string
  active?: boolean
}

export const IconButton = forwardRef<HTMLButtonElement, IconButtonProps>(function IconButton({ label, active, className, children, title, ...rest }, ref) {
  // 悬停提示用 HeroUI Tooltip；外层只负责感应悬停，不参与 Tab 焦点
  return (
    <Tooltip delay={400} closeDelay={0}>
      <Tooltip.Trigger tabIndex={-1} role="presentation" className="inline-flex shrink-0">
        <button
          ref={ref}
          type="button"
          aria-label={label}
          className={cx(
            'inline-flex size-8 shrink-0 items-center justify-center rounded-lg transition-colors duration-150 disabled:opacity-40',
            active ? 'bg-sel text-ink' : 'text-muted hover:bg-sel/60 hover:text-ink',
            className
          )}
          {...rest}
        >
          {children}
        </button>
      </Tooltip.Trigger>
      <Tooltip.Content placement="bottom" className="px-2 py-1 text-xs">
        {title ?? label}
      </Tooltip.Content>
    </Tooltip>
  )
})

export function Spinner({ size = 14, className }: { size?: number; className?: string }): React.JSX.Element {
  return <Loader2 size={size} className={cx('animate-spin', className)} aria-hidden />
}

// ---------- 胶囊开关 Switch（对齐 Folo 40×24 物理滑块） ----------

export interface SwitchProps {
  id?: string
  checked: boolean
  onCheckedChange(checked: boolean): void
  disabled?: boolean
  size?: 'sm' | 'md'
  ariaLabel?: string
}

export function Switch({ id, checked, onCheckedChange, disabled, size = 'md', ariaLabel }: SwitchProps): React.JSX.Element {
  const [pressed, setPressed] = useState(false)
  const isSm = size === 'sm'
  const trackW = isSm ? 32 : 40
  const trackH = isSm ? 18 : 22
  const pad = 2
  const baseThumb = trackH - pad * 2
  const stretch = pressed && !disabled ? 3 : 0
  const thumbW = baseThumb + stretch
  const left = checked ? trackW - pad - thumbW : pad

  return (
    <button
      id={id}
      type="button"
      role="switch"
      aria-checked={checked}
      aria-label={ariaLabel}
      disabled={disabled}
      onPointerDown={() => setPressed(true)}
      onPointerUp={() => setPressed(false)}
      onPointerLeave={() => setPressed(false)}
      onPointerCancel={() => setPressed(false)}
      onClick={() => !disabled && onCheckedChange(!checked)}
      style={{ width: trackW, height: trackH }}
      className={cx(
        'relative inline-flex shrink-0 cursor-pointer items-center rounded-full border-0 p-0 transition-colors duration-200 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-accent disabled:cursor-not-allowed disabled:opacity-50',
        checked ? 'bg-accent' : 'bg-sel'
      )}
    >
      <span
        aria-hidden
        style={{ width: thumbW, height: baseThumb, transform: `translateX(${left}px)` }}
        className="pointer-events-none block rounded-full bg-white shadow-[0_1px_3px_rgba(0,0,0,.22)] transition-[transform,width] duration-200 ease-[cubic-bezier(0.16,1,0.3,1)]"
      />
    </button>
  )
}

// ---------- 分段控件 SegmentedControl（带平滑横移胶囊背景） ----------

export interface SegmentOption<T extends string> {
  value: T
  label: ReactNode
}

export function SegmentedControl<T extends string>({
  value,
  onChange,
  options,
  ariaLabel,
  size = 'md',
  className
}: {
  value: T
  onChange(next: T): void
  options: Array<SegmentOption<T>>
  ariaLabel: string
  size?: 'sm' | 'md'
  className?: string
}): React.JSX.Element {
  const containerRef = useRef<HTMLDivElement>(null)
  const [indicator, setIndicator] = useState<{ left: number; width: number } | null>(null)

  useLayoutEffect(() => {
    const el = containerRef.current
    if (!el) return
    const update = (): void => {
      const idx = options.findIndex((o) => o.value === value)
      const btn = el.querySelectorAll<HTMLButtonElement>('[data-seg-btn]')[idx]
      if (btn) {
        setIndicator({ left: btn.offsetLeft, width: btn.offsetWidth })
      }
    }
    update()
    const ro = new ResizeObserver(update)
    ro.observe(el)
    return () => ro.disconnect()
  }, [value, options])

  const handleKeyDown = (e: KeyboardEvent<HTMLDivElement>): void => {
    if (e.key !== 'ArrowLeft' && e.key !== 'ArrowRight') return
    e.preventDefault()
    const idx = options.findIndex((o) => o.value === value)
    if (idx === -1) return
    const nextIdx = e.key === 'ArrowRight' ? (idx + 1) % options.length : (idx - 1 + options.length) % options.length
    const nextOpt = options[nextIdx]
    if (nextOpt) onChange(nextOpt.value)
  }

  return (
    <div
      ref={containerRef}
      role="radiogroup"
      aria-label={ariaLabel}
      onKeyDown={handleKeyDown}
      className={cx('relative inline-flex items-center rounded-[9px] bg-sel p-0.5', className)}
    >
      {indicator && (
        <span
          aria-hidden
          style={{ width: indicator.width, transform: `translateX(${indicator.left}px)` }}
          className={cx(
            'pointer-events-none absolute left-0 rounded-[7px] bg-bg shadow-xs transition-[transform,width] duration-200 ease-[cubic-bezier(0.16,1,0.3,1)]',
            size === 'sm' ? 'h-[26px]' : 'h-7'
          )}
        />
      )}
      {options.map((opt) => {
        const active = opt.value === value
        return (
          <button
            key={opt.value}
            type="button"
            role="radio"
            data-seg-btn=""
            aria-checked={active}
            tabIndex={active ? 0 : -1}
            onClick={() => onChange(opt.value)}
            className={cx(
              'relative z-10 inline-flex items-center justify-center gap-1.5 whitespace-nowrap rounded-[7px] font-medium transition-colors duration-150',
              size === 'sm' ? 'h-[26px] px-2.5 text-xs' : 'h-7 px-2.5 text-xs',
              active ? 'text-ink' : 'text-muted hover:text-ink'
            )}
          >
            {opt.label}
          </button>
        )
      })}
    </div>
  )
}

// ---------- 表单 ----------

export function Field({ label, htmlFor, hint, error, children }: { label: ReactNode; htmlFor?: string; hint?: ReactNode; error?: ReactNode; children: ReactNode }): React.JSX.Element {
  return (
    <div className="flex flex-col gap-1.5">
      <label htmlFor={htmlFor} className="text-[13px] font-semibold text-ink">
        {label}
      </label>
      {children}
      {error ? <div className="text-xs leading-[18px] text-danger">{error}</div> : hint ? <div className="text-xs leading-[18px] text-faint">{hint}</div> : null}
    </div>
  )
}

export const TextInput = forwardRef<HTMLInputElement, InputHTMLAttributes<HTMLInputElement>>(function TextInput({ className, ...rest }, ref) {
  return (
    <input
      ref={ref}
      className={cx('h-9 w-full min-w-0 rounded-lg border border-line bg-field px-3 text-sm text-ink transition-colors outline-none placeholder:text-faint focus:border-accent', className)}
      {...rest}
    />
  )
})

export const Select = forwardRef<HTMLSelectElement, SelectHTMLAttributes<HTMLSelectElement>>(function Select({ className, children, ...rest }, ref) {
  return (
    <select
      ref={ref}
      className={cx(
        'verso-select h-8 w-full min-w-0 rounded-lg border border-line bg-field pl-2.5 text-xs font-medium text-ink transition-colors outline-none hover:border-faint/60 focus:border-accent',
        className
      )}
      {...rest}
    >
      {children}
    </select>
  )
})

// ---------- 弹窗 ----------

export interface DialogProps {
  open: boolean
  onOpenChange(open: boolean): void
  title: string
  /** 弹窗宽度，默认 560 */
  width?: number
  children: ReactNode
  footer?: ReactNode
  /** 不显示标题栏（例如设置页自己画左侧导航） */
  bare?: boolean
}

export function Dialog({ open, onOpenChange, title, width = 560, children, footer, bare }: DialogProps): React.JSX.Element {
  return (
    <RDialog.Root open={open} onOpenChange={onOpenChange}>
      <RDialog.Portal>
        <RDialog.Overlay className="verso-overlay fixed inset-0 z-40 bg-backdrop backdrop-blur-[1px]" />
        <RDialog.Content
          aria-describedby={undefined}
          className="verso-dialog fixed left-1/2 top-[12vh] z-50 flex max-h-[80vh] -translate-x-1/2 flex-col overflow-hidden rounded-[14px] border border-line/60 bg-bg text-ink shadow-[0_24px_64px_rgba(0,0,0,.24)] outline-none"
          style={{ width }}
        >
          {bare ? (
            <RDialog.Title className="sr-only">{title}</RDialog.Title>
          ) : (
            <div className="flex h-13 shrink-0 items-center justify-between border-b border-line pl-6 pr-3">
              <RDialog.Title className="m-0 text-[15px] font-semibold">{title}</RDialog.Title>
              <RDialog.Close asChild>
                <IconButton label="关闭（Esc）">
                  <X size={16} />
                </IconButton>
              </RDialog.Close>
            </div>
          )}
          <div className={cx('min-h-0 flex-1 overflow-y-auto', !bare && 'px-6 py-5')}>{children}</div>
          {footer && <div className="flex shrink-0 justify-end gap-2 border-t border-line px-6 py-3.5">{footer}</div>}
        </RDialog.Content>
      </RDialog.Portal>
    </RDialog.Root>
  )
}

// ---------- 提示条（底部 toast，HeroUI Toast；用 stores/ui 的 toast() 调用） ----------

export function ToastViewport(): React.JSX.Element {
  return <Toast.Provider placement="bottom" />
}
