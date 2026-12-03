import { Plus } from 'lucide-react'
import { useEffect, useRef, useState } from 'react'
import type { Folder } from '@shared/api'
import { ComboBox, Input, ListBox } from '@heroui/react'
import { TextInput } from '../../components/hero'
import { Button, IconButton } from '../../components/ui'
import { call, errorMessage, verso } from '../../lib/api'
import { useUi } from '../../stores/ui'

const NONE = 'none'

export interface FolderPickerProps {
  id: string
  folders: Folder[]
  value: number | null
  onChange(folderId: number | null): void
  onFolderCreated(folder: Folder): void
  disabled?: boolean
}

/** 文件夹选择器：支持「不放入文件夹」及原地新建文件夹 */
export function FolderPicker({
  id,
  folders,
  value,
  onChange,
  onFolderCreated,
  disabled
}: FolderPickerProps): React.JSX.Element {
  const [creating, setCreating] = useState(false)
  const [draftName, setDraftName] = useState('')
  const [submitting, setSubmitting] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const inputRef = useRef<HTMLInputElement>(null)

  useEffect(() => {
    if (disabled && creating) {
      setCreating(false)
      setDraftName('')
      setError(null)
    }
  }, [disabled, creating])

  useEffect(() => {
    if (creating) {
      inputRef.current?.focus()
    }
  }, [creating])

  const cancel = (): void => {
    if (submitting) return
    setCreating(false)
    setDraftName('')
    setError(null)
  }

  const submit = async (): Promise<void> => {
    const trimmed = draftName.trim()
    if (!trimmed || submitting) return
    setSubmitting(true)
    setError(null)
    try {
      const folder = await call(verso.folders.create(trimmed))
      onFolderCreated(folder)
      onChange(folder.id)
      useUi.getState().invalidate()
      setCreating(false)
      setDraftName('')
    } catch (err) {
      setError(errorMessage(err))
    } finally {
      setSubmitting(false)
    }
  }

  if (creating) {
    return (
      <div className="flex flex-col gap-1.5">
        <div className="flex gap-1.5">
          <TextInput
            id={id}
            ref={inputRef}
            value={draftName}
            disabled={submitting}
            placeholder="文件夹名称"
            onChange={(e) => {
              setDraftName(e.target.value)
              if (error) setError(null)
            }}
            onKeyDown={(e) => {
              if (e.nativeEvent.isComposing) return
              if (e.key === 'Enter') {
                e.preventDefault()
                void submit()
              } else if (e.key === 'Escape') {
                e.preventDefault()
                e.stopPropagation()
                e.nativeEvent.stopPropagation()
                cancel()
              }
            }}
          />
          <Button
            variant="primary"
            className="h-9 px-2.5"
            loading={submitting}
            disabled={submitting || !draftName.trim()}
            onClick={() => void submit()}
          >
            确定
          </Button>
          <Button variant="secondary" className="h-9 px-2.5" disabled={submitting} onClick={cancel}>
            取消
          </Button>
        </div>
        {error && (
          <div role="alert" className="text-xs leading-[18px] text-danger">
            {error}
          </div>
        )}
      </div>
    )
  }

  return (
    <div className="flex gap-1.5">
      {/* 可输入筛选的文件夹选择；失焦时输入框回到当前选中项 */}
      <ComboBox
        aria-label="文件夹"
        className="min-w-0 flex-1"
        isDisabled={disabled}
        selectedKey={value === null ? NONE : String(value)}
        onSelectionChange={(key) => {
          if (key == null) return
          onChange(key === NONE ? null : Number(key))
        }}
      >
        <ComboBox.InputGroup>
          <Input id={id} className="text-[13px]" />
          <ComboBox.Trigger />
        </ComboBox.InputGroup>
        <ComboBox.Popover>
          <ListBox>
            <ListBox.Item id={NONE} textValue="不放入文件夹" className="text-[13px]">
              不放入文件夹
              <ListBox.ItemIndicator />
            </ListBox.Item>
            {folders.map((folder) => (
              <ListBox.Item key={folder.id} id={String(folder.id)} textValue={folder.name} className="text-[13px]">
                {folder.name}
                <ListBox.ItemIndicator />
              </ListBox.Item>
            ))}
          </ListBox>
        </ComboBox.Popover>
      </ComboBox>
      <IconButton
        label="新建文件夹"
        disabled={disabled}
        className="size-9 border border-line bg-bg"
        onClick={() => {
          setCreating(true)
          setDraftName('')
          setError(null)
        }}
      >
        <Plus size={15} />
      </IconButton>
    </div>
  )
}
