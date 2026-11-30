// 侧栏：智能视图、文件夹与订阅树、右键菜单体系、角落播放器、设置入口（对齐 Folo subscription-column）

import * as CM from '@radix-ui/react-context-menu'
import {
  Check,
  ChevronRight,
  CircleDot,
  FolderPlus,
  Inbox,
  PanelLeftClose,
  Plus,
  SlidersHorizontal,
  Star,
  XCircle
} from 'lucide-react'
import { useEffect, useRef, useState, type ReactNode } from 'react'
import type { Feed, Folder, Scope } from '@shared/api'
import { FeedIcon } from '../../components/FeedIcon'
import { Button, cx, Dialog, IconButton, MENU_CLS, MENU_ITEM_CLS, MENU_SEP_CLS, MenuKbd, TextInput } from '../../components/ui'
import { call, errorMessage, verso } from '../../lib/api'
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

function MenuItem({
  children,
  onSelect,
  danger,
  disabled,
  shortcut
}: {
  children: ReactNode
  onSelect(): void
  danger?: boolean
  disabled?: boolean
  shortcut?: string
}): React.JSX.Element {
  return (
    <CM.Item disabled={disabled} className={cx(MENU_ITEM_CLS, danger && 'text-danger')} onSelect={onSelect}>
      <span className="flex items-center gap-2 truncate">{children}</span>
      {shortcut && <MenuKbd>{shortcut}</MenuKbd>}
    </CM.Item>
  )
}

function UnreadBadge({ count }: { count?: number }): React.JSX.Element | null {
  const showNumber = useUi((s) => s.prefs.sidebarShowUnreadCount)
  if (!count || count <= 0) return null
  if (!showNumber) {
    return <span aria-label={`${count} 篇未读`} className="size-1.5 shrink-0 rounded-full bg-faint/70" />
  }
  return <span className="text-[10px] font-normal tabular-nums text-faint">{count}</span>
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

export function Sidebar({ width = 256 }: { width?: number }): React.JSX.Element {
  const { folders, feeds, counts, loaded } = useFeeds()
  const scope = useUi((s) => s.scope)
  const setScope = useUi((s) => s.setScope)
  const invalidate = useUi((s) => s.invalidate)
  const hideRead = useUi((s) => s.prefs.hideReadFeeds && s.unreadOnly)

  const [collapsed, toggleCollapsed] = useCollapsed()
  const [renaming, setRenaming] = useState<number | 'new' | null>(null)
  const [dropTarget, setDropTarget] = useState<number | 'root' | null>(null)

  const [unsubFeed, setUnsubFeed] = useState<Feed | null>(null)
  const [ungroupFolder, setUngroupFolder] = useState<Folder | null>(null)
  const [newFolderForFeed, setNewFolderForFeed] = useState<{ feed: Feed; name: string } | null>(null)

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
        toast(r.count ? `已标为已读（${r.count} 篇）` : '没有未读的文章', {
          action: r.count ? { label: '撤销', run: () => run(call(verso.articles.undo(r.undoToken))) } : undefined,
          duration: 10000
        })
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

  const refreshFolder = (folderId: number): void => {
    const targetFeeds = feeds.filter((f) => f.folderId === folderId)
    if (!targetFeeds.length) return
    useUi.getState().setRefreshing({ done: 0, total: targetFeeds.length })
    for (const f of targetFeeds) {
      void call(verso.feeds.refresh(f.id)).catch((e: unknown) => toast(errorMessage(e)))
    }
  }

  const handleConfirmUnsubscribe = (): void => {
    if (!unsubFeed) return
    const target = unsubFeed
    setUnsubFeed(null)
    void call(verso.feeds.remove(target.id)).then(
      () => {
        if (sameScope(scope, { type: 'feed', id: target.id })) {
          setScope({ type: 'all' })
        }
        invalidate()
        toast(`已取消订阅 ${target.title}`)
      },
      (e: unknown) => toast(errorMessage(e))
    )
  }

  const handleConfirmUngroup = (): void => {
    if (!ungroupFolder) return
    const target = ungroupFolder
    setUngroupFolder(null)
    if (sameScope(scope, { type: 'folder', id: target.id })) {
      setScope({ type: 'all' })
    }
    run(call(verso.folders.remove(target.id)), `已解散文件夹「${target.name}」，里面的订阅已移至顶层`)
  }

  const handleCreateFolderAndMove = (): void => {
    if (!newFolderForFeed || !newFolderForFeed.name.trim()) return
    const { feed, name } = newFolderForFeed
    setNewFolderForFeed(null)
    void call(verso.folders.create(name.trim()))
      .then((folder) => call(verso.feeds.update(feed.id, { folderId: folder.id })).then(() => folder))
      .then(
        (folder) => {
          invalidate()
          toast(`已移入「${folder.name}」`)
        },
        (e: unknown) => toast(errorMessage(e))
      )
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

  const smart: Array<{ scope: Scope; label: string; icon: ReactNode; count?: number; canMarkRead?: boolean }> = [
    { scope: { type: 'all' }, label: '全部', icon: <Inbox size={15} className="text-muted" />, canMarkRead: true },
    { scope: { type: 'unread' }, label: '未读', icon: <CircleDot size={15} className="text-muted" />, count: counts.unread, canMarkRead: true },
    { scope: { type: 'starred' }, label: '星标', icon: <Star size={15} className="fill-amber-400 text-amber-400" />, count: counts.starred }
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
              'flex h-[26px] w-full items-center gap-2.5 rounded-lg pr-2.5 text-left text-[13px] font-medium transition-colors data-[state=open]:bg-sel',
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
            <UnreadBadge count={unread} />
          </button>
        </CM.Trigger>
        <CM.Portal>
          <CM.Content className={MENU_CLS}>
            <MenuItem disabled={unread <= 0} onSelect={() => markScopeRead({ type: 'feed', id: f.id })}>
              全部标为已读
            </MenuItem>
            <CM.Separator className={MENU_SEP_CLS} />
            <MenuItem onSelect={() => run(call(verso.feeds.refresh(f.id)))}>刷新</MenuItem>
            <MenuItem shortcut="E" onSelect={() => useUi.getState().setEditFeedId(f.id)}>
              编辑订阅…
            </MenuItem>

            <CM.Sub>
              <CM.SubTrigger className={MENU_ITEM_CLS}>
                <span>移动到文件夹</span>
                <ChevronRight size={13} className="text-faint" aria-hidden />
              </CM.SubTrigger>
              <CM.Portal>
                <CM.SubContent sideOffset={4} className={MENU_CLS}>
                  <CM.Item className={MENU_ITEM_CLS} onSelect={() => moveFeed(f.id, null)}>
                    <span>不放入文件夹</span>
                    {f.folderId === null && <Check size={13} className="text-accent" aria-hidden />}
                  </CM.Item>
                  {folders.length > 0 && <CM.Separator className={MENU_SEP_CLS} />}
                  {folders.map((folder) => (
                    <CM.Item key={folder.id} className={MENU_ITEM_CLS} onSelect={() => moveFeed(f.id, folder.id)}>
                      <span className="truncate">{folder.name}</span>
                      {f.folderId === folder.id && <Check size={13} className="shrink-0 text-accent" aria-hidden />}
                    </CM.Item>
                  ))}
                  <CM.Separator className={MENU_SEP_CLS} />
                  <CM.Item className={MENU_ITEM_CLS} onSelect={() => setNewFolderForFeed({ feed: f, name: '' })}>
                    <span>新建文件夹并移入…</span>
                  </CM.Item>
                </CM.SubContent>
              </CM.Portal>
            </CM.Sub>

            <CM.Separator className={MENU_SEP_CLS} />
            {f.siteUrl && <MenuItem onSelect={() => void verso.app.openExternal(f.siteUrl!)}>打开网站</MenuItem>}
            <MenuItem
              onSelect={() => {
                void navigator.clipboard.writeText(f.feedUrl).then(() => toast('已复制订阅源地址'))
              }}
            >
              复制订阅地址
            </MenuItem>
            <CM.Separator className={MENU_SEP_CLS} />
            <MenuItem danger onSelect={() => setUnsubFeed(f)}>
              取消订阅…
            </MenuItem>
          </CM.Content>
        </CM.Portal>
      </CM.Root>
    )
  }

  const folderBlock = (folder: Folder): React.JSX.Element | null => {
    const isCollapsed = collapsed.has(folder.id)
    const active = sameScope(scope, { type: 'folder', id: folder.id })
    const allChildren = feeds.filter((f) => f.folderId === folder.id)
    const visibleChildren = hideRead
      ? allChildren.filter((f) => (counts.byFeed[f.id] ?? f.unread) > 0 || sameScope(scope, { type: 'feed', id: f.id }))
      : allChildren
    const unread = counts.byFolder[folder.id] ?? folder.unread

    if (hideRead && visibleChildren.length === 0 && unread <= 0 && !active && renaming !== folder.id) {
      return null
    }

    return (
      <div key={folder.id} className="flex flex-col">
        <CM.Root>
          <CM.Trigger asChild>
            <div
              {...dropProps(folder.id)}
              onDoubleClick={() => renaming !== folder.id && toggleCollapsed(folder.id)}
              className={cx(
                'flex h-[26px] items-center rounded-lg pl-1 pr-2.5 transition-colors data-[state=open]:bg-sel',
                active ? 'bg-sel' : 'hover:bg-sel/50',
                dropTarget === folder.id && 'ring-2 ring-accent'
              )}
            >
              <button
                type="button"
                aria-label={`${isCollapsed ? '展开' : '折叠'} ${folder.name}`}
                aria-expanded={!isCollapsed}
                onClick={() => toggleCollapsed(folder.id)}
                className="flex size-[22px] items-center justify-center rounded-md text-faint hover:bg-sel/60"
              >
                <ChevronRight
                  size={13}
                  className={cx('transition-transform duration-150', !isCollapsed && 'rotate-90')}
                  aria-hidden
                />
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
                  {isCollapsed && <UnreadBadge count={unread} />}
                </button>
              )}
            </div>
          </CM.Trigger>
          <CM.Portal>
            <CM.Content className={MENU_CLS}>
              <MenuItem disabled={unread <= 0} onSelect={() => markScopeRead({ type: 'folder', id: folder.id })}>
                全部标为已读
              </MenuItem>
              <MenuItem disabled={allChildren.length === 0} onSelect={() => refreshFolder(folder.id)}>
                刷新此文件夹
              </MenuItem>
              <CM.Separator className={MENU_SEP_CLS} />
              <MenuItem onSelect={() => setRenaming(folder.id)}>重命名</MenuItem>
              <MenuItem danger onSelect={() => setUngroupFolder(folder)}>
                解散文件夹…
              </MenuItem>
            </CM.Content>
          </CM.Portal>
        </CM.Root>

        <div
          className={cx(
            'grid transition-[grid-template-rows,opacity] duration-200 ease-[cubic-bezier(0.16,1,0.3,1)]',
            isCollapsed ? 'grid-rows-[0fr] opacity-0' : 'grid-rows-[1fr] opacity-100'
          )}
        >
          <div className="overflow-hidden">
            {visibleChildren.length > 0 && (
              <div className="flex flex-col gap-px pt-px">{visibleChildren.map((f) => feedRow(f, true))}</div>
            )}
          </div>
        </div>
      </div>
    )
  }

  const allLoose = feeds.filter((f) => f.folderId === null)
  const loose = hideRead
    ? allLoose.filter((f) => (counts.byFeed[f.id] ?? f.unread) > 0 || sameScope(scope, { type: 'feed', id: f.id }))
    : allLoose

  return (
    <>
      <nav aria-label="订阅" style={{ width }} className="flex shrink-0 flex-col bg-side">
        <div className="drag flex h-[52px] shrink-0 items-center justify-end gap-0.5 pl-20 pr-2.5">
          <IconButton label="添加订阅" onClick={() => useUi.getState().setAddFeedOpen(true)}>
            <Plus size={16} />
          </IconButton>
          <IconButton label="收起侧栏（[）" onClick={() => useUi.getState().toggleSidebar()}>
            <PanelLeftClose size={16} />
          </IconButton>
        </div>

        <div className="flex flex-col gap-px px-2 pb-2 pt-0.5">
          {smart.map((s) => {
            const active = sameScope(scope, s.scope)
            const rowBtn = (
              <button
                key={s.label}
                type="button"
                onClick={() => setScope(s.scope)}
                aria-current={active ? 'page' : undefined}
                className={cx(
                  'flex h-8 w-full items-center gap-2.5 rounded-lg px-2.5 text-left text-[13px] font-medium transition-colors data-[state=open]:bg-sel',
                  active ? 'bg-sel' : 'hover:bg-sel/50'
                )}
              >
                <span aria-hidden>{s.icon}</span>
                <span className="flex-1">{s.label}</span>
                <UnreadBadge count={s.count} />
              </button>
            )
            if (!s.canMarkRead) return rowBtn
            return (
              <CM.Root key={s.label}>
                <CM.Trigger asChild>{rowBtn}</CM.Trigger>
                <CM.Portal>
                  <CM.Content className={MENU_CLS}>
                    <MenuItem disabled={counts.unread <= 0} onSelect={() => markScopeRead(s.scope)}>
                      全部标为已读
                    </MenuItem>
                  </CM.Content>
                </CM.Portal>
              </CM.Root>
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
            <div className="flex h-7 items-center px-2.5">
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
            <div className="flex flex-col gap-0.5">
              {folders.map(folderBlock)}
              {loose.map((f) => feedRow(f, false))}
            </div>
          )}
        </div>

        <CornerPlayer />

        <div className="flex h-10 shrink-0 items-center px-2 pb-1.5 pt-0.5">
          <button
            type="button"
            onClick={() => useUi.getState().openSettings()}
            className="flex h-8 w-full items-center gap-2.5 rounded-lg px-2.5 text-[13px] text-muted transition-colors hover:bg-sel/50 hover:text-ink"
          >
            <SlidersHorizontal size={15} aria-hidden />
            <span>设置</span>
          </button>
        </div>
      </nav>

      {/* 取消订阅二次确认弹窗 */}
      <Dialog
        open={unsubFeed !== null}
        onOpenChange={(o) => !o && setUnsubFeed(null)}
        title="取消订阅"
        width={420}
        footer={
          <>
            <Button onClick={() => setUnsubFeed(null)}>保留</Button>
            <Button variant="danger" onClick={handleConfirmUnsubscribe}>
              取消订阅
            </Button>
          </>
        }
      >
        <p className="m-0 text-[13px] leading-5 text-muted">
          确定要取消订阅「<span className="font-medium text-ink">{unsubFeed?.title}</span>」吗？该源下的本地文章与译文缓存也会一并删除。
        </p>
      </Dialog>

      {/* 解散文件夹确认弹窗 */}
      <Dialog
        open={ungroupFolder !== null}
        onOpenChange={(o) => !o && setUngroupFolder(null)}
        title="解散文件夹"
        width={420}
        footer={
          <>
            <Button onClick={() => setUngroupFolder(null)}>取消</Button>
            <Button variant="danger" onClick={handleConfirmUngroup}>
              解散文件夹
            </Button>
          </>
        }
      >
        <p className="m-0 text-[13px] leading-5 text-muted">
          确定要解散文件夹「<span className="font-medium text-ink">{ungroupFolder?.name}</span>」吗？里面的订阅源不会被删除，会自动移回顶层列表。
        </p>
      </Dialog>

      {/* 新建文件夹并移入订阅源 */}
      <Dialog
        open={newFolderForFeed !== null}
        onOpenChange={(o) => !o && setNewFolderForFeed(null)}
        title="新建文件夹"
        width={400}
        footer={
          <>
            <Button onClick={() => setNewFolderForFeed(null)}>取消</Button>
            <Button variant="primary" disabled={!newFolderForFeed?.name.trim()} onClick={handleCreateFolderAndMove}>
              创建并移入
            </Button>
          </>
        }
      >
        <div className="flex flex-col gap-2">
          <label htmlFor="ctx-new-folder" className="text-[13px] text-muted">
            将「{newFolderForFeed?.feed.title}」移入新建文件夹：
          </label>
          <TextInput
            id="ctx-new-folder"
            autoFocus
            placeholder="输入文件夹名称"
            value={newFolderForFeed?.name ?? ''}
            onChange={(e) => setNewFolderForFeed((prev) => (prev ? { ...prev, name: e.target.value } : null))}
            onKeyDown={(e) => {
              if (e.nativeEvent.isComposing) return
              if (e.key === 'Enter' && newFolderForFeed?.name.trim()) {
                e.preventDefault()
                handleCreateFolderAndMove()
              }
            }}
          />
        </div>
      </Dialog>
    </>
  )
}
