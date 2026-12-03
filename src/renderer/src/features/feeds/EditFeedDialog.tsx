import { RefreshCw } from 'lucide-react'
import { useEffect, useRef, useState } from 'react'
import type { Feed, Folder } from '@shared/api'
import { Switch, TextInput } from '../../components/hero'
import { Button, Dialog, Field, Spinner } from '../../components/ui'
import { call, errorMessage, useVersoEvent, verso } from '../../lib/api'
import { relativeTime } from '../../lib/format'
import { toast, useUi } from '../../stores/ui'
import { FeedAvatar } from './FeedAvatar'
import { FolderPicker } from './FolderPicker'

export function EditFeedDialog(): React.JSX.Element {
  const editFeedId = useUi((s) => s.editFeedId)
  const setEditFeedId = useUi((s) => s.setEditFeedId)
  const open = editFeedId !== null

  const [loading, setLoading] = useState(false)
  const [loadError, setLoadError] = useState<string | null>(null)
  const [feed, setFeed] = useState<Feed | null>(null)
  const [folders, setFolders] = useState<Folder[]>([])

  const [title, setTitle] = useState('')
  const [folderId, setFolderId] = useState<number | null>(null)
  const [alwaysFullText, setAlwaysFullText] = useState(false)
  const [titleError, setTitleError] = useState<string | null>(null)

  const [saving, setSaving] = useState(false)
  const [deleting, setDeleting] = useState(false)
  const [confirmDelete, setConfirmDelete] = useState(false)
  const [refreshing, setRefreshing] = useState(false)
  const [actionError, setActionError] = useState<string | null>(null)

  const loadSeqRef = useRef(0)
  const titleInputRef = useRef<HTMLInputElement>(null)
  const confirmDeleteRef = useRef<HTMLDivElement>(null)

  useEffect(() => {
    if (confirmDelete) {
      confirmDeleteRef.current?.scrollIntoView({ behavior: 'smooth', block: 'nearest' })
    }
  }, [confirmDelete])

  useEffect(() => {
    if (editFeedId === null) {
      loadSeqRef.current += 1
      return
    }

    const seq = ++loadSeqRef.current
    setLoading(true)
    setLoadError(null)
    setFeed(null)
    setTitleError(null)
    setSaving(false)
    setDeleting(false)
    setConfirmDelete(false)
    setRefreshing(false)
    setActionError(null)

    void call(verso.feeds.list())
      .then((res) => {
        if (seq !== loadSeqRef.current) return
        const found = res.feeds.find((f) => f.id === editFeedId) ?? null
        setFolders(res.folders)
        if (!found) {
          setLoadError('找不到这个订阅源，可能已被删除。')
          return
        }
        setFeed(found)
        setTitle(found.title)
        setFolderId(found.folderId)
        setAlwaysFullText(found.alwaysFullText)
      })
      .catch((err) => {
        if (seq !== loadSeqRef.current) return
        setLoadError(errorMessage(err))
      })
      .finally(() => {
        if (seq === loadSeqRef.current) setLoading(false)
      })
  }, [editFeedId])

  useVersoEvent('feeds:refresh-done', (payload) => {
    if (!refreshing || !open || editFeedId === null) return
    setRefreshing(false)

    const targetId = editFeedId
    const seq = loadSeqRef.current
    const failedItem = payload.failed.find((item) => item.feedId === targetId)

    void call(verso.feeds.list())
      .then((res) => {
        if (seq !== loadSeqRef.current) return
        const latest = res.feeds.find((f) => f.id === targetId)
        if (latest) setFeed(latest)
        setFolders(res.folders)
      })
      .catch(() => {
        // 刷新列表失败时保留当前展示
      })

    useUi.getState().invalidate()
    if (!failedItem) {
      toast('已刷新订阅')
    }
  })

  const handleOpenChange = (nextOpen: boolean): void => {
    if (!nextOpen && (saving || deleting)) return
    if (!nextOpen) setEditFeedId(null)
  }

  const handleRefresh = async (): Promise<void> => {
    if (!feed || refreshing || saving || deleting) return
    setRefreshing(true)
    setActionError(null)
    try {
      await call(verso.feeds.refresh(feed.id))
    } catch (err) {
      setRefreshing(false)
      setActionError(errorMessage(err))
    }
  }

  const handleSave = async (): Promise<void> => {
    if (!feed || saving || deleting) return
    const trimmed = title.trim()
    if (!trimmed) {
      setTitleError('订阅名称不能为空。')
      titleInputRef.current?.focus()
      return
    }

    setSaving(true)
    setTitleError(null)
    setActionError(null)
    try {
      await call(
        verso.feeds.update(feed.id, {
          title: trimmed,
          folderId,
          alwaysFullText
        })
      )
      useUi.getState().invalidate()
      setEditFeedId(null)
    } catch (err) {
      setActionError(errorMessage(err))
    } finally {
      setSaving(false)
    }
  }

  const handleDelete = async (): Promise<void> => {
    if (!feed || deleting || saving) return
    setDeleting(true)
    setActionError(null)
    try {
      await call(verso.feeds.remove(feed.id))
      setEditFeedId(null)
      const ui = useUi.getState()
      if (ui.scope.type === 'feed' && ui.scope.id === feed.id) ui.setScope({ type: 'all' })
      ui.invalidate()
      toast(`已取消订阅 ${feed.title}`)
    } catch (err) {
      setActionError(errorMessage(err))
      setDeleting(false)
    }
  }

  const busy = saving || deleting

  const footer = feed ? (
    <div className="flex w-full items-center justify-between gap-2">
      <Button
        variant="ghost"
        className="h-9 px-3 text-danger hover:bg-danger-soft"
        disabled={busy || confirmDelete}
        onClick={() => {
          setConfirmDelete(true)
          setActionError(null)
        }}
      >
        取消订阅
      </Button>
      <div className="flex items-center gap-2">
        <Button variant="secondary" className="h-9 px-4" disabled={busy} onClick={() => handleOpenChange(false)}>
          取消
        </Button>
        <Button
          variant="primary"
          className="h-9 px-4"
          loading={saving}
          disabled={busy || !title.trim()}
          onClick={() => void handleSave()}
        >
          {saving ? '保存中…' : '保存'}
        </Button>
      </div>
    </div>
  ) : (
    <Button variant="secondary" className="h-9 px-4" onClick={() => handleOpenChange(false)}>
      关闭
    </Button>
  )

  return (
    <Dialog open={open} onOpenChange={handleOpenChange} title="编辑订阅" width={560} footer={footer}>
      {loading ? (
        <div className="flex items-center justify-center gap-2 py-10 text-sm text-muted">
          <Spinner size={16} />
          <span>正在加载订阅信息…</span>
        </div>
      ) : loadError ? (
        <div role="alert" className="rounded-[10px] bg-danger-soft px-3.5 py-3 text-[13px] leading-5 text-danger">
          {loadError}
        </div>
      ) : feed ? (
        <div className="flex flex-col gap-[18px]">
          {feed.lastError && (
            <div
              role="alert"
              className="flex items-start justify-between gap-3 rounded-[10px] bg-danger-soft px-3.5 py-3 text-[13px] leading-5"
            >
              <div className="min-w-0 flex-1">
                <div className="font-semibold text-ink">最近一次刷新失败</div>
                <div className="mt-0.5 break-words text-danger">{feed.lastError.message}</div>
              </div>
              <Button
                variant="secondary"
                size="sm"
                loading={refreshing}
                disabled={busy}
                icon={!refreshing ? <RefreshCw size={12} /> : undefined}
                onClick={() => void handleRefresh()}
              >
                {refreshing ? '刷新中…' : '立即刷新'}
              </Button>
            </div>
          )}

          <div className="flex items-center gap-3 rounded-[10px] border border-line bg-list px-3.5 py-3">
            <FeedAvatar title={title || feed.title} iconUrl={feed.iconUrl} />
            <div className="min-w-0 flex-1">
              <div className="truncate text-sm font-semibold text-ink">{title.trim() || feed.title}</div>
              <div className="mt-0.5 truncate text-xs text-faint">
                {feed.lastFetchedAt !== null ? `上次更新：${relativeTime(feed.lastFetchedAt)}` : '尚未抓取'}
              </div>
            </div>
          </div>

          <div className="grid grid-cols-2 gap-3">
            <Field label="名称" htmlFor="edit-feed-name" error={titleError}>
              <TextInput
                id="edit-feed-name"
                ref={titleInputRef}
                type="text"
                value={title}
                disabled={busy}
                onChange={(e) => {
                  setTitle(e.target.value)
                  if (titleError) setTitleError(null)
                }}
                onKeyDown={(e) => {
                  if (e.nativeEvent.isComposing) return
                  if (e.key === 'Enter' && !busy) {
                    e.preventDefault()
                    void handleSave()
                  }
                }}
              />
            </Field>

            <Field label="文件夹" htmlFor="edit-feed-folder">
              <FolderPicker
                id="edit-feed-folder"
                folders={folders}
                value={folderId}
                disabled={busy}
                onChange={setFolderId}
                onFolderCreated={(folder) => setFolders((prev) => [...prev, folder])}
              />
            </Field>
          </div>

          <Field label="订阅地址" htmlFor="edit-feed-url">
            <TextInput
              id="edit-feed-url"
              type="url"
              value={feed.feedUrl}
              readOnly
              className="bg-side font-mono text-xs text-muted"
            />
          </Field>

          <div className="flex items-center justify-between gap-4 rounded-[10px] border border-line bg-list px-3.5 py-3">
            <label htmlFor="edit-feed-fulltext" className="min-w-0 flex-1 cursor-pointer text-[13px] leading-5">
              <span className="block font-semibold text-ink">总是抓取全文</span>
              <span className="text-xs text-muted">开启后，Verso 会从原网页抓取新文章的正文，方便完整阅读和翻译。</span>
            </label>
            <Switch
              id="edit-feed-fulltext"
              checked={alwaysFullText}
              disabled={busy}
              onCheckedChange={setAlwaysFullText}
            />
          </div>

          {confirmDelete && (
            <div ref={confirmDeleteRef} role="alert" className="rounded-[10px] bg-danger-soft px-3.5 py-3 text-[13px] leading-5">
              <div className="font-semibold text-danger">确定要取消订阅「{feed.title}」吗？</div>
              <div className="mt-0.5 text-muted">该源下的本地文章与译文缓存也会一并删除，无法恢复。</div>
              <div className="mt-3 flex items-center justify-end gap-2">
                <Button
                  variant="secondary"
                  size="sm"
                  disabled={deleting}
                  onClick={() => setConfirmDelete(false)}
                >
                  保留
                </Button>
                <Button
                  variant="danger"
                  size="sm"
                  loading={deleting}
                  onClick={() => void handleDelete()}
                >
                  {deleting ? '正在取消订阅…' : '取消订阅'}
                </Button>
              </div>
            </div>
          )}

          {actionError && (
            <div role="alert" className="rounded-[10px] bg-danger-soft px-3.5 py-3 text-[13px] leading-5 text-danger">
              {actionError}
            </div>
          )}
        </div>
      ) : null}
    </Dialog>
  )
}
