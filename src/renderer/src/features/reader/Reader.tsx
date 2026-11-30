// 正文与双语翻译（设计稿 docs/design/Main.dc.html 右栏；状态机见 docs/方案.md §8）

import * as DM from '@radix-ui/react-dropdown-menu'
import { AlertCircle, BookOpen, ExternalLink, Languages, MoreHorizontal, Star, X } from 'lucide-react'
import { useEffect, useState } from 'react'
import type { Article } from '@shared/api'
import { Button, cx, Dialog, IconButton, Spinner } from '../../components/ui'
import { call, errorMessage, verso } from '../../lib/api'
import { fullDate, readingMinutes, tokens } from '../../lib/format'
import { useFeeds } from '../../stores/feeds'
import { toast, useUi } from '../../stores/ui'
import { InlinePlayer } from '../player'
import { BilingualBody } from './BilingualBody'
import { useTranslation } from './useTranslation'

const MENU = 'z-50 min-w-[240px] rounded-[10px] border border-line bg-bg p-1.5 text-[13px] text-ink shadow-[0_12px_32px_rgba(0,0,0,.16)]'
const ITEM = 'flex h-8 cursor-default items-center justify-between gap-3 rounded-md px-2.5 outline-none data-[highlighted]:bg-sel data-[disabled]:opacity-40'

const BANNERS: Record<string, { title: string; action: string; tone: 'info' | 'danger' }> = {
  NO_KEY: { title: '还没有设置 API Key', action: '去设置', tone: 'info' },
  AUTH: { title: '无法翻译：API Key 未通过验证', action: '打开设置', tone: 'danger' },
  BALANCE: { title: '翻译已停止：账户余额不足', action: '去 DeepSeek 充值', tone: 'danger' }
}

const BANNER_BODY: Record<string, string> = {
  NO_KEY: 'Verso 用你自己的 DeepSeek API Key 翻译。在设置里填好后，回到这里点「翻译」即可。',
  AUTH: '服务返回 401。请到设置里检查 API Key 和接口地址。本次没有产生费用。',
  BALANCE: '服务返回 402。充值后点「继续翻译」，已翻好的段落会保留。'
}

export function Reader(): React.JSX.Element {
  const articleId = useUi((s) => s.selectedArticleId)
  const [article, setArticle] = useState<Article | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [showZh, setShowZh] = useState(true)
  const [confirmLong, setConfirmLong] = useState(false)
  const [fetchingFull, setFetchingFull] = useState(false)
  const feed = useFeeds((s) => (article ? s.feeds.find((f) => f.id === article.feedId) : undefined))
  const t = useTranslation(article?.id ?? null, article?.title ?? '')

  useEffect(() => {
    setArticle(null)
    setError(null)
    setShowZh(true)
    if (articleId === null) return
    let alive = true
    void call(verso.articles.get(articleId)).then(
      (a) => {
        if (!alive) return
        setArticle(a)
        if (!a.isRead) {
          void verso.articles.markRead([a.id], true)
          useUi.getState().patchArticle(a.id, { isRead: true })
          useUi.getState().bumpCounts()
        }
      },
      (e: unknown) => alive && setError(errorMessage(e))
    )
    return () => {
      alive = false
    }
  }, [articleId])

  if (articleId === null || (!article && !error)) {
    return (
      <main className="flex min-w-0 flex-1 flex-col bg-bg">
        <div className="drag h-[52px] shrink-0 border-b border-line" />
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
        <div className="drag h-[52px] shrink-0 border-b border-line" />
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

  const patch = (p: Partial<Article>): void => {
    setArticle((a) => (a ? { ...a, ...p } : a))
    useUi.getState().patchArticle(article.id, p)
    useUi.getState().bumpCounts()
  }

  const startTranslate = (): void => {
    if (t.estimate?.needsConfirm) setConfirmLong(true)
    else t.start('continue')
  }

  const fetchFull = (): void => {
    setFetchingFull(true)
    void call(verso.articles.fetchFullText(article.id))
      .then(
        (a) => {
          setArticle(a)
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

  const bannerInfo = t.banner ? BANNERS[t.banner.code] : undefined
  const summaryOnly = !article.isFullText && article.wordCount < 80 && !!article.url

  return (
    <main className="flex min-w-0 flex-1 flex-col bg-bg">
      <header className="drag relative flex h-[52px] shrink-0 items-center justify-between gap-4 border-b border-line pl-6 pr-4">
        <div className="min-w-0 flex-1 truncate text-[13px] text-faint">
          {feed?.title}
          {article.author ? ` · ${article.author}` : ''}
        </div>
        <div className="flex shrink-0 items-center gap-1.5">
          {hasSome && (
            <div role="group" aria-label="显示方式" className="flex rounded-[9px] bg-sel p-0.5">
              {[
                { on: showZh, label: '双语对照', set: true },
                { on: !showZh, label: '只看原文', set: false }
              ].map((s) => (
                <button
                  key={s.label}
                  type="button"
                  aria-pressed={s.on}
                  onClick={() => setShowZh(s.set)}
                  className={cx('h-7 rounded-[7px] px-2.5 text-xs font-medium', s.on ? 'bg-bg text-ink shadow-sm' : 'text-muted')}
                >
                  {s.label}
                </button>
              ))}
            </div>
          )}

          {status === 'done_with_failures' && (
            <>
              <span className="ml-1.5 text-xs text-danger">{counts?.failed} 段翻译失败</span>
              <Button onClick={() => t.start('retry_failed')}>重试失败的段落</Button>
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
            status !== 'done_with_failures' && (
              <>
                {translatable && remaining > 0 && (
                  <span className="mx-1 text-xs tabular-nums text-faint">
                    {hasSome ? `剩 ${remaining} 段 · ` : ''}约 {tokens((t.estimate?.inputTokens ?? 0) + (t.estimate?.outputTokens ?? 0))} tokens
                  </span>
                )}
                <Button
                  variant="primary"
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

          <span aria-hidden className="mx-1 h-[18px] w-px bg-line" />
          <IconButton label={article.isStarred ? '取消星标' : '添加星标'} aria-pressed={article.isStarred} onClick={() => {
            const next = !article.isStarred
            void verso.articles.star(article.id, next)
            patch({ isStarred: next })
          }}>
            <Star size={16} className={cx(article.isStarred && 'fill-current text-accent')} />
          </IconButton>
          <IconButton label="在浏览器中打开原文" onClick={openOriginal} disabled={!article.url}>
            <ExternalLink size={16} />
          </IconButton>
          <DM.Root>
            <DM.Trigger asChild>
              <IconButton label="更多操作">
                <MoreHorizontal size={16} />
              </IconButton>
            </DM.Trigger>
            <DM.Portal>
              <DM.Content align="end" sideOffset={6} className={MENU}>
                <DM.Item className={ITEM} onSelect={() => {
                  void verso.articles.markRead([article.id], false)
                  patch({ isRead: false })
                }}>
                  标为未读
                </DM.Item>
                <DM.Item className={ITEM} disabled={!article.url || fetchingFull} onSelect={fetchFull}>
                  抓取全文 <span className="text-xs text-faint">只有摘要时用</span>
                </DM.Item>
                <DM.Item className={ITEM} disabled={!hasSome || status === 'running'} onSelect={() => t.start('retranslate')}>
                  重新翻译
                  <span className="text-xs text-faint">{hasSome ? `约 ${tokens(Math.round((t.estimate?.inputTokens ?? 0) + (counts?.total ?? 0) * 120))} tokens` : '还没有译文'}</span>
                </DM.Item>
                <DM.Item className={ITEM} disabled={!hasSome || status === 'running'} onSelect={t.clear}>
                  清除译文
                </DM.Item>
                <DM.Item className={ITEM} disabled={!article.url} onSelect={() => {
                  void navigator.clipboard.writeText(article.url ?? '').then(() => toast('已复制链接'))
                }}>
                  复制链接
                </DM.Item>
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
        <div role="alert" className={cx('flex shrink-0 items-start gap-3 border-b border-line py-3 pl-6 pr-4', bannerInfo.tone === 'danger' ? 'bg-danger-soft' : 'bg-accent-soft')}>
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

      <div className="min-h-0 flex-1 overflow-y-auto">
        <article className="mx-auto max-w-[680px] px-10 pb-20 pt-9">
          <h1 className="m-0 font-serif text-[32px] font-bold leading-10 tracking-[-0.01em]">
            {article.url ? (
              <a href={article.url} className="text-ink no-underline hover:underline" target="_blank" rel="noreferrer">
                {article.title}
              </a>
            ) : (
              article.title
            )}
          </h1>
          {showZh && v?.titleZh && <div lang="zh-CN" className="mt-2 text-xl font-medium leading-[30px] text-zh">{v.titleZh}</div>}
          <div className="mt-3.5 text-[13px] text-faint">
            {[article.author, fullDate(article.publishedAt), article.audio ? null : `预计阅读 ${readingMinutes(article.wordCount)} 分钟`].filter(Boolean).join(' · ')}
          </div>

          {article.audio && (
            <div className="mt-6">
              <InlinePlayer episode={{ articleId: article.id, title: article.title, feedTitle: feed?.title ?? '', audio: article.audio }} />
            </div>
          )}

          {summaryOnly && (
            <div className="mt-6 flex items-center justify-between gap-3 rounded-[10px] bg-side px-3.5 py-2.5 text-[13px] text-muted">
              <span>这篇只提供了摘要。</span>
              <Button size="sm" loading={fetchingFull} onClick={fetchFull}>
                抓取全文
              </Button>
            </div>
          )}

          <div className="mt-7">
            <BilingualBody
              html={v?.segmentedHtml ?? article.contentHtml}
              blocks={v?.blocks ?? null}
              running={status === 'running'}
              showZh={showZh}
              onRetry={t.retryBlock}
            />
          </div>
        </article>
      </div>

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
                t.start('continue')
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
