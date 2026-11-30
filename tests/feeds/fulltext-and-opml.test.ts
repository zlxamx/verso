import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { afterEach, describe, expect, it } from 'vitest'
import type { VersoEvents } from '@shared/api'
import { VersoFailure } from '@shared/errors'
import { createFeedHandlers } from '../../src/main/services/feeds'
import { makeDeps } from '../helpers'
import { createMockFetch, makeResponse, readFixture, waitForEvent } from './mock-fetch'

const tempDirs: string[] = []

function makeTempDir(): string {
  const dir = mkdtempSync(join(tmpdir(), 'verso-opml-test-'))
  tempDirs.push(dir)
  return dir
}

afterEach(() => {
  while (tempDirs.length > 0) {
    const dir = tempDirs.pop()!
    rmSync(dir, { recursive: true, force: true })
  }
})

describe('全文抓取（AC-M3-04 / AC-M3-05 / AC-M3-06）', () => {
  const summaryRss = `<?xml version="1.0" encoding="UTF-8"?>
    <rss version="2.0"><channel><title>Summary Feed</title><link>https://summary.example.com/</link>
      <item>
        <title>Open Article</title>
        <link>https://summary.example.com/posts/open</link>
        <guid>open-1</guid>
        <pubDate>Tue, 24 Nov 2026 10:00:00 GMT</pubDate>
        <description><![CDATA[<p>Short teaser summary of open article.</p>]]></description>
      </item>
      <item>
        <title>Paywalled Article</title>
        <link>https://summary.example.com/posts/paywall</link>
        <guid>paywall-1</guid>
        <pubDate>Mon, 23 Nov 2026 10:00:00 GMT</pubDate>
        <description><![CDATA[<p>This summary describes the key findings of the research paper in enough detail to exceed a tiny paywall notice.</p>]]></description>
      </item>
    </channel></rss>`

  it('手动抓取全文：成功时补全相对路径并更新正文与词数，付费墙或短内容返回 FULLTEXT_FAILED', async () => {
    const fullHtml = readFixture('sample-article.html')
    const paywallHtml = readFixture('sample-paywall.html')

    const deps = makeDeps({
      fetch: createMockFetch({
        'https://summary.example.com/rss.xml': () =>
          makeResponse(summaryRss, { url: 'https://summary.example.com/rss.xml', headers: { 'content-type': 'application/rss+xml' } }),
        'https://summary.example.com/posts/open': () =>
          makeResponse(fullHtml, { url: 'https://summary.example.com/posts/open', headers: { 'content-type': 'text/html' } }),
        'https://summary.example.com/posts/paywall': () =>
          makeResponse(paywallHtml, { url: 'https://summary.example.com/posts/paywall', headers: { 'content-type': 'text/html' } })
      })
    })
    const handlers = createFeedHandlers(deps)

    const feed = await handlers['feeds.add']({
      feedUrl: 'https://summary.example.com/rss.xml',
      title: 'Summary Feed',
      folderId: null,
      alwaysFullText: false
    })

    const list = await handlers['articles.list']({ scope: { type: 'feed', id: feed.id }, unreadOnly: false })
    const openItem = list.items.find((i) => i.title === 'Open Article')!
    const paywallItem = list.items.find((i) => i.title === 'Paywalled Article')!

    const fetched = await handlers['articles.fetchFullText'](openItem.id)
    expect(fetched.isFullText).toBe(true)
    expect(fetched.wordCount).toBeGreaterThan(50)
    expect(fetched.contentHtml).toContain('href="https://summary.example.com/reference/spec"')
    expect(fetched.contentHtml).toContain('src="https://summary.example.com/media/diagram.png"')

    // 付费墙正文比原摘要更短 -> FULLTEXT_FAILED 且保留原内容
    const beforePaywall = await handlers['articles.get'](paywallItem.id)
    await expect(handlers['articles.fetchFullText'](paywallItem.id)).rejects.toSatisfy(
      (err: unknown) =>
        err instanceof VersoFailure &&
        err.code === 'FULLTEXT_FAILED' &&
        err.message === '没能抓取到全文，可能需要登录或付费。可以在浏览器中打开原文。'
    )
    const afterPaywall = await handlers['articles.get'](paywallItem.id)
    expect(afterPaywall.isFullText).toBe(false)
    expect(afterPaywall.contentHtml).toBe(beforePaywall.contentHtml)
  })

  it('always_full_text 源在添加与刷新时自动抓全文，单篇失败保留原内容不报错', async () => {
    const fullHtml = readFixture('sample-article.html')
    const paywallHtml = readFixture('sample-paywall.html')

    const deps = makeDeps({
      fetch: createMockFetch({
        'https://summary.example.com/rss.xml': () =>
          makeResponse(summaryRss, { url: 'https://summary.example.com/rss.xml', headers: { 'content-type': 'application/rss+xml' } }),
        'https://summary.example.com/posts/open': () =>
          makeResponse(fullHtml, { url: 'https://summary.example.com/posts/open', headers: { 'content-type': 'text/html' } }),
        'https://summary.example.com/posts/paywall': () =>
          makeResponse(paywallHtml, { url: 'https://summary.example.com/posts/paywall', headers: { 'content-type': 'text/html' } })
      })
    })
    const handlers = createFeedHandlers(deps)

    const feed = await handlers['feeds.add']({
      feedUrl: 'https://summary.example.com/rss.xml',
      title: 'Summary Feed',
      folderId: null,
      alwaysFullText: true
    })
    expect(feed.lastError).toBeNull()

    const list = await handlers['articles.list']({ scope: { type: 'feed', id: feed.id }, unreadOnly: false })
    const openArt = await handlers['articles.get'](list.items.find((i) => i.title === 'Open Article')!.id)
    const paywallArt = await handlers['articles.get'](list.items.find((i) => i.title === 'Paywalled Article')!.id)

    expect(openArt.isFullText).toBe(true)
    expect(openArt.wordCount).toBeGreaterThan(50)

    expect(paywallArt.isFullText).toBe(false)
    expect(paywallArt.contentHtml).toContain('key findings of the research paper')
  })
})

describe('OPML 导入与导出（AC-M3-01 / AC-M3-02）', () => {
  const sampleOpmlPath = resolve('tests/fixtures/feeds/sample.opml')

  it('导入包含文件夹的 OPML、跳过已订阅源、推送进度，并在完成后触发全量刷新', async () => {
    const rssXml = readFixture('sample-rss.xml')
    const deps = makeDeps({
      fetch: createMockFetch({
        'https://alpha.example.com/rss.xml': () => makeResponse(rssXml, { url: 'https://alpha.example.com/rss.xml' }),
        'https://beta.example.com/atom.xml': () => makeResponse(rssXml, { url: 'https://beta.example.com/atom.xml' }),
        'https://gamma.example.com/feed.json': () => makeResponse(rssXml, { url: 'https://gamma.example.com/feed.json' }),
        'https://delta.example.com/podcast.xml': () => makeResponse(rssXml, { url: 'https://delta.example.com/podcast.xml' }),
        'https://top.example.com/feed': () => makeResponse(rssXml, { url: 'https://top.example.com/feed' })
      }),
      dialogs: {
        openFile: async () => sampleOpmlPath,
        saveFile: async () => null
      }
    })
    const handlers = createFeedHandlers(deps)

    // 先手动订阅 Feed Alpha，导入时应计入 skipped
    await handlers['feeds.add']({
      feedUrl: 'https://alpha.example.com/rss.xml',
      title: 'Feed Alpha',
      folderId: null,
      alwaysFullText: false
    })

    const evStart = deps.events.length
    const summary = await handlers['opml.import']()
    expect(summary).toEqual({ feeds: 4, folders: 3, skipped: 1 })

    const progress = deps.events
      .slice(evStart)
      .filter((e) => e.channel === 'opml:progress')
      .map((e) => e.payload)
    expect(progress).toEqual([
      { done: 1, total: 5 },
      { done: 2, total: 5 },
      { done: 3, total: 5 },
      { done: 4, total: 5 },
      { done: 5, total: 5 }
    ])

    // 导入完成后应自动触发一次全量 refresh
    const refreshDone = await waitForEvent<VersoEvents['feeds:refresh-done']>(deps, 'feeds:refresh-done', evStart)
    expect(refreshDone.failed).toEqual([])

    const tree = await handlers['feeds.list']()
    expect(tree.folders.map((f) => f.name)).toEqual(['Tech', 'AI', 'Podcasts'])
    expect(tree.feeds).toHaveLength(5)
  })

  it('OPML 导入支持取消对话框返回全 0，也支持 opml.cancel() 中途停止', async () => {
    // 1. 取消文件选择框
    const cancelDialogDeps = makeDeps({
      dialogs: { openFile: async () => null, saveFile: async () => null }
    })
    const cancelDialogHandlers = createFeedHandlers(cancelDialogDeps)
    expect(await cancelDialogHandlers['opml.import']()).toEqual({ feeds: 0, folders: 0, skipped: 0 })

    // 2. 导入中途调用 opml.cancel()
    const rssXml = readFixture('sample-rss.xml')
    let handlersRef: ReturnType<typeof createFeedHandlers> | null = null
    const midCancelDeps = makeDeps({
      fetch: createMockFetch({
        'https://alpha.example.com/rss.xml': () => makeResponse(rssXml, { url: 'https://alpha.example.com/rss.xml' }),
        'https://beta.example.com/atom.xml': () => makeResponse(rssXml, { url: 'https://beta.example.com/atom.xml' })
      }),
      dialogs: { openFile: async () => sampleOpmlPath, saveFile: async () => null }
    })
    const origEmit = midCancelDeps.emit
    midCancelDeps.emit = (channel, payload) => {
      origEmit(channel, payload)
      if (channel === 'opml:progress' && (payload as { done: number }).done === 2) {
        handlersRef?.['opml.cancel']()
      }
    }
    const handlers = createFeedHandlers(midCancelDeps)
    handlersRef = handlers

    const result = await handlers['opml.import']()
    expect(result.feeds).toBe(2)
    expect((await handlers['feeds.list']()).feeds).toHaveLength(2)
    // 等待触发的后台 refresh 结束，避免残留未完成异步任务
    await waitForEvent<VersoEvents['feeds:refresh-done']>(midCancelDeps, 'feeds:refresh-done')
  })

  it('导出 OPML 后重新导入新库，文件夹与订阅源结构完全一致（AC-M3-02）', async () => {
    const dir = makeTempDir()
    const exportPath = join(dir, 'exported.opml')
    const rssXml = readFixture('sample-rss.xml')

    const mockFetch = createMockFetch({
      'https://alpha.example.com/rss.xml': () => makeResponse(rssXml, { url: 'https://alpha.example.com/rss.xml' }),
      'https://beta.example.com/atom.xml': () => makeResponse(rssXml, { url: 'https://beta.example.com/atom.xml' }),
      'https://gamma.example.com/feed.json': () => makeResponse(rssXml, { url: 'https://gamma.example.com/feed.json' }),
      'https://delta.example.com/podcast.xml': () => makeResponse(rssXml, { url: 'https://delta.example.com/podcast.xml' }),
      'https://top.example.com/feed': () => makeResponse(rssXml, { url: 'https://top.example.com/feed' })
    })

    // 源数据库导入 sample.opml 后导出到 exportPath
    const srcDeps = makeDeps({
      fetch: mockFetch,
      dialogs: {
        openFile: async () => sampleOpmlPath,
        saveFile: async () => exportPath
      }
    })
    const srcHandlers = createFeedHandlers(srcDeps)
    await srcHandlers['opml.import']()
    await waitForEvent<VersoEvents['feeds:refresh-done']>(srcDeps, 'feeds:refresh-done')

    const exported = await srcHandlers['opml.export']()
    expect(exported.path).toBe(exportPath)

    // 目标空库导入刚刚导出的 exportPath
    const dstDeps = makeDeps({
      fetch: mockFetch,
      dialogs: {
        openFile: async () => exportPath,
        saveFile: async () => null
      }
    })
    const dstHandlers = createFeedHandlers(dstDeps)
    const reimported = await dstHandlers['opml.import']()
    await waitForEvent<VersoEvents['feeds:refresh-done']>(dstDeps, 'feeds:refresh-done')

    expect(reimported).toEqual({ feeds: 5, folders: 3, skipped: 0 })

    const normalizeTree = async (h: ReturnType<typeof createFeedHandlers>) => {
      const { folders, feeds } = await h['feeds.list']()
      const folderNameById = new Map(folders.map((f) => [f.id, f.name]))
      return {
        folders: folders.map((f) => f.name).sort(),
        feeds: feeds
          .map((f) => ({
            title: f.title,
            feedUrl: f.feedUrl,
            folder: f.folderId !== null ? folderNameById.get(f.folderId) ?? null : null
          }))
          .sort((a, b) => a.feedUrl.localeCompare(b.feedUrl))
      }
    }

    expect(await normalizeTree(dstHandlers)).toEqual(await normalizeTree(srcHandlers))
  })
})
