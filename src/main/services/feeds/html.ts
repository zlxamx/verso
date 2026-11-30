import { parseHTML } from 'linkedom'

const SKIP_PROTOCOL_RE = /^(?:mailto:|tel:|javascript:|data:|blob:|about:|#)/i
const CJK_RE = /[\u4e00-\u9fff\u3400-\u4dbf\uf900-\ufaff]/g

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
  return srcset
    .split(',')
    .map((part) => {
      const trimmed = part.trim()
      if (!trimmed) return part
      const spaceIdx = trimmed.search(/\s/)
      if (spaceIdx === -1) {
        return resolveAttrUrl(trimmed, baseUrl)
      }
      const urlPart = trimmed.slice(0, spaceIdx)
      const descriptor = trimmed.slice(spaceIdx)
      return `${resolveAttrUrl(urlPart, baseUrl)}${descriptor}`
    })
    .join(', ')
}

/** 用 linkedom 把 HTML 片段里的 src / href / poster / srcset 相对路径补成绝对路径 */
export function resolveRelativeUrls(html: string, baseUrl: string | null): string {
  if (!html || !baseUrl) return html
  try {
    // 校验 baseUrl 可解析
    new URL(baseUrl)
  } catch {
    return html
  }

  const { document } = parseHTML(`<!doctype html><html><body><div id="__verso_root__">${html}</div></body></html>`)
  const root = document.getElementById('__verso_root__')
  if (!root) return html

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

  return root.innerHTML
}

/** 把 HTML 转成压缩过空白的纯文本 */
export function htmlToPlainText(html: string): string {
  if (!html) return ''
  const { document } = parseHTML(`<!doctype html><html><body><div id="__verso_root__">${html}</div></body></html>`)
  const root = document.getElementById('__verso_root__')
  const rawText = root?.textContent ?? ''
  return rawText.replace(/\s+/g, ' ').trim()
}

/** 生成最多 maxChars 字符的纯文本摘要（不拆断代理对） */
export function makeSnippet(html: string, maxChars = 200): string {
  const plain = htmlToPlainText(html)
  if (plain.length <= maxChars) return plain
  const chars = Array.from(plain)
  let out = ''
  for (const ch of chars) {
    if (out.length + ch.length > maxChars) break
    out += ch
  }
  return out.trimEnd()
}

/** 统计词数：英文按空格分词，中文按字数 ÷ 2 估算 */
export function countWords(html: string): number {
  const plain = htmlToPlainText(html)
  if (!plain) return 0
  const cjkMatches = plain.match(CJK_RE)
  const cjkCount = cjkMatches ? cjkMatches.length : 0
  const withoutCjk = plain.replace(CJK_RE, ' ').trim()
  const nonCjkWords = withoutCjk ? withoutCjk.split(/\s+/).filter(Boolean).length : 0
  return nonCjkWords + Math.round(cjkCount / 2)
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
