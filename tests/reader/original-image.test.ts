import { parseHTML } from 'linkedom'
import { describe, expect, it } from 'vitest'
import { isWrappedByImageLink, pickOriginalImage } from '../../src/renderer/src/lib/originalImage'

function img(html: string): Element {
  const { document } = parseHTML(`<!doctype html><html><body>${html}</body></html>`)
  const el = document.querySelector('img')
  if (!el) throw new Error('no img')
  return el
}

describe('pickOriginalImage', () => {
  it('图片包在原图链接里时用链接地址', () => {
    const el = img('<a href="https://ex.com/full.jpg"><img src="https://ex.com/full-1024x768.jpg"></a>')
    expect(pickOriginalImage(el)).toEqual({
      src: 'https://ex.com/full.jpg',
      fallback: 'https://ex.com/full-1024x768.jpg'
    })
    expect(isWrappedByImageLink(el)).toBe(true)
  })

  it('链接不是图片文件时不用它，改用 srcset 里最大的一张', () => {
    const el = img(
      '<a href="https://ex.com/post"><img src="https://ex.com/s.jpg" srcset="https://ex.com/s.jpg 300w, https://ex.com/l.jpg 2048w, https://ex.com/m.jpg 1024w"></a>'
    )
    expect(pickOriginalImage(el)?.src).toBe('https://ex.com/l.jpg')
    expect(isWrappedByImageLink(el)).toBe(false)
  })

  it('srcset 用倍率描述时取倍率最大的', () => {
    const el = img('<img src="https://ex.com/a.png" srcset="https://ex.com/a.png 1x, https://ex.com/a@3x.png 3x, https://ex.com/a@2x.png 2x">')
    expect(pickOriginalImage(el)?.src).toBe('https://ex.com/a@3x.png')
  })

  it('没有更大的版本时就用正文里那张', () => {
    const el = img('<img src="https://ex.com/a.webp">')
    expect(pickOriginalImage(el)).toEqual({ src: 'https://ex.com/a.webp', fallback: 'https://ex.com/a.webp' })
  })

  it('没有任何地址时返回 null', () => {
    expect(pickOriginalImage(img('<img alt="x">'))).toBeNull()
  })
})
