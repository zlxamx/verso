import { Plus } from 'lucide-react'
import { useEffect, useRef, useState } from 'react'
import type { Folder } from '@shared/api'
import { Button, IconButton, Select, TextInput } from '../../components/ui'
import { call, errorMessage, verso } from '../../lib/api'
import { useUi } from '../../stores/ui'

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
      <Select
        id={id}
        value={value === null ? '' : String(value)}
        disabled={disabled}
        onChange={(e) => onChange(e.target.value === '' ? null : Number(e.target.value))}
      >
        <option value="">不放入文件夹</option>
        {folders.map((folder) => (
          <option key={folder.id} value={String(folder.id)}>
            {folder.name}
          </option>
        ))}
      </Select>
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
