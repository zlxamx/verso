import { describe, expect, it } from 'vitest'
import { parseHTML } from 'linkedom'
import { restoreTranslation, segment, shouldSkip } from '../../src/main/services/translation/segmenter'

const translatable = (html: string): string[] =>
  segment(html)
    .blocks.filter((b) => !b.skipped)
    .map((b) => b.text)

describe('切段（AC-M2-05）', () => {
  it('样本 1：普通段落和标题', () => {
    const { blocks } = segment('<h2>Intro here</h2><p>First paragraph text.</p><p>Second paragraph text.</p>')
    expect(blocks.map((b) => [b.kind, b.text])).toEqual([
      ['heading', 'Intro here'],
      ['text', 'First paragraph text.'],
      ['text', 'Second paragraph text.']
    ])
  })

  it('样本 2：blockquote 里套 p 只取里面的 p，不重复', () => {
    expect(translatable('<blockquote><p>Quoted one.</p><p>Quoted two.</p></blockquote>')).toEqual(['Quoted one.', 'Quoted two.'])
  })

  it('样本 3：嵌套列表——li 自己的文字单独成段，子列表各自成段', () => {
    const r = segment('<ul><li>Parent item text<ul><li>Child item one</li><li>Child item two</li></ul></li></ul>')
    expect(r.blocks.filter((b) => !b.skipped).map((b) => b.text)).toEqual(['Parent item text', 'Child item one', 'Child item two'])
    // 父级文字被包进 span，译文会插在子列表之前
    const { document } = parseHTML(`<html><body>${r.segmentedHtml}</body></html>`)
    const lead = document.querySelector('[data-block-id="b0"]')!
    expect(lead.tagName).toBe('SPAN')
    expect(lead.textContent).toBe('Parent item text')
    expect(lead.nextElementSibling?.tagName).toBe('UL')
  })

  it('样本 4：老博客 div + br 分段——双 br 处断开，单 br 不断', () => {
    expect(translatable('<div>First paragraph of an old blog.<br>Same paragraph.<br><br>Second paragraph here.</div>')).toEqual([
      'First paragraph of an old blog. Same paragraph.',
      'Second paragraph here.'
    ])
    expect(translatable('<div>A div without double breaks is one block.</div>')).toEqual(['A div without double breaks is one block.'])
  })

  it('样本 4b：根节点散装文字 + br 分段 + 夹着 div/blockquote（MacRumors 写法）', () => {
    const html = [
      'Lead paragraph about a new project.\n<br/>\n\n<br/>\n<img src="a.jpg" />\n<br/>\n',
      'Second paragraph with a <a href="https://x.com/a">link</a> inside.<br/>\n\n<br/>\n',
      '<div class="center-wrap"><blockquote class="twitter-tweet"><a href="https://twitter.com/x"></a></blockquote></div>\n<br/>\n\n<br/>\n',
      'Third paragraph after the embed.<br/>\n'
    ].join('')
    const r = segment(html)
    expect(r.blocks.filter((b) => !b.skipped).map((b) => b.text)).toEqual([
      'Lead paragraph about a new project.',
      'Second paragraph with a link inside.',
      'Third paragraph after the embed.'
    ])
    expect(r.blocks.find((b) => b.text.startsWith('Second'))!.links).toEqual(['https://x.com/a'])
  })

  it('样本 5：代码块整体跳过，行内 code 保留在段落里', () => {
    const r = segment('<p>Call <code>rotate()</code> first.</p><pre><code>q = rotate(q)\n</code></pre>')
    expect(r.blocks.map((b) => b.skipped)).toEqual([false, true])
    expect(r.blocks[0]!.source).toBe('Call <code>rotate()</code> first.')
  })

  it('样本 6：中英混排里中文占多数的段落跳过', () => {
    const r = segment('<p>这一段主要是中文内容，只夹了一个 API 词。</p><p>This one is English.</p>')
    expect(r.blocks.map((b) => b.skipped)).toEqual([true, false])
  })

  it('样本 7：纯图片段、纯数字、过短的段落跳过', () => {
    const r = segment('<p><img src="a.png"></p><p>2026</p><p>Ok.</p><p>A real sentence here.</p>')
    expect(r.blocks.map((b) => b.skipped)).toEqual([true, true, true, false])
  })

  it('样本 8：没有任何块标签的裸文本整体成段；script 被去掉', () => {
    const r = segment('Just some plain text in a feed.<script>alert(1)</script>')
    expect(r.blocks.map((b) => b.text)).toEqual(['Just some plain text in a feed.'])
    expect(r.segmentedHtml).not.toContain('script')
  })

  it('行内格式：只保留 a/strong/em/code，链接换成编号', () => {
    const r = segment('<p>See <a href="https://x.com/a" class="c">this <b>bold</b> link</a> and <span style="x">plain</span> <i>it</i>.</p>')
    expect(r.blocks[0]!.source).toBe('See <a data-i="0">this <strong>bold</strong> link</a> and plain <em>it</em>.')
    expect(r.blocks[0]!.links).toEqual(['https://x.com/a'])
  })

  it('同样的内容 hash 稳定，不同内容 hash 不同', () => {
    const a = segment('<p>Same text here.</p>').blocks[0]!.hash
    const b = segment('<div><p>Same text here.</p></div>').blocks[0]!.hash
    const c = segment('<p>Other text here.</p>').blocks[0]!.hash
    expect(a).toBe(b)
    expect(a).not.toBe(c)
  })

  it('shouldSkip 规则', () => {
    expect(shouldSkip('abc')).toBe(true)
    expect(shouldSkip('https://example.com/x')).toBe(true)
    expect(shouldSkip('12:30 — 14:00')).toBe(true)
    expect(shouldSkip('Hello world')).toBe(false)
  })
})

describe('原文结构不变（AC-M2-06）', () => {
  it('去掉标记属性和包裹 span 后，与原文 DOM 一致', () => {
    const html =
      '<h2>T</h2><p>A <a href="https://x.com">b</a></p><ul><li>Lead text<ul><li>Child</li></ul></li></ul><pre><code>x</code></pre>' +
      'Loose text one.<br><br>Loose <b>two</b>.<div><p>In div</p></div>'
    const { segmentedHtml } = segment(html)
    const { document } = parseHTML(`<html><body><div id="r">${segmentedHtml}</div></body></html>`)
    const r = document.getElementById('r')!
    for (const el of Array.from(r.querySelectorAll('[data-block-id]') as ArrayLike<Element>)) el.removeAttribute('data-block-id')
    for (const span of Array.from(r.querySelectorAll('span[data-verso-lead]') as ArrayLike<Element>)) span.replaceWith(...Array.from(span.childNodes))
    expect(r.innerHTML).toBe(html)
  })
})

describe('译文回收', () => {
  const block = { source: 'See <a data-i="0">this <strong>bold</strong> link</a>.', links: ['https://x.com/a'] }

  it('标签对得上：还原真实链接', () => {
    const r = restoreTranslation('看看<a data-i="0">这个<strong>加粗</strong>链接</a>。', block)
    expect(r).toEqual({ html: '看看<a href="https://x.com/a">这个<strong>加粗</strong>链接</a>。', plainFallback: false })
  })

  it('标签对不上：退回纯文本（AC-M2-13）', () => {
    const r = restoreTranslation('看看这个<strong>加粗</strong>链接。', block)
    expect(r.plainFallback).toBe(true)
    expect(r.html).toBe('看看这个加粗链接。')
  })

  it('出现不允许的标签：退回纯文本，并转义', () => {
    const r = restoreTranslation('<img src=x onerror=alert(1)>看<a data-i="0">这个<strong>加粗</strong>链接</a> &lt;b&gt;', block)
    expect(r.plainFallback).toBe(true)
    expect(r.html).not.toContain('<img')
  })

  it('非 http 链接不还原，只保留文字', () => {
    const r = restoreTranslation('点<a data-i="0">这里</a>', { source: 'Click <a data-i="0">here</a>', links: ['javascript:alert(1)'] })
    expect(r.html).toBe('点这里')
  })
})
