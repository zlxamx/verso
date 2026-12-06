// 阅读页脚本 reader-bridge.js 的测试（契约 §4、S2-08）：在 jsdom 里加载 reader-shell.html + DOMPurify + reader-bridge.js，
// 用恶意 HTML 断言净化规则，并覆盖译文插入位置、状态、头部、点击消息、模式与外观。
import { readFileSync } from 'node:fs'
import { JSDOM } from 'jsdom'
import { describe, expect, it } from 'vitest'

const dir = new URL('../Sources/VersoApp/Resources/reader/', import.meta.url)
const read = (name) => readFileSync(new URL(name, dir), 'utf8')
const shell = read('reader-shell.html')
const purify = read('purify.min.js')
const katex = read('katex.min.js')
const bridge = read('reader-bridge.js')

function setup(opts = {}) {
  const dom = new JSDOM(shell, { runScripts: 'outside-only', url: 'https://reader.invalid/reader-shell.html' })
  const { window } = dom
  const posted = []
  window.webkit = { messageHandlers: { verso: { postMessage: (m) => posted.push(m) } } }
  // jsdom 没有布局和滚动，loadArticle 里的 scrollTo 换成空函数
  window.scrollTo = () => {}
  window.scrollBy = () => {}
  if (!window.CSS || !window.CSS.escape) window.CSS = { escape: (s) => String(s).replace(/["\\]/g, '\\$&') }
  if (opts.mermaid) window.mermaid = opts.mermaid
  window.eval(purify)
  if (opts.katex !== false) window.eval(katex)
  window.eval(bridge)
  window.document.dispatchEvent(new window.Event('DOMContentLoaded'))
  return { window, document: window.document, reader: window.VersoReader, posted }
}

function load(ctx, html, header = null) {
  return ctx.reader.loadArticle({ articleId: 1, segmentedHtml: html, blocks: {}, running: false, mode: 'bilingual', lang: 'en', header })
}

function click(ctx, el, extra = {}) {
  const ev = new ctx.window.MouseEvent('click', { bubbles: true, cancelable: true, ...extra })
  el.dispatchEvent(ev)
  return ev
}

const article = (ctx) => ctx.document.getElementById('verso-article')

const MALICIOUS = [
  '<script>window.__pwned=1</script>',
  '<img src="https://x.example/a.png" onerror="window.__pwned=2">',
  '<iframe src="https://evil.example"></iframe>',
  '<style>body{display:none}</style>',
  '<form><input name=a><button>b</button></form>',
  '<object data=x></object><embed src=x>',
  '<a href="javascript:alert(1)">bad</a>',
  '<a href="https://ok.example/">ok</a>',
  '<p style="color:red" class="c" id="i" onclick="x()" data-block-id="b0">para</p>',
  '<svg><script>window.__pwned=3</script></svg>',
  '<p data-block-id="b1"><span data-verso-lead>lead</span></p>'
].join('')

describe('reader-bridge.js', () => {
  it('启动后通知 Swift ready', () => {
    expect(setup().posted).toContainEqual({ type: 'ready' })
  })

  it('恶意正文：script、事件属性、iframe、style、表单、object、javascript: 链接都被去掉', () => {
    const ctx = setup()
    load(ctx, MALICIOUS)
    const html = article(ctx).innerHTML
    for (const bad of ['<script', 'onerror', 'onclick', '<iframe', '<style', '<form', '<input', '<button', '<object', '<embed', 'javascript:', 'style=', 'class="c"', 'id="i"']) {
      expect(html).not.toContain(bad)
    }
    expect(ctx.window.__pwned).toBeUndefined()
    expect(html).toContain('data-block-id="b0"')
    expect(html).toContain('data-block-id="b1"')
    expect(html).toContain('data-verso-lead')
    const ok = article(ctx).querySelector('a[href="https://ok.example/"]')
    expect(ok.getAttribute('rel')).toBe('noreferrer noopener')
    expect(ok.getAttribute('target')).toBe('_blank')
    const bad = [...article(ctx).querySelectorAll('a')].find((a) => a.textContent === 'bad')
    expect(bad.hasAttribute('href')).toBe(false)
    const img = article(ctx).querySelector('img')
    expect(img.getAttribute('referrerpolicy')).toBe('no-referrer')
    expect(img.getAttribute('loading')).toBe('lazy')
  })

  it('译文只保留 a / strong / em / code / sup / sub 和 http(s) 链接，插在段落后面', () => {
    const ctx = setup()
    load(ctx, '<p data-block-id="b0">Hello</p>')
    ctx.reader.applyBlock('b0', { status: 'done', html: '<strong>你好</strong><img src=x onerror=alert(1)><a href="javascript:1">x</a><a href="https://a.example/">y</a><script>1</script>' }, false)
    const p = article(ctx).querySelector('p')
    const zh = article(ctx).querySelector('[data-verso-for="b0"]')
    expect(p.nextElementSibling).toBe(zh)
    expect(zh.className).toContain('verso-zh')
    expect(zh.innerHTML).not.toMatch(/<img|<script|javascript:/)
    expect(zh.innerHTML).toContain('<strong>你好</strong>')
    expect(zh.innerHTML).toContain('https://a.example/')
    expect(p.hasAttribute('data-verso-has-zh')).toBe(true)
  })

  it('插入位置与 BilingualBody.tsx 相同：叶子 li 内部末尾、标题后加 verso-zh-heading、lead 紧跟其后', () => {
    const ctx = setup()
    load(ctx, '<ul><li data-block-id="b0">item</li></ul><h2 data-block-id="b1">T</h2><ul><li><span data-verso-lead data-block-id="b2">lead</span><ul><li data-block-id="b3">sub</li></ul></li></ul>')
    for (const id of ['b0', 'b1', 'b2']) ctx.reader.applyBlock(id, { status: 'done', html: '译' + id }, false)
    const li = article(ctx).querySelector('[data-block-id="b0"]')
    expect(li.lastElementChild.getAttribute('data-verso-for')).toBe('b0')
    const h2 = article(ctx).querySelector('h2')
    expect(h2.nextElementSibling.getAttribute('data-verso-for')).toBe('b1')
    expect(h2.nextElementSibling.className).toContain('verso-zh-heading')
    const span = article(ctx).querySelector('[data-block-id="b2"]')
    expect(span.nextElementSibling.getAttribute('data-verso-for')).toBe('b2')
    expect(span.nextElementSibling.nextElementSibling.tagName).toBe('UL')
  })

  it('失败段落显示原因和「重试」，点一次后变成「正在重新翻译这一段…」且不能重复点', () => {
    const ctx = setup()
    load(ctx, '<p data-block-id="b0">Hello</p>')
    ctx.reader.applyBlock('b0', { status: 'failed', error: { code: 'TIMEOUT', message: '请求超时' } }, false)
    const zh = article(ctx).querySelector('[data-verso-for="b0"]')
    expect(zh.textContent).toContain('此段翻译失败（请求超时）')
    const btn = zh.querySelector('[data-verso-retry]')
    click(ctx, btn)
    click(ctx, btn)
    expect(ctx.posted.filter((m) => m.type === 'retryBlock')).toEqual([{ type: 'retryBlock', blockId: 'b0' }])
    expect(btn.textContent).toBe('正在重新翻译这一段…')
    expect(btn.disabled).toBe(true)
  })

  it('翻译中显示骨架，停止后清掉；同一状态重复应用只有一个节点', () => {
    const ctx = setup()
    load(ctx, '<p data-block-id="b0">Hello</p>')
    ctx.reader.applyBlock('b0', { status: 'pending' }, true)
    ctx.reader.applyBlock('b0', { status: 'pending' }, true)
    const nodes = article(ctx).querySelectorAll('[data-verso-for="b0"]')
    expect(nodes.length).toBe(1)
    expect(nodes[0].className).toContain('verso-zh-pending')
    expect(nodes[0].querySelectorAll('span').length).toBe(2)
    ctx.reader.setRunning(false)
    expect(article(ctx).querySelector('[data-verso-for]')).toBeNull()
  })

  it('插入译文后再全部去掉，正文 DOM 与插入前完全相同', () => {
    const ctx = setup()
    load(ctx, '<p data-block-id="b0">A <a href="https://x.example/">x</a></p><ul><li data-block-id="b1">B</li></ul><h3 data-block-id="b2">C</h3>')
    const before = article(ctx).innerHTML
    for (const id of ['b0', 'b1', 'b2']) ctx.reader.applyBlock(id, { status: 'done', html: '译' }, false)
    expect(article(ctx).innerHTML).not.toBe(before)
    for (const id of ['b0', 'b1', 'b2']) ctx.reader.applyBlock(id, null, false)
    expect(article(ctx).innerHTML).toBe(before)
  })

  it('文章头部全部用 textContent 生成，点源名、抓取全文发消息给 Swift', () => {
    const ctx = setup()
    load(ctx, '<p>x</p>', {
      title: '<img src=x onerror=alert(1)>Title', titleZh: null, url: 'https://ok.example/a', feedId: 7, feedTitle: '<b>Feed</b>',
      feedIcon: 'javascript:alert(1)', author: null, dateText: '3 小时前', dateTitle: '2026 年 1 月 1 日', readingText: '预计阅读 5 分钟', summaryOnly: true
    })
    const header = ctx.document.getElementById('verso-header')
    expect(header.querySelector('img')).toBeNull()
    expect(header.querySelector('b')).toBeNull()
    const link = header.querySelector('h1.verso-title a')
    expect(link.textContent).toBe('<img src=x onerror=alert(1)>Title')
    expect(link.getAttribute('href')).toBe('https://ok.example/a')
    expect(header.querySelector('.verso-meta-feed').textContent).toContain('<b>Feed</b>')
    expect(header.querySelector('.verso-meta-date').getAttribute('title')).toBe('2026 年 1 月 1 日')
    click(ctx, header.querySelector('.verso-meta-feed span'))
    click(ctx, header.querySelector('.verso-summary-only button'))
    expect(ctx.posted).toContainEqual({ type: 'openFeed', feedId: 7 })
    expect(ctx.posted).toContainEqual({ type: 'fetchFullText' })
  })

  it('链接（含 ⌘ 点击）只交给 Swift 打开，页面不跳转；图片按 Reader.tsx 的规则打开查看层', () => {
    const ctx = setup()
    load(ctx, '<p data-block-id="b0"><a href="https://ok.example/x">link</a> <img src="https://img.example/a.jpg" srcset="https://img.example/a.jpg 1x, https://img.example/a@2x.jpg 2x"> <a href="https://site.example/post"><img src="https://img.example/b.jpg"></a> <a href="https://img.example/full.png"><img src="https://img.example/c.jpg"></a></p>')
    // 净化会去掉 id 属性，按地址选取
    const $ = (s) => ctx.document.querySelector(s)
    const link = 'a[href="https://ok.example/x"]'
    expect(click(ctx, $(link)).defaultPrevented).toBe(true)
    expect(click(ctx, $(link), { metaKey: true }).defaultPrevented).toBe(true)
    expect(ctx.posted.filter((m) => m.type === 'openLink')).toEqual([
      { type: 'openLink', url: 'https://ok.example/x' },
      { type: 'openLink', url: 'https://ok.example/x' }
    ])
    ctx.posted.length = 0
    click(ctx, $('img[src="https://img.example/a.jpg"]'))
    expect(ctx.posted).toEqual([{ type: 'openImage', src: 'https://img.example/a.jpg', srcset: 'https://img.example/a.jpg 1x, https://img.example/a@2x.jpg 2x', linkHref: null }])
    ctx.posted.length = 0
    click(ctx, $('img[src="https://img.example/b.jpg"]'))
    expect(ctx.posted).toEqual([{ type: 'openLink', url: 'https://site.example/post' }])
    ctx.posted.length = 0
    click(ctx, $('img[src="https://img.example/c.jpg"]'))
    expect(ctx.posted).toEqual([{ type: 'openImage', src: 'https://img.example/c.jpg', srcset: '', linkHref: 'https://img.example/full.png' }])
  })

  it('setMode 只切 class', () => {
    const ctx = setup()
    load(ctx, '<p data-block-id="b0">x</p>')
    ctx.reader.setMode('zh')
    expect(article(ctx).classList.contains('verso-only-zh')).toBe(true)
    ctx.reader.setMode('original')
    expect(article(ctx).classList.contains('verso-hide-zh')).toBe(true)
    expect(article(ctx).classList.contains('verso-only-zh')).toBe(false)
    ctx.reader.setMode('bilingual')
    expect(article(ctx).className).toBe('verso-article')
  })

  it('setAppearance 写 CSS 变量和 data 属性', () => {
    const ctx = setup()
    ctx.reader.setAppearance({ font: 'serif', fontSize: 18, lineHeight: 'compact', accent: 'teal', quoteStyle: false, scheme: 'system', reduceMotion: true })
    const root = ctx.document.documentElement
    expect(root.style.getPropertyValue('--reader-font')).toBe('var(--font-serif)')
    expect(root.style.getPropertyValue('--reader-font-size')).toBe('18px')
    expect(root.style.getPropertyValue('--reader-line-height')).toBe('1.62')
    expect(root.getAttribute('data-accent')).toBe('teal')
    expect(root.getAttribute('data-zh-quote')).toBe('off')
    expect(root.getAttribute('data-reduce-motion')).toBe('on')
  })

  it('S3-22：li 带子列表时，父项译文紧跟 lead span 在子 ul 之前，子项译文在子 li 内部末尾', () => {
    const ctx = setup()
    const golden = JSON.parse(readFileSync(new URL('../Tests/Golden/segment/inline-03-nested-list.json', import.meta.url), 'utf8'))
    load(ctx, golden.output.segmentedHtml)
    ctx.reader.applyBlock('b0', { status: 'done', html: '父项译文' }, false)
    ctx.reader.applyBlock('b1', { status: 'done', html: '子项一译文' }, false)
    ctx.reader.applyBlock('b2', { status: 'done', html: '子项二译文' }, false)

    const lead = article(ctx).querySelector('[data-block-id="b0"]')
    expect(lead.hasAttribute('data-verso-lead')).toBe(true)
    const parentZh = lead.nextElementSibling
    expect(parentZh.getAttribute('data-verso-for')).toBe('b0')
    expect(parentZh.textContent).toBe('父项译文')
    expect(parentZh.nextElementSibling.tagName).toBe('UL')

    const child1 = article(ctx).querySelector('[data-block-id="b1"]')
    expect(child1.lastElementChild.getAttribute('data-verso-for')).toBe('b1')
    expect(child1.lastElementChild.textContent).toBe('子项一译文')
    const child2 = article(ctx).querySelector('[data-block-id="b2"]')
    expect(child2.lastElementChild.getAttribute('data-verso-for')).toBe('b2')
    expect(child2.lastElementChild.textContent).toBe('子项二译文')
  })

  it('S3-22：嵌套列表、标题、段落混合插入 done / failed / pending 后全部还原，DOM 与插入前完全相同', () => {
    const ctx = setup()
    const golden = JSON.parse(readFileSync(new URL('../Tests/Golden/segment/inline-11-structure.json', import.meta.url), 'utf8'))
    load(ctx, golden.output.segmentedHtml)
    const before = article(ctx).innerHTML

    ctx.reader.applyBlock('b0', { status: 'done', html: '标题译文' }, true)
    ctx.reader.applyBlock('b1', { status: 'failed', error: { code: 'TIMEOUT', message: '请求超时' } }, true)
    ctx.reader.applyBlock('b2', { status: 'done', html: '父项译文' }, true)
    ctx.reader.applyBlock('b3', { status: 'pending' }, true)
    ctx.reader.applyBlock('b5', { status: 'done', html: '散落段落一' }, true)
    ctx.reader.applyBlock('b6', { status: 'failed', error: { code: 'UPSTREAM', message: '出错' } }, true)
    ctx.reader.applyBlock('b7', { status: 'pending' }, true)
    expect(article(ctx).innerHTML).not.toBe(before)

    for (const id of ['b0', 'b1', 'b2', 'b3', 'b5', 'b6', 'b7']) {
      ctx.reader.applyBlock(id, { status: 'pending' }, true)
    }
    ctx.reader.setRunning(false)
    expect(article(ctx).innerHTML).toBe(before)
  })

  it('setRunning(true) 给所有待翻 pending 段落显示骨架，setRunning(false) 后清空且不影响 done', () => {
    const ctx = setup()
    ctx.reader.loadArticle({
      articleId: 1,
      segmentedHtml: '<p data-block-id="b0">Zero</p><p data-block-id="b1">One</p><p data-block-id="b2">Two</p>',
      blocks: {
        b0: { status: 'done', html: '零' },
        b1: { status: 'pending' },
        b2: { status: 'pending' }
      },
      running: false,
      mode: 'bilingual',
      lang: 'en',
      header: null
    })
    expect(article(ctx).querySelector('[data-verso-for="b0"]').textContent).toBe('零')
    expect(article(ctx).querySelector('[data-verso-for="b1"]')).toBeNull()
    expect(article(ctx).querySelector('[data-verso-for="b2"]')).toBeNull()

    ctx.reader.setRunning(true)
    expect(article(ctx).querySelector('[data-verso-for="b1"]').className).toContain('verso-zh-pending')
    expect(article(ctx).querySelector('[data-verso-for="b2"]').className).toContain('verso-zh-pending')
    expect(article(ctx).querySelector('[data-verso-for="b0"]').textContent).toBe('零')

    ctx.reader.setRunning(false)
    expect(article(ctx).querySelector('[data-verso-for="b1"]')).toBeNull()
    expect(article(ctx).querySelector('[data-verso-for="b2"]')).toBeNull()
    expect(article(ctx).querySelector('[data-verso-for="b0"]').textContent).toBe('零')
  })

  it('setTitleZh 只更新头部标题译文，按纯文本显示且空串时移除', () => {
    const ctx = setup()
    load(ctx, '<p data-block-id="b0">Hello</p>', {
      title: 'Original Title', titleZh: null, url: 'https://ok.example/a', feedId: 1, feedTitle: 'Feed',
      feedIcon: null, author: null, dateText: '刚刚', dateTitle: '', readingText: '', summaryOnly: false
    })
    const header = ctx.document.getElementById('verso-header')
    expect(header.querySelector('.verso-title-zh')).toBeNull()

    ctx.reader.setTitleZh('中文标题')
    const zh = header.querySelector('.verso-title-zh')
    expect(zh).not.toBeNull()
    expect(zh.textContent).toBe('中文标题')

    ctx.reader.setTitleZh('<b>x</b>')
    const zhEscaped = header.querySelector('.verso-title-zh')
    expect(zhEscaped.textContent).toBe('<b>x</b>')
    expect(zhEscaped.querySelector('b')).toBeNull()

    ctx.reader.setTitleZh('')
    expect(header.querySelector('.verso-title-zh')).toBeNull()
  })

  it('setMode 同步切换文章头部的 verso-only-zh 与 verso-hide-zh', () => {
    const ctx = setup()
    load(ctx, '<p data-block-id="b0">x</p>', {
      title: 'Original', titleZh: '中文', url: null, feedId: 1, feedTitle: 'Feed',
      feedIcon: null, author: null, dateText: '刚刚', dateTitle: '', readingText: '', summaryOnly: false
    })
    const header = ctx.document.getElementById('verso-header')

    ctx.reader.setMode('zh')
    expect(header.classList.contains('verso-only-zh')).toBe(true)
    expect(header.classList.contains('verso-hide-zh')).toBe(false)

    ctx.reader.setMode('original')
    expect(header.classList.contains('verso-hide-zh')).toBe(true)
    expect(header.classList.contains('verso-only-zh')).toBe(false)

    ctx.reader.setMode('bilingual')
    expect(header.classList.contains('verso-hide-zh')).toBe(false)
    expect(header.classList.contains('verso-only-zh')).toBe(false)
  })

  it('KaTeX 渲染块级公式（$$ / \\[\\]）和行内公式（\\(\\) / 安全单 $），同时不误伤金额、环境变量和代码块', () => {
    const ctx = setup()
    const html = [
      '<p data-block-id="b0">$$\\text{G}(\\text{“0=0”}) = 2^1 \\times 3^3 \\times 5^1 = 270$$</p>',
      '<p data-block-id="b1">连续 100 次活下来的概率只有 \\((5/6)^{100}\\)，设 $d = \\text{G}(P(x))$，当 $x$ 等于 $d$ 时。</p>',
      '<p data-block-id="b2">\\[E = mc^2\\]</p>',
      '<p data-block-id="b3">The price rose from $100 to $200, range ($50–$100), shell path $HOME/$USER, escaped \\$x\\$.</p>',
      '<p data-block-id="b4">行内代码 <code>$x + y$</code> 不应渲染。</p>',
      '<pre><code>$$a + b = c$$</code></pre>',
      '<p data-block-id="b5">$\\href{javascript:alert(1)}{click}$</p>'
    ].join('')
    load(ctx, html)

    const b0 = article(ctx).querySelector('[data-block-id="b0"]')
    expect(b0.querySelector('.katex-display')).not.toBeNull()

    const b1 = article(ctx).querySelector('[data-block-id="b1"]')
    expect(b1.querySelectorAll('.katex').length).toBe(4)

    const b2 = article(ctx).querySelector('[data-block-id="b2"]')
    expect(b2.querySelector('.katex-display')).not.toBeNull()

    // 金额、环境变量、转义美元符不能被误判为公式
    const b3 = article(ctx).querySelector('[data-block-id="b3"]')
    expect(b3.querySelector('.katex')).toBeNull()
    expect(b3.textContent).toContain('$100 to $200')
    expect(b3.textContent).toContain('$HOME/$USER')

    // code 和 pre 内部不渲染公式
    const b4 = article(ctx).querySelector('[data-block-id="b4"]')
    expect(b4.querySelector('.katex')).toBeNull()
    expect(b4.querySelector('code').textContent).toBe('$x + y$')
    expect(article(ctx).querySelector('pre .katex')).toBeNull()

    // trust: false 阻止 LaTeX 注入 javascript: 链接
    const b5 = article(ctx).querySelector('[data-block-id="b5"]')
    expect(b5.querySelector('a[href^="javascript:"]')).toBeNull()

    // 译文块内的公式也能渲染
    ctx.reader.applyBlock('b1', { status: 'done', html: '设 $x$ 满足 $P(x)$。' }, false)
    const zh = article(ctx).querySelector('[data-verso-for="b1"]')
    expect(zh.querySelectorAll('.katex').length).toBe(2)
  })

  it('Mermaid 兼容 class=language-mermaid、data-lang=mermaid 和 div.mermaid，失败回退源码且打印模式重渲浅色', async () => {
    const calls = []
    const inits = []
    const fakeMermaid = {
      initialize: (cfg) => inits.push(cfg),
      render: async (id, text) => {
        calls.push({ id, text })
        if (text.includes('BROKEN')) throw new Error('syntax error')
        return { svg: '<svg data-rendered="' + id + '"><text>' + text.slice(0, 12) + '</text></svg>' }
      }
    }
    const ctx = setup({ mermaid: fakeMermaid })
    const html = [
      '<pre tabindex="0"><code class="language-mermaid" data-lang="mermaid">flowchart TB\nA-->B</code></pre>',
      '<pre tabindex="0"><code data-lang="mermaid">sequenceDiagram\nC->>R: DNS</code></pre>',
      '<pre><code class="language-mermaid">BROKEN GRAPH</code></pre>',
      '<div class="mermaid">pie\n"A": 1</div>',
      '<div class="mermaid"><p>Not a diagram</p></div>'
    ].join('')
    load(ctx, html)
    await ctx.reader.whenMermaidReady()

    expect(calls.length).toBe(4)
    const holders = [...article(ctx).querySelectorAll('.verso-mermaid')]
    expect(holders.length).toBe(4)

    // 成功的 3 个图表上屏且源码块隐藏
    expect(holders[0].hidden).toBe(false)
    expect(holders[0].querySelector('svg')).not.toBeNull()
    expect(holders[0].nextElementSibling.hidden).toBe(true)

    expect(holders[1].hidden).toBe(false)
    expect(holders[1].querySelector('svg')).not.toBeNull()

    expect(holders[3].hidden).toBe(false)
    expect(holders[3].querySelector('svg')).not.toBeNull()

    // 语法错误的第 3 个退回显示原代码块
    expect(holders[2].hidden).toBe(true)
    expect(holders[2].nextElementSibling.hidden).toBe(false)
    expect(holders[2].nextElementSibling.textContent).toContain('BROKEN GRAPH')

    // 含富文本块标签的 div.mermaid 不被误吞
    expect(article(ctx).textContent).toContain('Not a diagram')

    // setPrintMode(true) 触发以浅色主题重渲
    const beforeInits = inits.length
    await ctx.reader.setPrintMode(true)
    expect(inits.length).toBeGreaterThan(beforeInits)
    expect(inits[inits.length - 1].themeVariables.darkMode).toBe(false)
    expect(inits[inits.length - 1].securityLevel).toBe('strict')
  })

  it('快速切换文章时丢弃旧文章尚未完成的 Mermaid 渲染结果', async () => {
    let resolveFirst
    let markStarted
    const started = new Promise((r) => { markStarted = r })
    const fakeMermaid = {
      initialize: () => {},
      render: () => {
        markStarted()
        return new Promise((r) => { resolveFirst = r })
      }
    }
    const ctx = setup({ mermaid: fakeMermaid })
    load(ctx, '<pre><code data-lang="mermaid">flowchart TB\nOld-->Node</code></pre>')
    await started
    // 第一篇渲染已在进行中，此时切到第二篇普通文章
    load(ctx, '<p data-block-id="b0">Second article</p>')
    resolveFirst({ svg: '<svg><text>STALE</text></svg>' })
    await ctx.reader.whenMermaidReady()
    expect(article(ctx).querySelector('svg')).toBeNull()
    expect(article(ctx).textContent).toBe('Second article')
  })

  it('右侧目录刻度：不足 2 个 h1–h3 标题时隐藏，2 个及以上时生成刻度与跳转按钮，并随译文模式同步', () => {
    const ctx = setup()
    const scrolled = []
    ctx.window.scrollTo = (arg) => scrolled.push(arg)
    const toc = ctx.document.getElementById('verso-toc')
    expect(toc).not.toBeNull()

    // 只有 1 个小标题 → 隐藏
    load(ctx, '<h2 data-block-id="b0">Only One</h2><p data-block-id="b1">text</p>')
    expect(toc.hidden).toBe(true)

    // 2 个及以上 h1–h3 → 显示，忽略 h4
    load(ctx, '<h2 data-block-id="b0">First Section</h2><h3 data-block-id="b1">Sub Topic</h3><h4>Ignored</h4><h2 data-block-id="b2">Second Section</h2>')
    expect(toc.hidden).toBe(false)
    expect(toc.querySelectorAll('.verso-toc-tick').length).toBe(3)
    const items = [...toc.querySelectorAll('.verso-toc-item')]
    expect(items.map((el) => el.textContent)).toEqual(['First Section', 'Sub Topic', 'Second Section'])
    expect(items[1].classList.contains('l3')).toBe(true)

    // 切到只看译文并到达标题译文 → 目录文案跟着切中文
    ctx.reader.setMode('zh')
    ctx.reader.applyBlock('b0', { status: 'done', html: '第一节' }, false)
    ctx.reader.applyBlock('b2', { status: 'done', html: '第二节' }, false)
    const zhItems = [...toc.querySelectorAll('.verso-toc-item')]
    expect(zhItems.map((el) => el.textContent)).toEqual(['第一节', 'Sub Topic', '第二节'])

    // 点击目录项触发滚动且不误发 openLink
    scrolled.length = 0
    ctx.posted.length = 0
    click(ctx, zhItems[2])
    expect(scrolled.length).toBe(1)
    expect(ctx.posted.filter((m) => m.type === 'openLink')).toEqual([])
  })
})
