// dom-worker.js 的入口：在 JavaScriptCore 里提供全局 VersoDOM（契约 §3）。
// 入参出参都是 JSON 字符串。hash 不在 JS 里算：segmenter.ts 的 hashOf 原样返回待哈希字符串，
// 这里把它改名为 hashInput 交给 Swift 用 CryptoKit 算 sha256。

import { parseHTML } from 'linkedom'
import { Readability } from '@mozilla/readability'
import { restoreTranslation, segment } from '../js/dom-worker/segmenter'
import { extractPage } from '../js/dom-worker/page'
import { htmlToPlainText, pickFirstImageFromRoot, processArticleHtml } from '../js/dom-worker/html'

function resolveAbsoluteUrl(raw: string | null | undefined, baseUrl: string | null | undefined): string | null {
  if (!raw) return null
  const trimmed = raw.trim()
  if (!trimmed) return null
  try {
    const resolved = baseUrl ? new URL(trimmed, baseUrl) : new URL(trimmed)
    if (resolved.protocol !== 'http:' && resolved.protocol !== 'https:') return null
    return resolved.toString()
  } catch {
    return null
  }
}

// Node 的 createHash().update(string) 按 UTF-8 编码，孤立代理项会变成 U+FFFD；toWellFormed 做同样的替换
const wellFormed = (s: string): string => (typeof (s as { toWellFormed?: () => string }).toWellFormed === 'function' ? (s as unknown as { toWellFormed(): string }).toWellFormed() : s)

// 与 src/main/services/feeds/fulltext.ts 的 ensureHtmlDocument 逐字相同
function ensureHtmlDocument(rawHtml: string): string {
  const lower = rawHtml.slice(0, 512).toLowerCase()
  if (lower.includes('<html') && lower.includes('<body')) {
    return rawHtml
  }
  return `<!doctype html><html><head><meta charset="utf-8"></head><body>${rawHtml}</body></html>`
}

// 与 src/main/services/feeds/parser.ts 的 extractFirstHtmlImage 逐字相同（parser.ts 依赖 rss-parser / node:crypto，不能打包进来）
function extractFirstHtmlImage(html: string, baseUrl: string | null): string | null {
  if (!html) return null
  const { document } = parseHTML(`<!doctype html><html><body><div id="__verso_img__">${html}</div></body></html>`)
  const root = document.getElementById('__verso_img__')
  if (!root) return null
  return pickFirstImageFromRoot(root, baseUrl)
}

// 与 src/main/services/feeds/discover.ts 的 extractHtmlLinks 逐字相同（discover.ts 依赖 parser.ts，同上）
const ALTERNATE_FEED_TYPES = new Set(['application/rss+xml', 'application/atom+xml', 'application/feed+json'])
function extractHtmlLinks(html: string, pageUrl: string): { feedUrls: string[]; iconUrl: string | null } {
  const { document } = parseHTML(html)
  const linkElements = document.querySelectorAll('link[href]')
  const feedUrls: string[] = []
  const seen = new Set<string>()
  let iconUrl: string | null = null

  for (const el of linkElements) {
    const relRaw = (el.getAttribute('rel') ?? '').toLowerCase()
    const relTokens = relRaw.split(/\s+/).filter(Boolean)
    const href = el.getAttribute('href')
    const resolved = resolveAbsoluteUrl(href, pageUrl)
    if (!resolved) continue

    if (relTokens.includes('alternate')) {
      const typeRaw = (el.getAttribute('type') ?? '').split(';')[0]?.trim().toLowerCase() ?? ''
      if (ALTERNATE_FEED_TYPES.has(typeRaw) && !seen.has(resolved)) {
        seen.add(resolved)
        feedUrls.push(resolved)
      }
    } else if (!iconUrl && relTokens.includes('icon')) {
      iconUrl = resolved
    }
  }

  return { feedUrls, iconUrl }
}

const VersoDOM = {
  segment(json: string): string {
    const { html } = JSON.parse(json) as { html: string }
    const r = segment(html)
    return JSON.stringify({
      segmentedHtml: r.segmentedHtml,
      blocks: r.blocks.map((b) => ({ id: b.id, source: b.source, links: b.links, text: b.text, hashInput: wellFormed(b.hash), kind: b.kind, skipped: b.skipped }))
    })
  },

  restore(json: string): string {
    const { translated, source, links } = JSON.parse(json) as { translated: string; source: string; links: string[] }
    return JSON.stringify(restoreTranslation(translated, { source, links }))
  },

  /** 与 fulltext.ts 相同：linkedom 解析 + Readability.parse()；抽不到返回 null。url 暂不参与抽取（TS 版也没传） */
  readability(json: string): string {
    const { html } = JSON.parse(json) as { html: string; url: string }
    const { document } = parseHTML(ensureHtmlDocument(html))
    const parsed = new Readability(document as unknown as Document).parse()
    if (!parsed?.content) return 'null'
    return JSON.stringify({ title: parsed.title ?? null, contentHtml: parsed.content })
  },

  /** 入库前的 HTML 处理（html.ts processArticleHtml），一次处理一个源的全部新文章 */
  processArticles(json: string): string {
    const items = JSON.parse(json) as Array<{ rawHtml: string; baseUrl: string | null; snippetFallback: string | null; needImage: boolean }>
    return JSON.stringify(
      items.map((it) => processArticleHtml(it.rawHtml, it.baseUrl, { snippetFallback: it.snippetFallback, needImage: it.needImage }))
    )
  },

  htmlToPlainText(json: string): string {
    const { html } = JSON.parse(json) as { html: string }
    return JSON.stringify(htmlToPlainText(html))
  },

  extractFirstHtmlImage(json: string): string {
    const { html, baseUrl } = JSON.parse(json) as { html: string; baseUrl: string | null }
    return JSON.stringify(extractFirstHtmlImage(html, baseUrl))
  },

  extractHtmlLinks(json: string): string {
    const { html, pageUrl } = JSON.parse(json) as { html: string; pageUrl: string }
    return JSON.stringify(extractHtmlLinks(html, pageUrl))
  },

  /** 存下单个网页：标题、作者、日期、正文（page.ts） */
  extractPage(json: string): string {
    const { html, url } = JSON.parse(json) as { html: string; url: string }
    return JSON.stringify(extractPage(html, url))
  },

  /**
   * fulltext.ts extractArticleFullText 在抓到网页之后的部分：Readability → processArticleHtml(按最终地址补路径) → 「变短即失败」。
   * 长度比较用 JS 字符串长度（UTF-16），所以放在 JS 里做。失败返回 {ok:false, detail}
   */
  extractFullText(json: string): string {
    const { html, baseUrl, existingHtml } = JSON.parse(json) as { html: string; baseUrl: string; existingHtml: string }
    let parsedContent: string | null | undefined
    try {
      const { document } = parseHTML(ensureHtmlDocument(html))
      parsedContent = new Readability(document as unknown as Document).parse()?.content
    } catch (err) {
      return JSON.stringify({ ok: false, detail: err instanceof Error ? err.message : String(err) })
    }
    if (!parsedContent) return JSON.stringify({ ok: false, detail: 'readability returned empty content' })
    const processed = processArticleHtml(parsedContent, baseUrl)
    const oldPlain = htmlToPlainText(existingHtml)
    if (!processed.plainText || (oldPlain.length > 0 && processed.plainText.length < oldPlain.length)) {
      return JSON.stringify({ ok: false, detail: 'extracted text is shorter than existing content' })
    }
    return JSON.stringify({ ok: true, contentHtml: processed.contentHtml, wordCount: processed.wordCount })
  }
}

;(globalThis as unknown as { VersoDOM: typeof VersoDOM }).VersoDOM = VersoDOM
