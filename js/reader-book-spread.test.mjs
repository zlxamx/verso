// 双页版式：分页、翻页、位置换算、左原文右译文、译文到达时不跳。jsdom 没有排版，这里按 CSS 多栏的规则自己算：
// 每个元素接着往下排，一栏排满了到右边一栏；data-verso-pin 换到下一栏，译文在原文里面时两边取高的。
import { readFileSync } from 'node:fs'
import { JSDOM } from 'jsdom'
import { describe, expect, it } from 'vitest'

const dir = new URL('../Sources/VersoApp/Resources/reader/', import.meta.url)
const [shell, purify, bridge] = ['book-shell.html', 'purify.min.js', 'reader-bridge.js'].map((n) => readFileSync(new URL(n, dir), 'utf8'))
const wait = (ms) => new Promise((r) => setTimeout(r, ms))
const LINE = 27.52

function setup({ width = 1440, height = 848, paged = true } = {}) {
  const { window } = new JSDOM(shell, { runScripts: 'outside-only', url: 'https://reader.invalid/book-shell.html' })
  const { document } = window
  const html = document.documentElement
  const ctx = { window, document, width, height, posted: [], lines: {}, y: 0 }
  window.webkit = { messageHandlers: { verso: { postMessage: (m) => ctx.posted.push(m) } } }
  Object.defineProperty(window, 'innerHeight', { get: () => ctx.height })
  Object.defineProperty(window, 'innerWidth', { get: () => ctx.width })
  Object.defineProperty(window, 'scrollY', { get: () => ctx.y })
  window.scrollTo = (a, b) => (ctx.y = Math.max(0, typeof a === 'object' ? a.top : b))
  window.CSS = { escape: String }
  const v = (name) => parseFloat(html.style.getPropertyValue('--pg-' + name))
  const on = (c) => html.classList.contains('verso-' + c)
  const own = (n) => (n.hasAttribute('data-verso-gap') ? parseFloat(n.style.height) || 0 : (ctx.lines[n.dataset.blockId ?? n.dataset.versoFor + 'zh'] ?? (n.classList.contains('verso-zh') ? 2 : 3)) * LINE)
  const tall = (n) => Math.max(own(n), n.firstElementChild?.classList.contains('verso-zh') ? own(n.firstElementChild) : 0)
  /** 每个元素接起来的坐标 */
  function flow() {
    let y = 0
    const out = new Map()
    for (const n of document.getElementById('verso-article').children) {
      if (on('paged') && n.hasAttribute('data-verso-pin') && y % v('height') > 0.01) y = Math.ceil(y / v('height')) * v('height')
      // 一行放不下就整行去下一栏
      const left = on('paged') && !n.hasAttribute('data-verso-gap') ? v('height') - (y % v('height')) : LINE
      if (left < LINE - 0.1) y += left
      out.set(n, [y, (y += tall(n))])
    }
    out.set('end', [y, y + 100])
    return out
  }
  function span(n) {
    const f = flow()
    if (n.id === 'verso-article') return [0, f.get('end')[0]]
    if (n.id === 'verso-end') return f.get('end')
    if (n.id === 'verso-header') return [0, 0]
    const top = [...f.keys()].find((k) => k !== 'end' && k.contains(n))
    if (!top) return null
    const [a, b] = f.get(top)
    return n.classList.contains('verso-zh') ? [a, a + own(n)] : [a, b]
  }
  window.Element.prototype.getClientRects = function () {
    if (this.id === 'verso-note') return [this.getBoundingClientRect()]
    const s = span(this)
    if (!s) return []
    if (!on('paged')) return [{ left: 390, right: 1050, top: s[0] - ctx.y, bottom: s[1] - ctx.y, width: 660, height: s[1] - s[0] }]
    const [H, w] = [v('height'), on('facing') ? v('view') : v('page')]
    const x0 = document.getElementById('verso-flow').getBoundingClientRect().left
    const out = []
    for (let c = Math.floor(s[0] / H + 1e-6); c === Math.floor(s[0] / H + 1e-6) || c * H < s[1] - 1e-3; c++) {
      const [t, b] = [Math.max(0, s[0] - c * H), Math.min(H, s[1] - c * H)]
      out.push({ left: x0 + c * (w + v('gap')), right: x0 + c * (w + v('gap')) + v('page'), top: v('top') + t, bottom: v('top') + b, width: v('page'), height: b - t })
    }
    return out
  }
  window.Element.prototype.getBoundingClientRect = function () {
    if (this.id === 'verso-flow') {
      const x = parseFloat(/translateX\((-?[\d.]+)px/.exec(this.style.transform)?.[1] ?? 0)
      return { left: v('left') + x, top: v('top'), bottom: v('top') + v('height'), height: v('height'), width: v('view') }
    }
    if (this.id === 'verso-note') return { left: 0, top: 0, width: 400, height: 120 }
    return this.getClientRects()[0] ?? { left: 0, right: 0, top: 0, bottom: 0, width: 0, height: 0 }
  }
  window.eval(purify)
  window.eval(bridge)
  document.dispatchEvent(new window.Event('DOMContentLoaded'))
  ctx.reader = window.VersoReader
  ctx.look = (p) => ctx.reader.setAppearance({ paged: p, quoteStyle: true })
  ctx.look(paged)
  ctx.load = (count, extra = {}) => {
    const ids = Array.from({ length: count }, (_, i) => i)
    ctx.reader.loadArticle({
      articleId: 11, blocks: {}, running: false, mode: 'bilingual', lang: 'en', header: null, book: 7, track: true,
      nav: { unit: '章', next: { id: 12, title: '下一', time: '' } },
      segmentedHtml: ids.map((i) => `<p data-block-id="b${i}">p${i}</p>`).join(''), blockHashes: Object.fromEntries(ids.map((i) => ['b' + i, 'h' + i])), ...extra
    })
  }
  ctx.of = (type) => ctx.posted.filter((m) => m.type === type)
  ctx.pages = () => { const { first, last, total } = ctx.of('pages').at(-1); return [first, last, total] }
  ctx.top = () => ctx.reader.anchor()
  ctx.el = (id) => document.querySelector(`[data-block-id="${id}"]`)
  ctx.resize = (w, h = ctx.height) => { ctx.width = w; ctx.height = h; window.dispatchEvent(new window.Event('resize')) }
  ctx.is = on
  ctx.v = v
  return ctx
}
const zh = (t) => ({ status: 'done', html: t, text: t })

describe.concurrent('双页版式', () => {
  it('按着鼠标拖选、停顿时不报选区，松开才报', async () => {
    const ctx = setup()
    ctx.load(3)
    const fire = (type) => ctx.document.body.dispatchEvent(new ctx.window.MouseEvent(type, { bubbles: true, button: 0 }))
    fire('mousedown')
    // jsdom 的 Range 没有矩形：放在左页里
    const box = { left: ctx.v('left') + 10, right: ctx.v('left') + 90, top: 100, bottom: 120, width: 80, height: 20 }
    ctx.window.Range.prototype.getClientRects = () => [box]
    ctx.window.Range.prototype.getBoundingClientRect = () => box
    const r = ctx.document.createRange()
    r.selectNodeContents(ctx.el('b1'))
    ctx.window.getSelection().addRange(r)
    await wait(300)
    expect(ctx.of('selectionChanged')).toEqual([])
    fire('mouseup')
    await wait(300)
    expect(ctx.of('selectionChanged').length).toBe(1)
  })

  it('拷贝：一段一行，不带注释号', () => {
    const ctx = setup()
    ctx.load(2, { lang: 'zh', segmentedHtml: '<p data-block-id="b0">大干<a href="https://verso-book.invalid/2?note#n1"><sup>1</sup></a>，退潮。</p><p data-block-id="b1">第二<b>段</b></p>' })
    const r = ctx.document.createRange()
    r.selectNodeContents(ctx.document.getElementById('verso-article'))
    ctx.window.getSelection().addRange(r)
    expect(ctx.reader.selectedText()).toBe('大干，退潮。\n第二段')
    ctx.window.getSelection().removeAllRanges()
    expect(ctx.reader.selectedText()).toBe('')
  })

  it('拷贝：代码留缩进和空行，表格用制表符，外链的字不丢', () => {
    const ctx = setup()
    const code = 'def f():\n    a = 1\n\n    return a\n'
    const table = '<table><tbody><tr>\n  <th>姓名</th>\n  <th>年龄</th>\n</tr><tr><td><p>林舟</p></td><td></td><td>30</td></tr></tbody></table>'
    ctx.load(1, { lang: 'zh', segmentedHtml: `<p data-block-id="b0">详见<a href="https://example.com/post?note=3">这篇\n说明</a>。</p><pre>${code}</pre>${table}` })
    const copy = (node) => {
      const r = ctx.document.createRange()
      r.selectNodeContents(node)
      ctx.window.getSelection().removeAllRanges()
      ctx.window.getSelection().addRange(r)
      return ctx.reader.selectedText()
    }
    const root = ctx.document.getElementById('verso-article')
    expect(copy(root)).toBe('详见这篇 说明。\n' + code.trimEnd() + '\n姓名\t年龄\n林舟\t\t30')
    expect(copy(root.querySelector('pre'))).toBe(code.trimEnd())
    expect(copy(root.querySelector('tr'))).toBe('姓名\t年龄')
  })

  it('窗口够宽是两页，每页是整数行；一页一页翻，到头才报', () => {
    const ctx = setup()
    ctx.load(40) // 120 行，每页 27 行 → 5 页
    expect(ctx.v('height') / LINE).toBeCloseTo(27, 3)
    expect(ctx.v('page')).toBe(528)
    expect(ctx.pages()).toEqual([1, 2, 5])
    ctx.reader.turnPage(false)
    expect(ctx.pages()).toEqual([3, 4, 5])
    expect(ctx.top().id).toBe('b18')
    ctx.reader.turnPage(false)
    expect(ctx.pages()).toEqual([5, 5, 5])
    ctx.reader.turnPage(false, true)
    expect(ctx.of('pageEdge')).toEqual([]) // 按住不放不换章
    ctx.reader.turnPage(false)
    expect(ctx.of('pageEdge')).toEqual([{ type: 'pageEdge', articleId: 11, up: false }])
    ctx.reader.goTo(null)
    ctx.reader.turnPage(true)
    expect(ctx.of('pageEdge').at(-1).up).toBe(true)
    expect(ctx.pages()).toEqual([1, 2, 5])
  })

  it('手机：一页加两边正好是屏宽，翻到后面不会越来越歪', () => {
    const ctx = setup({ width: 402, height: 874 })
    ctx.reader.setAppearance({ paged: true, fontSize: 27, bookTheme: 'auto', pageBox: { side: 24, top: 36, bottom: 68 } })
    ctx.load(80)
    expect(ctx.v('page') + ctx.v('left') * 2).toBe(402)
    expect(ctx.v('page') + ctx.v('gap')).toBe(402)
  })

  it('窄于 1000 变单页，变宽恢复，都在同一段，来回改不会越挪越远', () => {
    const ctx = setup()
    ctx.load(80)
    ctx.reader.turnPage(false)
    ctx.reader.turnPage(false)
    const was = [ctx.top().id, ctx.pages()]
    for (let i = 0; i < 5; i++) {
      ctx.resize(999, 700)
      expect(ctx.is('two')).toBe(false)
      expect(ctx.pages()[0]).toBe(ctx.pages()[1])
      expect(ctx.reader.visibleBlockIds()).toContain(was[0])
      ctx.resize(1440, 848)
    }
    expect([ctx.top().id, ctx.pages()]).toEqual(was)
    ctx.resize(1000)
    expect(ctx.is('two')).toBe(true)
  })

  it('跨好几页的长段：存的是段内比例，回来还是那一页', async () => {
    const ctx = setup()
    ctx.lines.b1 = 200
    ctx.load(5)
    ctx.reader.turnPage(false)
    ctx.reader.turnPage(false)
    const at = ctx.pages()
    await wait(450)
    const p = ctx.of('readingPosition').at(-1)
    expect(p).toMatchObject({ blockHash: 'h1', end: false })
    expect(p.blockOffset).toBeCloseTo((4 * 27 - 3) / 200, 2)
    const other = setup()
    other.lines.b1 = 200
    other.load(5, { restore: p })
    expect(other.pages()).toEqual(at)
    // 重复排版也不动
    other.resize(1440, 849)
    expect(other.pages()).toEqual(at)
  })

  it('滚动和双页之间切换停在同一段；换回滚动后收拾干净', () => {
    const ctx = setup({ paged: false })
    ctx.load(80)
    expect(ctx.of('pages')).toEqual([])
    ctx.window.scrollTo(0, 60 * 3 * LINE + 10)
    ctx.look(true)
    expect(ctx.reader.visibleBlockIds()).toContain('b60')
    ctx.reader.turnPage(true)
    const id = ctx.top().id
    ctx.look(false)
    expect(Math.abs(ctx.reader.anchorTopOf(id))).toBeLessThan(1)
    expect(ctx.of('pages').at(-1)).toEqual({ type: 'pages', total: 0 })
    expect(ctx.document.documentElement.className).not.toMatch(/paged|two|facing/)
    expect(ctx.document.querySelector('[data-verso-gap], [data-verso-pin]')).toBe(null)
  })

  it('刚打开、还在恢复位置时就重新排版：之后仍认准那一段', () => {
    const ctx = setup()
    ctx.load(80, { restore: { percent: 50, blockHash: 'h50', blockOffset: 0 } })
    ctx.resize(1440, 400)
    ctx.resize(1440, 848)
    ctx.window.dispatchEvent(new ctx.window.Event('wheel'))
    const { id } = ctx.top()
    expect(ctx.reader.visibleBlockIds()).toContain('b50')
    ctx.resize(1440, 420)
    expect(ctx.reader.visibleBlockIds()).toContain(id)
    ctx.resize(1440, 848)
    expect(ctx.top().id).toBe(id)
  })

  it('读到章末算 100%；只是跳去看一处不上报', async () => {
    const ctx = setup()
    ctx.load(40)
    ctx.reader.goTo({ percent: 100 })
    expect(ctx.reader.position()).toMatchObject({ end: true, percent: 100 })
    ctx.reader.goTo(null)
    ctx.reader.setHighlights([{ excerptId: 5, color: 'yellow', hasNote: false, quoteText: 'p30', prefixText: '', suffixText: '' }])
    expect(ctx.reader.scrollToHighlight(5)).toBe(true)
    expect(ctx.reader.visibleBlockIds()).toContain('b30')
    await wait(450)
    expect(ctx.of('readingPosition')).toEqual([])
    ctx.reader.turnPage(false)
    await wait(450)
    expect(ctx.of('readingPosition').at(-1).end).toBe(true)
  })

  it('标题后面的内容在下一页时，标题一起过去', () => {
    const ctx = setup()
    ctx.lines = { b0: 26, b1: 1, b2: 3 }
    ctx.load(3, { segmentedHtml: '<p data-block-id="b0">a</p><h2 data-block-id="b1">t</h2><p data-block-id="b2">b</p>' })
    expect(ctx.el('b1').hasAttribute('data-verso-pin')).toBe(true)
    expect(ctx.reader.anchorTopOf('b1')).toBe(ctx.v('top'))
  })

  it('旁白把后面的页滚出来：换成翻页；鼠标按着拖选时不跟', () => {
    const ctx = setup()
    ctx.load(80)
    const page = ctx.document.getElementById('verso-page')
    const reveal = () => {
      page.scrollLeft = ctx.v('page') + ctx.v('gap')
      page.dispatchEvent(new ctx.window.Event('scroll'))
      return page.scrollLeft
    }
    ctx.document.dispatchEvent(new ctx.window.MouseEvent('mousedown', { button: 0 }))
    expect(reveal()).toBe(0)
    expect(ctx.pages()[0]).toBe(1)
    ctx.document.dispatchEvent(new ctx.window.MouseEvent('mouseup'))
    reveal()
    expect(ctx.pages()[0]).toBe(3)
  })

  it('订阅文章带了也不理', () => {
    const ctx = setup()
    ctx.load(40, { book: null })
    expect(ctx.is('paged')).toBe(false)
    expect(ctx.document.getElementById('verso-flow')).toBe(null)
    expect(ctx.of('pages')).toEqual([])
  })
})

describe.concurrent('双页对照', () => {
  const all = (n) => Object.fromEntries(Array.from({ length: n }, (_, i) => ['b' + i, zh('译' + i)]))

  it('译文放进原文里浮到右页，一次翻一对；只看一种时是普通双页；窄了上下排', () => {
    const ctx = setup()
    ctx.load(40, { blocks: all(40) })
    const node = () => ctx.document.querySelector('[data-verso-for="b3"]')
    expect(ctx.is('facing')).toBe(true)
    expect(ctx.is('indent')).toBe(false)
    expect(ctx.el('b3').firstChild).toBe(node())
    expect(ctx.pages()).toEqual([1, 2, 10])
    ctx.reader.turnPage(false)
    expect(ctx.pages()).toEqual([3, 4, 10])
    const id = ctx.top().id
    ctx.reader.setMode('zh')
    expect(ctx.is('facing')).toBe(false)
    expect(ctx.is('cjk') && ctx.is('indent')).toBe(true)
    expect(ctx.reader.visibleBlockIds()).toContain(id)
    ctx.reader.setMode('bilingual')
    expect(ctx.is('facing')).toBe(true)
    expect(ctx.el('b3').firstChild).toBe(node())
    ctx.resize(900)
    expect(ctx.is('facing')).toBe(false)
    expect(ctx.el('b3').nextSibling).toBe(node())
    expect(ctx.reader.visibleBlockIds()).toContain(id)
  })

  it('没有译文时是普通双页，开始翻译就分左右，译文在右边等', () => {
    const ctx = setup()
    ctx.load(40, { blocks: Object.fromEntries(Array.from({ length: 40 }, (_, i) => ['b' + i, { status: 'pending' }])) })
    expect(ctx.is('facing')).toBe(false)
    ctx.reader.setRunning(true)
    expect(ctx.is('facing')).toBe(true)
    expect(ctx.el('b2').firstChild.className).toContain('verso-zh-pending')
  })

  it('眼前的译文马上排，看不到的攒着一起排；换章时没排的作废', async () => {
    const ctx = setup()
    ctx.load(60, { blocks: { b59: zh('末') } })
    const has = (id) => ctx.el(id).firstElementChild?.textContent.includes('译') ?? false
    ctx.reader.applyBlock('b0', zh('译0'), true)
    ctx.reader.applyBlock('b40', zh('译40'), true)
    ctx.reader.applyBlock('b41', zh('译41'), true)
    expect([has('b0'), has('b40'), has('b41')]).toEqual([true, false, false])
    await wait(450)
    expect([has('b40'), has('b41')]).toEqual([true, true])
    ctx.reader.applyBlock('b42', zh('译42'), true)
    ctx.resize(1300)
    expect(has('b42')).toBe(true)
    ctx.reader.applyBlock('b43', zh('译43'), true)
    ctx.load(60)
    await wait(450)
    expect(has('b43')).toBe(false)
  })

  it('前面的译文到了、变高了：正在读的那段一直在页首；往回翻接得上，不留空', async () => {
    const ctx = setup()
    // 前面几段的译文比原文高两行
    ctx.lines = Object.fromEntries(Array.from({ length: 9 }, (_, i) => [`b${i}zh`, 5]))
    ctx.load(60, { blocks: { b59: zh('末') } })
    for (let i = 0; i < 3; i++) ctx.reader.turnPage(false)
    const { id } = ctx.top()
    expect(id).toBe('b27')
    for (let i = 0; i < 9; i++) {
      ctx.reader.applyBlock('b' + i, zh('译' + i), true)
      if (i % 4 === 0) await wait(450)
      expect(ctx.top().id).toBe(id)
      expect(Math.abs(ctx.reader.anchorTopOf(id) - ctx.v('top'))).toBeLessThan(2)
    }
    ctx.reader.turnPage(true)
    expect(ctx.document.querySelector('[data-verso-gap]')).toBe(null)
    expect(ctx.reader.visibleBlockIds()).toContain('b26')
  })

  it('注释开着时滚一下：收起；长注释上滚的是注释', () => {
    const ctx = setup()
    ctx.load(9, { segmentedHtml: '<p data-block-id="b0"><a href="https://verso-book.invalid/2?note#n1">1</a></p>' })
    const open = () => {
      ctx.document.querySelector('#verso-article a').click()
      ctx.reader.showNote('<p>甲</p>', '', 'https://verso-book.invalid/2?note#n1')
      return ctx.document.getElementById('verso-note')
    }
    const roll = (n) => n.dispatchEvent(new ctx.window.Event('wheel', { bubbles: true }))
    const long = open()
    Object.defineProperty(long, 'scrollHeight', { value: 900 })
    roll(long.querySelector('p'))
    expect(ctx.document.getElementById('verso-note')).toBe(long)
    roll(ctx.el('b0'))
    expect(ctx.document.getElementById('verso-note')).toBe(null)
    roll(open().querySelector('p'))
    expect(ctx.document.getElementById('verso-note')).toBe(null)
  })
})
