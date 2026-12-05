// dom-worker.js 的入口：在 JavaScriptCore 里提供全局 VersoDOM（契约 §3）。
// 入参出参都是 JSON 字符串。hash 不在 JS 里算：segmenter.ts 的 hashOf 在打包时被换成原样返回，
// 这里把它改名为 hashInput 交给 Swift 用 CryptoKit 算 sha256。

import { parseHTML } from 'linkedom'
import { Readability } from '@mozilla/readability'
import { restoreTranslation, segment } from '../../src/main/services/translation/segmenter'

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
  }
}

;(globalThis as unknown as { VersoDOM: typeof VersoDOM }).VersoDOM = VersoDOM
