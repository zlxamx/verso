// 侧栏：智能视图、文件夹与订阅树、刷新、角落播放器、设置入口（设计稿 docs/design/Sidebar.dc.html）

import * as CM from '@radix-ui/react-context-menu'
import { ChevronDown, ChevronRight, CircleDot, FolderPlus, Inbox, Plus, RefreshCw, SlidersHorizontal, Star, XCircle } from 'lucide-react'
import { useEffect, useRef, useState, type ReactNode } from 'react'
import type { Feed, Folder, Scope } from '@shared/api'
import { FeedIcon } from '../../components/FeedIcon'
import { Button, cx, IconButton } from '../../components/ui'
import { call, errorMessage, useVersoEvent, verso } from '../../lib/api'
import { useFeeds } from '../../stores/feeds'
import { toast, useUi } from '../../stores/ui'
import { CornerPlayer } from '../player'

const sameScope = (a: Scope, b: Scope): boolean => a.type === b.type && ('id' in a ? a.id : 0) === ('id' in b ? b.id : 0)

function useCollapsed(): [Set<number>, (id: number) => void] {
  const [set, setSet] = useState<Set<number>>(() => {
    try {
      return new Set(JSON.parse(localStorage.getItem('verso.collapsed') ?? '[]') as number[])
    } catch {
      return new Set()
    }
  })
  const toggle = (id: number): void => {
    setSet((prev) => {
      const next = new Set(prev)
      if (next.has(id)) next.delete(id)
      else next.add(id)
      try {
        localStorage.setItem('verso.collapsed', JSON.stringify([...next]))
      } catch {
        /* 忽略 */
      }
      return next
    })
  }
  return [set, toggle]
}

const MENU = 'min-w-[180px] rounded-[10px] border border-line bg-bg p-1.5 text-[13px] text-ink shadow-[0_12px_32px_rgba(0,0,0,.16)] z-50'
const ITEM = 'flex h-8 cursor-default items-center rounded-md px-2.5 outline-none data-[highlighted]:bg-sel'

function MenuItem({ children, onSelect, danger }: { children: ReactNode; onSelect(): void; danger?: boolean }): React.JSX.Element {
  return (
    <CM.Item className={cx(ITEM, danger && 'text-danger')} onSelect={onSelect}>
      {children}
    </CM.Item>
  )
}

function InlineRename({ initial, onDone }: { initial: string; onDone(name: string | null): void }): React.JSX.Element {
  const ref = useRef<HTMLInputElement>(null)
  useEffect(() => ref.current?.select(), [])
  return (
    <input
      ref={ref}
      defaultValue={initial}
      aria-label="文件夹名称"
      className="h-6 min-w-0 flex-1 rounded border border-accent bg-field px-1.5 text-xs text-ink outline-none"
      onKeyDown={(e) => {
        if (e.key === 'Enter') onDone(e.currentTarget.value.trim() || null)
        if (e.key === 'Escape') onDone(null)
      }}
      onBlur={(e) => onDone(e.currentTarget.value.trim() || null)}
    />
  )
}

export function Sidebar(): React.JSX.Element {
  const { folders, feeds, counts, loaded } = useFeeds()
  const scope = useUi((s) => s.scope)
  const setScope = useUi((s) => s.setScope)
  const invalidate = useUi((s) => s.invalidate)
  const [collapsed, toggleCollapsed] = useCollapsed()
  const [refreshing, setRefreshing] = useState<{ done: number; total: number } | null>(null)
  const [renaming, setRenaming] = useState<number | 'new' | null>(null)
  const [dropTarget, setDropTarget] = useState<number | 'root' | null>(null)

  useVersoEvent('feeds:refresh-progress', (p) => setRefreshing(p.done < p.total ? p : null))
  useVersoEvent('feeds:refresh-done', (p) => {
    setRefreshing(null)
    invalidate()
    if (p.failed.length) toast(`${p.failed.length} 个订阅源刷新失败，已在侧栏标出`)
  })

  const refreshAll = (): void => {
    setRefreshing({ done: 0, total: feeds.length })
    void call(verso.feeds.refresh()).catch((e: unknown) => {
      setRefreshing(null)
      toast(errorMessage(e))
    })
  }

  const run = (p: Promise<unknown>, done?: string): void => {
    void p.then(
      () => {
        invalidate()
        if (done) toast(done)
      },
      (e: unknown) => toast(errorMessage(e))
    )
  }

  const markScopeRead = (s: Scope): void => {
    void call(verso.articles.markAllRead(s)).then(
      (r) => {
        invalidate()
        toast(`已标为已读（${r.count} 篇）`, { action: { label: '撤销', run: () => run(call(verso.articles.undo(r.undoToken))) }, duration: 10000 })
      },
      (e: unknown) => toast(errorMessage(e))
    )
  }

  const finishRename = (folder: Folder | null, name: string | null): void => {
    setRenaming(null)
    if (!name) return
    if (folder) run(call(verso.folders.rename(folder.id, name)))
    else run(call(verso.folders.create(name)))
  }

  const moveFeed = (feedId: number, folderId: number | null): void => {
    const feed = feeds.find((f) => f.id === feedId)
    if (!feed || feed.folderId === folderId) return
    run(call(verso.feeds.update(feedId, { folderId })))
  }

  const dropProps = (target: number | 'root'): React.HTMLAttributes<HTMLElement> => ({
    onDragOver: (e) => {
      if (e.dataTransfer.types.includes('text/verso-feed')) {
        e.preventDefault()
        setDropTarget(target)
      }
    },
    onDragLeave: () => setDropTarget((t) => (t === target ? null : t)),
    onDrop: (e) => {
      e.preventDefault()
      setDropTarget(null)
      const id = Number(e.dataTransfer.getData('text/verso-feed'))
      if (id) moveFeed(id, target === 'root' ? null : target)
    }
  })

  const smart: Array<{ scope: Scope; label: string; icon: ReactNode; count?: number }> = [
    { scope: { type: 'all' }, label: '全部', icon: <Inbox size={15} /> },
    { scope: { type: 'unread' }, label: '未读', icon: <CircleDot size={15} />, count: counts.unread },
    { scope: { type: 'starred' }, label: '星标', icon: <Star size={15} />, count: counts.starred }
  ]

  const feedRow = (f: Feed, indent: boolean): React.JSX.Element => {
    const active = sameScope(scope, { type: 'feed', id: f.id })
    const unread = counts.byFeed[f.id] ?? f.unread
    return (
      <CM.Root key={f.id}>
        <CM.Trigger asChild>
          <button
            type="button"
            draggable
            onDragStart={(e) => {
              e.dataTransfer.setData('text/verso-feed', String(f.id))
              e.dataTransfer.effectAllowed = 'move'
            }}
            onClick={() => setScope({ type: 'feed', id: f.id })}
            aria-current={active ? 'page' : undefined}
            title={f.lastError ? `刷新失败：${f.lastError.message}` : f.title}
            className={cx(
              'flex h-[26px] w-full items-center gap-2.5 rounded-lg pr-2.5 text-left text-[13px] font-medium',
              indent ? 'pl-[30px]' : 'pl-2.5',
              active ? 'bg-sel' : 'hover:bg-sel/50'
            )}
          >
            <FeedIcon title={f.title} iconUrl={f.iconUrl} />
            <span className="flex min-w-0 flex-1 items-center">
              <span className={cx('truncate', f.lastError && 'text-danger')}>{f.title}</span>
              {f.lastError && (
                <XCircle
                  size={14}
                  aria-label="刷新失败"
                  className="ml-1 shrink-0 fill-current text-danger [&_path]:stroke-side"
                />
              )}
            </span>
            {unread > 0 && <span className="text-[10px] tabular-nums text-faint">{unread}</span>}
          </button>
        </CM.Trigger>
        <CM.Portal>
          <CM.Content className={MENU}>
            <MenuItem onSelect={() => useUi.getState().setEditFeedId(f.id)}>编辑订阅…</MenuItem>
            <MenuItem onSelect={() => run(call(verso.feeds.refresh(f.id)))}>刷新</MenuItem>
            <MenuItem onSelect={() => markScopeRead({ type: 'feed', id: f.id })}>全部标为已读</MenuItem>
            {f.siteUrl && <MenuItem onSelect={() => void verso.app.openExternal(f.siteUrl!)}>打开网站</MenuItem>}
          </CM.Content>
        </CM.Portal>
      </CM.Root>
    )
  }

  const folderBlock = (folder: Folder): React.JSX.Element => {
    const isCollapsed = collapsed.has(folder.id)
    const active = sameScope(scope, { type: 'folder', id: folder.id })
    const children = feeds.filter((f) => f.folderId === folder.id)
    const unread = counts.byFolder[folder.id] ?? folder.unread
    return (
      <div key={folder.id} className="flex flex-col gap-px">
        <CM.Root>
          <CM.Trigger asChild>
            <div
              {...dropProps(folder.id)}
              className={cx('flex h-[26px] items-center rounded-lg pl-1 pr-2.5', active && 'bg-sel', dropTarget === folder.id && 'ring-2 ring-accent')}
            >
              <button
                type="button"
                aria-label={`${isCollapsed ? '展开' : '折叠'} ${folder.name}`}
                aria-expanded={!isCollapsed}
                onClick={() => toggleCollapsed(folder.id)}
                className="flex size-[22px] items-center justify-center rounded-md text-faint hover:bg-sel/60"
              >
                {isCollapsed ? <ChevronRight size={13} /> : <ChevronDown size={13} />}
              </button>
              {renaming === folder.id ? (
                <InlineRename initial={folder.name} onDone={(n) => finishRename(folder, n)} />
              ) : (
                <button
                  type="button"
                  onClick={() => setScope({ type: 'folder', id: folder.id })}
                  aria-current={active ? 'page' : undefined}
                  className="flex min-w-0 flex-1 items-center justify-between pl-0.5 text-left text-[13px] font-medium text-ink"
                >
                  <span className="truncate">{folder.name}</span>
                  {isCollapsed && unread > 0 && <span className="text-[10px] font-normal tabular-nums text-faint">{unread}</span>}
                </button>
              )}
            </div>
          </CM.Trigger>
          <CM.Portal>
            <CM.Content className={MENU}>
              <MenuItem onSelect={() => markScopeRead({ type: 'folder', id: folder.id })}>全部标为已读</MenuItem>
              <MenuItem onSelect={() => setRenaming(folder.id)}>重命名</MenuItem>
              <MenuItem danger onSelect={() => run(call(verso.folders.remove(folder.id)), `已删除文件夹「${folder.name}」，里面的订阅已移出`)}>
                删除文件夹
              </MenuItem>
            </CM.Content>
          </CM.Portal>
        </CM.Root>
        {!isCollapsed && children.map((f) => feedRow(f, true))}
      </div>
    )
  }

  const loose = feeds.filter((f) => f.folderId === null)

  return (
    <nav aria-label="订阅" className="flex w-64 shrink-0 flex-col border-r border-line bg-side">
      <div className="drag flex h-[52px] shrink-0 items-center justify-end gap-0.5 pl-20 pr-2.5">
        <IconButton label={refreshing ? `正在刷新 ${refreshing.done}/${refreshing.total}` : '刷新全部订阅'} onClick={refreshAll} disabled={!!refreshing || !feeds.length}>
          <RefreshCw size={16} className={cx(refreshing && 'animate-spin')} />
        </IconButton>
        <IconButton label="添加订阅" onClick={() => useUi.getState().setAddFeedOpen(true)}>
          <Plus size={16} />
        </IconButton>
      </div>

      <div className="flex flex-col gap-px px-2 pb-2 pt-1">
        {smart.map((s) => {
          const active = sameScope(scope, s.scope)
          return (
            <button
              key={s.label}
              type="button"
              onClick={() => setScope(s.scope)}
              aria-current={active ? 'page' : undefined}
              className={cx('flex h-8 items-center gap-2.5 rounded-lg px-2.5 text-left text-[13px] font-medium', active ? 'bg-sel' : 'hover:bg-sel/50')}
            >
              <span className="text-muted" aria-hidden>
                {s.icon}
              </span>
              <span className="flex-1">{s.label}</span>
              {!!s.count && <span className="text-[10px] tabular-nums text-faint">{s.count}</span>}
            </button>
          )
        })}
      </div>

      <div className="min-h-0 flex-1 overflow-y-auto px-2 pb-2">
        <div {...dropProps('root')} className={cx('flex h-7 items-center justify-between rounded-lg pl-2.5 pr-1', dropTarget === 'root' && 'ring-2 ring-accent')}>
          <span className="text-xs font-semibold text-faint">订阅</span>
          <IconButton label="新建文件夹" className="size-6" onClick={() => setRenaming('new')}>
            <FolderPlus size={14} />
          </IconButton>
        </div>
        {renaming === 'new' && (
          <div className="flex h-8 items-center px-2.5">
            <InlineRename initial="新建文件夹" onDone={(n) => finishRename(null, n)} />
          </div>
        )}

        {loaded && !feeds.length ? (
          <div className="mt-6 flex flex-col items-center gap-3 px-4 text-center text-[13px] text-faint">
            <p className="m-0">还没有订阅。添加一个网站，或者导入其他阅读器的 OPML。</p>
            <Button variant="primary" icon={<Plus size={14} />} onClick={() => useUi.getState().setAddFeedOpen(true)}>
              添加订阅
            </Button>
            <Button onClick={() => useUi.getState().openSettings('subscriptions')}>导入 OPML</Button>
          </div>
        ) : (
          <div className="flex flex-col gap-2.5">
            {folders.map(folderBlock)}
            {loose.length > 0 && <div className="flex flex-col gap-px">{loose.map((f) => feedRow(f, false))}</div>}
          </div>
        )}
      </div>

      <CornerPlayer />

      <div className="flex h-12 shrink-0 items-center border-t border-line px-2">
        <button
          type="button"
          onClick={() => useUi.getState().openSettings()}
          className="flex h-8 items-center gap-2.5 rounded-lg px-2.5 text-[13px] text-muted hover:bg-sel/50 hover:text-ink"
        >
          <SlidersHorizontal size={15} aria-hidden />
          设置
        </button>
      </div>
    </nav>
  )
}
