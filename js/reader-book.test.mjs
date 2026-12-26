// 图书阅读页（book-shell.html + reader-bridge.js）：针对恶意书的净化、书内链接、章内定位；文章模式不受影响。
import { readFileSync } from 'node:fs'
import { JSDOM } from 'jsdom'
import { describe, expect, it } from 'vitest'

const dir = new URL('../Sources/VersoApp/Resources/reader/', import.meta.url)
const read = (name) => readFileSync(new URL(name, dir), 'utf8')
const [shell, article, purify, bridge] = ['book-shell.html', 'reader-shell.html', 'purify.min.js', 'reader-bridge.js'].map(read)
const csp = (html) => html.match(/Content-Security-Policy" content="([^"]+)"/)[1]

function setup() {
  const { window } = new JSDOM(shell, { runScripts: 'outside-only', url: 'https://reader.invalid/book-shell.html' })
  const posted = []
  window.webkit = { messageHandlers: { verso: { postMessage: (m) => posted.push(m) } } }
  window.scrollTo = () => {}
  window.CSS = window.CSS || { escape: (s) => String(s) }
  window.eval(purify)
  window.eval(bridge)
  window.document.dispatchEvent(new window.Event('DOMContentLoaded'))
  const load = (html, book = 7) => {
    window.VersoReader.loadArticle({ articleId: 1, segmentedHtml: html, blocks: {}, running: false, mode: 'bilingual', lang: 'zh', header: null, book })
    return window.document.getElementById('verso-article')
  }
  return { window, posted, load, reader: window.VersoReader }
}

const MINE = 'verso-reader://app/book/7/OEBPS/a.png'
const REMOTE = [
  '<img src="https://evil.test/a.png">', '<img src="data:image/gif;base64,AA">', '<img src="verso-reader://app/book/8/a.png">',
  '<img src="verso-reader://app/book/7/../8/a.png">', '<img src="verso-reader://app/book/7/%2e%2e/%2E%2e/image-proxy?url=https://evil.test">',
  '<img src="verso-reader://app/image-proxy?url=https%3A%2F%2Fevil.test">', `<img src="${MINE}" srcset="https://evil.test/b.png 2x">`,
  '<picture><source srcset="https://evil.test/c.png"><img src="//evil.test/d.png"></picture>', '<video poster="https://evil.test/e.png" src="https://evil.test/f.mp4"></video>',
  '<audio src="https://evil.test/g.mp3"></audio>', '<svg><image xlink:href="https://evil.test/h.png" href="https://evil.test/i.png"/><style>@import "https://evil.test"</style></svg>',
  '<table background="https://evil.test/j.png"><tr><td background="https://evil.test/k.png">t</td></tr></table>', '<link rel="stylesheet" href="https://evil.test/l.css">',
  '<base href="https://evil.test/">', '<div style="background:url(https://evil.test/m.png)">d</div>', '<iframe src="https://evil.test"></iframe>',
  '<math><mtext><img src="https://evil.test/n.png"></mtext></math>'
].join('')

describe('图书阅读页', () => {
  it('外壳只有 CSP 比文章的严：图片只能来自本地 scheme', () => {
    expect(shell.replace(csp(shell), '')).toBe(article.replace(csp(article), ''))
    expect(csp(shell)).toBe("default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self'; font-src 'self'")
  })

  it('除了这本书自己的图片，什么都不去取', () => {
    const root = setup().load(REMOTE)
    expect(root.innerHTML).not.toContain('evil.test')
    const srcs = [...root.querySelectorAll('[src]')].map((e) => e.getAttribute('src'))
    expect(srcs).toEqual([MINE])
    expect(setup().load('<img src="verso-reader://app/book/7/a..b.png">').querySelector('img').hasAttribute('src')).toBe(true)
    expect(root.querySelector('style,iframe,svg,video,audio,link,base,source')).toBe(null)
  })

  it('脚本、事件属性、表单去掉；冒充 App 按钮点了没反应', () => {
    const ctx = setup()
    const root = ctx.load('<script>window.__p=1</script><p onclick="window.__p=2" class="verso-end-next">x</p><form><button>重试</button></form><a href="javascript:window.__p=3">y</a>')
    expect(root.innerHTML).not.toMatch(/script|onclick|class=|<form|<button/)
    const before = ctx.posted.length
    root.querySelector('p').click()
    root.querySelector('a').click()
    expect(ctx.window.__p).toBeUndefined()
    expect(ctx.posted.length).toBe(before)
  })

  it('点书内链接交给 App，不当网页打开；外链照旧', () => {
    const ctx = setup()
    const root = ctx.load('<p data-block-id="b0"><a href="https://verso-book.invalid/2?note#n1"><sup>1</sup></a><a href="https://ok.test/">ok</a></p>')
    root.querySelector('sup').dispatchEvent(new ctx.window.MouseEvent('click', { bubbles: true, cancelable: true }))
    expect(ctx.posted.at(-1)).toMatchObject({ type: 'bookLink', url: 'https://verso-book.invalid/2?note#n1', rect: { x: 0 } })
    root.querySelectorAll('a')[1].click()
    expect(ctx.posted.at(-1)).toEqual({ type: 'openLink', url: 'https://ok.test/' })
  })

  it('译文里的书内链接留着', () => {
    const ctx = setup()
    const root = ctx.load('<p data-block-id="b0">a</p>')
    ctx.reader.applyBlock('b0', { status: 'done', html: '译<a href="https://verso-book.invalid/2#n1">1</a>' }, false)
    root.querySelector('.verso-zh a').click()
    expect(ctx.posted.at(-1).type).toBe('bookLink')
  })

  it('滚到章内的一处；找不到返回 false', () => {
    const ctx = setup()
    ctx.load('<a data-verso-anchor="3:"></a><p data-block-id="b0"><a data-verso-anchor="3:x y&quot;"></a>t</p>')
    expect(ctx.reader.scrollToAnchor('3:x y"')).toBe(true)
    expect(ctx.reader.scrollToAnchor('3:')).toBe(true)
    expect(ctx.reader.scrollToAnchor('3:nope')).toBe(false)
  })

  it('文章里写书的图片地址、书内链接都不起作用；读完书再读文章，远程图片照常', () => {
    const ctx = setup()
    ctx.load('<p>x</p>')
    const root = ctx.load(`<img src="${MINE}"><img src="https://ok.test/a.png"><a href="https://verso-book.invalid/2#n1">l</a>`, null)
    expect([...root.querySelectorAll('img')].map((i) => i.getAttribute('src'))).toEqual([null, 'https://ok.test/a.png'])
    root.querySelector('a').click()
    expect(ctx.posted.at(-1).type).toBe('openLink')
  })
})
