// 文末的上一篇 / 下一篇和阅读位置。jsdom 没有布局，这里给每段一个固定高度，自己算位置和滚动。
import { readFileSync } from 'node:fs'
import { JSDOM } from 'jsdom'
import { describe, expect, it } from 'vitest'

const dir = new URL('../Sources/VersoApp/Resources/reader/', import.meta.url)
const read = (name) => readFileSync(new URL(name, dir), 'utf8')
const shell = read('reader-shell.html')
const scripts = [read('purify.min.js'), read('reader-bridge.js')]

const TOP = 100 // 标题高度
const VIEW = 600
const wait = (ms) => new Promise((r) => setTimeout(r, ms))

/** 正文是一摞 heights 高的段落；ctx.heights 可以中途改，模拟图片、译文撑开 */
function setup() {
  const dom = new JSDOM(shell, { runScripts: 'outside-only', url: 'https://reader.invalid/reader-shell.html' })
  const { window } = dom
  const ctx = { window, document: window.document, posted: [], y: 0, heights: [], resized: null }
  window.webkit = { messageHandlers: { verso: { postMessage: (m) => ctx.posted.push(m) } } }
  Object.defineProperty(window, 'innerHeight', { value: VIEW })
  Object.defineProperty(window, 'scrollY', { get: () => ctx.y })
  const total = () => ctx.heights.reduce((a, b) => a + b, 0)
  window.scrollTo = (a, b) => {
    ctx.y = Math.max(0, Math.min(TOP + total() + 300 - VIEW, typeof a === 'object' ? a.top : b))
    window.document.dispatchEvent(new window.Event('scroll'))
  }
  window.scrollBy = (a, b) => window.scrollTo(0, ctx.y + (typeof a === 'object' ? a.top : b))
  window.CSS = { escape: (s) => String(s) }
  window.ResizeObserver = class {
    constructor(f) { ctx.resized = f }
    observe() {}
  }
  const rect = (top, height) => ({ top, bottom: top + height, height, left: 0, right: 600, width: 600 })
  window.Element.prototype.getClientRects = () => [1]
  window.Element.prototype.getBoundingClientRect = function () {
    if (this.id === 'verso-article') return rect(TOP - ctx.y, total())
    const id = this.getAttribute('data-block-id')
    if (!id) return rect(0, 0)
    const i = [...this.parentNode.children].indexOf(this)
    return rect(TOP - ctx.y + ctx.heights.slice(0, i).reduce((a, b) => a + b, 0), ctx.heights[i])
  }
  scripts.forEach((s) => window.eval(s))
  window.document.dispatchEvent(new window.Event('DOMContentLoaded'))
  ctx.reader = window.VersoReader
  ctx.positions = () => ctx.posted.filter((m) => m.type === 'readingPosition')
  return ctx
}

/** hashes 每段一个，段落 id 按位置编 b0、b1… */
function load(ctx, hashes, extra = {}) {
  ctx.heights = extra.heights || hashes.map(() => 400)
  return ctx.reader.loadArticle({
    articleId: 1, blocks: {}, running: false, mode: 'bilingual', lang: 'en', header: { title: 'T', dateText: '今天' },
    segmentedHtml: hashes.map((h, i) => `<p data-block-id="b${i}">${h}</p>`).join(''),
    track: true, blockHashes: Object.fromEntries(hashes.map((h, i) => ['b' + i, h])), ...extra
  })
}
const scroll = (ctx, y) => ctx.window.scrollTo(0, y)
const five = ['h0', 'h1', 'h2', 'h3', 'h4'] // 正文 2000，滚到 1500 时末尾露出来

describe.concurrent('阅读位置', () => {
  it('滚动停下后上报段落 hash、段内比例和百分比', async () => {
    const ctx = setup()
    load(ctx, five)
    scroll(ctx, 600) // b1 占 500–900
    expect(ctx.positions()).toEqual([])
    await wait(450)
    expect(ctx.positions()).toEqual([{ type: 'readingPosition', articleId: 1, end: false, percent: 40, blockHash: 'h1', blockOffset: 0.25 }])
  })

  it('打开不滚动、一屏放得下：不上报', async () => {
    const ctx = setup()
    load(ctx, five)
    await wait(450)
    load(ctx, ['h0'], { articleId: 2 })
    scroll(ctx, 50)
    await wait(450)
    expect(ctx.positions()).toEqual([])
  })

  it('没带 track（手机端）：不上报，也不加导航', async () => {
    const ctx = setup()
    load(ctx, five, { track: undefined, blockHashes: undefined })
    scroll(ctx, 600)
    await wait(450)
    load(ctx, five, { articleId: 2, track: undefined, restore: undefined })
    expect(ctx.positions()).toEqual([])
    expect(ctx.y).toBe(0)
    expect(ctx.document.getElementById('verso-end')).toBeNull()
  })

  it('没停稳就换文章：先把上一篇的位置报掉', () => {
    const ctx = setup()
    load(ctx, five)
    scroll(ctx, 600)
    load(ctx, ['x0', 'x1', 'x2', 'x3', 'x4'], { articleId: 2 })
    expect(ctx.positions()).toMatchObject([{ articleId: 1, percent: 40, blockHash: 'h1' }])
    expect(ctx.y).toBe(0)
  })

  it('读到末尾只报一次 end，往回滚不再记', async () => {
    const ctx = setup()
    load(ctx, five)
    scroll(ctx, 1490)
    await wait(450)
    scroll(ctx, 600)
    await wait(450)
    expect(ctx.positions()).toMatchObject([{ end: true }])
  })

  it('takePosition 取走还没报的，不重复', async () => {
    const ctx = setup()
    load(ctx, five)
    expect(ctx.reader.takePosition()).toBeNull()
    scroll(ctx, 600)
    expect(ctx.reader.takePosition()).toMatchObject({ articleId: 1, blockHash: 'h1' })
    await wait(450)
    expect(ctx.positions()).toEqual([])
  })

  it('两段之间的大图在屏幕顶上：记上一段的末尾', async () => {
    const ctx = setup()
    ctx.reader.loadArticle({
      articleId: 1, segmentedHtml: '<p data-block-id="b0">a</p><figure></figure><p data-block-id="b1">b</p><p data-block-id="b2">c</p>',
      track: true, blockHashes: { b0: 'h0', b1: 'h1', b2: 'h2' }
    })
    ctx.heights = [200, 800, 400, 800]
    scroll(ctx, 350)
    await wait(450)
    expect(ctx.positions()).toMatchObject([{ blockHash: 'h0', blockOffset: 1 }])
  })

  it('恢复：先按段落 hash，段落移了位置也对得上', () => {
    const ctx = setup()
    load(ctx, ['new', 'h0', 'h1', 'h2', 'h3'], { restore: { percent: 40, blockHash: 'h1', blockOffset: 0.25 } })
    expect(ctx.y).toBe(1000)
  })

  it('恢复：找不到段落按百分比；同样内容的有几段取最近的', () => {
    const ctx = setup()
    load(ctx, five, { restore: { percent: 40, blockHash: 'gone', blockOffset: 0.5 } })
    expect(ctx.y).toBe(600)
    load(ctx, ['same', 'h1', 'same', 'h3', 'same'], { articleId: 2, restore: { percent: 60, blockHash: 'same', blockOffset: 0 } })
    expect(ctx.y).toBe(900)
  })

  it('恢复后末尾已经露出来（窗口变大了）：算读完；还没露出来的不算', async () => {
    const ctx = setup()
    load(ctx, ['h0', 'h1'], { restore: { percent: 50, blockHash: 'h1', blockOffset: 0.5 } })
    const other = setup()
    load(other, five, { restore: { percent: 40, blockHash: 'h1', blockOffset: 0 } })
    await wait(3100)
    expect(ctx.positions()).toMatchObject([{ articleId: 1, end: true }])
    expect(other.positions()).toEqual([])
  })

  it('恢复后图片撑开正文：跟着修正；用户一滚就不再动', async () => {
    const ctx = setup()
    load(ctx, five, { restore: { percent: 40, blockHash: 'h1', blockOffset: 0 } })
    expect(ctx.y).toBe(500)
    ctx.heights = [700, 400, 400, 400, 400]
    ctx.resized()
    expect(ctx.y).toBe(800)
    await wait(450)
    expect(ctx.positions()).toEqual([])
    ctx.window.dispatchEvent(new ctx.window.Event('wheel'))
    ctx.heights = [900, 400, 400, 400, 400]
    ctx.resized()
    expect(ctx.y).toBe(800)
    scroll(ctx, 900)
    await wait(450)
    expect(ctx.positions()).toHaveLength(1)
  })

  it('停下以后图片把正文撑开：眼前换了内容，重报；没滚动过的不报', async () => {
    const ctx = setup()
    load(ctx, five)
    ctx.heights = [500, 400, 400, 400, 400]
    ctx.resized()
    await wait(450)
    expect(ctx.positions()).toEqual([])
    scroll(ctx, 700)
    await wait(450)
    expect(ctx.positions().at(-1)).toMatchObject({ blockHash: 'h1' })
    ctx.heights = [1000, 400, 400, 400, 400]
    ctx.resized()
    await wait(450)
    expect(ctx.positions()).toHaveLength(2)
    expect(ctx.positions().at(-1)).toMatchObject({ blockHash: 'h0', blockOffset: 0.6 })
  })

  it('撑开后没等到回调就换文章：按换之前眼前的内容报', async () => {
    const ctx = setup()
    load(ctx, five)
    scroll(ctx, 700)
    await wait(450)
    ctx.heights = [1000, 400, 400, 400, 400]
    ctx.reader.loadArticle({ articleId: 2, segmentedHtml: '<p data-block-id="b0">x</p>', track: true, blockHashes: {} })
    expect(ctx.positions().at(-1)).toMatchObject({ articleId: 1, blockHash: 'h0', blockOffset: 0.6 })
  })

  it('导出 PDF 时换了排版：不滚动，也不上报', async () => {
    const ctx = setup()
    load(ctx, five, { restore: { percent: 40, blockHash: 'h1', blockOffset: 0 } })
    await ctx.reader.setPrintMode(true)
    ctx.heights = [100, 100, 100, 100, 100]
    ctx.resized()
    expect(ctx.y).toBe(500)
    await wait(450)
    expect(ctx.positions()).toEqual([])
  })

  it('手动标为已读后：图片撑开正文不再上报，接着滚才报', async () => {
    const ctx = setup()
    load(ctx, five)
    scroll(ctx, 600)
    await wait(450)
    ctx.reader.forgetPosition()
    ctx.heights = [500, 400, 400, 400, 400]
    ctx.resized()
    await wait(450)
    expect(ctx.positions()).toHaveLength(1)
    scroll(ctx, 700)
    await wait(450)
    expect(ctx.positions()).toHaveLength(2)
  })

  it('跳回原文滚到高亮：不改读到哪；跳之前没报的先报', async () => {
    const ctx = setup()
    Object.defineProperty(ctx.document.documentElement, 'scrollHeight', { get: () => 2400 })
    load(ctx, five)
    scroll(ctx, 1000)
    ctx.reader.setHighlights([{ excerptId: 7, color: 'yellow', startBlockId: 'b0', startOffset: 0, endBlockId: 'b0', endOffset: 2, exact: 'h0', prefix: '', suffix: '' }])
    expect(ctx.reader.scrollToHighlight(7)).toBe(true)
    await wait(450)
    expect(ctx.y).toBeLessThan(600)
    expect(ctx.positions()).toMatchObject([{ percent: expect.closeTo(66.7, 1) }])
  })

  it('同一篇换成全文：留在原来那段，按新正文重报百分比', async () => {
    const ctx = setup()
    load(ctx, ['h0', 'h1', 'h2'])
    scroll(ctx, 600)
    load(ctx, ['lead', 'h0', 'h1', 'h2', 'h3', 'h4'], { reload: true, restore: { percent: 99, blockHash: null, blockOffset: 0 } })
    expect(ctx.y).toBe(1000)
    ctx.window.dispatchEvent(new ctx.window.Event('wheel'))
    await wait(450)
    expect(ctx.positions().at(-1)).toMatchObject({ articleId: 1, end: false, blockHash: 'h1' })
    expect(ctx.positions().at(-1).percent).toBeCloseTo(52.6, 1)
  })

  it('同一篇换成全文、原来那段没了：滚动距离不变；停在开头的仍在开头', () => {
    const ctx = setup()
    load(ctx, ['h0', 'h1', 'h2'])
    scroll(ctx, 600)
    load(ctx, ['a', 'b', 'c', 'd', 'e', 'f'], { reload: true })
    expect(ctx.y).toBe(600)
    load(ctx, five, { articleId: 2 })
    load(ctx, five, { articleId: 2, reload: true, restore: { percent: 40, blockHash: 'h1', blockOffset: 0 } })
    expect(ctx.y).toBe(0)
  })

  it('网页进程重启后重载：用库里的位置', () => {
    const ctx = setup()
    load(ctx, five, { reload: true, restore: { percent: 40, blockHash: 'h1', blockOffset: 0.25 } })
    expect(ctx.y).toBe(600)
  })
})

describe('文末的上一篇 / 下一篇', () => {
  const nav = { prev: { id: 11, title: '怎样留白', time: '2 天前' }, next: { id: 13, title: '<b>地铁图</b>', time: '3 天前' } }
  const end = (ctx) => ctx.document.getElementById('verso-end')

  it('画在正文容器外面，文字不当 HTML，打印时隐藏', () => {
    const ctx = setup()
    load(ctx, five, { nav })
    expect(ctx.document.getElementById('verso-article').contains(end(ctx))).toBe(false)
    expect(end(ctx).getAttribute('data-print')).toBe('hide')
    expect(end(ctx).textContent).toBe('上一篇怎样留白2 天前下一篇<b>地铁图</b>3 天前')
  })

  it('点上一篇、下一篇', () => {
    const ctx = setup()
    load(ctx, five, { nav })
    end(ctx).querySelector('.verso-end-next .verso-end-title').dispatchEvent(new ctx.window.MouseEvent('click', { bubbles: true }))
    expect(ctx.posted.at(-1)).toEqual({ type: 'openNeighbor', articleId: 1, targetId: 13 })
    end(ctx).querySelector('.verso-end-prev').click()
    expect(ctx.posted.at(-1)).toEqual({ type: 'openNeighbor', articleId: 1, targetId: 11 })
  })

  it('正文里带同名属性的链接照常当链接', () => {
    const ctx = setup()
    ctx.reader.loadArticle({ articleId: 1, segmentedHtml: '<p data-block-id="b0"><a href="https://a.test/" data-verso-nav="5">x</a></p>', nav, track: true })
    ctx.document.querySelector('#verso-article a').dispatchEvent(new ctx.window.MouseEvent('click', { bubbles: true, cancelable: true }))
    expect(ctx.posted.filter((m) => m.type === 'openNeighbor')).toEqual([])
    expect(ctx.posted.at(-1)).toMatchObject({ type: 'openLink', url: 'https://a.test/' })
  })

  it('没有的那一侧不显示；换成 null、换到没有导航的文章后去掉', () => {
    const ctx = setup()
    load(ctx, five, { nav })
    ctx.reader.setNav({ next: nav.next })
    expect(end(ctx).querySelector('.verso-end-prev')).toBeNull()
    ctx.reader.setNav(null)
    expect(end(ctx).hidden).toBe(true)
    ctx.reader.setNav(nav)
    expect(end(ctx).hidden).toBe(false)
    load(ctx, five, { articleId: 2 })
    expect(end(ctx).hidden).toBe(true)
  })

  it('百分比只算正文，不算导航卡片', async () => {
    const ctx = setup()
    load(ctx, five, { nav })
    scroll(ctx, 1500)
    await wait(30)
    expect(ctx.posted.filter((m) => m.type === 'scrollProgress').at(-1).percent).toBe(100)
  })
})
