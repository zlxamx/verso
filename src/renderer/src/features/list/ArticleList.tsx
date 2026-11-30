// 文章列表：范围标题、刷新、只看未读、全部已读、无标题优雅降级、条目右键菜单、虚拟滚动（对齐 Folo entry-column）

import * as CM from '@radix-ui/react-context-menu'
import { useVirtualizer } from '@tanstack/react-virtual'
import { CheckCheck, Circle, CircleDot, Inbox, Languages, PanelLeftOpen, RefreshCw, Star } from 'lucide-react'
import { useCallback, useEffect, useRef, useState } from 'react'
import type { ArticleListItem, Scope } from '@shared/api'
import { FeedIcon } from '../../components/FeedIcon'
import { cx, IconButton, MENU_CLS, MENU_ITEM_CLS, MENU_SEP_CLS, MenuKbd, Spinner } from '../../components/ui'
import { call, errorMessage, verso } from '../../lib/api'
import { relativeTime } from '../../lib/format'
import { useFeeds } from '../../stores/feeds'
import { toast, useUi } from '../../stores/ui'
import { EpisodeCover, usePlayer } from '../player'

export function isUntitledArticle(title: string): boolean {
  const t = title.trim()
  return !t || t === '(无标题)'
}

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

function Thumbnail({ src }: { src: string }): React.JSX.Element | null {
  const [broken, setBroken] = useState(false)
  useEffect(() => {
    setBroken(false)
  }, [src])
  if (broken) return null
  return (
    <img
      src={src}
      alt=""
      loading="lazy"
      referrerPolicy="no-referrer"
      onError={() => setBroken(true)}
      className="ml-2 size-20 shrink-0 rounded object-cover"
    />
  )
}

function Row({
  item,
  active,
  inSingleFeed,
  onOpen
}: {
  item: ArticleListItem
  active: boolean
  inSingleFeed: boolean
  onOpen(): void
}): React.JSX.Element {
  const feed = useFeeds((s) => s.feeds.find((f) => f.id === item.feedId))
  const isPlayingThis = usePlayer((s) => s.episode?.articleId === item.id && (s.status === 'playing' || s.status === 'loading'))
  const badge = item.translationState === 'done' ? '已翻译' : item.translationState === 'partial' ? '部分已译' : null
  const untitled = isUntitledArticle(item.title)
  const episodePayload = item.audio
    ? { articleId: item.id, title: untitled ? item.snippet.slice(0, 48) || '播客单集' : item.title, feedTitle: feed?.title ?? '', audio: item.audio }
    : null

  const toggleRead = (): void => {
    const next = !item.isRead
    void verso.articles.markRead([item.id], next)
    useUi.getState().patchArticle(item.id, { isRead: next })
    useUi.getState().bumpCounts()
  }

  const toggleStar = (): void => {
    const next = !item.isStarred
    void verso.articles.star(item.id, next)
    useUi.getState().patchArticle(item.id, { isStarred: next })
    useUi.getState().bumpCounts()
  }

  const fetchFullFromMenu = (): void => {
    void call(verso.articles.fetchFullText(item.id)).then(
      (art) => {
        useUi.getState().patchArticle(item.id, { snippet: art.snippet })
        if (useUi.getState().selectedArticleId === item.id) {
          window.dispatchEvent(new CustomEvent('verso:reload-article', { detail: item.id }))
        }
        toast('已抓取全文')
      },
      (e: unknown) => toast(errorMessage(e))
    )
  }

  const openInBrowser = (): void => {
    void call(verso.articles.get(item.id)).then(
      (art) => {
        if (art.url) void verso.app.openExternal(art.url)
        else toast('这篇文章没有原文链接')
      },
      (e: unknown) => toast(errorMessage(e))
    )
  }

  const copyLink = (): void => {
    void call(verso.articles.get(item.id)).then(
      (art) => {
        if (art.url) void navigator.clipboard.writeText(art.url).then(() => toast('已复制链接'))
        else toast('这篇文章没有原文链接')
      },
      (e: unknown) => toast(errorMessage(e))
    )
  }

  return (
    <CM.Root>
      <CM.Trigger asChild>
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
          className={cx(
            'group relative flex cursor-default items-start gap-2 border-b border-line/50 py-3.5 pl-5 pr-4 outline-none transition-colors duration-100 data-[state=open]:bg-sel',
            active ? 'bg-sel' : 'hover:bg-sel/50'
          )}
        >
          {!item.isRead && <span aria-hidden className="absolute left-2 top-5 size-2 rounded-full bg-accent" />}
          <FeedIcon title={feed?.title ?? ''} iconUrl={feed?.iconUrl ?? null} size={24} />
          <div className="min-w-0 flex-1">
            <div className={cx('flex items-center gap-1 text-[10px] font-bold leading-4', item.isRead ? 'text-faint/75' : 'text-faint')}>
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

            {untitled ? (
              <div className={cx('relative my-0.5', item.isStarred && 'pr-5')}>
                <div className={cx('line-clamp-3 text-[13px] leading-[19px]', item.isRead ? 'text-muted' : 'text-ink')}>
                  {item.snippet || '（空内容）'}
                </div>
                {item.isStarred && <Star size={12} aria-label="已加星标" className="absolute right-0 top-0.5 fill-current text-accent" />}
              </div>
            ) : (
              <>
                <div className={cx('relative my-0.5', item.isStarred && 'pr-5')}>
                  <div className={cx('line-clamp-2 text-sm font-medium leading-tight', item.isRead ? 'text-muted' : 'text-ink')}>
                    {item.title}
                  </div>
                  {item.isStarred && <Star size={12} aria-label="已加星标" className="absolute right-0 top-0.5 fill-current text-accent" />}
                </div>
                {item.titleZh && <div className="mt-0.5 line-clamp-2 text-[13px] leading-[19px] text-zh">{item.titleZh}</div>}
                {item.snippet && (
                  <div className={cx('mt-1 line-clamp-2 text-[13px] leading-[19px]', item.isRead ? 'text-faint/85' : 'text-muted')}>
                    {item.snippet}
                  </div>
                )}
              </>
            )}
          </div>

          {episodePayload ? (
            <EpisodeCover episode={episodePayload} size={80} className="ml-2" />
          ) : (
            item.imageUrl && <Thumbnail src={item.imageUrl} />
          )}
        </div>
      </CM.Trigger>

      <CM.Portal>
        <CM.Content className={MENU_CLS}>
          <CM.Item className={MENU_ITEM_CLS} onSelect={toggleRead}>
            <span>{item.isRead ? '标为未读' : '标为已读'}</span>
            <MenuKbd>M</MenuKbd>
          </CM.Item>
          <CM.Item className={MENU_ITEM_CLS} onSelect={toggleStar}>
            <span>{item.isStarred ? '取消星标' : '添加星标'}</span>
            <MenuKbd>S</MenuKbd>
          </CM.Item>
          {episodePayload && (
            <CM.Item className={MENU_ITEM_CLS} onSelect={() => usePlayer.getState().toggle(episodePayload)}>
              <span>{isPlayingThis ? '暂停播放' : '播放此集'}</span>
            </CM.Item>
          )}
          <CM.Separator className={MENU_SEP_CLS} />
          <CM.Item className={MENU_ITEM_CLS} onSelect={fetchFullFromMenu}>
            <span>抓取全文</span>
          </CM.Item>
          <CM.Separator className={MENU_SEP_CLS} />
          <CM.Item className={MENU_ITEM_CLS} onSelect={openInBrowser}>
            <span>在浏览器中打开</span>
            <MenuKbd>V</MenuKbd>
          </CM.Item>
          <CM.Item className={MENU_ITEM_CLS} onSelect={copyLink}>
            <span>复制链接</span>
          </CM.Item>
          {!untitled && (
            <CM.Item
              className={MENU_ITEM_CLS}
              onSelect={() => {
                void navigator.clipboard.writeText(item.title).then(() => toast('已复制标题'))
              }}
            >
              <span>复制标题</span>
            </CM.Item>
          )}
          {!inSingleFeed && feed && (
            <>
              <CM.Separator className={MENU_SEP_CLS} />
              <CM.Item className={MENU_ITEM_CLS} onSelect={() => useUi.getState().setScope({ type: 'feed', id: feed.id })}>
                <span className="truncate">定位到「{feed.title}」</span>
              </CM.Item>
            </>
          )}
        </CM.Content>
      </CM.Portal>
    </CM.Root>
  )
}

export function ArticleList({ width = 340 }: { width?: number }): React.JSX.Element {
  const scope = useUi((s) => s.scope)
  const unreadOnly = useUi((s) => s.unreadOnly)
  const dataVersion = useUi((s) => s.dataVersion)
  const selected = useUi((s) => s.selectedArticleId)
  const patches = useUi((s) => s.patches)
  const sidebarCollapsed = useUi((s) => s.sidebarCollapsed)
  const refreshing = useUi((s) => s.refreshing)
  const feeds = useFeeds((s) => s.feeds)
  useFeeds((s) => s.counts) // 计数变化时刷新标题

  const [items, setItems] = useState<ArticleListItem[]>([])
  const [cursor, setCursor] = useState<string | null>(null)
  const [loading, setLoading] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [scrolled, setScrolled] = useState(false)
  const reqId = useRef(0)
  /** 上一次加载用的范围 + 筛选；没变时重新加载不会把已读的文章清出列表 */
  const loadedKey = useRef('')
  const parentRef = useRef<HTMLDivElement>(null)

  const effectiveUnreadOnly = unreadOnly && scope.type !== 'unread' && scope.type !== 'starred'
  const activeFeed = scope.type === 'feed' ? feeds.find((f) => f.id === scope.id) : undefined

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
    setScrolled(false)
  }, [scope, effectiveUnreadOnly])

  const rows = items.map((it) => (patches[it.id] ? { ...it, ...patches[it.id] } : it))

  const virtualizer = useVirtualizer({
    count: rows.length,
    getScrollElement: () => parentRef.current,
    estimateSize: () => 96,
    overscan: 8,
    getItemKey: (i) => rows[i]?.id ?? i
  })

  // 监听 J / K 全局上下篇切换事件并自动滚动可见
  useEffect(() => {
    const onNav = (e: Event): void => {
      const delta = (e as CustomEvent<number>).detail
      if (!rows.length) return
      const curIdx = rows.findIndex((r) => r.id === selected)
      const nextIdx =
        curIdx === -1 ? (delta > 0 ? 0 : rows.length - 1) : Math.max(0, Math.min(rows.length - 1, curIdx + delta))
      const target = rows[nextIdx]
      if (!target) return
      useUi.getState().selectArticle(target.id)
      virtualizer.scrollToIndex(nextIdx, { align: 'auto' })
    }
    window.addEventListener('verso:nav-article', onNav)
    return () => window.removeEventListener('verso:nav-article', onNav)
  }, [rows, selected, virtualizer])

  const virtualItems = virtualizer.getVirtualItems()
  const last = virtualItems[virtualItems.length - 1]
  useEffect(() => {
    if (last && last.index >= rows.length - 10 && cursor && !loading) void load(cursor)
  }, [last, rows.length, cursor, loading, load])

  const open = (it: ArticleListItem): void => useUi.getState().selectArticle(it.id)

  const refreshScope = (): void => {
    if (!feeds.length || refreshing) return
    const ui = useUi.getState()
    if (scope.type === 'feed') {
      ui.setRefreshing({ done: 0, total: 1 })
      void call(verso.feeds.refresh(scope.id)).catch((e: unknown) => {
        ui.setRefreshing(null)
        toast(errorMessage(e))
      })
    } else if (scope.type === 'folder') {
      const folderFeeds = feeds.filter((f) => f.folderId === scope.id)
      if (!folderFeeds.length) return
      ui.setRefreshing({ done: 0, total: folderFeeds.length })
      for (const f of folderFeeds) {
        void call(verso.feeds.refresh(f.id)).catch((e: unknown) => toast(errorMessage(e)))
      }
    } else {
      ui.setRefreshing({ done: 0, total: feeds.length })
      void call(verso.feeds.refresh()).catch((e: unknown) => {
        ui.setRefreshing(null)
        toast(errorMessage(e))
      })
    }
  }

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

  const refreshLabel = refreshing
    ? `正在刷新 ${refreshing.done}/${refreshing.total}`
    : scope.type === 'feed'
      ? '刷新当前订阅（R）'
      : scope.type === 'folder'
        ? '刷新当前文件夹（R）'
        : '刷新全部订阅（R）'

  return (
    <section aria-label="文章列表" style={{ width }} className="flex shrink-0 flex-col bg-list">
      <header
        className={cx(
          'drag flex h-[52px] shrink-0 items-center justify-between gap-2 border-b pr-2.5 transition-colors duration-150',
          sidebarCollapsed ? 'pl-[86px]' : 'pl-5',
          scrolled ? 'border-line' : 'border-transparent'
        )}
      >
        <div className="flex min-w-0 flex-1 items-center gap-2.5">
          {sidebarCollapsed && (
            <IconButton label="展开侧栏（[）" onClick={() => useUi.getState().toggleSidebar()}>
              <PanelLeftOpen size={16} />
            </IconButton>
          )}
          {activeFeed && <FeedIcon title={activeFeed.title} iconUrl={activeFeed.iconUrl} size={20} />}
          <h2 className="m-0 min-w-0 truncate text-lg font-bold">{scopeTitle(scope)}</h2>
        </div>

        <div className="flex shrink-0 items-center gap-1">
          <IconButton label={refreshLabel} onClick={refreshScope} disabled={!!refreshing || !feeds.length}>
            <RefreshCw size={16} className={cx(refreshing && 'animate-spin')} />
          </IconButton>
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

      <div
        ref={parentRef}
        onScroll={(e) => {
          const next = e.currentTarget.scrollTop > 10
          if (next !== scrolled) setScrolled(next)
        }}
        className="min-h-0 flex-1 overflow-y-auto pb-2"
      >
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
                  <Row item={it} active={it.id === selected} inSingleFeed={scope.type === 'feed'} onOpen={() => open(it)} />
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
