import { describe, expect, it } from 'vitest'
import type { VersoEvents } from '@shared/api'
import { VersoFailure } from '@shared/errors'
import { createFeedHandlers } from '../../src/main/services/feeds'
import { parseFeedContent } from '../../src/main/services/feeds/parser'
import { makeDeps } from '../helpers'
import { createMockFetch, makeResponse, readFixture, waitForEvent } from './mock-fetch'

describe('订阅源解析：RSS 2.0 / Atom / JSON Feed / 播客', () => {
  it('正确解析 RSS 2.0（正文优先级、相对路径补全、三级 guid 回退、词数估算）', async () => {
    const rssXml = readFixture('sample-rss.xml')
    const deps = makeDeps({
      fetch: createMockFetch({
        'https://tech.example.com/rss.xml': () =>
          makeResponse(rssXml, { url: 'https://tech.example.com/rss.xml', headers: { 'content-type': 'application/rss+xml' } })
      })
    })
    const handlers = createFeedHandlers(deps)

    const feed = await handlers['feeds.add']({
      feedUrl: 'https://tech.example.com/rss.xml',
      title: 'Minimal Tech RSS',
      folderId: null,
      alwaysFullText: false
    })
    expect(feed.unread).toBe(3)
    expect(feed.siteUrl).toBe('https://tech.example.com/')
    expect(feed.iconUrl).toBe('https://tech.example.com/logo.png')
    expect(feed.lastError).toBeNull()

    const page = await handlers['articles.list']({ scope: { type: 'feed', id: feed.id }, unreadOnly: false })
    expect(page.items).toHaveLength(3)

    const first = await handlers['articles.get'](page.items[0]!.id)
    expect(first.title).toBe('First RSS Post')
    expect(first.author).toBe('Alice Tester')
    // content:encoded 优先于 description，且相对路径已补全为绝对路径
    expect(first.contentHtml).toContain('Full encoded body')
    expect(first.contentHtml).not.toContain('Short description')
    expect(first.contentHtml).toContain('href="https://tech.example.com/docs/guide"')
    expect(first.contentHtml).toContain('src="https://tech.example.com/images/pic.png"')

    const second = await handlers['articles.get'](page.items[1]!.id)
    expect(second.title).toBe('Link Fallback Guid Post')
    // "Summary only body with 中文测试内容 here." -> 5 英文词 + 6 中文/2 = 8
    expect(second.wordCount).toBe(8)

    const third = await handlers['articles.get'](page.items[2]!.id)
    expect(third.title).toBe('Hash Fallback Guid Post')
    expect(third.url).toBeNull()
    expect(third.snippet.length).toBeLessThanOrEqual(200)
  })

  it('超过 200 字符的正文生成 snippet 时自动截断到最多 200 字符', async () => {
    const longBody = 'a'.repeat(350)
    const longSnippetRss = `<?xml version="1.0" encoding="UTF-8"?>
      <rss version="2.0"><channel><title>Long Snippet</title><link>https://snip.example.com/</link>
      <item><title>Long</title><guid>snip-1</guid><description><![CDATA[<p>${longBody}</p>]]></description></item>
      </channel></rss>`

    const deps = makeDeps({
      fetch: createMockFetch({
        'https://snip.example.com/rss.xml': () => makeResponse(longSnippetRss, { url: 'https://snip.example.com/rss.xml' })
      })
    })
    const handlers = createFeedHandlers(deps)
    const feed = await handlers['feeds.add']({
      feedUrl: 'https://snip.example.com/rss.xml',
      title: 'Long Snippet',
      folderId: null,
      alwaysFullText: false
    })
    const list = await handlers['articles.list']({ scope: { type: 'feed', id: feed.id }, unreadOnly: false })
    expect(list.items[0]?.snippet.length).toBe(200)
  })

  it('正确解析 Atom 1.0 与 JSON Feed 1.1', async () => {
    const atomXml = readFixture('sample-atom.xml')
    const jsonFeed = readFixture('sample-jsonfeed.json')

    const deps = makeDeps({
      fetch: createMockFetch({
        'https://atom.example.com/atom.xml': () =>
          makeResponse(atomXml, { url: 'https://atom.example.com/atom.xml', headers: { 'content-type': 'application/atom+xml' } }),
        'https://json.example.com/feed.json': () =>
          makeResponse(jsonFeed, { url: 'https://json.example.com/feed.json', headers: { 'content-type': 'application/feed+json' } })
      })
    })
    const handlers = createFeedHandlers(deps)

    const atomFeed = await handlers['feeds.add']({
      feedUrl: 'https://atom.example.com/atom.xml',
      title: 'Minimal Atom Journal',
      folderId: null,
      alwaysFullText: false
    })
    const atomList = await handlers['articles.list']({ scope: { type: 'feed', id: atomFeed.id }, unreadOnly: false })
    expect(atomList.items).toHaveLength(2)

    const atom1 = await handlers['articles.get'](atomList.items[0]!.id)
    expect(atom1.author).toBe('Bob Writer')
    expect(atom1.url).toBe('https://atom.example.com/articles/atom-1')
    expect(atom1.contentHtml).toContain('href="https://atom.example.com/articles/sub/ref.html"')
    expect(atom1.contentHtml).toContain('src="https://atom.example.com/assets/hero.jpg"')

    const atom2 = await handlers['articles.get'](atomList.items[1]!.id)
    expect(atom2.contentHtml).toContain('Only a summary is provided')

    const jFeed = await handlers['feeds.add']({
      feedUrl: 'https://json.example.com/feed.json',
      title: 'Minimal JSON Feed',
      folderId: null,
      alwaysFullText: false
    })
    expect(jFeed.iconUrl).toBe('https://json.example.com/favicon-512.png')
    const jList = await handlers['articles.list']({ scope: { type: 'feed', id: jFeed.id }, unreadOnly: false })
    expect(jList.items).toHaveLength(2)

    const j1 = await handlers['articles.get'](jList.items[0]!.id)
    expect(j1.author).toBe('Carol Dev')
    expect(j1.contentHtml).toContain('href="https://json.example.com/about"')
    expect(j1.contentHtml).toContain('src="https://json.example.com/posts/img/chart.png"')

    const j2 = await handlers['articles.get'](jList.items[1]!.id)
    expect(j2.audio).toEqual({
      url: 'https://json.example.com/media/ep2.mp3',
      durationSec: 185,
      coverUrl: 'https://json.example.com/favicon-512.png'
    })
  })

  it('正确解析播客的第一个 audio/* enclosure、三种时长格式及封面回退', async () => {
    const podXml = readFixture('sample-podcast.xml')
    const deps = makeDeps({
      fetch: createMockFetch({
        'https://pod.example.com/podcast.xml': () =>
          makeResponse(podXml, { url: 'https://pod.example.com/podcast.xml', headers: { 'content-type': 'application/rss+xml' } })
      })
    })
    const handlers = createFeedHandlers(deps)

    const feed = await handlers['feeds.add']({
      feedUrl: 'https://pod.example.com/podcast.xml',
      title: 'Minimal Podcast Show',
      folderId: null,
      alwaysFullText: false
    })

    const list = await handlers['articles.list']({ scope: { type: 'feed', id: feed.id }, unreadOnly: false })
    expect(list.items).toHaveLength(3)

    // Episode 1: 跳过 image/jpeg，取 audio/mpeg；hh:mm:ss = 1:05:30 -> 3930；单集封面优先
    expect(list.items[0]?.audio).toEqual({
      url: 'https://pod.example.com/ep1.mp3',
      durationSec: 3930,
      coverUrl: 'https://pod.example.com/ep1-cover.jpg'
    })

    // Episode 2: 相对路径音频 URL 补全；mm:ss = 42:15 -> 2535；回退频道封面
    expect(list.items[1]?.audio).toEqual({
      url: 'https://pod.example.com/audio/ep2.m4a',
      durationSec: 2535,
      coverUrl: 'https://pod.example.com/channel-cover.jpg'
    })

    // Episode 3: 纯秒数 360；回退频道封面
    expect(list.items[2]?.audio).toEqual({
      url: 'https://pod.example.com/ep3.ogg',
      durationSec: 360,
      coverUrl: 'https://pod.example.com/channel-cover.jpg'
    })
  })
})

describe('刷新、去重、304、坏源隔离与重复订阅（AC-M1-03 / 04 / 05 / 06）', () => {
  it('连续刷新两次不重复入库，且保留已读、星标和译文字段（AC-M1-03）', async () => {
    const rssXml = readFixture('sample-rss.xml')
    const deps = makeDeps({
      fetch: createMockFetch({
        'https://tech.example.com/rss.xml': () =>
          makeResponse(rssXml, { url: 'https://tech.example.com/rss.xml', headers: { 'content-type': 'application/rss+xml' } })
      })
    })
    const handlers = createFeedHandlers(deps)

    const feed = await handlers['feeds.add']({
      feedUrl: 'https://tech.example.com/rss.xml',
      title: 'Minimal Tech RSS',
      folderId: null,
      alwaysFullText: false
    })

    const initialList = await handlers['articles.list']({ scope: { type: 'feed', id: feed.id }, unreadOnly: false })
    const firstId = initialList.items[0]!.id
    await handlers['articles.markRead']([firstId], true)
    await handlers['articles.star'](firstId, true)
    // 模拟翻译模块已写入 title_zh 和 translation_state
    deps.db
      .prepare("UPDATE articles SET title_zh = '第一篇中文标题', translation_state = 'done' WHERE id = ?")
      .run(firstId)

    deps.clock.t += 60_000
    const evStart = deps.events.length
    handlers['feeds.refresh'](feed.id)
    const done = await waitForEvent<VersoEvents['feeds:refresh-done']>(deps, 'feeds:refresh-done', evStart)
    expect(done).toEqual({ added: 0, failed: [] })

    const afterList = await handlers['articles.list']({ scope: { type: 'feed', id: feed.id }, unreadOnly: false })
    expect(afterList.items).toHaveLength(3)
    const firstAfter = afterList.items.find((a) => a.id === firstId)
    expect(firstAfter?.isRead).toBe(true)
    expect(firstAfter?.isStarred).toBe(true)
    expect(firstAfter?.titleZh).toBe('第一篇中文标题')
    expect(firstAfter?.translationState).toBe('done')
  })

  it('刷新时发送 ETag / Last-Modified，收到 304 不解析、不写文章，仅更新 last_fetched_at（AC-M1-04）', async () => {
    const rssXml = readFixture('sample-rss.xml')
    let callCount = 0
    let seenIfNoneMatch: string | null = null
    let seenIfModifiedSince: string | null = null

    const deps = makeDeps({
      fetch: createMockFetch({
        'https://cache.example.com/rss.xml': (_url, init) => {
          callCount++
          const headers = new Headers(init?.headers)
          if (callCount === 1) {
            return makeResponse(rssXml, {
              url: 'https://cache.example.com/rss.xml',
              headers: {
                'content-type': 'application/rss+xml',
                etag: '"v1-etag"',
                'last-modified': 'Mon, 23 Nov 2026 10:00:00 GMT'
              }
            })
          }
          seenIfNoneMatch = headers.get('if-none-match')
          seenIfModifiedSince = headers.get('if-modified-since')
          return makeResponse('', { status: 304, url: 'https://cache.example.com/rss.xml' })
        }
      })
    })
    const handlers = createFeedHandlers(deps)

    const feed = await handlers['feeds.add']({
      feedUrl: 'https://cache.example.com/rss.xml',
      title: 'Cached RSS',
      folderId: null,
      alwaysFullText: false
    })
    const firstFetchedAt = feed.lastFetchedAt
    expect(firstFetchedAt).toBe(deps.clock.t)

    deps.clock.t += 120_000
    const evStart = deps.events.length
    handlers['feeds.refresh'](feed.id)
    const done = await waitForEvent<VersoEvents['feeds:refresh-done']>(deps, 'feeds:refresh-done', evStart)
    expect(done).toEqual({ added: 0, failed: [] })
    expect(seenIfNoneMatch).toBe('"v1-etag"')
    expect(seenIfModifiedSince).toBe('Mon, 23 Nov 2026 10:00:00 GMT')

    const listed = (await handlers['feeds.list']()).feeds.find((f) => f.id === feed.id)
    expect(listed?.lastFetchedAt).toBe(deps.clock.t)
    expect(listed?.lastError).toBeNull()
  })

  it('坏源刷新失败写入 last_error，不影响其他源正常更新，恢复后清空 last_error（AC-M1-05）', async () => {
    const rssXml = readFixture('sample-rss.xml')
    let badFeedBroken = true

    const deps = makeDeps({
      fetch: createMockFetch({
        'https://good.example.com/rss.xml': () =>
          makeResponse(rssXml, { url: 'https://good.example.com/rss.xml', headers: { 'content-type': 'application/rss+xml' } }),
        'https://bad.example.com/nope.xml': () =>
          badFeedBroken
            ? makeResponse('Not Found', { status: 404, url: 'https://bad.example.com/nope.xml' })
            : makeResponse(rssXml, { url: 'https://bad.example.com/nope.xml', headers: { 'content-type': 'application/rss+xml' } })
      })
    })
    const handlers = createFeedHandlers(deps)

    const goodFeed = await handlers['feeds.add']({
      feedUrl: 'https://good.example.com/rss.xml',
      title: 'Good Feed',
      folderId: null,
      alwaysFullText: false
    })
    const badFeed = await handlers['feeds.add']({
      feedUrl: 'https://bad.example.com/nope.xml',
      title: 'Bad Feed',
      folderId: null,
      alwaysFullText: false
    })

    expect(goodFeed.lastError).toBeNull()
    expect(badFeed.lastError?.code).toBe('FEED_NOT_FOUND')

    const evStart = deps.events.length
    handlers['feeds.refresh']()
    const done = await waitForEvent<VersoEvents['feeds:refresh-done']>(deps, 'feeds:refresh-done', evStart)
    expect(done.failed).toHaveLength(1)
    expect(done.failed[0]?.feedId).toBe(badFeed.id)
    expect(done.failed[0]?.error.code).toBe('FEED_NOT_FOUND')

    const progressEvents = deps.events
      .slice(evStart)
      .filter((e) => e.channel === 'feeds:refresh-progress')
      .map((e) => e.payload)
    expect(progressEvents).toEqual([
      { done: 1, total: 2 },
      { done: 2, total: 2 }
    ])

    // 坏源恢复后再刷一次，last_error 应清空
    badFeedBroken = false
    const evStart2 = deps.events.length
    handlers['feeds.refresh'](badFeed.id)
    const done2 = await waitForEvent<VersoEvents['feeds:refresh-done']>(deps, 'feeds:refresh-done', evStart2)
    expect(done2.failed).toEqual([])
    expect(done2.added).toBe(3)
    const badFeedAfter = (await handlers['feeds.list']()).feeds.find((f) => f.id === badFeed.id)
    expect(badFeedAfter?.lastError).toBeNull()
  })

  it('刷新遇到临时断网会重试一次，重试成功就不标红', async () => {
    const rssXml = readFixture('sample-rss.xml')
    let calls = 0
    let failNext = false
    const deps = makeDeps({
      fetch: createMockFetch({
        'https://flaky.example.com/rss.xml': () => {
          calls++
          if (failNext) {
            failNext = false
            throw new TypeError('fetch failed: ECONNRESET')
          }
          return makeResponse(rssXml, { url: 'https://flaky.example.com/rss.xml', headers: { 'content-type': 'application/rss+xml' } })
        }
      })
    })
    const handlers = createFeedHandlers(deps)
    const feed = await handlers['feeds.add']({ feedUrl: 'https://flaky.example.com/rss.xml', title: 'Flaky', folderId: null, alwaysFullText: false })

    failNext = true
    calls = 0
    const evStart = deps.events.length
    handlers['feeds.refresh'](feed.id)
    const done = await waitForEvent<VersoEvents['feeds:refresh-done']>(deps, 'feeds:refresh-done', evStart)
    expect(done.failed).toEqual([])
    expect(calls).toBe(2)
    const after = (await handlers['feeds.list']()).feeds.find((f) => f.id === feed.id)
    expect(after?.lastError).toBeNull()
  }, 10_000)

  it('一次刷新一组订阅源，只推送一轮进度和一次完成', async () => {
    const rssXml = readFixture('sample-rss.xml')
    const mk = (url: string) => makeResponse(rssXml, { url, headers: { 'content-type': 'application/rss+xml' } })
    const deps = makeDeps({
      fetch: createMockFetch({
        'https://a.example.com/rss.xml': () => mk('https://a.example.com/rss.xml'),
        'https://b.example.com/rss.xml': () => mk('https://b.example.com/rss.xml')
      })
    })
    const handlers = createFeedHandlers(deps)
    const a = await handlers['feeds.add']({ feedUrl: 'https://a.example.com/rss.xml', title: 'A', folderId: null, alwaysFullText: false })
    const b = await handlers['feeds.add']({ feedUrl: 'https://b.example.com/rss.xml', title: 'B', folderId: null, alwaysFullText: false })

    const evStart = deps.events.length
    handlers['feeds.refresh']([a.id, b.id])
    await waitForEvent<VersoEvents['feeds:refresh-done']>(deps, 'feeds:refresh-done', evStart)
    const fresh = deps.events.slice(evStart)
    expect(fresh.filter((e) => e.channel === 'feeds:refresh-done')).toHaveLength(1)
    expect(fresh.filter((e) => e.channel === 'feeds:refresh-progress').pop()?.payload).toEqual({ done: 2, total: 2 })
  })

  it('重复订阅同一个 feed_url 抛出 DUPLICATE（AC-M1-06）', async () => {
    const rssXml = readFixture('sample-rss.xml')
    const deps = makeDeps({
      fetch: createMockFetch({
        'https://dup.example.com/rss.xml': () =>
          makeResponse(rssXml, { url: 'https://dup.example.com/rss.xml', headers: { 'content-type': 'application/rss+xml' } })
      })
    })
    const handlers = createFeedHandlers(deps)

    await handlers['feeds.add']({
      feedUrl: 'https://dup.example.com/rss.xml',
      title: 'Dup Feed',
      folderId: null,
      alwaysFullText: false
    })

    await expect(
      handlers['feeds.add']({
        feedUrl: 'https://dup.example.com/rss.xml',
        title: 'Dup Feed Again',
        folderId: null,
        alwaysFullText: false
      })
    ).rejects.toSatisfy((err: unknown) => err instanceof VersoFailure && err.code === 'DUPLICATE' && err.message.includes('已经订阅'))
  })

  it('全量刷新立即返回且并发受控（总并发上限与单域名限流）', async () => {
    const rssXml = readFixture('sample-rss.xml')
    let inFlight = 0
    let maxInFlight = 0
    let sameHostInFlight = 0
    let maxSameHostInFlight = 0
    let delayEnabled = false

    const deps = makeDeps({
      fetch: (async (input: string | URL | Request) => {
        const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
        const isSameHost = url.startsWith('https://shared.example.com/')
        if (delayEnabled) {
          inFlight++
          if (inFlight > maxInFlight) maxInFlight = inFlight
          if (isSameHost) {
            sameHostInFlight++
            if (sameHostInFlight > maxSameHostInFlight) maxSameHostInFlight = sameHostInFlight
          }
          await new Promise((r) => setTimeout(r, 20))
          if (isSameHost) sameHostInFlight--
          inFlight--
        }
        return makeResponse(rssXml, { url, headers: { 'content-type': 'application/rss+xml' } })
      }) as unknown as typeof fetch
    })
    const handlers = createFeedHandlers(deps)

    for (let i = 1; i <= 18; i++) {
      await handlers['feeds.add']({
        feedUrl: `https://pool${i}.example.com/rss.xml`,
        title: `Pool Feed ${i}`,
        folderId: null,
        alwaysFullText: false
      })
    }
    for (let i = 1; i <= 4; i++) {
      await handlers['feeds.add']({
        feedUrl: `https://shared.example.com/rss-${i}.xml`,
        title: `Shared Host Feed ${i}`,
        folderId: null,
        alwaysFullText: false
      })
    }

    delayEnabled = true
    const evStart = deps.events.length
    const ret = handlers['feeds.refresh']()
    expect(ret).toBeUndefined()

    const done = await waitForEvent<VersoEvents['feeds:refresh-done']>(deps, 'feeds:refresh-done', evStart)
    expect(done.failed).toEqual([])
    expect(maxInFlight).toBeLessThanOrEqual(16)
    expect(maxInFlight).toBeGreaterThanOrEqual(4)
    expect(maxSameHostInFlight).toBeLessThanOrEqual(2)
  })
})

describe('刷新去重', () => {
  it('同一个源上一轮没结束时再次刷新会被忽略，只发一次请求', async () => {
    let calls = 0
    let release: () => void = () => {}
    const gate = new Promise<void>((r) => (release = r))
    const deps = makeDeps({
      fetch: (async (input: string | URL | Request) => {
        if (String(input) === 'https://t.test/rss') calls++ // 只数订阅源请求（站点图标查找也会发请求）
        await gate
        return new Response('<rss version="2.0"><channel><title>T</title><item><title>A</title><guid>a</guid></item></channel></rss>', {
          headers: { 'content-type': 'application/rss+xml' }
        })
      }) as unknown as typeof fetch
    })
    deps.db.prepare("INSERT INTO feeds (id, title, feed_url, created_at) VALUES (1, 'T', 'https://t.test/rss', 0)").run()
    const h = createFeedHandlers(deps)
    await h['feeds.refresh']()
    await h['feeds.refresh']()
    await new Promise((r) => setTimeout(r, 10))
    release()
    await new Promise((r) => setTimeout(r, 30))
    expect(calls).toBe(1)
    expect(deps.events.filter((e) => e.channel === 'feeds:refresh-done')).toHaveLength(1)
  })
})

describe('播客只保留最新 50 集', () => {
  it('入库时只取最新 50 集；已有的旧节目被清理，星标的保留', async () => {
    const item = (i: number): string =>
      `<item><title>Ep ${i}</title><guid>ep-${i}</guid><pubDate>${new Date(Date.UTC(2026, 0, 1) + i * 86400000).toUTCString()}</pubDate><enclosure url="https://a.test/${i}.mp3" type="audio/mpeg" length="1"/></item>`
    const xml = `<rss version="2.0"><channel><title>Pod</title>${Array.from({ length: 120 }, (_, i) => item(i)).join('')}</channel></rss>`
    const deps = makeDeps({
      fetch: (async () => new Response(xml, { headers: { 'content-type': 'application/rss+xml' } })) as unknown as typeof fetch
    })
    deps.db.prepare("INSERT INTO feeds (id, title, feed_url, created_at) VALUES (1, 'Pod', 'https://p.test/rss', 0)").run()
    // 之前已经存过的一集很老的节目：一集星标、一集没星标
    deps.db.prepare("INSERT INTO articles (feed_id, guid, title, published_at, fetched_at, is_starred, audio_url) VALUES (1, 'old-a', 'Old A', 1, 0, 1, 'x'), (1, 'old-b', 'Old B', 1, 0, 0, 'x')").run()
    const h = createFeedHandlers(deps)
    await h['feeds.refresh'](1)
    await new Promise((r) => setTimeout(r, 30))
    const rows = deps.db.prepare('SELECT guid FROM articles WHERE feed_id = 1 ORDER BY published_at DESC').all() as Array<{ guid: string }>
    expect(rows).toHaveLength(51)
    expect(rows[0]!.guid).toBe('ep-119')
    expect(rows.map((r) => r.guid)).toContain('old-a')
    expect(rows.map((r) => r.guid)).not.toContain('old-b')
  })
})

describe('播客清理在 304 时也生效', () => {
  it('源没变化（304）时也会把超出 50 集的旧节目清掉', async () => {
    const deps = makeDeps({ fetch: (async () => new Response(null, { status: 304 })) as unknown as typeof fetch })
    deps.db.prepare("INSERT INTO feeds (id, title, feed_url, etag, created_at) VALUES (1, 'Pod', 'https://p.test/rss', 'x', 0)").run()
    const ins = deps.db.prepare("INSERT INTO articles (feed_id, guid, title, published_at, fetched_at, audio_url) VALUES (1, ?, 't', ?, 0, 'a')")
    for (let i = 0; i < 80; i++) ins.run(`g${i}`, i)
    const h = createFeedHandlers(deps)
    await h['feeds.refresh'](1)
    await new Promise((r) => setTimeout(r, 30))
    expect((deps.db.prepare('SELECT COUNT(*) AS n FROM articles').get() as { n: number }).n).toBe(50)
  })
})

describe('文章首图提取（imageUrl）', () => {
  it('按优先级提取 media:content / media:thumbnail → image/* enclosure → 正文首图，并转绝对地址', async () => {
    const xml = `<?xml version="1.0" encoding="UTF-8"?>
      <rss version="2.0" xmlns:media="http://search.yahoo.com/mrss/">
        <channel>
          <title>Image Priority</title>
          <link>https://img.example.com/</link>
          <item>
            <title>From media:content</title>
            <guid>img-1</guid>
            <link>https://img.example.com/posts/1</link>
            <media:content url="/media/hero.jpg" medium="image" width="800" height="600" />
            <enclosure url="/enc/fallback.jpg" type="image/jpeg" length="100" />
            <description><![CDATA[<p><img src="/html/body.png" /></p>]]></description>
          </item>
          <item>
            <title>From media:thumbnail</title>
            <guid>img-2</guid>
            <link>https://img.example.com/posts/2</link>
            <media:thumbnail url="thumb/cover.webp" width="400" height="300" />
            <enclosure url="/enc/fallback2.jpg" type="image/jpeg" length="100" />
          </item>
          <item>
            <title>From image enclosure</title>
            <guid>img-3</guid>
            <link>https://img.example.com/posts/3</link>
            <enclosure url="/audio/clip.mp3" type="audio/mpeg" length="100" />
            <enclosure url="/enc/photo.png" type="image/png" length="100" />
            <description><![CDATA[<p><img src="/html/later.jpg" /></p>]]></description>
          </item>
          <item>
            <title>From HTML img</title>
            <guid>img-4</guid>
            <link>https://img.example.com/posts/4</link>
            <description><![CDATA[<p>Intro <img src="assets/first.jpg" /> and <img src="assets/second.jpg" /></p>]]></description>
          </item>
        </channel>
      </rss>`

    const parsed = await parseFeedContent(xml, 'https://img.example.com/rss.xml', 'application/rss+xml', 1000)
    expect(parsed.items.map((i) => i.imageUrl)).toEqual([
      'https://img.example.com/media/hero.jpg',
      'https://img.example.com/posts/thumb/cover.webp',
      'https://img.example.com/enc/photo.png',
      'https://img.example.com/posts/assets/first.jpg'
    ])
  })

  it('过滤 1x1 追踪图和 .gif，回退到下一张有效图片或 null', async () => {
    const xml = `<?xml version="1.0" encoding="UTF-8"?>
      <rss version="2.0" xmlns:media="http://search.yahoo.com/mrss/">
        <channel>
          <title>Tracking Filter</title>
          <link>https://track.example.com/</link>
          <item>
            <title>Skip gif and 1x1 pixels</title>
            <guid>t-1</guid>
            <link>https://track.example.com/p/1</link>
            <media:content url="/animated.GIF?v=1" medium="image" />
            <media:thumbnail url="/pixel.png" width="1" height="1" />
            <enclosure url="/banner.gif" type="image/gif" length="100" />
            <description><![CDATA[
              <img src="https://track.example.com/p1.png" width="1" height="1" />
              <img src="https://track.example.com/p2.png" style="width: 1px; height: 1px" />
              <img src="https://track.example.com/anim.gif" />
              <img src="/real-photo.jpg" width="600" height="400" />
            ]]></description>
          </item>
          <item>
            <title>Only trackers</title>
            <guid>t-2</guid>
            <link>https://track.example.com/p/2</link>
            <description><![CDATA[
              <img src="https://track.example.com/open.png" width="1" />
              <img src="https://track.example.com/spinner.gif" />
            ]]></description>
          </item>
        </channel>
      </rss>`

    const parsed = await parseFeedContent(xml, 'https://track.example.com/rss.xml', 'application/rss+xml', 1000)
    expect(parsed.items[0]?.imageUrl).toBe('https://track.example.com/real-photo.jpg')
    expect(parsed.items[1]?.imageUrl).toBeNull()
  })

  it('入库后非播客文章返回 imageUrl，播客文章 imageUrl 为 null 且封面仍在 audio.coverUrl', async () => {
    const xml = `<?xml version="1.0" encoding="UTF-8"?>
      <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
        <channel>
          <title>Mixed Feed</title>
          <link>https://mix.example.com/</link>
          <item>
            <title>Article with Image</title>
            <guid>m-1</guid>
            <pubDate>Tue, 24 Nov 2026 10:00:00 GMT</pubDate>
            <enclosure url="/cover.jpg" type="image/jpeg" length="100" />
          </item>
          <item>
            <title>Podcast Episode</title>
            <guid>m-2</guid>
            <pubDate>Mon, 23 Nov 2026 10:00:00 GMT</pubDate>
            <enclosure url="/ep.mp3" type="audio/mpeg" length="100" />
            <itunes:image href="https://mix.example.com/pod-cover.jpg" />
          </item>
        </channel>
      </rss>`

    const deps = makeDeps({
      fetch: createMockFetch({
        'https://mix.example.com/rss.xml': () =>
          makeResponse(xml, { url: 'https://mix.example.com/rss.xml', headers: { 'content-type': 'application/rss+xml' } })
      })
    })
    const handlers = createFeedHandlers(deps)
    const feed = await handlers['feeds.add']({
      feedUrl: 'https://mix.example.com/rss.xml',
      title: 'Mixed Feed',
      folderId: null,
      alwaysFullText: false
    })

    const list = await handlers['articles.list']({ scope: { type: 'feed', id: feed.id }, unreadOnly: false })
    const art = list.items.find((it) => it.title === 'Article with Image')
    const pod = list.items.find((it) => it.title === 'Podcast Episode')
    expect(art?.imageUrl).toBe('https://mix.example.com/cover.jpg')
    expect(art?.audio).toBeNull()
    expect(pod?.imageUrl).toBeNull()
    expect(pod?.audio?.coverUrl).toBe('https://mix.example.com/pod-cover.jpg')
  })
})

describe('订阅源没带图标时到站点补图标', () => {
  const noIconRss = (site: string): string => `<?xml version="1.0"?><rss version="2.0"><channel><title>No Icon</title><link>${site}</link>
    <item><title>a</title><guid>a</guid></item></channel></rss>`

  it('从首页 <link rel=icon>（不带引号）取图标', async () => {
    const deps = makeDeps({
      fetch: createMockFetch({
        'https://a.test/rss': () => makeResponse(noIconRss('https://a.test/'), { headers: { 'content-type': 'application/rss+xml' } }),
        'https://a.test/': () => makeResponse('<html><head><link rel=icon href=/favicon.png></head></html>', { headers: { 'content-type': 'text/html' } })
      })
    })
    const feed = await createFeedHandlers(deps)['feeds.add']({ feedUrl: 'https://a.test/rss', title: 'A', folderId: null, alwaysFullText: false })
    expect(feed.iconUrl).toBe('https://a.test/favicon.png')
  })

  it('首页没声明时退回 /favicon.ico，不是图片则不写', async () => {
    const deps = makeDeps({
      fetch: createMockFetch({
        'https://b.test/rss': () => makeResponse(noIconRss('https://b.test/blog/'), { headers: { 'content-type': 'application/rss+xml' } }),
        'https://b.test/blog/': () => makeResponse('<html></html>', { headers: { 'content-type': 'text/html' } }),
        'https://b.test/favicon.ico': () => makeResponse('x', { headers: { 'content-type': 'image/x-icon' } }),
        'https://c.test/rss': () => makeResponse(noIconRss('https://c.test/'), { headers: { 'content-type': 'application/rss+xml' } }),
        'https://c.test/favicon.ico': () => makeResponse('<html>404</html>', { headers: { 'content-type': 'text/html' } })
      })
    })
    const h = createFeedHandlers(deps)
    const b = await h['feeds.add']({ feedUrl: 'https://b.test/rss', title: 'B', folderId: null, alwaysFullText: false })
    expect(b.iconUrl).toBe('https://b.test/favicon.ico')
    const c = await h['feeds.add']({ feedUrl: 'https://c.test/rss', title: 'C', folderId: null, alwaysFullText: false })
    expect(c.iconUrl).toBeNull()
  })
})
