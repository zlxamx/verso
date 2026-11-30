import { describe, expect, it } from 'vitest'
import { coverAfterFullText } from '../../src/main/services/feeds/fulltext'

const fullHtml = '<p>正文</p><img src="https://ex.com/images/a.avif"><img src="https://ex.com/images/b.avif">'

describe('coverAfterFullText', () => {
  it('旧缩略图取自旧正文（可能补错了地址）时，换成全文里的第一张图', () => {
    const oldHtml = '<img src="https://ex.com/post/images/a.avif">'
    expect(coverAfterFullText('https://ex.com/post/images/a.avif', oldHtml, fullHtml)).toBe('https://ex.com/images/a.avif')
  })

  it('旧缩略图来自 media:thumbnail 等标签（不在旧正文里）时保留', () => {
    expect(coverAfterFullText('https://cdn.ex.com/thumb.jpg', '<p>摘要</p>', fullHtml)).toBe('https://cdn.ex.com/thumb.jpg')
  })

  it('原来没有缩略图时用全文里的第一张图', () => {
    expect(coverAfterFullText(null, '<p>摘要</p>', fullHtml)).toBe('https://ex.com/images/a.avif')
  })

  it('全文里没有图时保留旧缩略图', () => {
    const oldHtml = '<img src="https://ex.com/x.jpg">'
    expect(coverAfterFullText('https://ex.com/x.jpg', oldHtml, '<p>纯文字</p>')).toBe('https://ex.com/x.jpg')
  })
})
