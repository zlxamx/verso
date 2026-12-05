// 文章列表：范围标题、刷新、只看未读、全部已读、无标题优雅降级、共享单实例右键菜单、虚拟滚动（对齐 Folo entry-column）

import * as CM from '@radix-ui/react-context-menu'
import { Skeleton } from '@heroui/react'
import { useVirtualizer } from '@tanstack/react-virtual'
import { CheckCheck, Circle, CircleDot, Inbox, Languages, PanelLeftOpen, RefreshCw, Rows3, Star } from 'lucide-react'
import { memo, useCallback, useEffect, useMemo, useRef, useState } from 'react'
import type { ArticleListItem, Feed, Scope } from '@shared/api'
import { FeedIcon } from '../../components/FeedIcon'
import { Button, cx, IconButton, MENU_CLS, MENU_ITEM_CLS, MENU_SEP_CLS, MenuKbd, Spinner } from '../../components/ui'
import { call, errorMessage, verso } from '../../lib/api'
import { relativeTime } from '../../lib/format'
import { refreshScope } from '../../lib/refresh'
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
      decoding="async"
      referrerPolicy="no-referrer"
      onError={() => setBroken(true)}
      className="ml-2 size-14 shrink-0 rounded object-cover"
    />
  )
}

/** 首次加载时的占位行，形状对应普通列表行 */
function SkeletonRows(): React.JSX.Element {
  return (
    <div aria-label="正在加载文章" role="status">
      {Array.from({ length: 6 }, (_, i) => (
        <div key={i} className="flex items-start gap-2 border-b border-line/50 py-3.5 pl-5 pr-4">
          <Skeleton className="size-6 shrink-0 rounded-md" />
          <div className="flex min-w-0 flex-1 flex-col gap-2">
            <Skeleton className="h-2.5 w-1/3 rounded-full" />
            <Skeleton className="h-3.5 w-11/12 rounded-full" />
            <Skeleton className="h-3.5 w-2/3 rounded-full" />
            <Skeleton className="h-2.5 w-4/5 rounded-full" />
          </div>
          <Skeleton className="ml-2 size-14 shrink-0 rounded" />
        </div>
      ))}
    </div>
  )
}

function toggleItemRead(item: ArticleListItem): void {
  const next = !item.isRead
  void verso.articles.markRead([item.id], next)
  useUi.getState().patchArticle(item.id, { isRead: next })
  useUi.getState().bumpCounts()
}

function toggleItemStar(item: ArticleListItem): void {
  const next = !item.isStarred
  void verso.articles.star(item.id, next)
  useUi.getState().patchArticle(item.id, { isStarred: next })
  useUi.getState().bumpCounts()
}

interface RowProps {
  item: ArticleListItem
  feed: Feed | undefined
  active: boolean
  contextActive: boolean
  skim: boolean
  translationOnlyMode: boolean
  onSelect(id: number): void
}

const Row = memo(function Row({
  item,
  feed,
  active,
  contextActive,
  skim,
  translationOnlyMode,
  onSelect
}: RowProps): React.JSX.Element {
  const badge = item.translationState === 'done' ? '已翻译' : item.translationState === 'partial' ? '部分已译' : null
  const untitled = isUntitledArticle(item.title)
  const zhOnly = translationOnlyMode && !!item.titleZh
  const episodePayload = item.audio
    ? { articleId: item.id, title: untitled ? item.snippet.slice(0, 48) || '播客单集' : item.title, feedTitle: feed?.title ?? '', audio: item.audio }
    : null

  const highlighted = active || contextActive

  if (skim) {
    return (
      <div
        role="button"
        tabIndex={0}
        data-article-id={item.id}
        aria-current={active ? 'true' : undefined}
        onClick={() => onSelect(item.id)}
        onDoubleClick={() => useUi.getState().setSkimMode(false)}
        onKeyDown={(e) => {
          if (e.key === 'Enter' || e.key === ' ') {
            e.preventDefault()
            onSelect(item.id)
            if (e.key === 'Enter') useUi.getState().setSkimMode(false)
          }
        }}
        className={cx(
          'group relative grid cursor-default grid-cols-[minmax(0,170px)_minmax(0,1fr)_minmax(0,1fr)_112px] items-center gap-4 border-b border-line/50 py-2 pl-7 pr-5 text-[13px] leading-5 outline-none transition-colors duration-100',
          highlighted ? 'bg-sel' : 'hover:bg-sel/50'
        )}
      >
        {!item.isRead && <span aria-hidden className="absolute left-3 top-1/2 size-1.5 -translate-y-1/2 rounded-full bg-accent" />}
        <div className="flex min-w-0 items-center gap-2">
          <FeedIcon title={feed?.title ?? ''} iconUrl={feed?.iconUrl ?? null} size={16} />
          <span className="truncate text-xs text-faint">{feed?.title}</span>
        </div>
        <div className={cx('flex min-w-0 items-center gap-1.5', item.isRead ? 'text-muted' : 'font-medium text-ink')}>
          {/* 星标按钮：已加星标常显，没加的悬停或选中时出现；点它不会选中这一行 */}
          <button
            type="button"
            aria-label={item.isStarred ? '取消星标（S）' : '添加星标（S）'}
            aria-pressed={item.isStarred}
            title={item.isStarred ? '取消星标（S）' : '添加星标（S）'}
            onClick={(e) => {
              e.stopPropagation()
              toggleItemStar(item)
            }}
            onDoubleClick={(e) => e.stopPropagation()}
            onKeyDown={(e) => e.stopPropagation()}
            className={cx(
              '-my-1 -ml-1 grid size-6 shrink-0 place-items-center rounded transition-opacity duration-100 hover:bg-sel',
              item.isStarred ? 'text-accent' : cx('text-faint hover:text-ink', active ? 'opacity-100' : 'opacity-0 group-hover:opacity-100 focus-visible:opacity-100')
            )}
          >
            <Star size={13} className={cx(item.isStarred && 'fill-current')} />
          </button>
          <span className="truncate" title={item.title}>
            {untitled ? item.snippet.slice(0, 80) || '（空内容）' : item.title}
          </span>
        </div>
        <span className="truncate text-zh" title={item.titleZh ?? undefined}>
          {item.titleZh}
        </span>
        <span className="whitespace-nowrap text-right text-xs tabular-nums text-faint">{relativeTime(item.publishedAt)}</span>
      </div>
    )
  }

  return (
    <div
      role="button"
      tabIndex={0}
      data-article-id={item.id}
      aria-current={active ? 'true' : undefined}
      onClick={() => onSelect(item.id)}
      onKeyDown={(e) => {
        if (e.key === 'Enter' || e.key === ' ') {
          e.preventDefault()
          onSelect(item.id)
        }
      }}
      className={cx(
        'group relative flex cursor-default items-start gap-2 border-b border-line/50 py-3.5 pl-5 pr-4 outline-none transition-colors duration-100',
        highlighted ? 'bg-sel' : 'hover:bg-sel/50'
      )}
    >
      {!item.isRead && <span aria-hidden className="absolute left-2 top-5 size-2 rounded-full bg-accent" />}
      <FeedIcon title={feed?.title ?? ''} iconUrl={feed?.iconUrl ?? null} size={24} />
      <div className="min-w-0 flex-1">
        <div className={cx('flex items-center gap-1 text-[11px] font-medium leading-4', item.isRead ? 'text-faint/75' : 'text-faint')}>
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
              <div className={cx('line-clamp-3 text-sm font-medium leading-tight', item.isRead ? 'text-muted' : 'text-ink')}>
                {zhOnly ? item.titleZh : item.title}
              </div>
              {item.isStarred && <Star size={12} aria-label="已加星标" className="absolute right-0 top-0.5 fill-current text-accent" />}
            </div>
            {item.titleZh && !zhOnly && <div className="mt-0.5 line-clamp-2 text-[13px] leading-[19px] text-zh">{item.titleZh}</div>}
            {item.snippet && (
              <div className={cx('mt-1 line-clamp-1 text-[13px] leading-[19px]', item.isRead ? 'text-faint/85' : 'text-muted')}>
                {item.snippet}
              </div>
            )}
          </>
        )}
      </div>

      {episodePayload ? (
        <EpisodeCover episode={episodePayload} size={56} className="ml-2" />
      ) : (
        item.imageUrl && <Thumbnail src={item.imageUrl} />
      )}
    </div>
  )
})

function ListContextMenuContent({
  item,
  feed,
  inSingleFeed
}: {
  item: ArticleListItem
  feed: Feed | undefined
  inSingleFeed: boolean
}): React.JSX.Element {
  const isPlayingThis = usePlayer((s) => s.episode?.articleId === item.id && (s.status === 'playing' || s.status === 'loading'))
  const untitled = isUntitledArticle(item.title)
  const episodePayload = item.audio
    ? { articleId: item.id, title: untitled ? item.snippet.slice(0, 48) || '播客单集' : item.title, feedTitle: feed?.title ?? '', audio: item.audio }
    : null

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
    <CM.Content className={MENU_CLS}>
      <CM.Item className={MENU_ITEM_CLS} onSelect={() => toggleItemRead(item)}>
        <span>{item.isRead ? '标为未读' : '标为已读'}</span>
        <MenuKbd>M</MenuKbd>
      </CM.Item>
      <CM.Item className={MENU_ITEM_CLS} onSelect={() => toggleItemStar(item)}>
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
  )
}

export function ArticleList({ width = 340, skim = false }: { width?: number; skim?: boolean }): React.JSX.Element {
  const scope = useUi((s) => s.scope)
  const unreadOnly = useUi((s) => s.unreadOnly)
  const dataVersion = useUi((s) => s.dataVersion)
  const selected = useUi((s) => s.selectedArticleId)
  const patches = useUi((s) => s.patches)
  const sidebarCollapsed = useUi((s) => s.sidebarCollapsed)
  const autoTitles = useUi((s) => s.prefs.autoTranslateTitles)
  const translationOnlyMode = useUi((s) => s.prefs.listTitleMode === 'translation-only')
  const refreshing = useUi((s) => s.refreshing)
  const feeds = useFeeds((s) => s.feeds)
  useFeeds((s) => s.folders) // 文件夹重命名时刷新标题

  const feedMap = useMemo(() => {
    const m = new Map<number, Feed>()
    for (const f of feeds) m.set(f.id, f)
    return m
  }, [feeds])

  const [items, setItems] = useState<ArticleListItem[]>([])
  const [cursor, setCursor] = useState<string | null>(null)
  const [loading, setLoading] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [scrolled, setScrolled] = useState(false)
  const [contextId, setContextId] = useState<number | null>(null)
  const reqId = useRef(0)
  /** 上一次加载用的范围 + 筛选；没变时重新加载不会把已读的文章清出列表 */
  const loadedKey = useRef('')
  const parentRef = useRef<HTMLDivElement>(null)
  /** 列表顶部翻译按钮：只对当前范围生效，切换范围后关掉 */
  const [titlesOn, setTitlesOn] = useState(false)
  /** 出错（如没设 API Key）后本范围内不再自动翻，免得滚动时反复报错 */
  const [titlesBlocked, setTitlesBlocked] = useState(false)
  const [titlesPending, setTitlesPending] = useState(0)
  const titlesRequested = useRef(new Set<number>())

  const effectiveUnreadOnly = unreadOnly && scope.type !== 'unread' && scope.type !== 'starred'
  const activeFeed = scope.type === 'feed' ? feedMap.get(scope.id) : undefined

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

  useEffect(() => {
    setTitlesOn(false)
    setTitlesBlocked(false)
  }, [scope])

  const rows = useMemo(
    () => items.map((it) => (patches[it.id] ? { ...it, ...patches[it.id] } : it)),
    [items, patches]
  )
  const contextItem = useMemo(
    () => (contextId !== null ? rows.find((r) => r.id === contextId) ?? null : null),
    [rows, contextId]
  )

  const virtualizer = useVirtualizer({
    count: rows.length,
    getScrollElement: () => parentRef.current,
    estimateSize: () => (skim ? 37 : 96),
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

  // 切换速览模式会重新挂载列表：加载完后把当前选中的文章滚到可见处
  const scrolledToSelected = useRef(false)
  useEffect(() => {
    if (scrolledToSelected.current || !rows.length) return
    scrolledToSelected.current = true
    const idx = rows.findIndex((r) => r.id === selected)
    if (idx > 0) virtualizer.scrollToIndex(idx, { align: 'center' })
  }, [rows, selected, virtualizer])

  // 速览模式下阅读栏不在，M / S / V 由列表处理当前选中的文章
  useEffect(() => {
    if (!skim) return
    const onAction = (e: Event): void => {
      const act = (e as CustomEvent<'toggle-read' | 'toggle-star' | 'open-external'>).detail
      const it = rows.find((r) => r.id === selected)
      if (!it) return
      if (act === 'toggle-read') {
        toggleItemRead(it)
      } else if (act === 'toggle-star') {
        toggleItemStar(it)
      } else if (act === 'open-external') {
        void call(verso.articles.get(it.id)).then(
          (art) => (art.url ? void verso.app.openExternal(art.url) : toast('这篇文章没有原文链接')),
          (err: unknown) => toast(errorMessage(err))
        )
      }
    }
    window.addEventListener('verso:reader-action', onAction)
    return () => window.removeEventListener('verso:reader-action', onAction)
  }, [skim, rows, selected])

  const virtualItems = virtualizer.getVirtualItems()
  const last = virtualItems[virtualItems.length - 1]

  // 翻译标题：只翻渲染出来的这些行（对齐 Folo：列表条目渲染时才请求翻译），滚动到哪翻到哪
  const translateTitles = (autoTitles || titlesOn || skim) && !titlesBlocked
  const untranslatedVisible = virtualItems
    .map((v) => rows[v.index])
    .filter((it): it is ArticleListItem => !!it && !it.titleZh && !isUntitledArticle(it.title) && !titlesRequested.current.has(it.id))
    .map((it) => it.id)
  const untranslatedKey = untranslatedVisible.join(',')
  useEffect(() => {
    if (!translateTitles || !untranslatedKey) return
    const ids = untranslatedKey.split(',').map(Number)
    const timer = window.setTimeout(() => {
      for (const id of ids) titlesRequested.current.add(id)
      setTitlesPending((n) => n + 1)
      void call(verso.translation.titles(ids))
        .then(
          (res) => {
            const ui = useUi.getState()
            for (const [id, titleZh] of Object.entries(res)) ui.patchArticle(Number(id), { titleZh })
          },
          (e: unknown) => {
            for (const id of ids) titlesRequested.current.delete(id)
            setTitlesOn(false)
            setTitlesBlocked(true)
            toast(`翻译标题失败：${errorMessage(e)}`)
          }
        )
        .finally(() => setTitlesPending((n) => n - 1))
    }, 300)
    return () => window.clearTimeout(timer)
  }, [translateTitles, untranslatedKey])
  useEffect(() => {
    if (last && last.index >= rows.length - 10 && cursor && !loading) void load(cursor)
  }, [last, rows.length, cursor, loading, load])

  const handleSelect = useCallback((id: number): void => {
    useUi.getState().selectArticle(id)
  }, [])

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
    <section aria-label="文章列表" style={skim ? undefined : { width }} className={cx('flex flex-col bg-list', skim ? 'min-w-0 flex-1' : 'shrink-0')}>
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
          <IconButton label={refreshLabel} onClick={() => refreshScope(scope)} disabled={!!refreshing || !feeds.length}>
            <RefreshCw size={16} className={cx(refreshing && 'animate-spin')} />
          </IconButton>
          <IconButton
            label={skim ? '退出速览（L）' : '速览模式（L）'}
            aria-pressed={skim}
            onClick={() => {
              const ui = useUi.getState()
              if (skim) ui.selectArticle(null)
              ui.setSkimMode(!skim)
            }}
          >
            <Rows3 size={16} className={cx(skim && 'text-accent')} />
          </IconButton>
          {!autoTitles && !skim && (
            <IconButton
              label={titlesOn ? '停止翻译标题' : '翻译列表标题'}
              aria-pressed={titlesOn}
              onClick={() => {
                setTitlesBlocked(false)
                setTitlesOn(!titlesOn)
              }}
            >
              {titlesPending > 0 ? <Spinner size={16} /> : <Languages size={16} className={cx(titlesOn && 'text-accent')} />}
            </IconButton>
          )}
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
      {skim && (
        <div className="grid shrink-0 grid-cols-[minmax(0,170px)_minmax(0,1fr)_minmax(0,1fr)_112px] gap-4 border-b border-line py-1.5 pl-7 pr-5 text-[11px] font-semibold text-faint">
          <span>订阅</span>
          <span>标题</span>
          <span className="flex items-center gap-1.5">
            译文
            {titlesPending > 0 && <Spinner size={11} />}
          </span>
          <span className="text-right">日期</span>
        </div>
      )}

      <CM.Root onOpenChange={(open) => !open && setContextId(null)}>
        <CM.Trigger asChild>
          <div
            ref={parentRef}
            onContextMenuCapture={(e) => {
              const rowEl = (e.target as HTMLElement | null)?.closest<HTMLElement>('[data-article-id]')
              if (!rowEl) {
                e.stopPropagation()
                return
              }
              const id = Number(rowEl.dataset['articleId'])
              if (Number.isInteger(id)) setContextId(id)
            }}
            onScroll={(e) => {
              const next = e.currentTarget.scrollTop > 10
              if (next !== scrolled) setScrolled(next)
            }}
            className="min-h-0 flex-1 overflow-y-auto pb-2"
          >
            {error ? (
              <div className="flex flex-col items-center gap-3 p-6 text-center text-[13px] text-danger">
                {error}
                <Button size="sm" onClick={() => void load(null)}>
                  重试
                </Button>
              </div>
            ) : !rows.length && !loading ? (
              <div className="flex h-full flex-col items-center justify-center gap-3 text-[13px] text-faint">
                <Inbox size={28} aria-hidden />
                {effectiveUnreadOnly || scope.type === 'unread' ? '没有未读文章了' : scope.type === 'starred' ? '还没有星标文章，按 S 即可收藏' : activeFeed?.lastError ? '这个订阅还没有文章，上次刷新失败了' : '暂无文章'}
                {effectiveUnreadOnly && (
                  <Button size="sm" onClick={() => useUi.getState().setUnreadOnly(false)}>
                    显示全部文章
                  </Button>
                )}
              </div>
            ) : !rows.length ? (
              <SkeletonRows />
            ) : (
              <div style={{ height: virtualizer.getTotalSize(), position: 'relative' }}>
                {virtualItems.map((v) => {
                  const it = rows[v.index]!
                  return (
                    <div key={it.id} data-index={v.index} ref={virtualizer.measureElement} className="absolute left-0 right-0" style={{ transform: `translateY(${v.start}px)` }}>
                      <Row
                        item={it}
                        feed={feedMap.get(it.feedId)}
                        active={it.id === selected}
                        contextActive={it.id === contextId}
                        skim={skim}
                        translationOnlyMode={translationOnlyMode}
                        onSelect={handleSelect}
                      />
                    </div>
                  )
                })}
              </div>
            )}
            {loading && rows.length > 0 && (
              <div className="flex justify-center p-3 text-faint">
                <Spinner />
              </div>
            )}
          </div>
        </CM.Trigger>
        {contextItem && (
          <CM.Portal>
            <ListContextMenuContent
              item={contextItem}
              feed={feedMap.get(contextItem.feedId)}
              inSingleFeed={scope.type === 'feed'}
            />
          </CM.Portal>
        )}
      </CM.Root>
    </section>
  )
}
