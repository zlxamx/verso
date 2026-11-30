// 文章列表：范围标题、只看未读、全部标为已读（可撤销）、虚拟滚动 + 无限加载（设计稿 docs/design/Main.dc.html 中栏）

import { useVirtualizer } from '@tanstack/react-virtual'
import { CheckCheck, CircleDot, Inbox, Languages } from 'lucide-react'
import { useCallback, useEffect, useRef, useState } from 'react'
import type { ArticleListItem, Scope } from '@shared/api'
import { cx, IconButton, Spinner } from '../../components/ui'
import { call, errorMessage, verso } from '../../lib/api'
import { relativeTime } from '../../lib/format'
import { useFeeds } from '../../stores/feeds'
import { toast, useUi } from '../../stores/ui'
import { EpisodeCover } from '../player'

function scopeTitle(scope: Scope): string {
  const { feeds, folders } = useFeeds.getState()
  switch (scope.type) {
    case 'all':
      return '全部'
    case 'unread':
      return '未读'
    case 'starred':
      return '星标'
    case 'folder':
      return folders.find((f) => f.id === scope.id)?.name ?? '文件夹'
    case 'feed':
      return feeds.find((f) => f.id === scope.id)?.title ?? '订阅'
  }
}

function scopeUnread(scope: Scope): number {
  const { counts } = useFeeds.getState()
  if (scope.type === 'feed') return counts.byFeed[scope.id] ?? 0
  if (scope.type === 'folder') return counts.byFolder[scope.id] ?? 0
  if (scope.type === 'starred') return counts.starred
  return counts.unread
}

function Row({ item, active, showFeed, onOpen }: { item: ArticleListItem; active: boolean; showFeed: boolean; onOpen(): void }): React.JSX.Element {
  const feed = useFeeds((s) => s.feeds.find((f) => f.id === item.feedId))
  const badge = item.translationState === 'done' ? '已翻译' : item.translationState === 'partial' ? '部分已译' : null
  return (
    <div
      role="button"
      tabIndex={0}
      aria-current={active ? 'true' : undefined}
      onClick={onOpen}
      onKeyDown={(e) => {
        if (e.key === 'Enter' || e.key === ' ') {
          e.preventDefault()
          onOpen()
        }
      }}
      className={cx('flex cursor-default gap-3 rounded-[10px] p-3 outline-none', active ? 'bg-sel' : 'hover:bg-sel/40')}
    >
      {item.audio && (
        <EpisodeCover episode={{ articleId: item.id, title: item.title, feedTitle: feed?.title ?? '', audio: item.audio }} />
      )}
      <span aria-hidden className={cx('mt-[7px] size-[7px] shrink-0 rounded-full', item.isRead ? 'bg-transparent' : 'bg-accent')} />
      <div className="min-w-0 flex-1">
        <div className={cx('text-sm font-semibold leading-5', item.isRead ? 'text-muted' : 'text-ink')}>{item.title}</div>
        {item.titleZh && <div className="mt-0.5 text-[13px] leading-[19px] text-zh">{item.titleZh}</div>}
        {item.snippet && !item.audio && <div className="mt-1 line-clamp-2 text-[13px] leading-[19px] text-muted">{item.snippet}</div>}
        <div className="mt-1.5 flex items-center gap-2 text-xs text-faint">
          {showFeed && feed && <span className="max-w-[140px] truncate">{feed.title}</span>}
          <span>{relativeTime(item.publishedAt)}</span>
          {item.isStarred && <span aria-label="已加星标">★</span>}
          {badge && (
            <span className="inline-flex items-center gap-[3px]">
              <Languages size={12} aria-hidden />
              {badge}
            </span>
          )}
        </div>
      </div>
    </div>
  )
}

export function ArticleList(): React.JSX.Element {
  const scope = useUi((s) => s.scope)
  const unreadOnly = useUi((s) => s.unreadOnly)
  const dataVersion = useUi((s) => s.dataVersion)
  const selected = useUi((s) => s.selectedArticleId)
  const patches = useUi((s) => s.patches)
  useFeeds((s) => s.counts) // 计数变化时刷新标题

  const [items, setItems] = useState<ArticleListItem[]>([])
  const [cursor, setCursor] = useState<string | null>(null)
  const [loading, setLoading] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const reqId = useRef(0)
  /** 上一次加载用的范围 + 筛选；没变时重新加载不会把已读的文章清出列表 */
  const loadedKey = useRef('')
  const parentRef = useRef<HTMLDivElement>(null)

  const effectiveUnreadOnly = unreadOnly && scope.type !== 'unread' && scope.type !== 'starred'

  const load = useCallback(
    async (after: string | null) => {
      const id = ++reqId.current
      setLoading(true)
      try {
        const key = JSON.stringify([scope, effectiveUnreadOnly])
        const page = await call(verso.articles.list({ scope, unreadOnly: effectiveUnreadOnly, cursor: after ?? undefined }))
        if (id !== reqId.current) return
        const sameView = key === loadedKey.current
        loadedKey.current = key
        setItems((prev) => {
          if (after) return [...prev, ...page.items]
          if (!sameView || !effectiveUnreadOnly) return page.items
          // 同一个视图里刷新：刚标为已读的文章不在新结果里，但继续留在原位（变成已读样式），切换视图时才移除
          const fresh = new Set(page.items.map((it) => it.id))
          const kept = prev.filter((it) => !fresh.has(it.id)).map((it) => ({ ...it, isRead: true }))
          return [...page.items, ...kept].sort((a, b) => b.publishedAt - a.publishedAt || b.id - a.id)
        })
        setCursor(page.nextCursor)
        setError(null)
      } catch (e) {
        if (id === reqId.current) setError(errorMessage(e))
      } finally {
        if (id === reqId.current) setLoading(false)
      }
    },
    [scope, effectiveUnreadOnly]
  )

  // 范围、筛选、数据版本变化时从头加载
  useEffect(() => {
    void load(null)
  }, [load, dataVersion])

  useEffect(() => {
    parentRef.current?.scrollTo({ top: 0 })
  }, [scope, effectiveUnreadOnly])

  const rows = items.map((it) => (patches[it.id] ? { ...it, ...patches[it.id] } : it))

  const virtualizer = useVirtualizer({
    count: rows.length,
    getScrollElement: () => parentRef.current,
    estimateSize: () => 104,
    overscan: 8,
    getItemKey: (i) => rows[i]?.id ?? i
  })

  const virtualItems = virtualizer.getVirtualItems()
  const last = virtualItems[virtualItems.length - 1]
  useEffect(() => {
    if (last && last.index >= rows.length - 10 && cursor && !loading) void load(cursor)
  }, [last, rows.length, cursor, loading, load])

  const open = (it: ArticleListItem): void => useUi.getState().selectArticle(it.id)

  const markAll = (): void => {
    const ids = rows.filter((it) => !it.isRead).map((it) => it.id)
    const setRead = (read: boolean): void => {
      const ui = useUi.getState()
      for (const id of ids) ui.patchArticle(id, { isRead: read })
      ui.bumpCounts()
    }
    void call(verso.articles.markAllRead(scope)).then(
      (r) => {
        // 只把列表里的文章就地变成已读，不重新加载，文章留在原位
        setRead(true)
        toast(r.count ? `已标为已读（${r.count} 篇）` : '没有未读的文章', {
          action: r.count
            ? {
                label: '撤销',
                run: () => void call(verso.articles.undo(r.undoToken)).then(() => setRead(false))
              }
            : undefined,
          duration: 10000
        })
      },
      (e: unknown) => toast(errorMessage(e))
    )
  }

  const unread = scopeUnread(scope)
  const showFeed = scope.type !== 'feed'

  return (
    <section aria-label="文章列表" className="flex w-[340px] shrink-0 flex-col border-r border-line bg-list">
      <header className="drag flex h-[52px] shrink-0 items-center justify-between pl-5 pr-2.5">
        <div className="min-w-0">
          <h2 className="m-0 truncate text-[15px] font-semibold">{scopeTitle(scope)}</h2>
          <div className="mt-px text-xs text-faint">{scope.type === 'starred' ? `${unread} 篇星标` : `${unread} 篇未读`}</div>
        </div>
        <div className="flex gap-2">
          {scope.type !== 'unread' && scope.type !== 'starred' && (
            <IconButton label="只看未读" aria-pressed={unreadOnly} active={unreadOnly} onClick={() => useUi.getState().setUnreadOnly(!unreadOnly)}>
              <CircleDot size={16} />
            </IconButton>
          )}
          <IconButton label="全部标为已读（可撤销）" onClick={markAll}>
            <CheckCheck size={16} />
          </IconButton>
        </div>
      </header>

      <div ref={parentRef} className="min-h-0 flex-1 overflow-y-auto px-2 pb-2">
        {error ? (
          <div className="p-6 text-center text-[13px] text-danger">{error}</div>
        ) : !rows.length && !loading ? (
          <div className="flex h-full flex-col items-center justify-center gap-2 text-[13px] text-faint">
            <Inbox size={28} aria-hidden />
            {effectiveUnreadOnly ? '没有未读文章了' : '暂无文章'}
          </div>
        ) : (
          <div style={{ height: virtualizer.getTotalSize(), position: 'relative' }}>
            {virtualItems.map((v) => {
              const it = rows[v.index]!
              return (
                <div key={it.id} data-index={v.index} ref={virtualizer.measureElement} className="absolute left-0 right-0 pb-0.5" style={{ transform: `translateY(${v.start}px)` }}>
                  <Row item={it} active={it.id === selected} showFeed={showFeed} onOpen={() => open(it)} />
                </div>
              )
            })}
          </div>
        )}
        {loading && (
          <div className="flex justify-center p-3 text-faint">
            <Spinner />
          </div>
        )}
      </div>
    </section>
  )
}
