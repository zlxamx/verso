import { useCallback, useEffect, useRef, useState } from 'react'
import type { Estimate, TranslateMode, TranslationView, VersoError } from '@shared/api'
import { ApiError, call, useVersoEvent, verso } from '../../lib/api'
import { toast, useUi } from '../../stores/ui'

/** 阻断整篇翻译、需要显示顶部提示条的错误 */
const BANNER_CODES = new Set(['NO_KEY', 'AUTH', 'BALANCE'])

export interface TranslationApi {
  view: TranslationView | null
  estimate: Estimate | null
  banner: VersoError | null
  /** 当前 articleId 的初始切段视图已就绪（避免 Reader 先渲染原始 HTML 再被 segmentedHtml 二次覆盖） */
  ready: boolean
  dismissBanner(): void
  start(mode: TranslateMode, priorityBlockIds?: string[]): void
  stop(): void
  retryBlock(blockId: string): void
  clear(): void
}

export function useTranslation(articleId: number | null, articleTitle: string): TranslationApi {
  const [view, setView] = useState<TranslationView | null>(null)
  const [estimate, setEstimate] = useState<Estimate | null>(null)
  const [banner, setBanner] = useState<VersoError | null>(null)
  const [readyId, setReadyId] = useState<number | null>(null)
  const viewRef = useRef(view)
  viewRef.current = view

  const reload = useCallback(async (id: number) => {
    try {
      const [v, e] = await Promise.all([call(verso.translation.get(id)), call(verso.translation.estimate(id))])
      if (id !== currentId.current) return
      setView(v)
      setEstimate(e)
      useUi.getState().patchArticle(id, {
        titleZh: v.titleZh,
        translationState: v.counts.done === 0 ? 'none' : v.counts.done === v.counts.total ? 'done' : 'partial'
      })
    } finally {
      if (id === currentId.current) setReadyId(id)
    }
  }, [])

  const currentId = useRef<number | null>(articleId)
  useEffect(() => {
    currentId.current = articleId
    setView(null)
    setEstimate(null)
    setBanner(null)
    setReadyId(null)
    if (articleId !== null) void reload(articleId).catch(() => {})
    return () => {
      // 切走时正在翻译：停止，已翻好的段落保留（AC-M2-10）
      const v = viewRef.current
      if (articleId !== null && v?.status === 'running') {
        void verso.translation.stop(articleId)
        toast(`已停止翻译《${articleTitle.slice(0, 30)}》，保留已译 ${v.counts.done} 段`)
      }
    }
    // articleTitle 只用于提示文字，不作为依赖
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [articleId, reload])

  useVersoEvent('translation:block', (p) => {
    if (p.articleId !== currentId.current) return
    setView((v) => (v ? { ...v, blocks: { ...v.blocks, [p.blockId]: { status: p.status, html: p.html, error: p.error } } } : v))
  })

  useVersoEvent('translation:status', (p) => {
    if (p.articleId !== currentId.current) return
    setView((v) => (v ? { ...v, status: p.status, counts: p.counts } : v))
    if (p.status !== 'running') void reload(p.articleId).catch(() => {})
  })

  useVersoEvent('translation:fatal', (p) => {
    if (p.articleId === currentId.current) setBanner(p.error)
  })

  const handleError = (e: unknown): void => {
    if (e instanceof ApiError && BANNER_CODES.has(e.code)) setBanner(e.error)
    else toast(e instanceof ApiError ? e.message : '出了点问题，请重试。')
  }

  return {
    view,
    estimate,
    banner,
    ready: articleId !== null && readyId === articleId,
    dismissBanner: () => setBanner(null),
    start: (mode, priorityBlockIds) => {
      if (articleId === null) return
      setBanner(null)
      void call(verso.translation.start(articleId, mode, priorityBlockIds)).catch(handleError)
    },
    stop: () => {
      if (articleId !== null) void verso.translation.stop(articleId)
    },
    retryBlock: (blockId) => {
      if (articleId === null) return
      setView((v) => (v ? { ...v, status: 'running', blocks: { ...v.blocks, [blockId]: { status: 'pending', html: null, error: null } } } : v))
      void call(verso.translation.retryBlock(articleId, blockId)).catch((e: unknown) => {
        handleError(e)
        void reload(articleId)
      })
    },
    clear: () => {
      if (articleId === null) return
      void call(verso.translation.clear(articleId)).then(() => reload(articleId), handleError)
    }
  }
}
