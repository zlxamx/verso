import { parseHTML } from 'linkedom'
import { parseSrcset } from '@shared/srcset'

const SKIP_PROTOCOL_RE = /^(?:mailto:|tel:|javascript:|data:|blob:|about:|#)/i
const CJK_RE = /[\u4e00-\u9fff\u3400-\u4dbf\uf900-\ufaff]/g
const TINY_INLINE_STYLE_RE = /(?:^|;)\s*(?:width|height)\s*:\s*(?:0|1)(?:\.0+)?px\b/i

function resolveAttrUrl(value: string, baseUrl: string): string {
  const trimmed = value.trim()
  if (!trimmed || SKIP_PROTOCOL_RE.test(trimmed)) return value
  try {
    return new URL(trimmed, baseUrl).toString()
  } catch {
    return value
  }
}

function resolveSrcset(srcset: string, baseUrl: string): string {
  return parseSrcset(srcset)
    .map(({ url, descriptor }) => {
      const resolved = resolveAttrUrl(url, baseUrl)
      return descriptor ? `${resolved} ${descriptor}` : resolved
    })
    .join(', ')
}

export function isTinyDimension(raw: string | number | null | undefined): boolean {
  if (raw === null || raw === undefined) return false
  if (typeof raw === 'number') return Number.isFinite(raw) && raw <= 1
  const trimmed = raw.trim().toLowerCase()
  if (!trimmed) return false
  const m = trimmed.match(/^(\d+(?:\.\d+)?)(?:px)?$/)
  if (!m) return false
  return Number(m[1]) <= 1
}

export function isAcceptableImageUrl(url: string | null): url is string {
  if (!url) return false
  try {
    const parsed = new URL(url)
    if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') return false
    if (parsed.pathname.toLowerCase().endsWith('.gif')) return false
    return true
  } catch {
    return false
  }
}

function rewriteRootUrls(root: Element, baseUrl: string): void {
  const urlAttrs = ['src', 'href', 'poster'] as const
  for (const attr of urlAttrs) {
    const nodes = root.querySelectorAll(`[${attr}]`)
    for (const node of nodes) {
      const current = node.getAttribute(attr)
      if (current !== null) {
        node.setAttribute(attr, resolveAttrUrl(current, baseUrl))
      }
    }
  }

  const srcsetNodes = root.querySelectorAll('[srcset]')
  for (const node of srcsetNodes) {
    const current = node.getAttribute('srcset')
    if (current !== null) {
      node.setAttribute('srcset', resolveSrcset(current, baseUrl))
    }
  }
}

export function pickFirstImageFromRoot(root: Element, baseUrl: string | null): string | null {
  for (const img of root.querySelectorAll('img')) {
    if (
      isTinyDimension(img.getAttribute('width')) ||
      isTinyDimension(img.getAttribute('height')) ||
      TINY_INLINE_STYLE_RE.test(img.getAttribute('style') ?? '')
    ) {
      continue
    }
    const rawSrc = img.getAttribute('src')?.trim()
    if (!rawSrc) continue
    let resolved: string | null = rawSrc
    if (baseUrl) {
      try {
        resolved = new URL(rawSrc, baseUrl).toString()
      } catch {
        resolved = null
      }
    }
    if (isAcceptableImageUrl(resolved)) return resolved
  }
  return null
}

function truncatePlainSnippet(plain: string, maxChars = 200): string {
  if (plain.length <= maxChars) return plain
  const chars = Array.from(plain)
  let out = ''
  for (const ch of chars) {
    if (out.length + ch.length > maxChars) break
    out += ch
  }
  return out.trimEnd()
}

export function countWordsFromPlain(plain: string): number {
  if (!plain) return 0
  const cjkMatches = plain.match(CJK_RE)
  const cjkCount = cjkMatches ? cjkMatches.length : 0
  const withoutCjk = plain.replace(CJK_RE, ' ').trim()
  const nonCjkWords = withoutCjk ? withoutCjk.split(/\s+/).filter(Boolean).length : 0
  return nonCjkWords + Math.round(cjkCount / 2)
}

export interface ProcessedArticleHtml {
  contentHtml: string
  plainText: string
  snippet: string
  wordCount: number
  firstImageUrl: string | null
}

/**
 * 单次 linkedom 解析同时完成：相对路径补全 + 纯文本提取 + 摘要截断 + 词数统计 +（可选）正文首图提取。
 * 避免对同一篇 HTML 重复构建 4 次 DOM 树。
 */
export function processArticleHtml(
  rawHtml: string,
  baseUrl: string | null,
  opts: { snippetFallback?: string | null; needImage?: boolean } = {}
): ProcessedArticleHtml {
  if (!rawHtml) {
    const fallbackPlain = opts.snippetFallback ? htmlToPlainText(opts.snippetFallback) : ''
    return {
      contentHtml: '',
      plainText: '',
      snippet: truncatePlainSnippet(fallbackPlain, 200),
      wordCount: 0,
      firstImageUrl: null
    }
  }

  let validBase: string | null = null
  if (baseUrl) {
    try {
      new URL(baseUrl)
      validBase = baseUrl
    } catch {
      validBase = null
    }
  }

  const { document } = parseHTML(`<!doctype html><html><body><div id="__verso_root__">${rawHtml}</div></body></html>`)
  const root = document.getElementById('__verso_root__')
  if (!root) {
    return {
      contentHtml: rawHtml,
      plainText: '',
      snippet: opts.snippetFallback ? makeSnippet(opts.snippetFallback) : '',
      wordCount: 0,
      firstImageUrl: null
    }
  }

  if (validBase) {
    rewriteRootUrls(root, validBase)
  }

  const contentHtml = validBase ? root.innerHTML : rawHtml
  const plainText = (root.textContent ?? '').replace(/\s+/g, ' ').trim()
  const snippetSource = plainText || (opts.snippetFallback ? htmlToPlainText(opts.snippetFallback) : '')
  const snippet = truncatePlainSnippet(snippetSource, 200)
  const wordCount = countWordsFromPlain(plainText)
  const firstImageUrl = opts.needImage ? pickFirstImageFromRoot(root, validBase) : null

  return { contentHtml, plainText, snippet, wordCount, firstImageUrl }
}

/** 用 linkedom 把 HTML 片段里的 src / href / poster / srcset 相对路径补成绝对路径 */
export function resolveRelativeUrls(html: string, baseUrl: string | null): string {
  if (!html || !baseUrl) return html
  try {
    new URL(baseUrl)
  } catch {
    return html
  }

  const { document } = parseHTML(`<!doctype html><html><body><div id="__verso_root__">${html}</div></body></html>`)
  const root = document.getElementById('__verso_root__')
  if (!root) return html

  rewriteRootUrls(root, baseUrl)
  return root.innerHTML
}

/** 把 HTML 转成压缩过空白的纯文本 */
export function htmlToPlainText(html: string): string {
  if (!html) return ''
  if (!/[<&]/.test(html)) return html.replace(/\s+/g, ' ').trim()
  const { document } = parseHTML(`<!doctype html><html><body><div id="__verso_root__">${html}</div></body></html>`)
  const root = document.getElementById('__verso_root__')
  const rawText = root?.textContent ?? ''
  return rawText.replace(/\s+/g, ' ').trim()
}

/** 生成最多 maxChars 字符的纯文本摘要（不拆断代理对） */
export function makeSnippet(html: string, maxChars = 200): string {
  return truncatePlainSnippet(htmlToPlainText(html), maxChars)
}

/** 统计词数：英文按空格分词，中文按字数 ÷ 2 估算 */
export function countWords(html: string): number {
  return countWordsFromPlain(htmlToPlainText(html))
}

/** 把纯文本安全转成 HTML 段落 */
export function plainTextToHtml(text: string): string {
  const escaped = text
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
  const paragraphs = escaped
    .split(/\n{2,}/)
    .map((p) => p.trim())
    .filter(Boolean)
    .map((p) => `<p>${p.replace(/\n/g, '<br>')}</p>`)
  return paragraphs.join('')
}
