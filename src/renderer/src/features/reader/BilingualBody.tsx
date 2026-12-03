// 正文 + 逐段插入译文。原文 HTML 只在换文章时整体写入一次，之后按段落增删译文节点，图片不会重载闪烁。

import { useLayoutEffect, useRef } from 'react'
import type { BlockView } from '@shared/api'
import { cx } from '../../components/ui'
import { sanitizeArticle, sanitizeTranslation } from '../../lib/sanitize'

/** 这些标签的译文放在元素内部末尾（放在外面会破坏列表 / 表格结构） */
const INSIDE = new Set(['LI', 'TD', 'TH', 'DT', 'DD'])

/** 对照：原文 + 译文；译文：已翻好的段落只显示译文；原文：隐藏译文 */
export type ReadMode = 'bilingual' | 'zh' | 'original'

interface Props {
  html: string
  blocks: Record<string, BlockView> | null
  running: boolean
  mode: ReadMode
  lang?: string
  onRetry(blockId: string): void
}

function stateKey(b: BlockView | undefined, running: boolean): string {
  if (!b) return 'none'
  if (b.status === 'done') return `done:${b.html}`
  if (b.status === 'failed') return `failed:${b.error?.message ?? ''}`
  if (b.status === 'pending' && running) return 'pending'
  return 'none'
}

function render(node: HTMLElement, b: BlockView, running: boolean, heading: boolean): void {
  node.className = cx('verso-zh', heading && 'verso-zh-heading', b.status === 'failed' && 'verso-zh-failed', b.status === 'pending' && 'verso-zh-pending')
  node.removeAttribute('role')
  node.removeAttribute('aria-label')
  if (b.status === 'done') {
    node.innerHTML = sanitizeTranslation(b.html ?? '')
  } else if (b.status === 'failed') {
    node.textContent = ''
    const msg = document.createElement('span')
    msg.textContent = `此段翻译失败（${b.error?.message ?? '未知错误'}）`
    const btn = document.createElement('button')
    btn.type = 'button'
    btn.textContent = '重试'
    btn.dataset['versoRetry'] = ''
    node.append(msg, btn)
  } else if (b.status === 'pending' && running) {
    node.setAttribute('role', 'status')
    node.setAttribute('aria-label', '等待翻译')
    // 占位条用 HeroUI Skeleton 的闪光样式
    node.innerHTML = '<span class="skeleton skeleton--shimmer"></span><span class="skeleton skeleton--shimmer"></span>'
  }
}

export function BilingualBody({ html, blocks, running, mode, lang, onRetry }: Props): React.JSX.Element {
  const ref = useRef<HTMLDivElement>(null)
  const inserted = useRef(new Map<string, { node: HTMLElement; key: string }>())

  useLayoutEffect(() => {
    if (!ref.current) return
    ref.current.innerHTML = sanitizeArticle(html)
    inserted.current.clear()
  }, [html])

  useLayoutEffect(() => {
    const root = ref.current
    if (!root) return
    for (const el of Array.from(root.querySelectorAll<HTMLElement>('[data-block-id]'))) {
      const id = el.dataset['blockId']!
      const b = blocks?.[id]
      const key = stateKey(b, running)
      const prev = inserted.current.get(id)
      // 「只看译文」靠这个标记隐藏已翻好的原文段落
      el.toggleAttribute('data-verso-has-zh', b?.status === 'done')
      if (prev?.key === key) continue
      if (key === 'none' || !b) {
        prev?.node.remove()
        inserted.current.delete(id)
        continue
      }
      const node = prev?.node ?? document.createElement('div')
      node.dataset['versoFor'] = id
      node.lang = 'zh-CN'
      render(node, b, running, /^H[1-6]$/.test(el.tagName))
      if (!prev) {
        if (INSIDE.has(el.tagName)) el.appendChild(node)
        else el.insertAdjacentElement('afterend', node)
      }
      inserted.current.set(id, { node, key })
    }
  }, [blocks, running, html])

  return (
    <div
      ref={ref}
      lang={lang}
      className={cx('verso-article', mode === 'original' && 'verso-hide-zh', mode === 'zh' && 'verso-only-zh')}
      onClick={(e) => {
        const btn = (e.target as HTMLElement).closest('[data-verso-retry]')
        const holder = btn?.closest<HTMLElement>('[data-verso-for]')
        if (holder?.dataset['versoFor']) onRetry(holder.dataset['versoFor'])
      }}
    />
  )
}
