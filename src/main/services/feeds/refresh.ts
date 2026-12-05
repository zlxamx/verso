import type { VersoError } from '@shared/api'
import { VersoFailure, toVersoError } from '@shared/errors'
import { tx } from '../../db/client'
import type { MainDeps } from '../../deps'
import { coverAfterFullText, extractArticleFullText } from './fulltext'
import { fetchText, httpStatusToFailure } from './http'
import { parseFeedContent } from './parser'
import { findSiteIcon } from './siteicon'
import {
  FULLTEXT_CONCURRENCY,
  PODCAST_KEEP,
  REFRESH_CONCURRENCY,
  REFRESH_PER_HOST_CONCURRENCY,
  REFRESH_RETRY_DELAY_MS,
  type FeedRow
} from './types'

const FEED_ACCEPT = 'application/rss+xml, application/atom+xml, application/feed+json, application/xml, text/xml, */*;q=0.8'

export interface SingleRefreshOutcome {
  added: number
  error: VersoError | null
}

interface InsertedArticleInfo {
  id: number
  url: string | null
  contentHtml: string
  coverUrl: string | null
  hasAudio: boolean
}

/** 播客只保留最新 PODCAST_KEEP 集带音频的条目（星标的保留）；对没有音频的源不起作用 */
function prunePodcast(deps: MainDeps, feedId: number): void {
  deps.db
    .prepare(
      `DELETE FROM articles WHERE feed_id = ? AND audio_url IS NOT NULL AND is_starred = 0 AND id NOT IN (
         SELECT id FROM articles WHERE feed_id = ? AND audio_url IS NOT NULL ORDER BY published_at DESC, id DESC LIMIT ?
       )`
    )
    .run(feedId, feedId, PODCAST_KEEP)
}

/** 本次运行里已经找过站点图标的源，找不到也不再每次刷新都去请求 */
const iconLookedUp = new Set<string>()

/** 订阅源没有图标时到站点补一个；失败静默。按订阅地址去重（feed id 删除后可能被复用） */
async function fillSiteIcon(deps: MainDeps, feed: FeedRow, siteUrl: string): Promise<void> {
  if (iconLookedUp.has(feed.feed_url)) return
  iconLookedUp.add(feed.feed_url)
  const iconUrl = await findSiteIcon(deps, siteUrl)
  if (!iconUrl) return
  try {
    deps.db.prepare('UPDATE feeds SET icon_url = ? WHERE id = ? AND icon_url IS NULL').run(iconUrl, feed.id)
  } catch {
    // 忽略数据库已关闭等清理期异常
  }
}

/** 超时、断网、服务器 5xx 多是临时状况（刚唤醒、代理还没起来），重试一次再算失败 */
function isTransient(err: unknown): boolean {
  return err instanceof VersoFailure && (err.code === 'TIMEOUT' || err.code === 'NETWORK' || err.code === 'UPSTREAM')
}

async function fetchFeedWithRetry(deps: MainDeps, feed: FeedRow): ReturnType<typeof fetchText> {
  const once = async (): ReturnType<typeof fetchText> => {
    const res = await fetchText(deps.fetch, feed.feed_url, {
      etag: feed.etag,
      lastModified: feed.last_modified,
      accept: FEED_ACCEPT
    })
    if (res.status !== 304 && (res.status < 200 || res.status >= 300)) {
      throw httpStatusToFailure(res.status, feed.feed_url)
    }
    return res
  }
  try {
    return await once()
  } catch (err) {
    if (!isTransient(err)) throw err
    await new Promise((r) => setTimeout(r, REFRESH_RETRY_DELAY_MS))
    return await once()
  }
}

function hostOf(url: string): string {
  try {
    return new URL(url).hostname.toLowerCase()
  } catch {
    return url
  }
}

/** 抓取单个订阅源并入库；失败时写入 feeds.last_error 并返回 error，不抛异常 */
export async function fetchAndStoreFeed(deps: MainDeps, feed: FeedRow): Promise<SingleRefreshOutcome> {
  try {
    const res = await fetchFeedWithRetry(deps, feed)

    const now = deps.now()

    if (res.status === 304) {
      deps.db
        .prepare('UPDATE feeds SET last_fetched_at = ?, last_error = NULL WHERE id = ?')
        .run(now, feed.id)
      prunePodcast(deps, feed.id)
      if (!feed.icon_url) await fillSiteIcon(deps, feed, feed.site_url ?? new URL('/', feed.feed_url).toString())
      return { added: 0, error: null }
    }

    // 预读取已入库的 guid 集合（命中唯一索引），解析时直接跳过旧条目的 HTML DOM 构建
    const existingRows = deps.db
      .prepare('SELECT guid FROM articles WHERE feed_id = ?')
      .all(feed.id) as Array<{ guid: string }>
    const knownGuids = existingRows.length > 0 ? new Set(existingRows.map((r) => r.guid)) : undefined

    const parsed = await parseFeedContent(
      res.body,
      res.url || feed.feed_url,
      res.headers.get('content-type'),
      now,
      { knownGuids, maxPodcastItems: PODCAST_KEEP }
    )

    const etag = res.headers.get('etag')
    const lastModified = res.headers.get('last-modified')

    const inserted = tx(deps.db, (): InsertedArticleInfo[] => {
      const stillExists = deps.db.prepare('SELECT id FROM feeds WHERE id = ?').get(feed.id) as { id: number } | undefined
      if (!stillExists) return []

      deps.db
        .prepare(
          `UPDATE feeds
           SET site_url = COALESCE(?, site_url),
               icon_url = COALESCE(?, icon_url),
               etag = ?,
               last_modified = ?,
               last_fetched_at = ?,
               last_error = NULL
           WHERE id = ?`
        )
        .run(parsed.siteUrl, parsed.iconUrl, etag, lastModified, now, feed.id)

      const addedItems: InsertedArticleInfo[] = []
      if (parsed.items.length > 0) {
        const insertMetaStmt = deps.db.prepare(
          `INSERT OR IGNORE INTO articles (
             feed_id, guid, title, url, author, snippet,
             is_full_text, word_count, published_at, fetched_at,
             audio_url, audio_duration, cover_url
           ) VALUES (?, ?, ?, ?, ?, ?, 0, ?, ?, ?, ?, ?, ?)`
        )
        const insertBodyStmt = deps.db.prepare(
          'INSERT OR REPLACE INTO article_bodies (article_id, content_html) VALUES (?, ?)'
        )

        for (const item of parsed.items) {
          const result = insertMetaStmt.run(
            feed.id,
            item.guid,
            item.title,
            item.url,
            item.author,
            item.snippet,
            item.wordCount,
            item.publishedAt,
            now,
            item.audio?.url ?? null,
            item.audio?.durationSec ?? null,
            item.audio?.coverUrl ?? item.imageUrl ?? null
          )
          if (result.changes > 0) {
            const id = Number(result.lastInsertRowid)
            if (item.contentHtml) {
              insertBodyStmt.run(id, item.contentHtml)
            }
            addedItems.push({
              id,
              url: item.url,
              contentHtml: item.contentHtml,
              coverUrl: item.audio?.coverUrl ?? item.imageUrl ?? null,
              hasAudio: !!item.audio
            })
          }
        }
      }
      prunePodcast(deps, feed.id)
      return addedItems
    })

    if (!feed.icon_url && !parsed.iconUrl) {
      await fillSiteIcon(deps, feed, parsed.siteUrl ?? feed.site_url ?? new URL('/', feed.feed_url).toString())
    }

    if (feed.always_full_text === 1 && inserted.length > 0) {
      let nextIdx = 0
      const updateMetaStmt = deps.db.prepare(
        "UPDATE articles SET content_html = '', is_full_text = 1, word_count = ?, cover_url = ? WHERE id = ?"
      )
      const updateBodyStmt = deps.db.prepare(
        'INSERT OR REPLACE INTO article_bodies (article_id, content_html) VALUES (?, ?)'
      )
      const ftWorker = async (): Promise<void> => {
        while (true) {
          const art = inserted[nextIdx++]
          if (!art) return
          try {
            const full = await extractArticleFullText(deps, art.url, art.contentHtml)
            const cover = art.hasAudio ? art.coverUrl : coverAfterFullText(art.coverUrl, art.contentHtml, full.contentHtml)
            tx(deps.db, () => {
              updateMetaStmt.run(full.wordCount, cover, art.id)
              updateBodyStmt.run(art.id, full.contentHtml)
            })
          } catch {
            // always_full_text 抓全文失败时保留原内容，不报错
          }
        }
      }
      await Promise.all(Array.from({ length: Math.min(FULLTEXT_CONCURRENCY, inserted.length) }, () => ftWorker()))
    }

    return { added: inserted.length, error: null }
  } catch (err) {
    const versoError = toVersoError(err)
    try {
      deps.db
        .prepare('UPDATE feeds SET last_error = ? WHERE id = ?')
        .run(JSON.stringify(versoError), feed.id)
    } catch {
      // 忽略数据库已关闭等清理期异常
    }
    return { added: 0, error: versoError }
  }
}

/** 正在刷新的订阅源：同一个源刷新没结束时再次触发会被忽略 */
const inFlight = new Set<number>()

/** 高并发刷新一组订阅源（按域名限流防 429），逐个推送进度并在结束后推送结果 */
export function startRefreshPool(deps: MainDeps, requested: FeedRow[]): void {
  if (requested.length > 0 && requested.every((f) => inFlight.has(f.id))) return // 都在刷新中，等那一轮结束即可
  const pending = requested.filter((f) => !inFlight.has(f.id))
  for (const f of pending) inFlight.add(f.id)
  const total = pending.length

  const run = async (): Promise<void> => {
    await Promise.resolve()
    if (total === 0) {
      deps.emit('feeds:refresh-done', { added: 0, failed: [] })
      return
    }

    let done = 0
    let totalAdded = 0
    const failed: Array<{ feedId: number; error: VersoError }> = []
    const hostActive = new Map<string, number>()
    const waiters: Array<() => void> = []

    const wakeWaiters = (): void => {
      while (waiters.length > 0) waiters.shift()!()
    }

    const takeNextFeed = async (): Promise<{ feed: FeedRow; host: string } | null> => {
      while (pending.length > 0) {
        for (let i = 0; i < pending.length; i++) {
          const candidate = pending[i]!
          const host = hostOf(candidate.feed_url)
          const activeOnHost = hostActive.get(host) ?? 0
          if (activeOnHost < REFRESH_PER_HOST_CONCURRENCY) {
            pending.splice(i, 1)
            hostActive.set(host, activeOnHost + 1)
            return { feed: candidate, host }
          }
        }
        await new Promise<void>((resolve) => waiters.push(resolve))
      }
      return null
    }

    const worker = async (): Promise<void> => {
      while (true) {
        const picked = await takeNextFeed()
        if (!picked) return
        const { feed, host } = picked

        const outcome = await fetchAndStoreFeed(deps, feed).finally(() => {
          inFlight.delete(feed.id)
          const left = (hostActive.get(host) ?? 1) - 1
          if (left <= 0) hostActive.delete(host)
          else hostActive.set(host, left)
          wakeWaiters()
        })
        totalAdded += outcome.added
        if (outcome.error) {
          failed.push({ feedId: feed.id, error: outcome.error })
        }

        done++
        deps.emit('feeds:refresh-progress', { done, total })
      }
    }

    const workerCount = Math.min(REFRESH_CONCURRENCY, total)
    await Promise.all(Array.from({ length: workerCount }, () => worker()))

    deps.emit('feeds:refresh-done', { added: totalAdded, failed })
  }

  void run().catch(() => {
    // 防御性兜底，确保后台任务不会出现未处理的 rejection
  })
}
