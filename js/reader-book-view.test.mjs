// 图书阅读视图用到的网页行为：章末停住、读到章末照样记位置、注释就地弹出、没有常驻目录。版面同 reader-position.test.mjs，自己算。
import { readFileSync } from 'node:fs'
import { JSDOM } from 'jsdom'
import { describe, expect, it } from 'vitest'

const dir = new URL('../Sources/VersoApp/Resources/reader/', import.meta.url)
const read = (name) => readFileSync(new URL(name, dir), 'utf8')
const [shell, purify, bridge] = ['book-shell.html', 'purify.min.js', 'reader-bridge.js'].map(read)
const wait = (ms) => new Promise((r) => setTimeout(r, ms))
const VIEW = 600

/** 每段 400 高；文末导航接在正文后面，150 高。正文右边在 640，默认窗口窄、放不下旁注 */
function setup(width = 800) {
  const { window } = new JSDOM(shell, { runScripts: 'outside-only', url: 'https://reader.invalid/book-shell.html' })
  const ctx = { window, document: window.document, posted: [], y: 0, count: 0, width }
  window.webkit = { messageHandlers: { verso: { postMessage: (m) => ctx.posted.push(m) } } }
  Object.defineProperty(window, 'innerHeight', { get: () => VIEW })
  Object.defineProperty(window, 'innerWidth', { get: () => ctx.width })
  Object.defineProperty(window, 'scrollY', { get: () => ctx.y })
  const body = () => ctx.count * 400
  Object.defineProperty(window.document.documentElement, 'scrollHeight', { get: () => body() + 250, configurable: true })
  window.scrollTo = (a, b) => {
    ctx.y = Math.max(0, Math.min(Math.max(0, body() + 250 - VIEW), typeof a === 'object' ? a.top : b))
    window.document.dispatchEvent(new window.Event('scroll'))
  }
  window.CSS = { escape: (s) => String(s) }
  const rect = (top, height) => ({ top, bottom: top + height, height, left: 40, right: 640, width: 600 })
  window.Element.prototype.getClientRects = () => [1]
  window.Element.prototype.getBoundingClientRect = function () {
    if (this.id === 'verso-article') return rect(-ctx.y, body())
    if (this.id === 'verso-end') return rect(body() - ctx.y, 150)
    if (this.closest('#verso-margin')) return rect((parseFloat(this.style.top) || 0) - ctx.y, 60)
    if (this.id === 'verso-note') return rect((parseFloat(this.style.top) || 0) - ctx.y, 100)
    const p = this.closest('[data-block-id]')
    return p ? rect(400 * [...p.parentNode.children].indexOf(p) - ctx.y, 400) : rect(0, 0)
  }
  window.eval(purify)
  window.eval(bridge)
  window.document.dispatchEvent(new window.Event('DOMContentLoaded'))
  ctx.reader = window.VersoReader
  ctx.of = (type) => ctx.posted.filter((m) => m.type === type)
  ctx.load = (count, extra = {}) => {
    ctx.count = count
    const ids = Array.from({ length: count }, (_, i) => i)
    ctx.reader.loadArticle({
      articleId: 11, blocks: {}, running: false, mode: 'bilingual', lang: 'en', header: null, book: 7, track: true,
      segmentedHtml: ids.map((i) => `<p data-block-id="b${i}">p${i}</p>`).join(''), blockHashes: Object.fromEntries(ids.map((i) => ['b' + i, 'h' + i])), ...extra
    })
  }
  ctx.end = () => window.document.getElementById('verso-end')
  return ctx
}

describe.concurrent('图书阅读视图', () => {
  it('百分比往下取整，到底才是 100；文章仍四舍五入', async () => {
    for (const [book, want] of [[7, 99], [null, 100]]) {
      const ctx = setup()
      ctx.load(100, { book, track: book != null })
      const last = () => ctx.of('scrollProgress').at(-1).percent
      ctx.window.scrollTo(0, (book != null ? 40000 : 40250) * 0.996 - VIEW * 0.996)
      await wait(50)
      expect(last()).toBe(want)
      ctx.window.scrollTo(0, 99999)
      await wait(50)
      expect(last()).toBe(100)
    }
  })

  it('翻译从一章中间开始：上面的译文插进来，正在读的那段不动，也不算用户滚过；文章带 steady 才这样', async () => {
    const zh = (t) => ({ status: 'done', html: `<p>${t}</p>`, text: t })
    for (const [book, steady] of [[7], [null], [null, true]]) {
      const ctx = setup()
      ctx.window.scrollBy = (_, d) => ctx.window.scrollTo(0, ctx.y + d)
      ctx.load(10, { book, steady })
      ctx.window.dispatchEvent(new ctx.window.Event('wheel'))
      ctx.window.scrollTo(0, 2100)
      ctx.reader.takePosition()
      const at = () => ctx.document.querySelector('[data-block-id="b5"]').getBoundingClientRect().top
      const before = at()
      ctx.reader.applyBlock('b1', zh('一'), true)
      ctx.reader.applyBlock('b8', zh('八'), true)
      ctx.reader.applyBlock('b2', zh('二'), true)
      expect(at() - before).toBe(book || steady ? 0 : 800)
      if (book || steady) expect(ctx.y).toBe(2900)
    }
  })

  it('章末是「上一章 / 下一章」；点了只通知 App，不自己接着滚', () => {
    const ctx = setup()
    ctx.load(3, { nav: { unit: '章', prev: { id: 10, title: '渡口', time: '' }, next: { id: 12, title: '灯塔看守', time: '' } } })
    expect(ctx.end().textContent).toBe('上一章渡口下一章灯塔看守')
    expect(ctx.end().getAttribute('aria-label')).toBe('上一章和下一章')
    ctx.window.scrollTo(0, 99999)
    expect(ctx.of('openNeighbor')).toEqual([])
    ctx.end().querySelector('.verso-end-next').click()
    expect(ctx.of('openNeighbor')).toEqual([{ type: 'openNeighbor', articleId: 11, targetId: 12 }])
  })

  it('最后一章显示读完，上一章还在', () => {
    const ctx = setup()
    ctx.load(3, { nav: { unit: '章', prev: { id: 10, title: '渡口', time: '' }, finished: { title: '读完了', text: '《潮汐表》已标为读完。', action: '回到书架' } } })
    expect(ctx.end().textContent).toBe('读完了《潮汐表》已标为读完。回到书架上一章渡口')
    ctx.end().querySelector('.verso-end-last button').click()
    expect(ctx.of('backToList').length).toBe(1)
    ctx.reader.setNav({ prev: { id: 1, title: 'a', time: '' }, next: { id: 2, title: 'b', time: '' } })
    expect(ctx.end().textContent).toBe('上一篇a下一篇b')
    expect(ctx.end().className).toBe('')
  })

  it('「下一章」整个露出来才算到章末，空格这时才换章', () => {
    const ctx = setup()
    ctx.load(3, { nav: { unit: '章', next: { id: 12, title: 'n', time: '' } } })
    expect(ctx.reader.atEnd()).toBe(false)
    ctx.window.scrollTo(0, 610) // 正文末尾露出来了，导航只露了一点
    expect(ctx.reader.atEnd()).toBe(false)
    ctx.window.scrollTo(0, 99999)
    expect(ctx.reader.atEnd()).toBe(true)
    ctx.reader.setNav(null)
    expect(ctx.reader.atEnd()).toBe(false)
  })

  it('读到章末报 end，翻回去继续报；文章读到末尾就不再报', async () => {
    const run = async (extra) => {
      const ctx = setup()
      ctx.load(5, extra)
      for (const y of [99999, 800, 400]) {
        ctx.window.scrollTo(0, y)
        await wait(450)
      }
      return ctx.of('readingPosition')
    }
    const [book, article] = await Promise.all([run({}), run({ book: null })])
    expect(book.map((p) => [p.end, p.blockHash])).toEqual([[true, 'h4'], [false, 'h2'], [false, 'h1']])
    expect(article.map((p) => p.end)).toEqual([true])
  })

  it('一屏放得下的章，停一会儿算读到章末；还没到末尾的不算', async () => {
    const [short, long] = [setup(), setup()]
    short.load(1)
    long.load(5)
    await wait(3100)
    expect(short.of('readingPosition')).toEqual([{ type: 'readingPosition', articleId: 11, end: true, percent: 100, blockHash: 'h0', blockOffset: 0, settled: true }])
    expect(long.of('readingPosition')).toEqual([])
  })

  it('随时能问现在停在哪，没动过也给', () => {
    const ctx = setup()
    expect(ctx.reader.position()).toBe(null)
    ctx.load(5)
    expect(ctx.reader.position()).toMatchObject({ articleId: 11, end: false, percent: 0, blockHash: 'h0' })
    ctx.window.scrollTo(0, 500)
    expect(ctx.reader.position()).toMatchObject({ blockHash: 'h1', blockOffset: 0.25 })
    // 段落上面露着 20 的空隙：回来时空隙也要在
    ctx.window.scrollTo(0, 780)
    const gap = ctx.reader.position()
    expect(gap.blockHash).toBe('h1')
    ctx.window.scrollTo(0, 0)
    ctx.reader.goTo(gap)
    expect(ctx.y).toBe(780)
  })

  it('在这一章里回到一处、回到开头：都不当成读到那儿', async () => {
    const ctx = setup()
    ctx.load(5)
    ctx.reader.goTo({ percent: 40, blockHash: 'h2', blockOffset: 0.5 })
    expect(ctx.y).toBe(1000)
    ctx.reader.goTo(null)
    expect(ctx.y).toBe(0)
    await wait(450)
    expect(ctx.of('readingPosition')).toEqual([])
  })

  it('章名只画标题；没有常驻的目录刻度', () => {
    const ctx = setup()
    ctx.load(1, { header: { title: '退潮之后', dateText: '今天', feedTitle: '源' }, segmentedHtml: '<h2>一</h2><h2>二</h2><h2>三</h2>' })
    expect(ctx.document.getElementById('verso-header').innerHTML).toBe('<h1 class="verso-title">退潮之后</h1>')
    expect(ctx.document.getElementById('verso-toc').hidden).toBe(true)
    expect(ctx.document.documentElement.classList.contains('verso-book')).toBe(true)
    expect(ctx.document.getElementById('verso-page').className).toBe('')
    ctx.load(1, { book: null, header: { title: 'T', dateText: '今天' }, segmentedHtml: '<h2>一</h2><h2>二</h2>' })
    expect(ctx.document.getElementById('verso-header').textContent).toContain('今天')
    expect(ctx.document.getElementById('verso-toc').hidden).toBe(false)
    expect(ctx.document.documentElement.classList.contains('verso-book')).toBe(false)
  })
})

describe.concurrent('注释就地弹出', () => {
  const LINK = '<p data-block-id="b0"><a href="https://verso-book.invalid/2?note#n1">1</a></p><p data-block-id="b1">x</p>'
  const note = (ctx) => ctx.document.getElementById('verso-note')
  function open(html = '<p>大干：当地渔民的说法。</p>') {
    const ctx = setup()
    ctx.load(4, { segmentedHtml: LINK + '<p data-block-id="b2">y</p><p data-block-id="b3">z</p>' })
    ctx.document.querySelector('#verso-article a').click()
    ctx.reader.showNote(html, '到书末注释里看')
    return ctx
  }

  it('和正文一样净化：脚本、事件、远程图片、冒充的按钮都没有', () => {
    const ctx = open('<p onclick="window.__p=1">a<script>window.__p=2</script><img src="https://evil.test/a.png"><img src="verso-reader://app/book/8/b.png"><img src="verso-reader://app/book/7/c.png"><button>去</button><a href="javascript:1">j</a></p>')
    const body = note(ctx).querySelector('.verso-note-body')
    expect(body.innerHTML).not.toMatch(/script|onclick|evil|book\/8|<button/)
    expect(body.querySelectorAll('img[src]').length).toBe(1)
    body.querySelector('p').click()
    expect(ctx.window.__p).toBeUndefined()
    expect(note(ctx).querySelectorAll('button').length).toBe(1)
  })

  it('底下的按钮通知 App；里面的书内链接照样交给 App', () => {
    const ctx = open('<p><a href="https://verso-book.invalid/3#x">见</a></p>')
    note(ctx).querySelector('a').click()
    expect(ctx.of('bookLink').at(-1).url).toBe('https://verso-book.invalid/3#x')
    note(ctx).querySelector('button').click()
    expect(ctx.of('openNote').length).toBe(1)
    expect(note(ctx)).toBe(null)
  })

  it('点别处、滚出屏幕、换章都收起并通知；点它自己不收', async () => {
    const press = (ctx, n) => n.dispatchEvent(new ctx.window.MouseEvent('mousedown', { bubbles: true }))
    const a = open()
    press(a, note(a).querySelector('p'))
    expect(note(a)).not.toBe(null)
    press(a, a.document.querySelector('[data-block-id="b1"]'))
    expect(note(a)).toBe(null)
    expect(a.of('noteClosed').length).toBe(1)
    const b = open()
    b.window.scrollTo(0, 1000)
    await wait(60)
    expect(note(b)).toBe(null)
    const c = open()
    c.load(1)
    expect(note(c)).toBe(null)
    expect(c.of('noteClosed').length).toBe(1)
    const d = open()
    d.reader.hideNote()
    expect(note(d)).toBe(null)
  })

  it('划线不带注释号，原文和译文都是；高亮照样画得上', () => {
    const ctx = setup()
    const mark = '<a href="https://verso-book.invalid/2?note#n1"><sup>1</sup></a>'
    ctx.load(1, { segmentedHtml: `<p data-block-id="b0">They called it a dry spell${mark}, and nobody asked.</p>`, blocks: { b0: { status: 'done', html: `他们叫它“大干”${mark}，没人问。` } } })
    const p = ctx.document.querySelector('#verso-article p')
    const range = ctx.document.createRange()
    range.selectNodeContents(p)
    ctx.window.getSelection().addRange(range)
    const sel = ctx.reader.selectionPayload()
    expect(sel.quoteText).toBe('They called it a dry spell, and nobody asked.')
    expect(sel.quoteTranslated).toBe('他们叫它“大干”，没人问。')
    expect(ctx.reader.setHighlights([{ ...sel, excerptId: 5, color: 'yellow', hasNote: false }])).toEqual([])
    expect([...p.querySelectorAll('mark')].map((m) => m.textContent)).toEqual(['They called it a dry spell', ', and nobody asked.'])
    expect(ctx.document.querySelectorAll('.verso-zh mark').length).toBe(2)
  })

  it('读文章时不弹', () => {
    const ctx = setup()
    ctx.load(1, { book: null })
    ctx.reader.showNote('<p>x</p>', 'y')
    expect(note(ctx)).toBe(null)
  })
})

describe.concurrent('右边够宽：注释和想法放在旁边', () => {
  const URL1 = 'https://verso-book.invalid/2?note#n1'
  const URL2 = 'https://verso-book.invalid/2?note#n2'
  const HTML = `<p data-block-id="b0">海走了<a href="${URL1}">1</a></p><p data-block-id="b1">但没有全走</p><p data-block-id="b2">远处<a href="${URL2}">2</a></p><p data-block-id="b3">z</p>`
  const hl = (excerptId, quoteText, note, color = 'yellow') => ({ excerptId, color, hasNote: !!note, note, quoteText, prefixText: '', suffixText: '' })
  const notes = (ctx) => [...ctx.document.querySelectorAll('.verso-side-note')]
  const thoughts = (ctx) => [...ctx.document.querySelectorAll('.verso-thought')]
  function open(width = 1280, extra = {}) {
    const ctx = setup(width)
    ctx.load(4, { segmentedHtml: HTML, ...extra })
    ctx.tap = (url, html) => {
      const a = ctx.document.querySelector(`#verso-article a[href="${url}"]`)
      a.click()
      ctx.reader.showNote(html, '到书末注释里看', url)
      return a
    }
    return ctx
  }

  it('注释不弹窗，可以开好几条；再点一下收起，都收起才通知', () => {
    const ctx = open()
    const a = ctx.tap(URL1, '<p>甲<script>1</script></p>')
    ctx.tap(URL2, '<p>乙</p>')
    expect(ctx.document.getElementById('verso-note')).toBe(null)
    expect(notes(ctx).map((n) => n.querySelector('.verso-note-body').textContent)).toEqual(['甲', '乙'])
    expect(a.classList.contains('verso-note-on')).toBe(true)
    a.click()
    expect(ctx.of('bookLink').length).toBe(2)
    expect(notes(ctx).length).toBe(1)
    expect(a.classList.contains('verso-note-on')).toBe(false)
    expect(ctx.of('noteClosed').length).toBe(0)
    ctx.reader.hideNote()
    expect(notes(ctx).length).toBe(0)
    expect(ctx.of('noteClosed').length).toBe(1)
  })

  it('点「到书末注释里看」说明是哪一条；点正文别处不收，滚出屏幕才收', async () => {
    const ctx = open()
    ctx.tap(URL1, '<p>甲</p>')
    ctx.document.querySelector('[data-block-id="b1"]').dispatchEvent(new ctx.window.MouseEvent('mousedown', { bubbles: true }))
    expect(notes(ctx).length).toBe(1)
    notes(ctx)[0].querySelector('button').click()
    expect(ctx.of('openNote')).toEqual([{ type: 'openNote', url: URL1 }])
    ctx.tap(URL1, '<p>甲</p>')
    ctx.window.scrollTo(0, 900)
    await wait(60)
    expect(notes(ctx).length).toBe(0)
  })

  it('译文晚到：接在原文下面，净化过', () => {
    const ctx = open()
    ctx.tap(URL1, '<p>A dry spell.</p>')
    ctx.reader.setNoteTranslation(URL2, ['无关'])
    ctx.reader.setNoteTranslation(URL1, ['大干<img src=x onerror=1>', '第二段'])
    ctx.reader.setNoteTranslation(URL1, ['<a href="https://verso-book.invalid/1#r1">1</a>大干', '第二段'])
    expect(notes(ctx)[0].querySelectorAll('.verso-note-zh').length).toBe(1)
    expect([...notes(ctx)[0].querySelectorAll('.verso-note-zh p')].map((p) => p.innerHTML)).toEqual(['大干', '第二段'])
  })

  it('弹出的注释：注释号那段重画了就按地址再找，找不到留在原处', () => {
    const ctx = open(800)
    ctx.window.scrollTo(0, 100)
    const a = ctx.tap(URL1, '<p>A dry spell.</p>')
    const pop = ctx.document.getElementById('verso-note')
    const at = [pop.style.left, pop.style.top]
    expect(parseFloat(pop.style.top)).toBeGreaterThan(0)
    a.replaceWith(a.cloneNode(true))
    ctx.reader.setNoteTranslation(URL1, ['大干'])
    expect([pop.style.left, pop.style.top]).toEqual(at)
    ctx.document.querySelectorAll(`#verso-article a[href="${URL1}"]`).forEach((n) => n.remove())
    ctx.reader.setNoteTranslation(URL1, ['大干'])
    expect([pop.style.left, pop.style.top]).toEqual(at)
  })

  it('只有写了想法的放在旁边；挤在一起的往下让；点了告诉 App 面板放哪', () => {
    const ctx = open()
    ctx.reader.setHighlights([hl(1, '海走了', '一'), hl(2, '但没有全走', ''), hl(3, '海走了', '<b>二</b>', 'green')])
    expect(thoughts(ctx).map((n) => n.textContent)).toEqual(['一', '<b>二</b>'])
    expect(thoughts(ctx)[1].querySelector('.verso-dot-green')).not.toBe(null)
    const tops = thoughts(ctx).map((n) => parseFloat(n.style.top))
    expect(tops[1] - tops[0]).toBeGreaterThanOrEqual(60)
    thoughts(ctx)[0].click()
    expect(ctx.of('highlightClicked').at(-1)).toMatchObject({ excerptId: 1, margin: { y: tops[0] } })
    ctx.document.querySelector('mark[data-excerpt-id="2"]').click()
    expect(ctx.of('highlightClicked').at(-1).margin.x).toBe(672)
    ctx.reader.setHighlights([])
    expect(thoughts(ctx).length).toBe(0)
  })

  it('原文藏起来、换章：旁边跟着没有', () => {
    const ctx = open()
    ctx.reader.setHighlights([hl(1, '海走了', '一')])
    ctx.load(1)
    expect(thoughts(ctx).length).toBe(0)
    ctx.load(1, { book: null, segmentedHtml: '<p data-block-id="b0">海走了</p>' })
    ctx.reader.setHighlights([hl(1, '海走了', '一')])
    expect(thoughts(ctx).length).toBe(0)
    expect(ctx.document.documentElement.classList.contains('verso-margin-on')).toBe(false)
  })

  it('窗口变窄：注释收起并通知，面板不放旁边；变宽又回来', () => {
    const ctx = open()
    ctx.reader.setHighlights([hl(1, '海走了', '一')])
    ctx.tap(URL1, '<p>甲</p>')
    const html = ctx.document.documentElement
    expect(html.classList.contains('verso-margin-on')).toBe(true)
    ctx.width = 800
    ctx.window.dispatchEvent(new ctx.window.Event('resize'))
    expect(html.classList.contains('verso-margin-on')).toBe(false)
    expect(notes(ctx).length).toBe(0)
    expect(ctx.of('noteClosed').length).toBe(1)
    ctx.document.querySelector('mark').click()
    expect(ctx.of('highlightClicked').at(-1).margin).toBe(undefined)
    ctx.width = 1280
    ctx.window.dispatchEvent(new ctx.window.Event('resize'))
    expect(html.classList.contains('verso-margin-on')).toBe(true)
  })

  it('关抽屉的同时改了窗口大小，等不到原来的宽度：过一会儿照样复原', async () => {
    const ctx = open(1079)
    const side = () => ctx.document.documentElement.style.getPropertyValue('--verso-side')
    ctx.reader.setSide(361, 1079)
    ctx.reader.setSide(0, 1440)
    ctx.width = 1000
    ctx.window.dispatchEvent(new ctx.window.Event('resize'))
    expect(side()).toBe('361px')
    await wait(560)
    expect(side()).toBe('0px')
  })

  it('开关抽屉：等网页真的变窄（变宽）了才挪正文', () => {
    const ctx = open(1440)
    const side = () => ctx.document.documentElement.style.getPropertyValue('--verso-side')
    ctx.reader.setSide(361, 1079)
    expect(side()).toBe('')
    ctx.width = 1079
    ctx.window.dispatchEvent(new ctx.window.Event('resize'))
    expect(side()).toBe('361px')
    ctx.reader.setSide(0, 1440)
    expect(side()).toBe('361px')
    ctx.width = 1440
    ctx.window.dispatchEvent(new ctx.window.Event('resize'))
    expect(side()).toBe('0px')
    ctx.width = 1079
    ctx.reader.setSide(361, 1079)
    expect(side()).toBe('361px')
  })

  it('专注时想法收起来、留圆点，注释照旧能看；退出又回来', () => {
    const ctx = open()
    ctx.reader.setHighlights([hl(1, '海走了', '一')])
    const html = ctx.document.documentElement
    ctx.reader.setFocus(true, null)
    expect(thoughts(ctx)[0].hidden).toBe(true)
    expect(html.classList.contains('verso-thoughts-off')).toBe(true)
    ctx.tap(URL2, '<p>乙</p>')
    expect(notes(ctx).length).toBe(1)
    ctx.document.querySelector('mark').click()
    expect(ctx.of('highlightClicked').at(-1).margin.x).toBe(672)
    ctx.reader.setFocus(false, null)
    expect(thoughts(ctx)[0].hidden).toBe(false)
    expect(html.classList.contains('verso-thoughts-off')).toBe(false)
  })
})
