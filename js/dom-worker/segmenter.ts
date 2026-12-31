// 把文章 HTML 切成可翻译的段落（docs/方案.md §4.1、§4.2）。
// 输出：带 data-block-id 的原文 HTML + 每段要发给模型的精简行内 HTML。

import { parseHTML } from 'linkedom'

export interface SegBlock {
  id: string
  /** 发给模型的内容：只保留 a[data-i] / strong / em / code / sup / sub */
  source: string
  /** source 里 <a data-i="n"> 对应的真实地址 */
  links: string[]
  /** 纯文本，用于估算和上下文 */
  text: string
  /** 段落原文的 hash，用作译文缓存键 */
  hash: string
  kind: 'heading' | 'text'
  skipped: boolean
}

export interface Segmented {
  segmentedHtml: string
  blocks: SegBlock[]
}

const BLOCK_TAGS = new Set(['P', 'H1', 'H2', 'H3', 'H4', 'H5', 'H6', 'LI', 'BLOCKQUOTE', 'FIGCAPTION', 'DT', 'DD', 'TD', 'TH'])
const CONTAINER_TAGS = new Set([...BLOCK_TAGS, 'DIV', 'SECTION', 'ARTICLE', 'UL', 'OL', 'DL', 'TABLE', 'PRE', 'FIGURE', 'HEADER', 'FOOTER', 'ASIDE', 'NAV', 'MAIN', 'FORM', 'HR'])
const NESTED_LIST = new Set(['UL', 'OL', 'P', 'DIV', 'BLOCKQUOTE', 'PRE', 'TABLE', 'DL', 'FIGURE'])
const INLINE_KEEP: Record<string, string> = { A: 'a', STRONG: 'strong', B: 'strong', EM: 'em', I: 'em', CODE: 'code', SUP: 'sup', SUB: 'sub' }
const DROP = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE'])
const DROP_INLINE = new Set(['IMG', 'SVG', 'VIDEO', 'AUDIO', 'IFRAME', 'PICTURE', 'SOURCE', 'BUTTON', 'INPUT', 'MATH', 'BR'])

const CJK = /[㐀-鿿豈-﫿]/g

// linkedom 的节点类型比较宽，这里只用到少量属性
type El = Element
type N = Node

/** linkedom 的 querySelectorAll 类型较宽，这里统一收窄成 Element[] */
function qa(root: { querySelectorAll(sel: string): unknown }, sel: string): El[] {
  return Array.from(root.querySelectorAll(sel) as ArrayLike<El>)
}

function isElement(n: N): n is El {
  return n.nodeType === 1
}

function hasAncestor(el: El, tags: Set<string>, root: El): boolean {
  for (let p = el.parentElement; p && p !== root; p = p.parentElement) if (tags.has(p.tagName)) return true
  return false
}

function hasDescendant(el: El, tags: Set<string>): boolean {
  for (const d of qa(el, '*')) if (tags.has(d.tagName)) return true
  return false
}

export function normalizeSpace(s: string): string {
  return s.replace(/\s+/g, ' ').trim()
}

export function shouldSkip(text: string): boolean {
  const t = normalizeSpace(text)
  if (t.length < 4) return true
  if (!/[A-Za-z]{2,}/.test(t)) return true // 纯数字、标点、符号
  if (/^(https?:\/\/|www\.)\S+$/i.test(t)) return true // 纯网址
  const cjk = (t.match(CJK) ?? []).length
  const letters = t.replace(/[\s\p{P}\p{S}\d]/gu, '').length
  return letters > 0 && cjk / letters > 0.4
}

/** 把一个块的内容转成发给模型的精简 HTML */
function toSource(nodes: N[], doc: Document): { source: string; links: string[] } {
  const links: string[] = []
  const out = doc.createElement('div')

  const copy = (n: N, parent: El): void => {
    if (n.nodeType === 3) {
      parent.appendChild(doc.createTextNode(n.textContent ?? ''))
      return
    }
    if (!isElement(n) || DROP.has(n.tagName) || DROP_INLINE.has(n.tagName)) return
    const keep = INLINE_KEEP[n.tagName]
    if (keep) {
      const el = doc.createElement(keep)
      if (keep === 'a') {
        const href = n.getAttribute('href') ?? ''
        el.setAttribute('data-i', String(links.length))
        links.push(href)
      }
      for (const c of Array.from(n.childNodes)) copy(c, el)
      parent.appendChild(el)
    } else {
      for (const c of Array.from(n.childNodes)) copy(c, parent)
    }
  }

  for (const n of nodes) copy(n, out)
  return { source: normalizeSpace(out.innerHTML), links }
}

// 实际 sha256 由 Swift 侧用 CryptoKit 计算，这里原样返回待哈希的原始输入（dom-worker-entry.ts 映射为 hashInput）。
function hashOf(s: string): string {
  return s
}

const LOOSE_CONTAINERS = new Set(['DIV', 'SECTION', 'ARTICLE', 'MAIN', 'HEADER', 'FOOTER', 'ASIDE'])

function isBr(n: N | null): boolean {
  return !!n && isElement(n) && n.tagName === 'BR'
}

function nextSignificant(n: N): N | null {
  let x = n.nextSibling
  while (x && x.nodeType === 3 && !(x.textContent ?? '').trim()) x = x.nextSibling
  return x
}

/**
 * 处理「散装文字」：容器里直接放文字、用 <br><br> 分段、中间夹着 div/blockquote 的写法（MacRumors 等 WordPress 站常见）。
 * 把每一段连续的行内内容包进 <span data-verso-lead>，在双 <br> 和块级元素处断开。
 */
function wrapLooseRuns(container: El, doc: Document): void {
  const children = Array.from(container.childNodes)
  const hasBlockChild = children.some((c) => isElement(c) && CONTAINER_TAGS.has(c.tagName))
  const hasDoubleBr = children.some((c) => isBr(c) && isBr(nextSignificant(c)))
  if (!hasBlockChild && !hasDoubleBr) return

  let run: N[] = []
  const flush = (): void => {
    const text = normalizeSpace(run.map((n) => n.textContent ?? '').join(''))
    if (text) {
      const span = doc.createElement('span')
      span.setAttribute('data-verso-lead', '')
      container.insertBefore(span, run[0]!)
      for (const n of run) span.appendChild(n)
    }
    run = []
  }
  for (const c of children) {
    if (isElement(c) && CONTAINER_TAGS.has(c.tagName)) {
      flush()
    } else if (isBr(c) && (isBr(nextSignificant(c)) || isBr(run.length ? c.previousSibling : null))) {
      flush()
    } else if (isBr(c) && run.length === 0) {
      // 段首的单个 <br>，不并入段落
    } else {
      run.push(c)
    }
  }
  flush()
}

export function segment(html: string): Segmented {
  const { document } = parseHTML(`<!doctype html><html><body><div id="verso-root">${html}</div></body></html>`)
  const root = document.getElementById('verso-root') as El
  for (const el of qa(root, 'script,style,noscript,template')) el.remove()

  // 0. 散装文字分段（根节点和通用容器，不处理段落类标签内部）
  for (const el of [root, ...qa(root, '*')]) {
    if ((el === root || LOOSE_CONTAINERS.has(el.tagName)) && !hasAncestor(el, new Set([...BLOCK_TAGS, 'PRE']), root)) {
      wrapLooseRuns(el, document)
    }
  }

  // 1. 找出所有「叶子块」及特殊情况
  const targets: Array<{ el: El; nodes: N[]; skip: boolean; kind: SegBlock['kind'] }> = []

  for (const el of qa(root, '*')) {
    const tag = el.tagName

    if (el.hasAttribute('data-verso-lead')) {
      if (!hasAncestor(el, new Set([...BLOCK_TAGS, 'PRE']), root)) {
        targets.push({ el, nodes: Array.from(el.childNodes), skip: false, kind: 'text' })
      }
      continue
    }

    if (tag === 'PRE') {
      if (!hasAncestor(el, new Set(['PRE']), root)) targets.push({ el, nodes: [], skip: true, kind: 'text' })
      continue
    }
    if (hasAncestor(el, new Set(['PRE']), root)) continue

    if (BLOCK_TAGS.has(tag)) {
      if (!hasDescendant(el, BLOCK_TAGS) && !hasDescendant(el, new Set(['PRE', 'DIV', 'TABLE']))) {
        targets.push({ el, nodes: Array.from(el.childNodes), skip: false, kind: /^H[1-6]$/.test(tag) ? 'heading' : 'text' })
        continue
      }
      // <li>自己的文字<ul>子列表</ul></li>：把子列表之前的行内内容包成一个块
      if (tag === 'LI' || tag === 'DD' || tag === 'BLOCKQUOTE' || tag === 'TD' || tag === 'TH') {
        const lead: N[] = []
        for (const c of Array.from(el.childNodes)) {
          if (isElement(c) && (NESTED_LIST.has(c.tagName) || CONTAINER_TAGS.has(c.tagName))) break
          lead.push(c)
        }
        if (normalizeSpace(lead.map((n) => n.textContent ?? '').join('')).length > 0) {
          const span = document.createElement('span')
          span.setAttribute('data-verso-lead', '')
          el.insertBefore(span, lead[0]!)
          for (const n of lead) span.appendChild(n)
          targets.push({ el: span, nodes: Array.from(span.childNodes), skip: false, kind: 'text' })
        }
      }
      continue
    }

    // 老博客：没有 <p>、用 <div> + <br> 分段
    if (tag === 'DIV' && !hasDescendant(el, CONTAINER_TAGS) && !el.querySelector('[data-verso-lead]') && normalizeSpace(el.textContent ?? '').length >= 20) {
      targets.push({ el, nodes: Array.from(el.childNodes), skip: false, kind: 'text' })
    }
  }

  // 整篇没有任何块标签、只有裸文本：把整个根当作一段
  if (targets.length === 0 && normalizeSpace(root.textContent ?? '').length > 0) {
    const wrap = document.createElement('div')
    while (root.firstChild) wrap.appendChild(root.firstChild)
    root.appendChild(wrap)
    targets.push({ el: wrap, nodes: Array.from(wrap.childNodes), skip: false, kind: 'text' })
  }

  // 2. 打标记、生成发给模型的内容
  const blocks: SegBlock[] = []
  targets.forEach((t, i) => {
    const id = `b${i}`
    t.el.setAttribute('data-block-id', id)
    const text = normalizeSpace(t.nodes.map((n) => n.textContent ?? '').join(' '))
    const { source, links } = t.skip ? { source: '', links: [] } : toSource(t.nodes, document)
    // 书里藏起来的段落（BookStyle.swift）不翻译：译文会露出来
    const skipped = t.skip || shouldSkip(text) || !!t.el.closest('[data-verso-hidden]')
    blocks.push({ id, source, links, text, hash: hashOf(t.skip ? (t.el.textContent ?? '') : source), kind: t.kind, skipped })
  })

  return { segmentedHtml: root.innerHTML, blocks }
}

// ---------- 译文回收 ----------

const ALLOWED_OUT = new Set(['A', 'STRONG', 'EM', 'CODE', 'SUP', 'SUB'])

function tagSignature(html: string): string {
  const { document } = parseHTML(`<!doctype html><html><body><div id="r">${html}</div></body></html>`)
  const tags = qa(document.getElementById('r')!, '*').map((e) => e.tagName)
  return tags.sort().join(',')
}

function escapeText(s: string): string {
  return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
}

/**
 * 把模型返回的译文变成可以安全插入的 HTML：
 * - 只允许 a / strong / em / code / sup / sub；标签和原文对不上就退回纯文本
 * - <a data-i="n"> 还原成原文的真实地址（只允许 http/https）
 */
export function restoreTranslation(translated: string, block: Pick<SegBlock, 'source' | 'links'>): { html: string; plainFallback: boolean } {
  const { document } = parseHTML(`<!doctype html><html><body><div id="r">${translated}</div></body></html>`)
  const r = document.getElementById('r') as El
  const all = qa(r, '*')
  const badTag = all.some((e) => !ALLOWED_OUT.has(e.tagName))
  const sameTags = tagSignature(translated) === tagSignature(block.source)

  if (badTag || !sameTags) {
    return { html: escapeText(normalizeSpace(r.textContent ?? '')), plainFallback: true }
  }

  for (const e of all) {
    for (const attr of Array.from(e.attributes as ArrayLike<Attr>)) if (!(e.tagName === 'A' && attr.name === 'data-i')) e.removeAttribute(attr.name)
    if (e.tagName === 'A') {
      const i = Number(e.getAttribute('data-i'))
      const href = block.links[i]
      e.removeAttribute('data-i')
      if (href && /^https?:\/\//i.test(href)) {
        e.setAttribute('href', href)
      } else {
        e.replaceWith(...Array.from(e.childNodes))
      }
    }
  }
  return { html: normalizeSpace(r.innerHTML), plainFallback: false }
}
