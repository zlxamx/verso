import { afterEach, describe, expect, it, vi } from 'vitest'
import { VersoFailure } from '@shared/errors'
import { createFeedHandlers } from '../../src/main/services/feeds'
import { makeDeps } from '../helpers'
import { createMockFetch, makeResponse, readFixture } from './mock-fetch'

afterEach(() => {
  vi.useRealTimers()
})

describe('feeds.discover（AC-M1-01 / AC-M3-04）', () => {
  it('站点首页自动补 https:// 并从 <link rel=alternate> 发现多个订阅源', async () => {
    const siteHtml = readFixture('sample-site.html')
    const rssXml = readFixture('sample-rss.xml')
    const jsonFeed = readFixture('sample-jsonfeed.json')

    const deps = makeDeps({
      fetch: createMockFetch({
        'https://example.com/': () =>
          makeResponse(siteHtml, { url: 'https://example.com/', headers: { 'content-type': 'text/html' } }),
        'https://example.com/rss.xml': () =>
          makeResponse(rssXml, { url: 'https://example.com/rss.xml', headers: { 'content-type': 'application/rss+xml' } }),
        'https://example.com/feed.json': () =>
          makeResponse(jsonFeed, { url: 'https://example.com/feed.json', headers: { 'content-type': 'application/feed+json' } })
      })
    })
    const handlers = createFeedHandlers(deps)

    const result = await handlers['feeds.discover']('example.com')
    expect(result.candidates).toHaveLength(2)

    const [rssCandidate, jsonCandidate] = result.candidates
    expect(rssCandidate?.feedUrl).toBe('https://example.com/rss.xml')
    expect(rssCandidate?.title).toBe('Minimal Tech RSS')
    expect(rssCandidate?.itemCount).toBe(3)
    expect(rssCandidate?.summaryOnly).toBe(true)
    expect(rssCandidate?.alreadySubscribedFeedId).toBeNull()

    expect(jsonCandidate?.feedUrl).toBe('https://example.com/feed.json')
    expect(jsonCandidate?.title).toBe('Minimal JSON Feed')
    expect(jsonCandidate?.itemCount).toBe(2)

    // 订阅之后再 discover 应返回 alreadySubscribedFeedId
    const added = await handlers['feeds.add']({
      feedUrl: 'https://example.com/rss.xml',
      title: 'Minimal Tech RSS',
      folderId: null,
      alwaysFullText: false
    })
    const resultAfter = await handlers['feeds.discover']('example.com')
    expect(resultAfter.candidates[0]?.alreadySubscribedFeedId).toBe(added.id)
  })

  it('直接填写 RSS 地址时立即识别，并根据平均词数判断 summaryOnly', async () => {
    const longWords = Array.from({ length: 100 }, (_, i) => `word${i}`).join(' ')
    const longRss = `<?xml version="1.0" encoding="UTF-8"?>
      <rss version="2.0"><channel><title>Long Form Blog</title><link>https://long.example.com/</link>
      <item><title>Deep Dive</title><guid>long-1</guid><description><![CDATA[<p>${longWords}</p>]]></description></item>
      </channel></rss>`

    const deps = makeDeps({
      fetch: createMockFetch({
        'https://long.example.com/feed.xml': () =>
          makeResponse(longRss, {
            url: 'https://long.example.com/feed.xml',
            headers: { 'content-type': 'application/rss+xml' }
          })
      })
    })
    const handlers = createFeedHandlers(deps)

    const result = await handlers['feeds.discover']('https://long.example.com/feed.xml')
    expect(result.candidates).toHaveLength(1)
    expect(result.candidates[0]?.title).toBe('Long Form Blog')
    expect(result.candidates[0]?.summaryOnly).toBe(false)
  })

  it('HTML 没有 <link rel=alternate> 时依次按常见路径兜底发现订阅源', async () => {
    const atomXml = readFixture('sample-atom.xml')
    const requestedUrls: string[] = []

    const deps = makeDeps({
      fetch: (async (input: string | URL | Request) => {
        const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
        requestedUrls.push(url)
        if (url === 'https://fallback.example.com/') {
          return makeResponse('<html><body><h1>Plain Page</h1></body></html>', {
            url,
            headers: { 'content-type': 'text/html' }
          })
        }
        if (url === 'https://fallback.example.com/atom.xml') {
          return makeResponse(atomXml, {
            url,
            headers: { 'content-type': 'application/atom+xml' }
          })
        }
        return makeResponse('Not Found', { status: 404, url })
      }) as unknown as typeof fetch
    })
    const handlers = createFeedHandlers(deps)

    const result = await handlers['feeds.discover']('https://fallback.example.com/')
    expect(result.candidates).toHaveLength(1)
    expect(result.candidates[0]?.feedUrl).toBe('https://fallback.example.com/atom.xml')
    expect(requestedUrls).toEqual([
      'https://fallback.example.com/',
      'https://fallback.example.com/feed',
      'https://fallback.example.com/rss',
      'https://fallback.example.com/feed.xml',
      'https://fallback.example.com/rss.xml',
      'https://fallback.example.com/atom.xml'
    ])
  })

  it('网址格式错误返回 VALIDATION，找不到订阅源返回 FEED_NOT_FOUND', async () => {
    const deps = makeDeps({
      fetch: createMockFetch({
        'https://nofeed.example.com/': () =>
          makeResponse('<html><body>No feed here</body></html>', {
            url: 'https://nofeed.example.com/',
            headers: { 'content-type': 'text/html' }
          })
      })
    })
    const handlers = createFeedHandlers(deps)

    await expect(handlers['feeds.discover']('   ')).rejects.toMatchObject({ code: 'VALIDATION' })
    await expect(handlers['feeds.discover']('ftp://example.com/rss.xml')).rejects.toMatchObject({ code: 'VALIDATION' })
    await expect(handlers['feeds.discover']('not-a-domain')).rejects.toMatchObject({ code: 'VALIDATION' })

    await expect(handlers['feeds.discover']('https://nofeed.example.com/')).rejects.toSatisfy(
      (err: unknown) => err instanceof VersoFailure && err.code === 'FEED_NOT_FOUND'
    )
  })

  it('发现时首页请求超过 30 秒返回 TIMEOUT，网络异常返回 NETWORK', async () => {
    vi.useFakeTimers()

    const timeoutDeps = makeDeps({
      fetch: ((_input: string | URL | Request, init?: RequestInit) =>
        new Promise<Response>((_resolve, reject) => {
          init?.signal?.addEventListener('abort', () => {
            const abortErr = new Error('The operation was aborted')
            abortErr.name = 'AbortError'
            reject(abortErr)
          })
        })) as unknown as typeof fetch
    })
    const timeoutHandlers = createFeedHandlers(timeoutDeps)

    const pending = timeoutHandlers['feeds.discover']('https://slow.example.com/feed.xml')
    const rejection = expect(pending).rejects.toMatchObject({ code: 'TIMEOUT' })
    await vi.advanceTimersByTimeAsync(30_001)
    await rejection

    vi.useRealTimers()

    const netDeps = makeDeps({
      fetch: (async () => {
        throw new TypeError('fetch failed: ECONNREFUSED')
      }) as unknown as typeof fetch
    })
    const netHandlers = createFeedHandlers(netDeps)
    await expect(netHandlers['feeds.discover']('https://down.example.com/feed.xml')).rejects.toMatchObject({
      code: 'NETWORK'
    })
  })
})
