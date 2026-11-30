// 共用的基础组件。所有界面都用这些，保证和设计稿一致（docs/design/*.dc.html）。

import * as RDialog from '@radix-ui/react-dialog'
import { Loader2, X } from 'lucide-react'
import { forwardRef, useEffect, type ButtonHTMLAttributes, type InputHTMLAttributes, type ReactNode, type SelectHTMLAttributes } from 'react'
import { useUi } from '../stores/ui'

export function cx(...parts: Array<string | false | null | undefined>): string {
  return parts.filter(Boolean).join(' ')
}

// ---------- 按钮 ----------

type ButtonVariant = 'primary' | 'secondary' | 'ghost' | 'danger'

const VARIANT: Record<ButtonVariant, string> = {
  primary: 'bg-accent text-on-accent hover:opacity-90',
  secondary: 'border border-line bg-bg text-ink hover:bg-sel/50',
  ghost: 'text-ink hover:bg-sel/60',
  danger: 'bg-danger text-white hover:opacity-90'
}

export interface ButtonProps extends ButtonHTMLAttributes<HTMLButtonElement> {
  variant?: ButtonVariant
  size?: 'sm' | 'md'
  loading?: boolean
  icon?: ReactNode
}

export const Button = forwardRef<HTMLButtonElement, ButtonProps>(function Button(
  { variant = 'secondary', size = 'md', loading, icon, className, children, disabled, ...rest },
  ref
) {
  return (
    <button
      ref={ref}
      type="button"
      disabled={disabled || loading}
      className={cx(
        'inline-flex shrink-0 items-center justify-center gap-1.5 rounded-lg font-medium transition-[background,opacity] disabled:cursor-default disabled:opacity-50',
        size === 'sm' ? 'h-[26px] px-2.5 text-xs' : 'h-8 px-3 text-[13px]',
        VARIANT[variant],
        className
      )}
      {...rest}
    >
      {loading ? <Loader2 size={14} className="animate-spin" aria-hidden /> : icon}
      {children}
    </button>
  )
})

export interface IconButtonProps extends ButtonHTMLAttributes<HTMLButtonElement> {
  /** 必填：既是 aria-label 也是悬停提示 */
  label: string
  active?: boolean
}

export const IconButton = forwardRef<HTMLButtonElement, IconButtonProps>(function IconButton({ label, active, className, children, ...rest }, ref) {
  return (
    <button
      ref={ref}
      type="button"
      aria-label={label}
      title={label}
      className={cx(
        'inline-flex size-8 shrink-0 items-center justify-center rounded-lg transition-colors disabled:opacity-40',
        active ? 'bg-sel text-ink' : 'text-muted hover:bg-sel/60 hover:text-ink',
        className
      )}
      {...rest}
    >
      {children}
    </button>
  )
})

export function Spinner({ size = 14, className }: { size?: number; className?: string }): React.JSX.Element {
  return <Loader2 size={size} className={cx('animate-spin', className)} aria-hidden />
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
      className={cx('h-9 w-full min-w-0 rounded-lg border border-line bg-field px-3 text-sm text-ink outline-none placeholder:text-faint focus:border-accent', className)}
      {...rest}
    />
  )
})

export const Select = forwardRef<HTMLSelectElement, SelectHTMLAttributes<HTMLSelectElement>>(function Select({ className, children, ...rest }, ref) {
  return (
    <select ref={ref} className={cx('h-9 w-full min-w-0 rounded-lg border border-line bg-field px-2.5 text-sm text-ink outline-none focus:border-accent', className)} {...rest}>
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
        <RDialog.Overlay className="fixed inset-0 z-40 bg-backdrop" />
        <RDialog.Content
          aria-describedby={undefined}
          className="fixed left-1/2 top-[12vh] z-50 flex max-h-[80vh] -translate-x-1/2 flex-col overflow-hidden rounded-[14px] bg-bg text-ink shadow-[0_24px_64px_rgba(0,0,0,.28)] outline-none"
          style={{ width }}
        >
          {bare ? (
            <RDialog.Title className="sr-only">{title}</RDialog.Title>
          ) : (
            <div className="flex h-14 shrink-0 items-center justify-between border-b border-line pl-6 pr-3">
              <RDialog.Title className="m-0 text-base font-semibold">{title}</RDialog.Title>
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

// ---------- 提示条（底部 toast，可带「撤销」等操作） ----------

function ToastItem({ id, message, action, duration = 4000 }: { id: number; message: string; action?: { label: string; run: () => void }; duration?: number }): React.JSX.Element {
  const dismiss = useUi((s) => s.dismissToast)
  useEffect(() => {
    const t = setTimeout(() => dismiss(id), duration)
    return () => clearTimeout(t)
  }, [id, duration, dismiss])
  return (
    <div role="status" className="flex items-center gap-3 rounded-[10px] bg-ink px-4 py-2.5 text-[13px] text-bg shadow-lg">
      <span>{message}</span>
      {action && (
        <button
          type="button"
          className="font-semibold text-accent-soft underline-offset-2 hover:underline"
          onClick={() => {
            action.run()
            dismiss(id)
          }}
        >
          {action.label}
        </button>
      )}
    </div>
  )
}

export function ToastViewport(): React.JSX.Element {
  const toasts = useUi((s) => s.toasts)
  return (
    <div aria-live="polite" className="pointer-events-none fixed bottom-6 left-1/2 z-[60] flex -translate-x-1/2 flex-col items-center gap-2 [&>*]:pointer-events-auto">
      {toasts.map((t) => (
        <ToastItem key={t.id} {...t} />
      ))}
    </div>
  )
}
