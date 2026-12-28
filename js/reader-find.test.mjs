// 正文查找：只找看得见的文字、跨行内标签、从眼前开始、译文到了和换模式后重新找、不改阅读位置和正文结构。
import { readFileSync } from 'node:fs'
import { JSDOM } from 'jsdom'
import { beforeEach, describe, expect, it } from 'vitest'

const dir = new URL('../Sources/VersoApp/Resources/reader/', import.meta.url)
const [shell, purify, bridge] = ['reader-shell.html', 'purify.min.js', 'reader-bridge.js'].map((n) => readFileSync(new URL(n, dir), 'utf8'))
const wait = (ms) => new Promise((r) => setTimeout(r, ms))
let window, document, reader, posted, y

/** 每段 400 高，一屏 600；藏着的（只看译文时的原文、只看原文时的译文）没有矩形 */
function setup({ highlights = true } = {}) {
  window = new JSDOM(shell, { runScripts: 'outside-only', url: 'https://reader.invalid/reader-shell.html' }).window
  document = window.document
  posted = []
  y = 0
  window.webkit = { messageHandlers: { verso: { postMessage: (m) => posted.push(m) } } }
  Object.defineProperty(window, 'innerHeight', { get: () => 600 })
  Object.defineProperty(window, 'scrollY', { get: () => y })
  Object.defineProperty(document.documentElement, 'scrollHeight', { get: () => 100_000 })
  window.scrollTo = (a, b) => {
    y = Math.max(0, typeof a === 'object' ? a.top : b)
    document.dispatchEvent(new window.Event('scroll'))
  }
  window.CSS = { escape: String }
  if (highlights) {
    window.CSS.highlights = new Map()
    window.Highlight = class extends Set {}
  }
  const root = () => document.getElementById('verso-article')
  const hidden = (n) => (n.closest('[data-verso-orig]') && root().classList.contains('verso-only-zh')) || (n.closest('[data-verso-for]') && root().classList.contains('verso-hide-zh'))
  const rect = (n) => {
    const b = n.closest('[data-block-id], [data-verso-for]')
    if (!b) return { top: -y, bottom: 100 - y, height: 100, left: 0, right: 600 }
    const i = Number((b.dataset.blockId ?? b.dataset.versoFor).slice(1))
    return { top: 100 + i * 400 - y, bottom: 500 + i * 400 - y, height: 400, left: 0, right: 600 }
  }
  window.Element.prototype.getClientRects = function () { return hidden(this) ? [] : [rect(this)] }
  window.Element.prototype.getBoundingClientRect = function () {
    return this === root() ? { top: 100 - y, bottom: 100 + 400 * root().querySelectorAll('[data-block-id]').length - y, height: 0 } : rect(this)
  }
  window.Range.prototype.getBoundingClientRect = function () { return rect(this.startContainer.parentElement) }
  window.Range.prototype.getClientRects = function () { return [this.getBoundingClientRect()] }
  window.eval(purify)
  window.eval(bridge)
  document.dispatchEvent(new window.Event('DOMContentLoaded'))
  reader = window.VersoReader
}
const load = (paras, extra = {}) =>
  reader.loadArticle({
    articleId: 1, segmentedHtml: paras.map((p, i) => `<p data-block-id="b${i}">${p}</p>`).join(''), blocks: {}, mode: 'bilingual', track: true,
    blockHashes: Object.fromEntries(paras.map((_, i) => [`b${i}`, `h${i}`])), header: { title: 'A Title', readingText: '', dateText: '' }, ...extra
  })
const current = () => [...window.CSS.highlights.get('verso-find-at')].map(String).join('|')
const done = (html) => ({ status: 'done', html })

describe('正文查找', () => {
  beforeEach(() => setup())

  it('不分大小写，跨行内标签，不跨段，弯引号当直引号', () => {
    load(['The <b>Qu</b>ick don’t', 'fox', 'QUICK'])
    expect(reader.find('quick', false, 'first')).toEqual({ at: 1, total: 2 })
    expect(current()).toBe('Quick')
    expect(reader.find("don't", false, 'first').total).toBe(1)
    expect(reader.find('fox quick', false, 'first').total).toBe(0)
    expect(reader.find('title', false, 'first').total).toBe(1)
  })

  it('上一处、下一处绕圈，跳到的地方在屏幕上；不算读到那儿，正文结构不变', async () => {
    load(['a hit', 'x', 'x', 'x', 'x', 'a hit'])
    const html = document.getElementById('verso-article').innerHTML
    reader.find('hit', false, 'first')
    expect(y).toBe(0)
    expect(reader.findStep(1)).toEqual({ at: 2, total: 2 })
    expect(y).toBeGreaterThan(1900)
    expect(reader.findStep(1).at).toBe(1)
    expect(reader.findStep(-1).at).toBe(2)
    await wait(500)
    expect(posted.filter((m) => m.type === 'readingPosition')).toEqual([])
    expect(document.getElementById('verso-article').innerHTML).toBe(html)
  })

  it('从眼前往后找；从搜索结果打开时几个词都标', () => {
    load(['hit', 'x', 'x', 'hit', 'word'])
    window.scrollTo(0, 900)
    expect(reader.find('hit', false, 'here')).toEqual({ at: 2, total: 2 })
    expect(reader.find('word hit', true, 'first')).toEqual({ at: 1, total: 3 })
    expect(reader.find('', false, 'here')).toEqual({ at: 0, total: 0 })
    expect(window.CSS.highlights.get('verso-find').size + window.CSS.highlights.get('verso-find-at').size).toBe(0)
  })

  it('译文到了重新找，停在原来那一处；只找看得见的一侧；没译完的不找', async () => {
    load(['x', 'cat one', 'cat two'])
    reader.find('cat', false, 'first')
    reader.findStep(1)
    reader.applyBlock('b0', done('猫 cat'), true)
    reader.applyBlock('b1', { status: 'failed', error: { message: 'cat' } }, true)
    await wait(100)
    expect(posted.filter((m) => m.type === 'find').at(-1)).toMatchObject({ at: 3, total: 3 })
    expect(document.querySelector('#verso-article').textContent).toContain('翻译失败')
    reader.setMode('original')
    await wait(100)
    expect(posted.at(-1)).toMatchObject({ type: 'find', total: 2 })
    reader.setMode('zh')
    reader.applyBlock('b1', done('猫一'), false)
    await wait(100)
    expect(posted.filter((m) => m.type === 'find').at(-1).total).toBe(2)
  })

  it('换章接着找，不滚动；没有在查找时不发消息', async () => {
    load(['hit'])
    await wait(100)
    expect(posted.some((m) => m.type === 'find')).toBe(false)
    reader.find('hit', false, 'here')
    load(['x', 'x', 'x', 'hit', 'hit'], { articleId: 2 })
    await wait(100)
    expect(posted.filter((m) => m.type === 'find').at(-1)).toMatchObject({ at: 1, total: 2 })
    expect(y).toBe(0)
  })

  it('跳过去以后上面的图片才载入：那一处留在原位；用户滚过就不管了', () => {
    let grow = 0, resized
    window.ResizeObserver = class { constructor(f) { resized = f } observe() {} }
    load(['x', 'x', 'x', 'x', 'hit'])
    const plain = window.Range.prototype.getBoundingClientRect
    window.Range.prototype.getBoundingClientRect = function () { const r = plain.call(this); return { ...r, top: r.top + grow, bottom: r.bottom + grow } }
    window.Element.prototype.getBoundingClientRect = () => ({ top: 0, bottom: 0, height: 2000 + grow })
    window.scrollBy = (a, b) => window.scrollTo(0, y + b)
    reader.find('hit', false, 'first')
    const was = y
    grow = 300
    resized()
    expect(y).toBe(was + 300)
    window.dispatchEvent(new window.Event('wheel'))
    grow = 500
    resized()
    expect(y).toBe(was + 300)
  })

  it('跳到的那一处藏起来、换了模式或换了章：正文不跟着跳', async () => {
    let resized, h = 2000
    window.ResizeObserver = class { constructor(f) { resized = f } observe() {} }
    load(['x', 'x', 'x', 'hit', 'x'])
    window.Element.prototype.getBoundingClientRect = () => ({ top: 0, bottom: 0, height: h })
    const plain = window.Range.prototype.getBoundingClientRect
    // 藏起来的 range 没有矩形，位置全是 0
    const hidden = (r) => r.collapsed || document.getElementById('verso-article').classList.contains('verso-only-zh')
    window.Range.prototype.getClientRects = function () { return hidden(this) ? [] : [plain.call(this)] }
    window.Range.prototype.getBoundingClientRect = function () { return hidden(this) ? { top: 0, bottom: 0, height: 0 } : plain.call(this) }
    window.scrollBy = (a, b) => window.scrollTo(0, y + b)
    const grow = () => { h += 100; resized() }
    reader.find('hit', false, 'first')
    reader.applyBlock('b3', done('命中'), false)
    let was = y
    expect(was).toBeGreaterThan(0)
    reader.setMode('zh')
    was = y
    grow()
    expect(y).toBe(was)
    reader.setMode('bilingual')
    await wait(100)
    reader.findStep(1)
    load(['hit', 'x', 'x'], { articleId: 2 })
    was = y
    grow()
    await wait(100)
    grow()
    expect(y).toBe(was)
  })

  it('没有自定义高亮的系统：照样数、照样跳，闪一下那一段', () => {
    setup({ highlights: false })
    load(['x', 'x', 'x', 'hit'])
    expect(reader.find('hit', false, 'first')).toEqual({ at: 1, total: 1 })
    expect(y).toBeGreaterThan(0)
    expect(document.querySelector('[data-block-id="b3"]').className).toContain('verso-block-pulse')
  })
})
