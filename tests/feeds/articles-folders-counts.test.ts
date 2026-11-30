import { describe, expect, it } from 'vitest'
import { createFeedHandlers } from '../../src/main/services/feeds'
import { makeDeps } from '../helpers'
import { createMockFetch, makeResponse } from './mock-fetch'

function buildRssWithCount(count: number, baseTimeMs: number, sameTimestamp = false): string {
  const items: string[] = []
  for (let i = 1; i <= count; i++) {
    const ts = sameTimestamp ? baseTimeMs : baseTimeMs - i * 60_000
    items.push(`
      <item>
        <title>Article ${i}</title>
        <link>https://bulk.example.com/p/${i}</link>
        <guid>bulk-${i}</guid>
        <pubDate>${new Date(ts).toUTCString()}</pubDate>
        <description><![CDATA[<p>Body of article ${i}.</p>]]></description>
      </item>
    `)
  }
  return `<?xml version="1.0" encoding="UTF-8"?><rss version="2.0"><channel><title>Bulk Feed</title><link>https://bulk.example.com/</link>${items.join('')}</channel></rss>`
}

describe('文章列表分页、状态操作、计数与文件夹管理（AC-M1-09 / 10 / 11 / 12）', () => {
  it('60 篇文章按默认每页 50 条分两页，不重不漏（含相同时间戳 tie-breaker）', async () => {
    const rss60 = buildRssWithCount(60, Date.UTC(2026, 10, 20, 12, 0, 0), true)
    const deps = makeDeps({
      fetch: createMockFetch({
        'https://bulk.example.com/rss.xml': () =>
          makeResponse(rss60, { url: 'https://bulk.example.com/rss.xml', headers: { 'content-type': 'application/rss+xml' } })
      })
    })
    const handlers = createFeedHandlers(deps)

    const feed = await handlers['feeds.add']({
      feedUrl: 'https://bulk.example.com/rss.xml',
      title: 'Bulk Feed',
      folderId: null,
      alwaysFullText: false
    })

    const page1 = await handlers['articles.list']({ scope: { type: 'feed', id: feed.id }, unreadOnly: false })
    expect(page1.items).toHaveLength(50)
    expect(page1.nextCursor).not.toBeNull()

    const page2 = await handlers['articles.list']({
      scope: { type: 'feed', id: feed.id },
      unreadOnly: false,
      cursor: page1.nextCursor!
    })
    expect(page2.items).toHaveLength(10)
    expect(page2.nextCursor).toBeNull()

    const allIds = [...page1.items, ...page2.items].map((a) => a.id)
    expect(new Set(allIds).size).toBe(60)
  })

  it('已读、星标、markAllRead 与 10 秒内/过期 undo（AC-M1-09 / AC-M1-10）', async () => {
    const rss5 = buildRssWithCount(5, Date.UTC(2026, 10, 25, 10, 0, 0))
    const deps = makeDeps({
      fetch: createMockFetch({
        'https://five.example.com/rss.xml': () =>
          makeResponse(rss5, { url: 'https://five.example.com/rss.xml', headers: { 'content-type': 'application/rss+xml' } })
      })
    })
    const handlers = createFeedHandlers(deps)

    const feed = await handlers['feeds.add']({
      feedUrl: 'https://five.example.com/rss.xml',
      title: 'Five Feed',
      folderId: null,
      alwaysFullText: false
    })

    const list = await handlers['articles.list']({ scope: { type: 'all' }, unreadOnly: false })
    expect(list.items).toHaveLength(5)
    const id0 = list.items[0]!.id
    const id1 = list.items[1]!.id

    // articles.get 本身不改变已读状态
    const got = await handlers['articles.get'](id0)
    expect(got.isRead).toBe(false)

    // 先手动把第一篇标已读、第二篇加星
    await handlers['articles.markRead']([id0], true)
    await handlers['articles.star'](id1, true)
    expect((await handlers['counts.get']()).unread).toBe(4)
    expect((await handlers['counts.get']()).starred).toBe(1)

    const starredList = await handlers['articles.list']({ scope: { type: 'starred' }, unreadOnly: false })
    expect(starredList.items.map((a) => a.id)).toEqual([id1])

    // 全部标为已读（只影响原本未读的 4 篇）
    const { count, undoToken } = await handlers['articles.markAllRead']({ type: 'feed', id: feed.id })
    expect(count).toBe(4)
    expect((await handlers['counts.get']()).unread).toBe(0)

    // 5 秒后撤销：原本那 4 篇恢复未读，但第一篇保持已读
    deps.clock.t += 5_000
    await handlers['articles.undo'](undoToken)
    expect((await handlers['counts.get']()).unread).toBe(4)
    expect((await handlers['articles.get'](id0)).isRead).toBe(true)
    expect((await handlers['articles.get'](id1)).isRead).toBe(false)

    // 再次全部标已读，超过 10 秒后撤销无效
    const secondMark = await handlers['articles.markAllRead']({ type: 'all' })
    expect(secondMark.count).toBe(4)
    deps.clock.t += 10_001
    await handlers['articles.undo'](secondMark.undoToken)
    expect((await handlers['counts.get']()).unread).toBe(0)
  })

  it('counts.unread 等于各源之和，删除文件夹后源保留并变为未分组（AC-M1-11 / AC-M1-12）', async () => {
    const rssA = buildRssWithCount(3, Date.UTC(2026, 10, 25, 10, 0, 0))
    const rssB = buildRssWithCount(2, Date.UTC(2026, 10, 25, 11, 0, 0))
    const rssC = buildRssWithCount(4, Date.UTC(2026, 10, 25, 12, 0, 0))

    const deps = makeDeps({
      fetch: createMockFetch({
        'https://a.example.com/rss.xml': () => makeResponse(rssA, { url: 'https://a.example.com/rss.xml' }),
        'https://b.example.com/rss.xml': () => makeResponse(rssB, { url: 'https://b.example.com/rss.xml' }),
        'https://c.example.com/rss.xml': () => makeResponse(rssC, { url: 'https://c.example.com/rss.xml' })
      })
    })
    const handlers = createFeedHandlers(deps)

    const f1 = await handlers['folders.create']('Tech')
    const f2 = await handlers['folders.create']('News')
    const renamedF2 = await handlers['folders.rename'](f2.id, 'Daily News')
    expect(renamedF2.name).toBe('Daily News')

    await handlers['folders.reorder']([f2.id, f1.id])
    const orderedFolders = (await handlers['feeds.list']()).folders
    expect(orderedFolders.map((f) => f.id)).toEqual([f2.id, f1.id])

    const feedA = await handlers['feeds.add']({
      feedUrl: 'https://a.example.com/rss.xml',
      title: 'Feed A',
      folderId: f1.id,
      alwaysFullText: false
    })
    const feedB = await handlers['feeds.add']({
      feedUrl: 'https://b.example.com/rss.xml',
      title: 'Feed B',
      folderId: f1.id,
      alwaysFullText: false
    })
    const feedC = await handlers['feeds.add']({
      feedUrl: 'https://c.example.com/rss.xml',
      title: 'Feed C',
      folderId: null,
      alwaysFullText: false
    })

    // 标记 Feed A 一篇已读
    const feedAItems = (await handlers['articles.list']({ scope: { type: 'feed', id: feedA.id }, unreadOnly: false })).items
    await handlers['articles.markRead']([feedAItems[0]!.id], true)

    const counts = await handlers['counts.get']()
    const sumByFeed = Object.values(counts.byFeed).reduce((a, b) => a + b, 0)
    expect(counts.unread).toBe(sumByFeed)
    expect(counts.unread).toBe(2 + 2 + 4)
    expect(counts.byFeed[feedA.id]).toBe(2)
    expect(counts.byFeed[feedB.id]).toBe(2)
    expect(counts.byFeed[feedC.id]).toBe(4)
    expect(counts.byFolder[f1.id]).toBe(4)
    expect(counts.byFolder[f2.id]).toBe(0)

    // Scope folder + unreadOnly 查询
    const folderUnread = await handlers['articles.list']({ scope: { type: 'folder', id: f1.id }, unreadOnly: true })
    expect(folderUnread.items).toHaveLength(4)

    // 删除文件夹 Tech，里面的 feedA 和 feedB 保留且 folderId 变为 null
    await handlers['folders.remove'](f1.id)
    const afterRemove = await handlers['feeds.list']()
    expect(afterRemove.folders.map((f) => f.id)).toEqual([f2.id])
    expect(afterRemove.feeds.find((f) => f.id === feedA.id)?.folderId).toBeNull()
    expect(afterRemove.feeds.find((f) => f.id === feedB.id)?.folderId).toBeNull()

    // 更新订阅源并删除订阅源（连同文章一起删）
    const updatedC = await handlers['feeds.update'](feedC.id, { title: 'Renamed C', folderId: f2.id, alwaysFullText: true })
    expect(updatedC.title).toBe('Renamed C')
    expect(updatedC.folderId).toBe(f2.id)
    expect(updatedC.alwaysFullText).toBe(true)

    await handlers['feeds.remove'](feedC.id)
    expect((await handlers['counts.get']()).unread).toBe(4)
    expect((await handlers['articles.list']({ scope: { type: 'feed', id: feedC.id }, unreadOnly: false })).items).toHaveLength(0)
  })
})
