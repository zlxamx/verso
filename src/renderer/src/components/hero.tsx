// HeroUI 版基础控件：接口与 ui.tsx 里的同名组件保持一致，设置页与订阅弹窗引用。按钮统一在 ui.tsx。
import { Input as HInput, ListBox, Select as HSelect, Switch as HSwitch, Tabs } from '@heroui/react'
import { forwardRef, type InputHTMLAttributes } from 'react'
import type { SegmentOption, SwitchProps } from './ui'

export function Switch({ id, checked, onCheckedChange, disabled, size = 'md', ariaLabel }: SwitchProps): React.JSX.Element {
  return (
    <HSwitch id={id} size={size} isSelected={checked} onChange={onCheckedChange} isDisabled={disabled} aria-label={ariaLabel}>
      <HSwitch.Control>
        <HSwitch.Thumb />
      </HSwitch.Control>
    </HSwitch>
  )
}

export const TextInput = forwardRef<HTMLInputElement, InputHTMLAttributes<HTMLInputElement>>(function TextInput(props, ref) {
  return <HInput ref={ref} {...props} />
})

export function SegmentedControl<T extends string>({
  value,
  onChange,
  options,
  ariaLabel,
  className
}: {
  value: T
  onChange(next: T): void
  options: Array<SegmentOption<T>>
  ariaLabel: string
  size?: 'sm' | 'md'
  className?: string
}): React.JSX.Element {
  return (
    <Tabs selectedKey={value} onSelectionChange={(key) => onChange(String(key) as T)} className={className ?? 'shrink-0'}>
      <Tabs.ListContainer>
        <Tabs.List aria-label={ariaLabel} className="p-0.5">
          {options.map((o) => (
            <Tabs.Tab key={o.value} id={o.value} className="h-7 gap-1 px-3 text-xs whitespace-nowrap">
              {o.label}
              <Tabs.Indicator />
            </Tabs.Tab>
          ))}
        </Tabs.List>
      </Tabs.ListContainer>
    </Tabs>
  )
}

export function Select<T extends string | number>({
  id,
  value,
  onChange,
  options,
  ariaLabel,
  className
}: {
  id?: string
  value: T
  onChange(next: T): void
  options: Array<{ value: T; label: string }>
  ariaLabel?: string
  className?: string
}): React.JSX.Element {
  return (
    <HSelect
      id={id}
      aria-label={ariaLabel}
      className={className}
      value={String(value)}
      onChange={(key) => {
        const hit = options.find((o) => String(o.value) === String(key))
        if (hit) onChange(hit.value)
      }}
    >
      <HSelect.Trigger className="min-h-8 py-1 text-xs">
        <HSelect.Value className="text-xs" />
        <HSelect.Indicator />
      </HSelect.Trigger>
      <HSelect.Popover>
        <ListBox>
          {options.map((o) => (
            <ListBox.Item key={o.value} id={String(o.value)} textValue={o.label} className="min-h-8 text-xs">
              {o.label}
              <ListBox.ItemIndicator />
            </ListBox.Item>
          ))}
        </ListBox>
      </HSelect.Popover>
    </HSelect>
  )
}
