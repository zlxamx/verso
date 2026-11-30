// 文章列表：范围标题、只看未读、全部标为已读（可撤销）、虚拟滚动 + 无限加载（设计稿 docs/design/Main.dc.html 中栏）

import { useVirtualizer } from '@tanstack/react-virtual'
import { CheckCheck, Circle, CircleDot, Inbox, Languages, Star } from 'lucide-react'
import { useCallback, useEffect, useRef, useState } from 'react'
import type { ArticleListItem, Scope } from '@shared/api'
import { FeedIcon } from '../../components/FeedIcon'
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

function Row({ item, active, onOpen }: { item: ArticleListItem; active: boolean; onOpen(): void }): React.JSX.Element {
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
      className={cx('group relative flex cursor-default items-start gap-2 py-3.5 pl-5 pr-4 outline-none', active ? 'bg-sel' : 'hover:bg-sel/50')}
    >
      {!item.isRead && <span aria-hidden className="absolute left-2 top-5 size-2 rounded-full bg-accent" />}
      <FeedIcon title={feed?.title ?? ''} iconUrl={feed?.iconUrl ?? null} size={24} />
      <div className="min-w-0 flex-1">
        <div className="flex items-center gap-1 text-[10px] font-bold leading-4 text-faint">
          {feed && <span className="min-w-0 truncate">{feed.title}</span>}
          {feed && (
            <span aria-hidden className="shrink-0">
              ·
            </span>
          )}
          <span className="shrink-0">{relativeTime(item.publishedAt)}</span>
          {badge && (
            <span className="ml-1 inline-flex shrink-0 items-center gap-[3px]">
              <Languages size={10} aria-hidden />
              {badge}
            </span>
          )}
        </div>
        <div className={cx('relative my-0.5', item.isStarred && 'pr-5')}>
          <div className={cx('line-clamp-2 text-sm font-medium leading-tight', item.isRead ? 'text-muted' : 'text-ink')}>{item.title}</div>
          {item.isStarred && <Star size={12} aria-label="已加星标" className="absolute right-0 top-0.5 fill-current text-accent" />}
        </div>
        {item.titleZh && <div className="mt-0.5 line-clamp-2 text-[13px] leading-[19px] text-zh">{item.titleZh}</div>}
        {item.snippet && <div className="mt-1 line-clamp-2 text-[13px] leading-[19px] text-muted">{item.snippet}</div>}
      </div>
      {item.audio && (
        <EpisodeCover
          episode={{ articleId: item.id, title: item.title, feedTitle: feed?.title ?? '', audio: item.audio }}
          size={80}
          className="ml-2"
        />
      )}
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
    estimateSize: () => 96,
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

  return (
    <section aria-label="文章列表" className="flex w-[340px] shrink-0 flex-col border-r border-line bg-list">
      <header className="drag flex h-[52px] shrink-0 items-center justify-between pl-5 pr-2.5">
        <h2 className="m-0 min-w-0 truncate text-lg font-bold">{scopeTitle(scope)}</h2>
        <div className="flex gap-2">
          {scope.type !== 'unread' && scope.type !== 'starred' && (
            <IconButton label="只看未读" aria-pressed={unreadOnly} onClick={() => useUi.getState().setUnreadOnly(!unreadOnly)}>
              {unreadOnly ? <CircleDot size={16} className="text-accent" /> : <Circle size={16} />}
            </IconButton>
          )}
          <IconButton label="全部标为已读（可撤销）" onClick={markAll}>
            <CheckCheck size={16} />
          </IconButton>
        </div>
      </header>

      <div ref={parentRef} className="min-h-0 flex-1 overflow-y-auto pb-2">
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
                <div key={it.id} data-index={v.index} ref={virtualizer.measureElement} className="absolute left-0 right-0" style={{ transform: `translateY(${v.start}px)` }}>
                  <Row item={it} active={it.id === selected} onOpen={() => open(it)} />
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
