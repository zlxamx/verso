// 正文与双语翻译（对齐 Folo entry-content：吸顶标题、顶栏常用操作外露、阅读进度百分比、图片灯箱、双语滑块）

import * as DM from '@radix-ui/react-dropdown-menu'
import {
  AlertCircle,
  BookOpen,
  CalendarClock,
  Circle,
  CircleDot,
  Clock,
  ExternalLink,
  FileText,
  Languages,
  Link2,
  MoreHorizontal,
  Star,
  User,
  X
} from 'lucide-react'
import { lazy, Suspense, useCallback, useEffect, useRef, useState } from 'react'
import type { Article } from '@shared/api'
import { FeedIcon } from '../../components/FeedIcon'
import { Button, cx, Dialog, IconButton, MENU_CLS, MENU_ITEM_CLS, MENU_SEP_CLS, Spinner } from '../../components/ui'
import { call, errorMessage, verso } from '../../lib/api'
import { fullDate, humanDuration, readingMinutes, relativeTime, tokens } from '../../lib/format'
import { useFeeds } from '../../stores/feeds'
import { toast, useUi } from '../../stores/ui'
import { isWrappedByImageLink, pickOriginalImage } from '../../lib/originalImage'
import { isUntitledArticle } from '../list/ArticleList'
import { InlinePlayer } from '../player'
import { BilingualBody, type ReadMode } from './BilingualBody'
import type { LightboxImage } from './ImageLightbox'
import { useTranslation } from './useTranslation'

const LazyImageLightbox = lazy(async () => {
  const m = await import('./ImageLightbox')
  return { default: m.ImageLightbox }
})

/** 采集当前阅读滚动视口（含上下少量预读缓冲）内的段落 id，优先发给模型翻译 */
function collectViewportBlockIds(scrollEl: HTMLDivElement | null): string[] | undefined {
  if (!scrollEl) return undefined
  const rect = scrollEl.getBoundingClientRect()
  const topBound = rect.top - 120
  const bottomBound = rect.bottom + 360
  const ids: string[] = []
  for (const el of scrollEl.querySelectorAll<HTMLElement>('[data-block-id]')) {
    const id = el.dataset['blockId']
    if (!id) continue
    const r = el.getBoundingClientRect()
    if (r.bottom >= topBound && r.top <= bottomBound) {
      ids.push(id)
    }
  }
  return ids.length > 0 ? ids : undefined
}

const BANNERS: Record<string, { title: string; action: string; tone: 'info' | 'danger' }> = {
  NO_KEY: { title: '还没有设置 API Key', action: '去设置', tone: 'info' },
  AUTH: { title: '无法翻译：API Key 未通过验证', action: '去设置', tone: 'danger' },
  BALANCE: { title: '翻译已停止：账户余额不足', action: '去 DeepSeek 充值', tone: 'danger' }
}

const BANNER_BODY: Record<string, string> = {
  NO_KEY: 'Verso 用你自己的 DeepSeek API Key 翻译。在设置里填好后，回到这里点「翻译」即可。',
  AUTH: '服务返回 401。请到设置里检查 API Key 和接口地址。本次没有产生费用。',
  BALANCE: '服务返回 402。充值后点「继续翻译」，已翻好的段落会保留。'
}

const MODE_LABEL: Record<ReadMode, string> = { bilingual: '对照', zh: '译文', original: '原文' }
const NEXT_MODE: Record<ReadMode, ReadMode> = { bilingual: 'zh', zh: 'original', original: 'bilingual' }

export function Reader(): React.JSX.Element {
  const articleId = useUi((s) => s.selectedArticleId)
  const [article, setArticle] = useState<Article | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [mode, setMode] = useState<ReadMode>('bilingual')
  const [confirmLong, setConfirmLong] = useState(false)
  const [confirmClear, setConfirmClear] = useState(false)
  const [fetchingFull, setFetchingFull] = useState(false)
  const [headerSticky, setHeaderSticky] = useState(false)
  const [scrollPct, setScrollPct] = useState(0)
  const [lightbox, setLightbox] = useState<LightboxImage | null>(null)

  const scrollRef = useRef<HTMLDivElement>(null)
  const feed = useFeeds((s) => (article ? s.feeds.find((f) => f.id === article.feedId) : undefined))
  // 直接传入 articleId 与 articles.get 并行拉取切段视图，避免串行瀑布与二次 DOM 重写
  const t = useTranslation(articleId, article?.title ?? '')
  const showTokenEstimate = useUi((s) => s.prefs.showTokenEstimate)

  const loadArticle = useCallback((id: number, markAsRead: boolean): (() => void) => {
    let alive = true
    void call(verso.articles.get(id)).then(
      (a) => {
        if (!alive) return
        setArticle(a)
        if (markAsRead && !a.isRead) {
          void verso.articles.markRead([a.id], true)
          a.isRead = true
          useUi.getState().patchArticle(a.id, { isRead: true })
          useUi.getState().bumpCounts()
        }
      },
      (e: unknown) => alive && setError(errorMessage(e))
    )
    return () => {
      alive = false
    }
  }, [])

  useEffect(() => {
    setArticle(null)
    setError(null)
    setMode('bilingual')
    setHeaderSticky(false)
    setScrollPct(0)
    setLightbox(null)
    setConfirmClear(false)
    if (articleId === null) return
    scrollRef.current?.scrollTo({ top: 0 })
    return loadArticle(articleId, true)
  }, [articleId, loadArticle])

  // 当列表右键触发抓取全文时同步刷新当前打开的文章
  useEffect(() => {
    const onReload = (e: Event): void => {
      const id = (e as CustomEvent<number>).detail
      if (id === articleId) loadArticle(id, false)
    }
    window.addEventListener('verso:reload-article', onReload)
    return () => window.removeEventListener('verso:reload-article', onReload)
  }, [articleId, loadArticle])

  // Space / Shift+Space 正文平滑翻页
  useEffect(() => {
    const onScrollCmd = (e: Event): void => {
      const dir = (e as CustomEvent<'down' | 'up'>).detail
      const el = scrollRef.current
      if (!el) return
      const delta = Math.round(el.clientHeight * 0.82) * (dir === 'down' ? 1 : -1)
      el.scrollBy({ top: delta, behavior: 'smooth' })
    }
    window.addEventListener('verso:scroll-reader', onScrollCmd)
    return () => window.removeEventListener('verso:scroll-reader', onScrollCmd)
  }, [])

  const patch = useCallback(
    (p: Partial<Article>): void => {
      if (!article) return
      setArticle((a) => (a ? { ...a, ...p } : a))
      useUi.getState().patchArticle(article.id, p)
      useUi.getState().bumpCounts()
    },
    [article]
  )

  // 全局快捷键（M 切换已读 / S 星标 / V 浏览器打开）
  useEffect(() => {
    const onAction = (e: Event): void => {
      if (!article) return
      const act = (e as CustomEvent<'toggle-read' | 'toggle-star' | 'open-external'>).detail
      if (act === 'toggle-read') {
        const next = !article.isRead
        void verso.articles.markRead([article.id], next)
        patch({ isRead: next })
      } else if (act === 'toggle-star') {
        const next = !article.isStarred
        void verso.articles.star(article.id, next)
        patch({ isStarred: next })
      } else if (act === 'open-external' && article.url) {
        void verso.app.openExternal(article.url)
      }
    }
    window.addEventListener('verso:reader-action', onAction)
    return () => window.removeEventListener('verso:reader-action', onAction)
  }, [article, patch])

  if (articleId === null || ((!article || !t.ready) && !error)) {
    return (
      <main className="flex min-w-0 flex-1 flex-col bg-bg">
        <div className="drag h-[52px] shrink-0" />
        <div className="flex flex-1 flex-col items-center justify-center gap-2 text-[13px] text-faint">
          {articleId === null ? (
            <>
              <BookOpen size={28} aria-hidden />
              选择一篇文章开始阅读
            </>
          ) : (
            <Spinner />
          )}
        </div>
      </main>
    )
  }

  if (!article) {
    return (
      <main className="flex min-w-0 flex-1 flex-col bg-bg">
        <div className="drag h-[52px] shrink-0" />
        <div className="p-8 text-center text-[13px] text-danger">{error}</div>
      </main>
    )
  }

  const v = t.view
  const counts = v?.counts
  const status = v?.status ?? 'none'
  const hasSome = !!counts && counts.done > 0
  const translatable = !!counts && counts.total > 0
  const remaining = t.estimate?.remainingBlocks ?? 0
  const untitled = isUntitledArticle(article.title)
  // 只看译文时标题也换成译文
  const headingTitle = mode === 'zh' && v?.titleZh ? v.titleZh : article.title
  const displayTitle = untitled ? article.snippet.slice(0, 60) || feed?.title || '' : article.title

  const startTranslate = (): void => {
    if (t.estimate?.needsConfirm) setConfirmLong(true)
    else t.start('continue', collectViewportBlockIds(scrollRef.current))
  }

  const fetchFull = (): void => {
    if (fetchingFull || !article.url) return
    setFetchingFull(true)
    void call(verso.articles.fetchFullText(article.id))
      .then(
        (a) => {
          setArticle(a)
          useUi.getState().patchArticle(a.id, { snippet: a.snippet })
          toast('已抓取全文')
        },
        (e: unknown) =>
          toast(errorMessage(e), article.url ? { action: { label: '在浏览器中打开', run: () => void verso.app.openExternal(article.url!) } } : undefined)
      )
      .finally(() => setFetchingFull(false))
  }

  const openOriginal = (): void => {
    if (article.url) void verso.app.openExternal(article.url)
  }

  const copyLink = (): void => {
    if (!article.url) return
    void navigator.clipboard.writeText(article.url).then(() => toast('已复制链接'))
  }

  /** 导出为 PDF：先让懒加载的图片全部加载（最多等 10 秒），再交给主进程打印当前页面 */
  const exportPdf = async (): Promise<void> => {
    const imgs = [...(scrollRef.current?.querySelectorAll('img') ?? [])]
    for (const img of imgs) img.loading = 'eager'
    const pending = imgs
      .filter((img) => !img.complete)
      .map((img) => new Promise<void>((resolve) => {
        img.addEventListener('load', () => resolve(), { once: true })
        img.addEventListener('error', () => resolve(), { once: true })
      }))
    await Promise.race([Promise.all(pending), new Promise<void>((resolve) => setTimeout(resolve, 10_000))])
    try {
      const path = await call(verso.app.exportPdf(untitled ? displayTitle : headingTitle))
      if (path) toast(`已导出 PDF：${path.split('/').pop() ?? path}`)
    } catch (e) {
      toast(`导出 PDF 失败：${errorMessage(e)}`)
    }
  }

  const handleScroll = (e: React.UIEvent<HTMLDivElement>): void => {
    const el = e.currentTarget
    const sticky = el.scrollTop > 88
    if (sticky !== headerSticky) setHeaderSticky(sticky)
    const max = el.scrollHeight - el.clientHeight
    const pct = max > 4 ? Math.min(100, Math.max(0, Math.round((el.scrollTop / max) * 100))) : 100
    if (pct !== scrollPct) setScrollPct(pct)
  }

  const bannerInfo = t.banner ? BANNERS[t.banner.code] : undefined
  const summaryOnly = !article.isFullText && article.wordCount < 80 && !!article.url

  return (
    <main data-print="expand" className="flex min-w-0 flex-1 flex-col bg-bg">
      <header
        data-print="hide"
        className={cx(
          'drag relative flex h-[52px] shrink-0 items-center justify-between gap-4 border-b pl-6 pr-4 transition-colors duration-150',
          headerSticky ? 'border-line/70' : 'border-transparent'
        )}
      >
        {/* 向下滚动越过标题时淡入紧凑源图标 + 文章标题 */}
        <div
          className={cx(
            'flex min-w-0 flex-1 items-center gap-2 transition-[opacity,transform] duration-200',
            headerSticky && displayTitle ? 'translate-y-0 opacity-100' : 'pointer-events-none translate-y-1 opacity-0'
          )}
        >
          {feed && <FeedIcon title={feed.title} iconUrl={feed.iconUrl} size={16} />}
          <span className="truncate text-[13px] font-semibold text-ink">{displayTitle}</span>
          {/* 阅读进度：滚过标题后跟在吸顶标题旁 */}
          <span aria-hidden className="shrink-0 text-xs tabular-nums text-faint">{scrollPct}%</span>
        </div>

        <div className="flex shrink-0 items-center gap-1">
          {hasSome && (
            <Button
              size="sm"
              icon={<Languages size={15} />}
              onClick={() => setMode(NEXT_MODE[mode])}
              title={`点按切换显示方式，下一个：${MODE_LABEL[NEXT_MODE[mode]]}`}
              aria-label={`显示方式：${MODE_LABEL[mode]}，点按切换`}
            >
              {MODE_LABEL[mode]}
            </Button>
          )}

          {status === 'done_with_failures' && (
            <>
              <span className="ml-1.5 text-xs text-danger">{counts?.failed} 段翻译失败</span>
              <Button size="sm" onClick={() => t.start('retry_failed')}>
                重试失败段落
              </Button>
            </>
          )}

          {status === 'running' ? (
            <>
              <span role="status" className="flex h-8 items-center gap-1.5 rounded-lg bg-accent-soft px-2.5 text-[13px] font-medium tabular-nums text-accent-strong">
                <Spinner />
                正在翻译 {counts?.done ?? 0}/{counts?.total ?? 0} 段
              </span>
              <Button onClick={t.stop} title="停止后，已翻好的段落会保留">
                停止
              </Button>
            </>
          ) : (
            (status === 'none' || status === 'partial' || t.banner) &&
            status !== 'done_with_failures' &&
            (!v || translatable) && (
              <>
                {showTokenEstimate && translatable && remaining > 0 && (
                  <span className="mx-1 text-xs tabular-nums text-faint">
                    {hasSome ? `剩 ${remaining} 段 · ` : ''}约 {tokens((t.estimate?.inputTokens ?? 0) + (t.estimate?.outputTokens ?? 0))} tokens
                  </span>
                )}
                <Button
                  variant="soft"
                  icon={<Languages size={15} />}
                  onClick={startTranslate}
                  disabled={!translatable || !v}
                  title={v && !translatable ? '这篇文章没有需要翻译的英文段落' : undefined}
                >
                  {hasSome ? '继续翻译' : '翻译'}
                </Button>
              </>
            )
          )}

          {(!v || translatable || hasSome || status === 'running' || status === 'done_with_failures') && (
            <span aria-hidden className="mx-1.5 h-[18px] w-px bg-line" />
          )}

          {/* 对齐 Folo 顶栏外露高频图标：已读切换 · 星标 · 抓取全文 · 浏览器打开 · 复制链接 · 更多 */}
          <IconButton
            label={article.isRead ? '标为未读（M）' : '标为已读（M）'}
            aria-pressed={!article.isRead}
            onClick={() => {
              const next = !article.isRead
              void verso.articles.markRead([article.id], next)
              patch({ isRead: next })
            }}
          >
            {article.isRead ? <Circle size={17} /> : <CircleDot size={17} className="text-accent" />}
          </IconButton>

          <IconButton
            label={article.isStarred ? '取消星标（S）' : '添加星标（S）'}
            aria-pressed={article.isStarred}
            onClick={() => {
              const next = !article.isStarred
              void verso.articles.star(article.id, next)
              patch({ isStarred: next })
            }}
          >
            <Star size={17} className={cx(article.isStarred && 'fill-current text-accent')} />
          </IconButton>

          <IconButton
            label={article.isFullText ? '重新抓取全文' : '抓取全文'}
            aria-pressed={article.isFullText}
            disabled={!article.url || fetchingFull}
            onClick={fetchFull}
          >
            {fetchingFull ? <Spinner size={16} /> : <FileText size={17} className={cx(article.isFullText && 'text-accent')} />}
          </IconButton>

          <IconButton label="在浏览器中打开（V）" onClick={openOriginal} disabled={!article.url}>
            <ExternalLink size={17} />
          </IconButton>

          <IconButton label="复制链接" onClick={copyLink} disabled={!article.url}>
            <Link2 size={17} />
          </IconButton>

          <DM.Root>
            <DM.Trigger asChild>
              <IconButton label="更多操作">
                <MoreHorizontal size={17} />
              </IconButton>
            </DM.Trigger>
            <DM.Portal>
              <DM.Content align="end" sideOffset={6} className={MENU_CLS}>
                <DM.Item
                  className={MENU_ITEM_CLS}
                  disabled={!hasSome || status === 'running'}
                  onSelect={() => t.start('retranslate', collectViewportBlockIds(scrollRef.current))}
                >
                  <span>重新翻译</span>
                  <span className="text-xs text-faint">
                    {!showTokenEstimate ? (hasSome ? '' : '暂无译文') : hasSome ? `约 ${tokens(Math.round((t.estimate?.inputTokens ?? 0) + (counts?.total ?? 0) * 120))} tokens` : '暂无译文'}
                  </span>
                </DM.Item>
                <DM.Item className={MENU_ITEM_CLS} disabled={!hasSome || status === 'running'} onSelect={() => setConfirmClear(true)}>
                  <span>清除译文</span>
                </DM.Item>
                <DM.Separator className={MENU_SEP_CLS} />
                {!untitled && (
                  <DM.Item
                    className={MENU_ITEM_CLS}
                    onSelect={() => {
                      void navigator.clipboard.writeText(article.title).then(() => toast('已复制标题'))
                    }}
                  >
                    <span>复制标题</span>
                  </DM.Item>
                )}
                <DM.Item className={MENU_ITEM_CLS} onSelect={() => void exportPdf()}>
                  <span>导出为 PDF</span>
                </DM.Item>
                {feed && (
                  <DM.Item className={MENU_ITEM_CLS} onSelect={() => useUi.getState().setScope({ type: 'feed', id: feed.id })}>
                    <span className="truncate">查看「{feed.title}」全部文章</span>
                  </DM.Item>
                )}
              </DM.Content>
            </DM.Portal>
          </DM.Root>
        </div>
        {status === 'running' && counts && counts.total > 0 && (
          <div aria-hidden className="absolute inset-x-0 -bottom-px h-0.5">
            <div className="h-0.5 bg-accent transition-[width]" style={{ width: `${Math.round((counts.done / counts.total) * 100)}%` }} />
          </div>
        )}
      </header>

      {t.banner && bannerInfo && (
        <div role="alert" data-print="hide" className={cx('flex shrink-0 items-start gap-3 border-b border-line py-3 pl-6 pr-4', bannerInfo.tone === 'danger' ? 'bg-danger-soft' : 'bg-accent-soft')}>
          <AlertCircle size={18} className={cx('mt-px shrink-0', bannerInfo.tone === 'danger' ? 'text-danger' : 'text-accent')} aria-hidden />
          <div className="flex-1 text-[13px] leading-5">
            <div className="font-semibold">{bannerInfo.title}</div>
            <div className="text-muted">{BANNER_BODY[t.banner.code]}</div>
          </div>
          <Button
            onClick={() =>
              t.banner?.code === 'BALANCE' ? void verso.app.openExternal('https://platform.deepseek.com') : useUi.getState().openSettings('translation')
            }
          >
            {bannerInfo.action}
          </Button>
          <IconButton label="关闭提示" onClick={t.dismissBanner}>
            <X size={14} />
          </IconButton>
        </div>
      )}

      <div ref={scrollRef} onScroll={handleScroll} data-print="expand" className="relative min-h-0 flex-1 overflow-y-auto">
        <div className="mx-auto flex max-w-[920px] justify-center px-6">
          <article key={article.id} className="verso-article-enter min-w-0 max-w-[680px] flex-1 px-4 pb-24 pt-8">
            {!untitled && (
              <h1 className="m-0 text-[27px] font-bold leading-normal">
                {article.url ? (
                  <a href={article.url} className="text-ink no-underline transition-opacity hover:opacity-85" target="_blank" rel="noreferrer">
                    {headingTitle}
                  </a>
                ) : (
                  headingTitle
                )}
              </h1>
            )}
            {mode === 'bilingual' && v?.titleZh && !untitled && (
              <div lang="zh-CN" className="mt-2 text-xl font-medium leading-[30px] text-zh">
                {v.titleZh}
              </div>
            )}

            <div className={cx('flex flex-wrap items-center gap-x-4 gap-y-2 text-xs text-faint', !untitled && 'mt-3.5')}>
              {feed && (
                <button
                  type="button"
                  onClick={() => useUi.getState().setScope({ type: 'feed', id: feed.id })}
                  className="inline-flex cursor-pointer items-center gap-1.5 rounded border-0 bg-transparent p-0 font-medium text-faint transition-colors hover:text-ink"
                >
                  <FeedIcon title={feed.title} iconUrl={feed.iconUrl} size={16} />
                  <span>{feed.title}</span>
                </button>
              )}
              {article.author && (
                <span className="inline-flex items-center gap-1.5">
                  <User size={16} className="shrink-0" aria-hidden />
                  <span className="break-words font-medium">{article.author}</span>
                </span>
              )}
              <span className="inline-flex items-center gap-1.5 tabular-nums" title={fullDate(article.publishedAt)}>
                <CalendarClock size={16} className="shrink-0" aria-hidden />
                <span>{relativeTime(article.publishedAt)}</span>
              </span>
              {article.audio ? (
                article.audio.durationSec != null &&
                article.audio.durationSec > 0 && (
                  <span className="inline-flex items-center gap-1.5 tabular-nums">
                    <Clock size={16} className="shrink-0" aria-hidden />
                    <span>{humanDuration(article.audio.durationSec)}</span>
                  </span>
                )
              ) : (
                <span className="inline-flex items-center gap-1.5 tabular-nums">
                  <Clock size={16} className="shrink-0" aria-hidden />
                  <span>预计阅读 {readingMinutes(article.wordCount)} 分钟</span>
                </span>
              )}
            </div>

            {article.audio && (
              <div data-print="hide" className="mt-6">
                <InlinePlayer
                  episode={{
                    articleId: article.id,
                    title: untitled ? displayTitle || '播客单集' : article.title,
                    feedTitle: feed?.title ?? '',
                    audio: article.audio
                  }}
                />
              </div>
            )}

            {summaryOnly && (
              <div data-print="hide" className="mt-6 flex items-center justify-between gap-3 rounded-[10px] bg-side px-3.5 py-2.5 text-[13px] text-muted">
                <span>这篇只提供了摘要。</span>
                <Button size="sm" loading={fetchingFull} onClick={fetchFull}>
                  抓取全文
                </Button>
              </div>
            )}

            <div
              className="mt-7"
              onClick={(e) => {
                const target = e.target as HTMLElement
                // 普通链接里的图片照旧去浏览器；没有链接或链接指向原图文件时打开预览
                if (target.tagName === 'IMG' && (!target.closest('a') || isWrappedByImageLink(target))) {
                  const image = pickOriginalImage(target)
                  if (image) {
                    e.preventDefault()
                    setLightbox(image)
                  }
                }
              }}
            >
              <BilingualBody
                html={v?.segmentedHtml ?? article.contentHtml}
                blocks={v?.blocks ?? null}
                running={status === 'running'}
                mode={mode}
                lang={translatable ? 'en' : undefined}
                onRetry={t.retryBlock}
              />
            </div>
          </article>
        </div>
      </div>

      {/* 正文图片全屏灯箱预览 */}
      {lightbox && (
        <Suspense fallback={null}>
          <LazyImageLightbox image={lightbox} onClose={() => setLightbox(null)} />
        </Suspense>
      )}

      <Dialog
        open={confirmClear}
        onOpenChange={setConfirmClear}
        title="清除译文"
        width={420}
        footer={
          <>
            <Button onClick={() => setConfirmClear(false)}>保留</Button>
            <Button
              variant="danger"
              onClick={() => {
                setConfirmClear(false)
                t.clear()
              }}
            >
              清除译文
            </Button>
          </>
        }
      >
        <p className="m-0 text-[13px] leading-5 text-muted">这篇文章已翻好的译文会被删除。想再看译文，需要重新翻译，会再次消耗 tokens。</p>
      </Dialog>

      <Dialog
        open={confirmLong}
        onOpenChange={setConfirmLong}
        title="这篇文章很长"
        width={440}
        footer={
          <>
            <Button onClick={() => setConfirmLong(false)}>取消</Button>
            <Button
              variant="primary"
              onClick={() => {
                setConfirmLong(false)
                t.start('continue', collectViewportBlockIds(scrollRef.current))
              }}
            >
              翻译全文
            </Button>
          </>
        }
      >
        <p className="m-0 text-[13px] leading-5 text-muted">
          还有 {remaining} 段没翻，预计消耗约 {tokens((t.estimate?.inputTokens ?? 0) + (t.estimate?.outputTokens ?? 0))} tokens。翻译过程中可以随时停止，已翻好的段落会保留。
        </p>
      </Dialog>
    </main>
  )
}
