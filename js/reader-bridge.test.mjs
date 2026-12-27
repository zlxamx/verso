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
    const btn = zh.querySelector('button')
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

  // ---------- N1-02：选区上报与高亮锚点 ----------

  describe('N1-02 摘录锚点', () => {
    /** 在 el 里找包含 str 的文本节点，返回 [节点, 起始下标] */
    function findText(ctx, el, str) {
      const walker = ctx.document.createTreeWalker(el, 4)
      for (let n = walker.nextNode(); n; n = walker.nextNode()) {
        const i = n.nodeValue.indexOf(str)
        if (i >= 0) return [n, i]
      }
      throw new Error('找不到文本：' + str)
    }
    /** 选中从 a 的开头到 b 的结尾（a、b 各自在一个文本节点里） */
    function select(ctx, elA, a, elB = elA, b = a) {
      const [na, ia] = findText(ctx, elA, a)
      const [nb, ib] = findText(ctx, elB, b)
      const r = ctx.document.createRange()
      r.setStart(na, ia)
      r.setEnd(nb, ib + b.length)
      const sel = ctx.window.getSelection()
      sel.removeAllRanges()
      sel.addRange(r)
      return r
    }
    const block = (ctx, id) => article(ctx).querySelector(`[data-block-id="${id}"]`)
    const marks = (ctx, id) => [...article(ctx).querySelectorAll(`mark.verso-hl[data-excerpt-id="${id}"]`)]
    /** 选区负载 → setHighlights 的一项（相当于 Swift 存库再取回） */
    const item = (p, excerptId, extra = {}) => ({
      excerptId, color: 'yellow', hasNote: false, quoteText: p.quoteText, prefixText: p.prefixText, suffixText: p.suffixText,
      startBlockId: p.startBlockId, startOffset: p.startOffset, endBlockId: p.endBlockId, endOffset: p.endOffset, ...extra
    })
    const wait = (ms) => new Promise((r) => setTimeout(r, ms))

    it('跨段选区能保存，并能完整画回（两个 mark 共享 id，想法标记在最后一个 mark 里）', () => {
      const ctx = setup()
      load(ctx, '<p data-block-id="b0">Alpha beta gamma.</p><p data-block-id="b1">Delta <em>epsilon</em> zeta.</p>')
      select(ctx, block(ctx, 'b0'), 'gamma.', block(ctx, 'b1'), 'Delta')
      const p = ctx.reader.selectionPayload()
      expect(p).toMatchObject({
        quoteText: 'gamma.\nDelta', quoteTranslated: null, startBlockId: 'b0', startOffset: 11, endBlockId: 'b1', endOffset: 5,
        prefixText: 'Alpha beta ', suffixText: ' epsilon zeta.'
      })
      expect(p.rect).toEqual(expect.objectContaining({ x: expect.any(Number), y: expect.any(Number) }))

      // 重新打开文章后画回
      load(ctx, '<p data-block-id="b0">Alpha beta gamma.</p><p data-block-id="b1">Delta <em>epsilon</em> zeta.</p>')
      expect(ctx.reader.setHighlights([item(p, 7, { color: 'green', hasNote: true })])).toEqual([])
      const ms = marks(ctx, 7)
      expect(ms.map((m) => m.textContent)).toEqual(['gamma.', 'Delta'])
      expect(ms.every((m) => m.className === 'verso-hl verso-hl-green')).toBe(true)
      expect(ms[0].closest('[data-block-id]').getAttribute('data-block-id')).toBe('b0')
      expect(ms[1].closest('[data-block-id]').getAttribute('data-block-id')).toBe('b1')
      expect(article(ctx).querySelectorAll('.verso-hl-note').length).toBe(1)
      expect(ms[1].lastElementChild.className).toBe('verso-hl-note')

      // 跨行内元素：一条摘录分成多个 mark
      ctx.reader.setHighlights([{ excerptId: 8, color: 'blue', hasNote: false, quoteText: 'Delta epsilon zeta', prefixText: '', suffixText: '' }])
      expect(marks(ctx, 8).map((m) => m.textContent)).toEqual(['Delta ', 'epsilon', ' zeta'])
      expect(marks(ctx, 8)[1].parentElement.tagName).toBe('EM')
    })

    it('正文前面插入一段（段落序号整体后移）后，高亮仍在原句上', () => {
      const ctx = setup()
      load(ctx, '<p data-block-id="b0">First paragraph.</p><p data-block-id="b1">The quick brown fox jumps.</p>')
      select(ctx, block(ctx, 'b1'), 'quick brown')
      const p = ctx.reader.selectionPayload()
      expect(p).toMatchObject({ quoteText: 'quick brown', startBlockId: 'b1', startOffset: 4, endBlockId: 'b1', endOffset: 15 })

      const changed = '<p data-block-id="b0">A new intro.</p><p data-block-id="b1">First paragraph.</p><p data-block-id="b2">The quick brown fox jumps.</p>'
      // Swift 把 hash 换算成当前的 b2
      load(ctx, changed)
      expect(ctx.reader.setHighlights([item(p, 1, { startBlockId: 'b2', endBlockId: 'b2' })])).toEqual([])
      expect(marks(ctx, 1).map((m) => m.textContent)).toEqual(['quick brown'])
      expect(marks(ctx, 1)[0].closest('[data-block-id]').getAttribute('data-block-id')).toBe('b2')
      // 段落锚点已经失效（还是旧的 b1、或换算不到为空）时，靠原文本身找回
      for (const stale of [{}, { startBlockId: null, endBlockId: null, startOffset: null, endOffset: null }]) {
        load(ctx, changed)
        expect(ctx.reader.setHighlights([item(p, 1, stale)])).toEqual([])
        expect(marks(ctx, 1)[0].closest('[data-block-id]').getAttribute('data-block-id')).toBe('b2')
      }
    })

    it('段落内容改动、原句消失后列为「找不到」，不画到别的句子上', () => {
      const ctx = setup()
      load(ctx, '<p data-block-id="b0">The quick brown fox jumps.</p>')
      select(ctx, block(ctx, 'b0'), 'quick brown fox')
      const p = ctx.reader.selectionPayload()
      load(ctx, '<p data-block-id="b0">The quick red fox jumps. A brown fox sleeps.</p>')
      const before = article(ctx).innerHTML
      expect(ctx.reader.setHighlights([item(p, 5)])).toEqual([5])
      expect(article(ctx).querySelector('mark')).toBeNull()
      expect(article(ctx).innerHTML).toBe(before)
    })

    it('同一句话在文中出现两次时，按前后缀画在当初划的那一处', () => {
      const ctx = setup()
      const html = '<p data-block-id="b0">She said: yes we can. Then left.</p><p data-block-id="b1">Later he replied, yes we can. And smiled.</p>'
      load(ctx, html)
      select(ctx, block(ctx, 'b1'), 'yes we can.')
      const p = ctx.reader.selectionPayload()
      expect(p.prefixText).toBe('She said: yes we can. Then left. Later he replied, '.slice(-32))
      // 正文前面插一段、段落锚点失效后，两处都匹配，按前后缀选第二处
      load(ctx, '<p data-block-id="b0">Intro.</p>' + html.replace('b0', 'b1x').replace('"b1"', '"b2"').replace('b1x', 'b1'))
      expect(ctx.reader.setHighlights([item(p, 3, { startBlockId: null, endBlockId: null })])).toEqual([])
      expect(marks(ctx, 3).length).toBe(1)
      expect(marks(ctx, 3)[0].closest('[data-block-id]').textContent).toContain('Later he replied')
      // 第一处也能按前后缀单独画回
      load(ctx, html)
      select(ctx, block(ctx, 'b0'), 'yes we can.')
      const p0 = ctx.reader.selectionPayload()
      ctx.reader.setHighlights([item(p0, 4, { startBlockId: null, endBlockId: null }), item(p, 3, { startBlockId: null, endBlockId: null })])
      expect(marks(ctx, 4)[0].closest('[data-block-id]').getAttribute('data-block-id')).toBe('b0')
      expect(marks(ctx, 3)[0].closest('[data-block-id]').getAttribute('data-block-id')).toBe('b1')
    })

    it('LI 里已插入译文时，原文偏移与没有译文时相同；高亮不碰译文', () => {
      const ctx = setup()
      const html = '<ul><li data-block-id="b0">Item one text</li><li data-block-id="b1">Item two text</li></ul>'
      load(ctx, html)
      select(ctx, block(ctx, 'b1'), 'two text')
      const plain = ctx.reader.selectionPayload()
      expect(plain).toMatchObject({ quoteText: 'two text', startBlockId: 'b1', startOffset: 5, endOffset: 13, prefixText: 'Item one text Item ' })

      ctx.reader.applyBlock('b0', { status: 'done', html: '第一项' }, false)
      ctx.reader.applyBlock('b1', { status: 'done', html: '第二项' }, false)
      expect(block(ctx, 'b1').lastElementChild.getAttribute('data-verso-for')).toBe('b1')
      select(ctx, block(ctx, 'b1'), 'two text')
      const withZh = ctx.reader.selectionPayload()
      // 偏移、前后缀不变；N3-02 起自动带上这一段的译文
      expect({ ...withZh, rect: null }).toEqual({ ...plain, rect: null, quoteTranslated: '第二项' })

      expect(ctx.reader.setHighlights([item(withZh, 2)])).toEqual([])
      expect(marks(ctx, 2).map((m) => m.textContent)).toEqual(['two text'])
      expect(article(ctx).querySelector('[data-verso-for] mark')).toBeNull()
      expect(article(ctx).querySelector('[data-verso-for="b1"]').textContent).toBe('第二项')
    })

    it('选区只在译文里时上报 quoteTranslated（N3-02 起带上整段原文）；同时含原文时只取原文', () => {
      const ctx = setup()
      load(ctx, '<p data-block-id="b0">Hello world</p><p data-block-id="b1">Second one</p>')
      ctx.reader.applyBlock('b0', { status: 'done', html: '你好<strong>世界</strong>' }, false)
      const zh = article(ctx).querySelector('[data-verso-for="b0"]')
      select(ctx, zh, '你好', zh, '世界')
      expect(ctx.reader.selectionPayload()).toMatchObject({
        quoteText: 'Hello world', quoteTranslated: '你好世界', startBlockId: 'b0', startOffset: 0, endBlockId: 'b0', endOffset: 11,
        prefixText: '', suffixText: ' Second one'
      })
      // 从原文拖到译文：只取原文部分，译文用选中的那部分
      select(ctx, block(ctx, 'b0'), 'world', zh, '你好')
      expect(ctx.reader.selectionPayload()).toMatchObject({ quoteText: 'world', quoteTranslated: '你好', startBlockId: 'b0', startOffset: 6, endOffset: 11 })
      // 从译文拖到下一段原文：只取原文部分；拖过的是别的段的译文，不配给它，下一段又没有译文
      select(ctx, zh, '世界', block(ctx, 'b1'), 'Second')
      expect(ctx.reader.selectionPayload()).toMatchObject({ quoteText: 'Second', quoteTranslated: null, startBlockId: 'b1', startOffset: 0 })
      // 只看译文模式：已译段落的原文看不见，跨过它的选区只剩译文，仍带上原文
      ctx.reader.setMode('zh')
      select(ctx, zh, '你好', zh, '世界')
      expect(ctx.reader.selectionPayload()).toMatchObject({ quoteText: 'Hello world', quoteTranslated: '你好世界' })
      // 只划在译文上（没有原文）的旧摘录：原文侧不画，段落还在就不算找不到
      expect(ctx.reader.setHighlights([{ excerptId: 9, color: 'yellow', hasNote: false, quoteText: '', prefixText: '', suffixText: '', startBlockId: 'b0', startOffset: null, endBlockId: 'b0', endOffset: null }])).toEqual([])
      expect(article(ctx).querySelector('mark')).toBeNull()
      expect(ctx.reader.setHighlights([{ excerptId: 9, color: 'yellow', hasNote: false, quoteText: '', prefixText: '', suffixText: '', startBlockId: 'b7', startOffset: null, endBlockId: 'b7', endOffset: null }])).toEqual([9])
    })

    it('重复调用 setHighlights 不叠加；传空数组后 DOM 还原', () => {
      const ctx = setup()
      load(ctx, '<p data-block-id="b0">One <a href="https://x.example/">two</a> three four.</p><p data-block-id="b1">Five six.</p>')
      const before = article(ctx).innerHTML
      const items = [
        { excerptId: 1, color: 'pink', hasNote: true, quoteText: 'two three', prefixText: 'One ', suffixText: ' four.' },
        { excerptId: 2, color: 'nope', hasNote: false, quoteText: 'three four. Five', prefixText: '', suffixText: '' }
      ]
      expect(ctx.reader.setHighlights(items)).toEqual([])
      const once = article(ctx).innerHTML
      expect(marks(ctx, 2)[0].className).toBe('verso-hl verso-hl-yellow')
      // 重叠处嵌套
      expect(article(ctx).querySelector('mark[data-excerpt-id="1"] mark[data-excerpt-id="2"], mark[data-excerpt-id="2"] mark[data-excerpt-id="1"]')).not.toBeNull()
      ctx.reader.setHighlights(items)
      ctx.reader.setHighlights(items)
      expect(article(ctx).innerHTML).toBe(once)
      expect(article(ctx).querySelectorAll('.verso-hl-note').length).toBe(1)
      expect(ctx.reader.setHighlights([])).toEqual([])
      expect(article(ctx).innerHTML).toBe(before)
      // 文本节点也合并回原样
      expect(block(ctx, 'b0').childNodes.length).toBe(3)
    })

    it('不进入 KaTeX 和 mermaid 内部', () => {
      const ctx = setup()
      load(ctx, '<p data-block-id="b0">Energy $E=mc^2$ is famous.</p><pre><code class="language-mermaid">flowchart TB\nA--&gt;famous</code></pre>')
      expect(ctx.reader.setHighlights([{ excerptId: 1, color: 'yellow', hasNote: false, quoteText: 'Energy is famous', prefixText: '', suffixText: '' }])).toEqual([])
      expect(marks(ctx, 1).map((m) => m.textContent)).toEqual(['Energy ', 'is famous'])
      expect(article(ctx).querySelector('.katex mark, pre mark')).toBeNull()
    })

    it('只看译文模式下，选区中间夹着看不见的原文段落时，只取第一段连续可见的原文', () => {
      const ctx = setup()
      load(ctx, '<p data-block-id="b0">Alpha shown</p><p data-block-id="b1">Bravo hidden</p><p data-block-id="b2">Charlie shown</p>')
      ctx.reader.applyBlock('b1', { status: 'done', html: '第二段' }, false)
      ctx.reader.setMode('zh')
      select(ctx, block(ctx, 'b0'), 'Alpha', block(ctx, 'b2'), 'Charlie')
      const p = ctx.reader.selectionPayload()
      expect(p.quoteText).toBe('Alpha shown')
      expect(p.quoteText).not.toContain('Bravo')
      expect(p).toMatchObject({ startBlockId: 'b0', endBlockId: 'b0' })
    })

    it('换文章、清选区时作废上一篇的「滚动中」状态：新文章的选区照常防抖上报，旧计时器不再上报', async () => {
      const ctx = setup()
      load(ctx, '<p data-block-id="b0">Alpha beta gamma.</p>')
      const fire = () => ctx.document.dispatchEvent(new ctx.window.Event('selectionchange'))
      ctx.document.dispatchEvent(new ctx.window.Event('scroll'))
      load(ctx, '<p data-block-id="b0">Delta epsilon.</p>')
      ctx.posted.length = 0
      select(ctx, block(ctx, 'b0'), 'epsilon')
      fire()
      await wait(170)
      expect(ctx.posted.filter((m) => m.type === 'selectionChanged').map((m) => m.quoteText)).toEqual(['epsilon'])
      await wait(150)
      expect(ctx.posted.filter((m) => m.type === 'selectionChanged').length).toBe(1)
    })

    it('selectionchange 防抖后上报；收起、滚动时发 selectionCleared；头部选区不上报', async () => {
      const ctx = setup()
      load(ctx, '<p data-block-id="b0">Alpha beta gamma.</p>', {
        title: 'Title text', titleZh: null, url: null, feedId: 1, feedTitle: 'Feed', feedIcon: null, author: null, dateText: '刚刚', dateTitle: '', readingText: '', summaryOnly: false
      })
      const fire = () => ctx.document.dispatchEvent(new ctx.window.Event('selectionchange'))
      ctx.posted.length = 0
      select(ctx, block(ctx, 'b0'), 'beta')
      fire()
      fire()
      expect(ctx.posted.filter((m) => m.type === 'selectionChanged')).toEqual([])
      await wait(220)
      const changed = ctx.posted.filter((m) => m.type === 'selectionChanged')
      expect(changed.length).toBe(1)
      expect(changed[0]).toMatchObject({ quoteText: 'beta', startBlockId: 'b0', startOffset: 6, endOffset: 10 })

      ctx.window.getSelection().removeAllRanges()
      fire()
      expect(ctx.posted[ctx.posted.length - 1]).toEqual({ type: 'selectionCleared' })

      // 滚动：立刻收起，停下来且选区还在时重新上报
      select(ctx, block(ctx, 'b0'), 'gamma')
      fire()
      await wait(220)
      ctx.posted.length = 0
      ctx.document.dispatchEvent(new ctx.window.Event('scroll'))
      expect(ctx.posted.filter((m) => m.type.startsWith('selection'))).toEqual([{ type: 'selectionCleared' }])
      await wait(260)
      expect(ctx.posted.filter((m) => m.type === 'selectionChanged').length).toBe(1)

      // 选区在文章头部：不上报
      ctx.reader.clearSelection()
      ctx.posted.length = 0
      select(ctx, ctx.document.getElementById('verso-header'), 'Title')
      fire()
      await wait(220)
      expect(ctx.posted.filter((m) => m.type === 'selectionChanged')).toEqual([])
      expect(ctx.reader.selectionPayload()).toBeNull()
    })

    it('点高亮发 highlightClicked（带 id 和矩形）；链接里的高亮仍按链接打开', () => {
      const ctx = setup()
      load(ctx, '<p data-block-id="b0">Plain words and <a href="https://ok.example/">linked words</a>.</p>')
      ctx.reader.setHighlights([
        { excerptId: 11, color: 'yellow', hasNote: true, quoteText: 'Plain words', prefixText: '', suffixText: '' },
        { excerptId: 12, color: 'yellow', hasNote: false, quoteText: 'linked words', prefixText: '', suffixText: '' }
      ])
      ctx.posted.length = 0
      click(ctx, marks(ctx, 11)[0])
      click(ctx, article(ctx).querySelector('.verso-hl-note'))
      expect(ctx.posted).toEqual([
        { type: 'highlightClicked', excerptId: 11, rect: { x: 0, y: 0, width: 0, height: 0 } },
        { type: 'highlightClicked', excerptId: 11, rect: { x: 0, y: 0, width: 0, height: 0 } }
      ])
      ctx.posted.length = 0
      click(ctx, marks(ctx, 12)[0])
      expect(ctx.posted).toEqual([{ type: 'openLink', url: 'https://ok.example/' }])
    })

    it('scrollToHighlight 居中滚动并脉冲；只有段落锚点时滚到该段；找不到返回 false', () => {
      const ctx = setup()
      const scrolled = []
      ctx.window.scrollTo = (arg) => scrolled.push(arg)
      // jsdom 没有布局：给元素一个假矩形，让它们算「显示中」
      const rect = { left: 0, top: 900, right: 100, bottom: 920, width: 100, height: 20, x: 0, y: 900 }
      ctx.window.Element.prototype.getClientRects = () => [rect]
      ctx.window.Element.prototype.getBoundingClientRect = () => rect
      Object.defineProperty(ctx.window, 'innerHeight', { value: 600, configurable: true })
      load(ctx, '<p data-block-id="b0">Hello world</p><p data-block-id="b1">Second</p>')
      ctx.reader.setHighlights([
        { excerptId: 1, color: 'yellow', hasNote: false, quoteText: 'world', prefixText: '', suffixText: '' },
        { excerptId: 2, color: 'yellow', hasNote: false, quoteText: '', prefixText: '', suffixText: '', startBlockId: 'b1' }
      ])
      scrolled.length = 0
      expect(ctx.reader.scrollToHighlight(1)).toBe(true)
      expect(scrolled).toEqual([{ top: 610, behavior: 'smooth' }])
      expect(marks(ctx, 1)[0].classList.contains('verso-hl-pulse')).toBe(true)

      ctx.reader.setAppearance({ reduceMotion: true })
      expect(ctx.reader.scrollToHighlight(2)).toBe(true)
      expect(scrolled[1]).toEqual({ top: 610, behavior: 'auto' })
      expect(block(ctx, 'b1').classList.contains('verso-block-pulse')).toBe(true)

      expect(ctx.reader.scrollToHighlight(99)).toBe(false)
      expect(scrolled.length).toBe(2)
    })
  })
  describe('N3-02 双语摘录联动', () => {
    function findText(ctx, el, str) {
      const walker = ctx.document.createTreeWalker(el, 4)
      for (let n = walker.nextNode(); n; n = walker.nextNode()) {
        const i = n.nodeValue.indexOf(str)
        if (i >= 0) return [n, i]
      }
      throw new Error('找不到文本：' + str)
    }
    function select(ctx, elA, a, elB = elA, b = a) {
      const [na, ia] = findText(ctx, elA, a)
      const [nb, ib] = findText(ctx, elB, b)
      const r = ctx.document.createRange()
      r.setStart(na, ia)
      r.setEnd(nb, ib + b.length)
      const sel = ctx.window.getSelection()
      sel.removeAllRanges()
      sel.addRange(r)
    }
    const block = (ctx, id) => article(ctx).querySelector(`[data-block-id="${id}"]`)
    const zhOf = (ctx, id) => article(ctx).querySelector(`[data-verso-for="${id}"]`)
    const marks = (ctx, id) => [...article(ctx).querySelectorAll(`mark.verso-hl[data-excerpt-id="${id}"]`)]
    const zhMarks = (ctx, id) => marks(ctx, id).filter((m) => m.classList.contains('verso-hl-zh'))
    const item = (p, excerptId, extra = {}) => ({
      excerptId, color: 'yellow', hasNote: false, quoteText: p.quoteText, quoteTranslated: p.quoteTranslated, prefixText: p.prefixText,
      suffixText: p.suffixText, startBlockId: p.startBlockId, startOffset: p.startOffset, endBlockId: p.endBlockId, endOffset: p.endOffset, ...extra
    })
    const HTML = '<p data-block-id="b0">Alpha beta. Gamma delta.</p><p data-block-id="b1">Epsilon zeta.</p><p data-block-id="b2">Eta theta.</p>'
    function setupTranslated() {
      const ctx = setup()
      load(ctx, HTML)
      ctx.reader.applyBlock('b0', { status: 'done', html: '甲乙。<em>丙丁</em>。' }, false)
      ctx.reader.applyBlock('b1', { status: 'done', html: '戊己。' }, false)
      return ctx
    }

    describe('选中后标出对应的段落', () => {
      const wait = (ms) => new Promise((r) => setTimeout(r, ms))
      /** 每段原文 40 高、译文 20 高，正文栏左边在 100 */
      async function setupPair(track = true) {
        const ctx = setup()
        const order = () => [...article(ctx).querySelectorAll('[data-block-id], [data-verso-for]')]
        ctx.window.Element.prototype.getClientRects = function () { return this.closest('.verso-hide-zh .verso-zh') ? [] : [this.getBoundingClientRect()] }
        ctx.window.Element.prototype.getBoundingClientRect = function () {
          const i = order().indexOf(this)
          const zh = this.hasAttribute('data-verso-for')
          const top = i < 0 ? 0 : Math.floor(Number((this.dataset.blockId ?? this.dataset.versoFor).slice(1))) * 100 + (zh ? 50 : 0)
          const height = zh ? 20 : 40
          return { left: 100, right: 700, width: 600, top, bottom: top + height, height, x: 100, y: top }
        }
        ctx.window.scrollTo = () => {}
        ctx.reader.loadArticle({ articleId: 1, segmentedHtml: HTML, blocks: {}, running: false, mode: 'bilingual', lang: 'en', header: null, ...(track ? { track, blockHashes: {} } : {}) })
        ctx.reader.applyBlock('b0', { status: 'done', html: '甲乙。<em>丙丁</em>。' }, false)
        ctx.reader.applyBlock('b1', { status: 'done', html: '戊己。' }, false)
        ctx.bars = () => [...ctx.document.querySelectorAll('.verso-pair')].map((b) => [b.style.left, b.style.top, b.style.height, b.style.width])
        ctx.pick = async (...args) => {
          select(ctx, ...args)
          ctx.document.dispatchEvent(new ctx.window.Event('selectionchange'))
          await wait(200)
        }
        ctx.mouse = (type) => ctx.document.dispatchEvent(new ctx.window.MouseEvent(type, { button: 0, bubbles: true }))
        return ctx
      }

      it('选译文标原文，选原文标译文；取消就没有；没译的没有', async () => {
        const ctx = await setupPair()
        await ctx.pick(zhOf(ctx, 'b0'), '乙')
        expect(ctx.bars()).toEqual([['86px', '0px', '40px', '622px']])
        await ctx.pick(zhOf(ctx, 'b0'), '乙', zhOf(ctx, 'b1'), '戊')
        expect(ctx.bars()).toEqual([]) // 中间那段原文已经一起选中了
        await ctx.pick(block(ctx, 'b0'), 'Gamma', block(ctx, 'b1'), 'Epsilon')
        expect(ctx.bars().map((b) => b[1])).toEqual(['150px'])
        await ctx.pick(block(ctx, 'b1'), 'zeta')
        expect(ctx.bars()).toEqual([['86px', '150px', '20px', '622px']])
        await ctx.pick(block(ctx, 'b2'), 'theta')
        expect(ctx.bars()).toEqual([])
        await ctx.pick(zhOf(ctx, 'b0'), '乙')
        ctx.window.getSelection().removeAllRanges()
        ctx.document.dispatchEvent(new ctx.window.Event('selectionchange'))
        expect(ctx.bars()).toEqual([])
      })

      it('按着鼠标时不画，松手才画；换显示方式、存好后收起', async () => {
        const ctx = await setupPair()
        ctx.mouse('mousedown')
        await ctx.pick(zhOf(ctx, 'b0'), '乙')
        expect(ctx.bars()).toEqual([])
        ctx.mouse('mouseup')
        expect(ctx.bars().length).toBe(1)
        ctx.reader.setMode('zh')
        expect(ctx.bars()).toEqual([])
        ctx.reader.setMode('bilingual')
        await ctx.pick(zhOf(ctx, 'b0'), '乙')
        ctx.reader.clearSelection()
        expect(ctx.bars()).toEqual([])
      })

      it('手机端不带 track：没有', async () => {
        const ctx = await setupPair(false)
        await ctx.pick(zhOf(ctx, 'b0'), '乙')
        expect(ctx.bars()).toEqual([])
      })
    })

    it('2026-12-17：上报划在哪一侧；划在译文上的只在译文上画（对照模式也显示），原文不画', () => {
      const ctx = setupTranslated()
      select(ctx, block(ctx, 'b0'), 'beta')
      expect(ctx.reader.selectionPayload().side).toBe('original')
      select(ctx, zhOf(ctx, 'b0'), '乙')
      const p = ctx.reader.selectionPayload()
      expect(p).toMatchObject({ side: 'translation', quoteText: 'Alpha beta. Gamma delta.', quoteTranslated: '乙' })
      expect(ctx.reader.setHighlights([item(p, 5, { side: p.side })])).toEqual([])
      // 原文一个字都不画；译文侧画的就是「乙」，带 solo（对照模式下也上色、可点）
      expect(marks(ctx, 5).filter((m) => !m.classList.contains('verso-hl-zh'))).toEqual([])
      expect(zhMarks(ctx, 5).map((m) => m.textContent)).toEqual(['乙'])
      expect(zhMarks(ctx, 5)[0].classList.contains('verso-hl-solo')).toBe(true)
      // 段落序号变了（抓全文）：按整段原文找回段落，照样画在那段译文上
      load(ctx, '<p data-block-id="b0">Intro.</p>' + HTML.replace(/b2/g, 'b3').replace(/b1/g, 'b2').replace(/b0/g, 'b1'))
      ctx.reader.applyBlock('b1', { status: 'done', html: '甲乙。<em>丙丁</em>。' }, false)
      expect(ctx.reader.setHighlights([item(p, 5, { side: p.side })])).toEqual([])
      expect(zhMarks(ctx, 5).map((m) => m.textContent)).toEqual(['乙'])
      // 整段原文和段落锚点都找不到：算找不到原句
      load(ctx, '<p data-block-id="b9">Other.</p>')
      expect(ctx.reader.setHighlights([item(p, 5, { side: p.side, startBlockId: 'b7', endBlockId: 'b7' })])).toEqual([5])
    })

    it('划选原文：自动带上覆盖到的段落的整段译文（跨段按先后拼接）；没有译文的段落、只看原文模式下不带', () => {
      const ctx = setupTranslated()
      select(ctx, block(ctx, 'b0'), 'Gamma')
      expect(ctx.reader.selectionPayload()).toMatchObject({ quoteText: 'Gamma', quoteTranslated: '甲乙。丙丁。', startBlockId: 'b0' })
      select(ctx, block(ctx, 'b0'), 'delta.', block(ctx, 'b2'), 'Eta')
      expect(ctx.reader.selectionPayload()).toMatchObject({ quoteText: 'delta.\nEpsilon zeta.\nEta', quoteTranslated: '甲乙。丙丁。\n戊己。' })
      select(ctx, block(ctx, 'b2'), 'theta')
      expect(ctx.reader.selectionPayload()).toMatchObject({ quoteText: 'theta', quoteTranslated: null })
      ctx.reader.setMode('original')
      select(ctx, block(ctx, 'b0'), 'Gamma')
      expect(ctx.reader.selectionPayload()).toMatchObject({ quoteText: 'Gamma', quoteTranslated: null })
    })

    it('划选译文：带上起止段落的整段原文（跨段）；原文按普通摘录画回，译文侧画在选中的译文上', () => {
      const ctx = setupTranslated()
      // 对照模式下跨两段译文会夹着中间那段原文：按原文处理，带上那段的整段译文
      select(ctx, zhOf(ctx, 'b0'), '丙丁', zhOf(ctx, 'b1'), '戊己')
      expect(ctx.reader.selectionPayload()).toMatchObject({ quoteText: 'Epsilon zeta.', quoteTranslated: '戊己。', startBlockId: 'b1' })
      // 只看译文模式：原文看不见，选区只剩译文
      ctx.reader.setMode('zh')
      select(ctx, zhOf(ctx, 'b0'), '丙丁', zhOf(ctx, 'b1'), '戊己')
      const p = ctx.reader.selectionPayload()
      expect(p).toMatchObject({
        quoteText: 'Alpha beta. Gamma delta.\nEpsilon zeta.', quoteTranslated: '丙丁。\n戊己', startBlockId: 'b0', startOffset: 0,
        endBlockId: 'b1', endOffset: 13, prefixText: '', suffixText: ' Eta theta.'
      })
      expect(ctx.reader.setHighlights([item(p, 4)])).toEqual([])
      const orig = marks(ctx, 4).filter((m) => !m.classList.contains('verso-hl-zh'))
      expect(orig.map((m) => m.textContent)).toEqual(['Alpha beta. Gamma delta.', 'Epsilon zeta.'])
      expect(zhMarks(ctx, 4).map((m) => m.textContent)).toEqual(['丙丁', '。', '戊己'])
      expect(zhMarks(ctx, 4)[0].parentElement.tagName).toBe('EM')
      expect(zhMarks(ctx, 4).every((m) => !m.classList.contains('verso-hl-solo'))).toBe(true)
    })

    it('译文侧高亮：带想法时译文侧也有圆点；译文整段重写后补画，新译文里没有这句就不画，也不算找不到；清空后 DOM 还原', () => {
      const ctx = setupTranslated()
      const before = article(ctx).innerHTML
      const it0 = { excerptId: 5, color: 'green', hasNote: true, quoteText: 'Epsilon zeta.', quoteTranslated: '戊己', prefixText: '', suffixText: '', startBlockId: 'b1', startOffset: 0, endBlockId: 'b1', endOffset: 13 }
      expect(ctx.reader.setHighlights([it0])).toEqual([])
      expect(zhMarks(ctx, 5).map((m) => m.textContent)).toEqual(['戊己'])
      expect(zhMarks(ctx, 5)[0].className).toBe('verso-hl verso-hl-green verso-hl-zh')
      expect(article(ctx).querySelectorAll('.verso-hl-note').length).toBe(2)
      expect(zhOf(ctx, 'b1').querySelectorAll('.verso-hl-note').length).toBe(1)
      // 重新翻译：同一段换了写法但还有这句 → 补画
      ctx.reader.applyBlock('b1', { status: 'done', html: '<strong>戊己</strong>啊。' }, false)
      expect(zhMarks(ctx, 5).map((m) => m.textContent)).toEqual(['戊己'])
      expect(zhMarks(ctx, 5)[0].parentElement.tagName).toBe('STRONG')
      // 新译文里没有这句 → 不画，原文侧照旧
      ctx.reader.applyBlock('b1', { status: 'done', html: '完全不同。' }, false)
      expect(zhMarks(ctx, 5)).toEqual([])
      expect(marks(ctx, 5).length).toBe(1)
      ctx.reader.applyBlock('b1', { status: 'done', html: '戊己。' }, false)
      expect(zhMarks(ctx, 5).length).toBe(1)
      ctx.reader.setHighlights([])
      expect(article(ctx).innerHTML).toBe(before)
    })

    it('只划在译文上的旧摘录（没有原文）：译文侧照常显示（solo），不算找不到', () => {
      const ctx = setupTranslated()
      const solo = { excerptId: 6, color: 'pink', hasNote: false, quoteText: '', quoteTranslated: '甲乙', prefixText: '', suffixText: '', startBlockId: 'b0', startOffset: null, endBlockId: 'b0', endOffset: null }
      expect(ctx.reader.setHighlights([solo])).toEqual([])
      expect(zhMarks(ctx, 6).map((m) => m.className)).toEqual(['verso-hl verso-hl-pink verso-hl-zh verso-hl-solo'])
      expect(marks(ctx, 6).length).toBe(1)
    })

    it('点译文侧高亮发 highlightClicked；只看译文模式下跳转优先滚到译文侧，对照模式下不算译文侧', () => {
      const ctx = setupTranslated()
      const scrolled = []
      ctx.window.scrollTo = (arg) => scrolled.push(arg)
      const rect = { left: 0, top: 900, right: 100, bottom: 920, width: 100, height: 20, x: 0, y: 900 }
      ctx.window.Element.prototype.getClientRects = () => [rect]
      ctx.window.Element.prototype.getBoundingClientRect = () => rect
      Object.defineProperty(ctx.window, 'innerHeight', { value: 600, configurable: true })
      ctx.reader.setHighlights([{ excerptId: 7, color: 'yellow', hasNote: false, quoteText: 'Gamma', quoteTranslated: '丙丁', prefixText: '', suffixText: '', startBlockId: 'b0', startOffset: 12, endBlockId: 'b0', endOffset: 17 }])
      ctx.posted.length = 0
      // 对照模式下译文侧只作对照：点了也不发（CSS 不可点之外，脚本也拦一道）
      click(ctx, zhMarks(ctx, 7)[0])
      expect(ctx.posted).toEqual([])
      expect(ctx.reader.scrollToHighlight(7)).toBe(true)
      expect(zhMarks(ctx, 7)[0].classList.contains('verso-hl-pulse')).toBe(false)
      ctx.reader.setMode('zh')
      click(ctx, zhMarks(ctx, 7)[0])
      expect(ctx.posted).toEqual([{ type: 'highlightClicked', excerptId: 7, rect: { x: 0, y: 900, width: 100, height: 20 } }])
      expect(ctx.reader.scrollToHighlight(7)).toBe(true)
      expect(zhMarks(ctx, 7)[0].classList.contains('verso-hl-pulse')).toBe(true)
    })

    it('对照模式下从一段原文拖到下一段原文（穿过前一段译文、碰不到后一段译文）：两段整段译文都带上', () => {
      const ctx = setupTranslated()
      select(ctx, block(ctx, 'b0'), 'Gamma', block(ctx, 'b1'), 'Epsilon')
      expect(ctx.reader.selectionPayload()).toMatchObject({ quoteText: 'Gamma delta.\nEpsilon', quoteTranslated: '甲乙。丙丁。\n戊己。' })
    })

    it('跨段摘录中间那段当时没译、后来译好了：译文侧仍画出摘录里有的那几段', () => {
      const ctx = setup()
      load(ctx, HTML)
      ctx.reader.applyBlock('b0', { status: 'done', html: '甲乙。<em>丙丁</em>。' }, false)
      ctx.reader.applyBlock('b2', { status: 'done', html: '辛。' }, false)
      select(ctx, block(ctx, 'b0'), 'Alpha', block(ctx, 'b2'), 'theta.')
      const p = ctx.reader.selectionPayload()
      expect(p.quoteTranslated).toBe('甲乙。丙丁。\n辛。')
      ctx.reader.setHighlights([item(p, 8)])
      expect(zhMarks(ctx, 8).map((m) => m.textContent).join('')).toBe('甲乙。丙丁。辛。')
      ctx.reader.applyBlock('b1', { status: 'done', html: '戊己。' }, false)
      expect(zhMarks(ctx, 8).map((m) => m.textContent).join('')).toBe('甲乙。丙丁。辛。')
      expect(zhOf(ctx, 'b1').querySelector('mark')).toBeNull()
    })
  })
})

// ---------- N6-03：高亮上的右键菜单 ----------

describe('N6-03 高亮右键菜单', () => {
  const marks = (ctx, id) => [...article(ctx).querySelectorAll(`mark.verso-hl[data-excerpt-id="${id}"]`)]
  /** 选中 el 里第一个文本节点的 [from, to) */
  function selectIn(ctx, el, from, to) {
    const walker = ctx.document.createTreeWalker(el, 4)
    const n = walker.nextNode()
    const r = ctx.document.createRange()
    r.setStart(n, from)
    r.setEnd(n, to)
    const sel = ctx.window.getSelection()
    sel.removeAllRanges()
    sel.addRange(r)
  }
  function mouseDown(ctx, el) {
    el.dispatchEvent(new ctx.window.MouseEvent('mousedown', { bubbles: true, cancelable: true, button: 2 }))
  }
  function contextMenu(ctx, el, x = 30, y = 40) {
    const ev = new ctx.window.MouseEvent('contextmenu', { bubbles: true, cancelable: true, button: 2, clientX: x, clientY: y })
    el.dispatchEvent(ev)
    return ev
  }
  // jsdom 自己的 DOMContentLoaded 晚于测试里手动派发的那次，会再发一次 ready：不算
  const types = (ctx) => ctx.posted.map((m) => m.type).filter((t) => t !== 'ready')
  function setupHighlights() {
    const ctx = setup()
    load(ctx, '<p data-block-id="b0">Plain words and <a href="https://ok.example/">linked words</a>.</p><p data-block-id="b1">Other text.</p>')
    ctx.reader.setHighlights([
      { excerptId: 11, color: 'green', hasNote: true, quoteText: 'Plain words', prefixText: '', suffixText: '' },
      { excerptId: 12, color: 'yellow', hasNote: false, quoteText: 'linked words', prefixText: '', suffixText: '' }
    ])
    ctx.posted.length = 0
    return ctx
  }

  it('在高亮上右键：拦下默认菜单，上报 excerptId、坐标和贴放面板的矩形；想法圆点上也算', () => {
    const ctx = setupHighlights()
    mouseDown(ctx, marks(ctx, 11)[0])
    const ev = contextMenu(ctx, marks(ctx, 11)[0], 30, 40)
    expect(ev.defaultPrevented).toBe(true)
    expect(ctx.posted).toEqual([
      { type: 'highlightContextMenu', excerptId: 11, x: 30, y: 40, rect: { x: 0, y: 0, width: 0, height: 0 } }
    ])
    ctx.posted.length = 0
    const dot = article(ctx).querySelector('.verso-hl-note')
    mouseDown(ctx, dot)
    expect(contextMenu(ctx, dot, 5, 6).defaultPrevented).toBe(true)
    expect(ctx.posted).toEqual([{ type: 'highlightContextMenu', excerptId: 11, x: 5, y: 6, rect: { x: 0, y: 0, width: 0, height: 0 } }])
  })

  it('不在高亮上、链接里的高亮：保持 WebKit 默认菜单，什么也不发', () => {
    const ctx = setupHighlights()
    const other = article(ctx).querySelector('[data-block-id="b1"]')
    mouseDown(ctx, other)
    expect(contextMenu(ctx, other).defaultPrevented).toBe(false)
    mouseDown(ctx, marks(ctx, 12)[0])
    expect(contextMenu(ctx, marks(ctx, 12)[0]).defaultPrevented).toBe(false)
    expect(ctx.posted).toEqual([])
  })

  it('WebKit 右键时顺手选中的词被清掉，不弹划词浮层；之前上报过选区的补发 selectionCleared', async () => {
    const ctx = setupHighlights()
    // 先有一个已经上报过的选区（浮层开着）
    selectIn(ctx, article(ctx).querySelector('[data-block-id="b1"]'), 0, 5)
    ctx.document.dispatchEvent(new ctx.window.Event('selectionchange'))
    await new Promise((r) => setTimeout(r, 200))
    expect(types(ctx)).toEqual(['selectionChanged'])
    ctx.posted.length = 0
    // 右键按下（记下当时的选区），WebKit 再把右键处的词选中，然后派发 contextmenu
    mouseDown(ctx, marks(ctx, 11)[0])
    selectIn(ctx, marks(ctx, 11)[0], 0, 5)
    expect(contextMenu(ctx, marks(ctx, 11)[0]).defaultPrevented).toBe(true)
    expect(ctx.window.getSelection().isCollapsed).toBe(true)
    expect(types(ctx)).toEqual(['selectionCleared', 'highlightContextMenu'])
    // 之后排进来的 selectionchange 不会再上报选区
    ctx.document.dispatchEvent(new ctx.window.Event('selectionchange'))
    await new Promise((r) => setTimeout(r, 200))
    expect(types(ctx)).toEqual(['selectionCleared', 'highlightContextMenu'])
  })

  it('右键落在自己选中的文字里（WebKit 不改选区）：保留默认菜单，可以拷贝选中的文字', () => {
    const ctx = setupHighlights()
    selectIn(ctx, marks(ctx, 11)[0], 0, 8)
    mouseDown(ctx, marks(ctx, 11)[0])
    expect(contextMenu(ctx, marks(ctx, 11)[0]).defaultPrevented).toBe(false)
    expect(ctx.window.getSelection().toString()).toBe('Plain wo')
    expect(ctx.posted).toEqual([])
  })

  // Gemini N6b #4：别处有选区时，在 WebKit 选不到词的地方（想法圆点、标点）右键，选区不变；原来只比选区就当成「在自己选中的文字里」
  it('别处有选区、在高亮的想法圆点上右键（选区没变但不在选区里）：仍按高亮处理', () => {
    const ctx = setupHighlights()
    selectIn(ctx, article(ctx).querySelector('[data-block-id="b1"]'), 0, 5)
    // 选区在 b1（y 200–220），右键点在第一段的想法圆点上（y 40）
    ctx.window.Range.prototype.getClientRects = () => [{ left: 0, right: 100, top: 200, bottom: 220 }]
    const dot = article(ctx).querySelector('.verso-hl-note')
    mouseDown(ctx, dot)
    expect(contextMenu(ctx, dot, 30, 40).defaultPrevented).toBe(true)
    expect(ctx.window.getSelection().isCollapsed).toBe(true)
    expect(types(ctx)).toEqual(['highlightContextMenu'])
  })

  it('选区没变且右键点在选区矩形里：保留默认菜单', () => {
    const ctx = setupHighlights()
    selectIn(ctx, marks(ctx, 11)[0], 0, 8)
    ctx.window.Range.prototype.getClientRects = () => [{ left: 0, right: 100, top: 30, bottom: 50 }]
    mouseDown(ctx, marks(ctx, 11)[0])
    expect(contextMenu(ctx, marks(ctx, 11)[0], 101, 40).defaultPrevented).toBe(false)
    expect(ctx.posted).toEqual([])
  })

  it('contextmenu 前没有按下鼠标：不拿上一次按下时记的选区', () => {
    const ctx = setupHighlights()
    selectIn(ctx, marks(ctx, 11)[0], 0, 8)
    mouseDown(ctx, marks(ctx, 11)[0])
    expect(contextMenu(ctx, marks(ctx, 11)[0]).defaultPrevented).toBe(false)
    // 再来一次没有 mousedown 的 contextmenu（键盘、辅助功能）
    expect(contextMenu(ctx, marks(ctx, 11)[0]).defaultPrevented).toBe(true)
    expect(types(ctx)).toEqual(['highlightContextMenu'])
  })

  it('对照模式下译文侧的高亮只作对照，右键照旧；只看译文模式下按高亮处理', () => {
    const ctx = setup()
    load(ctx, '<p data-block-id="b0">Alpha beta. Gamma delta.</p>')
    ctx.reader.applyBlock('b0', { status: 'done', html: '甲乙。丙丁。' }, false)
    ctx.reader.setHighlights([{ excerptId: 7, color: 'yellow', hasNote: false, quoteText: 'Gamma', quoteTranslated: '丙丁', prefixText: '', suffixText: '', startBlockId: 'b0', startOffset: 12, endBlockId: 'b0', endOffset: 17 }])
    const zh = marks(ctx, 7).find((m) => m.classList.contains('verso-hl-zh'))
    ctx.posted.length = 0
    mouseDown(ctx, zh)
    expect(contextMenu(ctx, zh).defaultPrevented).toBe(false)
    ctx.reader.setMode('zh')
    mouseDown(ctx, zh)
    expect(contextMenu(ctx, zh).defaultPrevented).toBe(true)
    expect(ctx.posted.map((m) => [m.type, m.excerptId])).toEqual([['highlightContextMenu', 7]])
  })

  it('点击跨段高亮的任意位置时，操作面板定位在点击处所在行，而不是最后一段', () => {
    const ctx = setup()
    load(ctx, '<p data-block-id="b0">First paragraph text.</p><p data-block-id="b1">Second paragraph text.</p>')
    ctx.reader.setHighlights([{ excerptId: 21, color: 'yellow', hasNote: false, quoteText: 'First paragraph text.\nSecond paragraph text.', prefixText: '', suffixText: '', startBlockId: 'b0', startOffset: 0, endBlockId: 'b1', endOffset: 22 }])
    const ms = marks(ctx, 21)
    expect(ms.length).toBe(2)
    ms[0].getClientRects = () => [
      { left: 100, right: 400, top: 80, bottom: 104, width: 300, height: 24 },
      { left: 100, right: 320, top: 108, bottom: 132, width: 220, height: 24 }
    ]
    ms[1].getClientRects = () => [
      { left: 100, right: 400, top: 220, bottom: 244, width: 300, height: 24 }
    ]
    ctx.posted.length = 0
    ms[0].dispatchEvent(new ctx.window.MouseEvent('click', { bubbles: true, clientX: 250, clientY: 92 }))
    const clicked = ctx.posted.find((m) => m.type === 'highlightClicked')
    expect(clicked).toEqual({ type: 'highlightClicked', excerptId: 21, rect: { x: 250, y: 80, width: 0, height: 24 } })
  })

  it('正向拖选取末行矩形、反向（从下往上）拖选取首行矩形作为操作框位置', () => {
    const ctx = setup()
    load(ctx, '<p data-block-id="b0">Top line text.</p><p data-block-id="b1">Bottom line text.</p>')
    const topNode = ctx.document.querySelector('[data-block-id="b0"]').firstChild
    const botNode = ctx.document.querySelector('[data-block-id="b1"]').firstChild
    const sel = ctx.window.getSelection()
    const origGetRangeAt = sel.getRangeAt.bind(sel)
    const fakeRects = [
      { left: 100, right: 300, top: 60, bottom: 84, width: 200, height: 24 },
      { left: 100, right: 340, top: 180, bottom: 204, width: 240, height: 24 }
    ]
    sel.getRangeAt = (i) => {
      const r = origGetRangeAt(i)
      r.getClientRects = () => fakeRects
      return r
    }
    // 从上往下选：停在底部
    sel.setBaseAndExtent(topNode, 0, botNode, 6)
    expect(ctx.reader.selectionPayload().rect).toEqual({ x: 100, y: 180, width: 240, height: 24 })
    // 从下往上选：停在顶部
    sel.setBaseAndExtent(botNode, 6, topNode, 0)
    expect(ctx.reader.selectionPayload().rect).toEqual({ x: 100, y: 60, width: 200, height: 24 })
  })
})

describe('图片加载失败回退代理', () => {
  it('正文图片加载失败后回退到 verso-reader 图片代理，且点击大图仍传原始地址', () => {
    const ctx = setup()
    const orig = 'https://cdnfile.sspai.com/2026/12/06/demo.jpg?imageView2/2/w/1120'
    const srcset = orig + ' 1x, https://cdnfile.sspai.com/2026/12/06/demo.jpg 2x'
    load(ctx, `<picture><source srcset="${srcset}"><img src="${orig}" srcset="${srcset}"></picture><img id="d" src="data:image/png;base64,AAA">`)
    const imgs = article(ctx).querySelectorAll('img')
    const img = imgs[0]
    const dataImg = imgs[1]

    // 首次失败：切换到代理 URL，移除 srcset 与 picture/source 的 srcset
    img.dispatchEvent(new ctx.window.Event('error'))
    const expectedProxy = 'verso-reader://app/image-proxy?url=' + encodeURIComponent(orig)
    expect(img.getAttribute('src')).toBe(expectedProxy)
    expect(img.hasAttribute('srcset')).toBe(false)
    expect(article(ctx).querySelector('source').hasAttribute('srcset')).toBe(false)

    // 再次失败：不再重复改写
    img.dispatchEvent(new ctx.window.Event('error'))
    expect(img.getAttribute('src')).toBe(expectedProxy)

    // 点击已代理图片：openImage 仍传原始 src 和 srcset
    ctx.posted.length = 0
    click(ctx, img)
    expect(ctx.posted).toContainEqual({ type: 'openImage', src: orig, srcset, linkHref: null })

    // data: 图片失败不走代理
    dataImg.dispatchEvent(new ctx.window.Event('error'))
    expect(dataImg.getAttribute('src')).toBe('data:image/png;base64,AAA')
  })
})

describe('只看译文：译文沿用原文元素的排版', () => {
  const visible = (ctx, sel) => {
    const el = article(ctx).querySelector(sel).cloneNode(true)
    el.querySelectorAll('[data-verso-orig]').forEach((n) => n.remove())
    return el.textContent.trim()
  }
  const HTML =
    '<h2 data-block-id="b0">Title</h2><ul><li data-block-id="b1">Item <b>one</b></li></ul>' +
    '<figure><figcaption data-block-id="b2">Caption</figcaption></figure>' +
    '<p data-block-id="b3"><a href="https://x.example/"><img src="https://x.example/a.png">Photo</a> text</p>'
  const ids = ['b0', 'b1', 'b2', 'b3']

  it('译文进到原文元素里、原文文字藏起、图片保留；切回对照完全还原', () => {
    const ctx = setup()
    load(ctx, HTML)
    ids.forEach((id) => ctx.reader.applyBlock(id, { status: 'done', html: '译' + id }, false))
    const before = article(ctx).innerHTML
    ctx.reader.setMode('zh')
    for (const id of ids) expect(visible(ctx, `[data-block-id=${id}]`)).toBe('译' + id)
    expect(article(ctx).querySelector('img').closest('[data-verso-orig]')).toBeNull()
    ctx.reader.setMode('zh')
    expect(article(ctx).querySelectorAll('[data-verso-orig] [data-verso-orig]').length).toBe(0)
    ctx.reader.setMode('bilingual')
    expect(article(ctx).innerHTML).toBe(before)
  })

  it('段首的 <br> 不跟着原文藏起来', () => {
    const ctx = setup()
    load(ctx, 'A<br><span data-block-id="b0">\n<br>Second</span>')
    ctx.reader.setMode('zh')
    ctx.reader.applyBlock('b0', { status: 'done', html: '第二段' }, false)
    expect(article(ctx).querySelector('span > br + .verso-zh')).not.toBeNull()
  })

  it('只看译文时重新翻译：等待中、失败时露出原文，译好后再换上译文', () => {
    const ctx = setup()
    load(ctx, '<p data-block-id="b0">Hello</p>')
    ctx.reader.setMode('zh')
    ctx.reader.applyBlock('b0', { status: 'done', html: '一' }, true)
    expect(visible(ctx, 'p')).toBe('一')
    ctx.reader.applyBlock('b0', { status: 'pending' }, true)
    expect(article(ctx).querySelector('p').innerHTML).toBe('Hello')
    expect(article(ctx).querySelector('p + .verso-zh-pending')).not.toBeNull()
    ctx.reader.applyBlock('b0', { status: 'done', html: '二' }, true)
    expect(visible(ctx, 'p')).toBe('二')
    ctx.reader.applyBlock('b0', undefined, false)
    expect(article(ctx).innerHTML).toBe('<p data-block-id="b0">Hello</p>')
  })
})

describe('正文不能冒充 App 自己画的按钮', () => {
  const header = { title: 'T', dateText: '今天', feedId: 7, feedTitle: '源', summaryOnly: true, audioUrl: 'https://ok.example/a.mp3' }
  // 正文里抄一遍 App 用过的所有标记（包括 class，净化会去掉），外加头部按钮自己的样子
  const forged = [
    'data-verso-action="fulltext"', 'data-verso-action="feed" data-feed-id="9"', 'data-verso-action="audio"',
    'data-verso-retry', 'data-verso-nav="5"', 'data-verso-toc-idx="0"', 'class="verso-meta-feed"', 'data-excerpt-id="3" class="verso-hl"'
  ]

  it('正文里带任何标记的元素，点了什么都不发；是链接就照常当链接', () => {
    for (const attrs of forged) {
      const ctx = setup()
      load(ctx, `<h2>一</h2><h2>二</h2><div data-verso-for="b0"><p data-block-id="b0"><span ${attrs}>点我</span><a ${attrs} href="https://a.example/">点我</a></p></div>`, header)
      let scrolled = 0
      ctx.window.scrollTo = () => scrolled++
      ctx.posted.length = 0
      click(ctx, article(ctx).querySelector('span'))
      expect(ctx.posted, attrs).toEqual([])
      click(ctx, article(ctx).querySelector('a'))
      expect(ctx.posted, attrs).toEqual([{ type: 'openLink', url: 'https://a.example/' }])
      expect(scrolled, attrs).toBe(0)
    }
  })

  it('整段正文包在伪造的标记里，也抢不走 App 自己的「重试」', () => {
    const ctx = setup()
    load(ctx, '<div data-verso-action="fulltext" data-verso-for="b9"><ul><li data-block-id="b0">text</li></ul></div>')
    ctx.reader.applyBlock('b0', { status: 'failed', error: { message: 'x' } }, false)
    ctx.posted.length = 0
    click(ctx, article(ctx).querySelector('button'))
    expect(ctx.posted).toEqual([{ type: 'retryBlock', blockId: 'b0' }])
  })

  it('<label> 不能把点正文文字转成点里面的「重试」', () => {
    const ctx = setup()
    load(ctx, '<label><ul><li data-block-id="b0"><span>text</span></li></ul></label>')
    ctx.reader.applyBlock('b0', { status: 'failed', error: { message: 'x' } }, false)
    ctx.posted.length = 0
    click(ctx, article(ctx).querySelector('span'))
    expect(ctx.posted).toEqual([])
  })

  it('正文图片不能谎报大图地址', () => {
    const ctx = setup()
    load(ctx, '<img src="https://ok.example/a.jpg" data-verso-orig-src="file:///etc/passwd" data-verso-orig-srcset="https://evil.example/b.jpg 9x" data-verso-proxied="1">')
    const img = article(ctx).querySelector('img')
    click(ctx, img)
    expect(ctx.posted.at(-1)).toEqual({ type: 'openImage', src: 'https://ok.example/a.jpg', srcset: '', linkHref: null })
    img.dispatchEvent(new ctx.window.Event('error'))
    expect(img.getAttribute('src')).toContain('image-proxy')
  })

  it('App 画的按钮照常：源名、抓全文、打开音频、目录', () => {
    const ctx = setup()
    load(ctx, '<h2>一</h2><h2>二</h2>', header)
    ctx.posted.length = 0
    click(ctx, ctx.document.querySelector('.verso-meta-feed'))
    click(ctx, ctx.document.querySelector('.verso-summary-only button'))
    click(ctx, ctx.document.querySelector('.verso-audio-card button'))
    expect(ctx.posted).toEqual([{ type: 'openFeed', feedId: 7 }, { type: 'fetchFullText' }, { type: 'openAudio' }])
    let scrolled = 0
    ctx.window.scrollTo = () => scrolled++
    click(ctx, ctx.document.querySelectorAll('.verso-toc-item')[1])
    expect(scrolled).toBe(1)
  })
})
