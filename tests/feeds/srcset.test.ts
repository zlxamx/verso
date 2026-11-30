import { describe, expect, it } from 'vitest'
import { resolveRelativeUrls } from '../../src/main/services/feeds/html'
import { isBrokenSrcset, parseSrcset } from '../../src/shared/srcset'

const SUBSTACK =
  'https://substackcdn.com/image/fetch/$s_!sMjl!,w_424,c_limit,f_webp,q_auto:good/https%3A%2F%2Fs3.example%2Fa.jpeg 424w, ' +
  'https://substackcdn.com/image/fetch/$s_!sMjl!,w_848,c_limit,f_webp,q_auto:good/https%3A%2F%2Fs3.example%2Fa.jpeg 848w'

describe('srcset', () => {
  it('地址里带逗号时不切开', () => {
    expect(parseSrcset(SUBSTACK)).toEqual([
      {
        url: 'https://substackcdn.com/image/fetch/$s_!sMjl!,w_424,c_limit,f_webp,q_auto:good/https%3A%2F%2Fs3.example%2Fa.jpeg',
        descriptor: '424w'
      },
      {
        url: 'https://substackcdn.com/image/fetch/$s_!sMjl!,w_848,c_limit,f_webp,q_auto:good/https%3A%2F%2Fs3.example%2Fa.jpeg',
        descriptor: '848w'
      }
    ])
  })

  it('补全相对路径时保留 Substack 地址原样', () => {
    const html = `<picture><source srcset="${SUBSTACK}"><img src="a.jpg" srcset="small.jpg 1x,big.jpg 2x"></picture>`
    const out = resolveRelativeUrls(html, 'https://x.substack.com/p/post')
    expect(out).toContain(`srcset="${SUBSTACK}"`)
    expect(out).toContain('srcset="https://x.substack.com/p/small.jpg 1x, https://x.substack.com/p/big.jpg 2x"')
  })

  it('识别旧版本切坏的 srcset', () => {
    const broken =
      'https://substackcdn.com/image/fetch/$s_!sMjl!, https://x.substack.com/p/w_424, https://x.substack.com/p/c_limit, https://x.substack.com/p/f_webp/https%3A%2F%2Fs3.example%2Fa.jpeg 424w'
    expect(isBrokenSrcset(broken)).toBe(true)
    expect(isBrokenSrcset(SUBSTACK)).toBe(false)
    expect(isBrokenSrcset('a.jpg')).toBe(false)
    expect(isBrokenSrcset('')).toBe(false)
  })
})
