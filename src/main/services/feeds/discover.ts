import { parseHTML } from 'linkedom'
import type { DiscoverCandidate, DiscoverResult } from '@shared/api'
import { VersoFailure } from '@shared/errors'
import type { Db } from '../../db/client'
import type { MainDeps } from '../../deps'
import { fetchText, normalizeHttpUrl, resolveAbsoluteUrl } from './http'
import { parseFeedContent } from './parser'
import { SUMMARY_ONLY_WORD_THRESHOLD, type ParsedFeed } from './types'

const FEED_ACCEPT =
  'application/rss+xml, application/atom+xml, application/feed+json, application/xml, text/xml, text/html;q=0.9, */*;q=0.8'

const ALTERNATE_FEED_TYPES = new Set([
  'application/rss+xml',
  'application/atom+xml',
  'application/feed+json'
])

const FALLBACK_PATHS = ['/feed', '/rss', '/feed.xml', '/rss.xml', '/atom.xml', '/index.xml'] as const

function findSubscribedFeedId(db: Db, feedUrl: string): number | null {
  const row = db.prepare('SELECT id FROM feeds WHERE feed_url = ?').get(feedUrl) as { id: number } | undefined
  return row ? row.id : null
}

function buildCandidate(
  db: Db,
  feedUrl: string,
  parsed: ParsedFeed,
  fallbackSiteUrl: string | null,
  fallbackIconUrl: string | null
): DiscoverCandidate {
  const itemCount = parsed.items.length
  const totalWords = parsed.items.reduce((acc, item) => acc + item.wordCount, 0)
  const summaryOnly = itemCount > 0 ? totalWords / itemCount < SUMMARY_ONLY_WORD_THRESHOLD : false

  return {
    feedUrl,
    title: parsed.title,
    siteUrl: parsed.siteUrl ?? fallbackSiteUrl,
    iconUrl: parsed.iconUrl ?? fallbackIconUrl,
    itemCount,
    lastUpdatedAt: parsed.lastUpdatedAt,
    summaryOnly,
    alreadySubscribedFeedId: findSubscribedFeedId(db, feedUrl)
  }
}

export function extractHtmlLinks(html: string, pageUrl: string): { feedUrls: string[]; iconUrl: string | null } {
  const { document } = parseHTML(html)
  const linkElements = document.querySelectorAll('link[href]')
  const feedUrls: string[] = []
  const seen = new Set<string>()
  let iconUrl: string | null = null

  for (const el of linkElements) {
    const relRaw = (el.getAttribute('rel') ?? '').toLowerCase()
    const relTokens = relRaw.split(/\s+/).filter(Boolean)
    const href = el.getAttribute('href')
    const resolved = resolveAbsoluteUrl(href, pageUrl)
    if (!resolved) continue

    if (relTokens.includes('alternate')) {
      const typeRaw = (el.getAttribute('type') ?? '').split(';')[0]?.trim().toLowerCase() ?? ''
      if (ALTERNATE_FEED_TYPES.has(typeRaw) && !seen.has(resolved)) {
        seen.add(resolved)
        feedUrls.push(resolved)
      }
    } else if (!iconUrl && relTokens.includes('icon')) {
      iconUrl = resolved
    }
  }

  return { feedUrls, iconUrl }
}

async function tryFetchAndParseFeed(
  deps: MainDeps,
  url: string
): Promise<{ finalUrl: string; parsed: ParsedFeed } | null> {
  try {
    const res = await fetchText(deps.fetch, url, { accept: FEED_ACCEPT })
    if (res.status < 200 || res.status >= 300) return null
    const finalUrl = res.url || url
    const parsed = await parseFeedContent(res.body, finalUrl, res.headers.get('content-type'), deps.now())
    return { finalUrl, parsed }
  } catch {
    return null
  }
}

/** 发现订阅源：支持直接填 RSS/Atom/JSON Feed 地址，或站点首页自动探测 */
export async function discoverFeeds(deps: MainDeps, rawUrl: string): Promise<DiscoverResult> {
  const normalizedUrl = normalizeHttpUrl(rawUrl)
  // 有些站点首页很重（Nature 首页实测 12 秒以上），发现时首个请求放宽到 30 秒
  const initialRes = await fetchText(deps.fetch, normalizedUrl, { accept: FEED_ACCEPT, timeoutMs: 30_000 })

  if (initialRes.status === 404 || initialRes.status === 410) {
    throw new VersoFailure('FEED_NOT_FOUND', '没有在这个网址找到订阅源。', `HTTP ${initialRes.status} ${normalizedUrl}`)
  }
  if (initialRes.status < 200 || initialRes.status >= 300) {
    throw new VersoFailure('NETWORK', `请求失败（HTTP ${initialRes.status}），请稍后重试。`, `HTTP ${initialRes.status} ${normalizedUrl}`)
  }

  const pageUrl = initialRes.url || normalizedUrl
  const contentType = initialRes.headers.get('content-type')

  // 1. 先尝试直接当作订阅源解析
  try {
    const parsed = await parseFeedContent(initialRes.body, pageUrl, contentType, deps.now())
    return {
      candidates: [buildCandidate(deps.db, pageUrl, parsed, null, null)]
    }
  } catch {
    // 不是订阅源，继续按 HTML 页面探测
  }

  // 2. 从 HTML <link rel="alternate"> 提取订阅源
  const { feedUrls, iconUrl } = extractHtmlLinks(initialRes.body, pageUrl)
  const candidates: DiscoverCandidate[] = []
  const seenFeeds = new Set<string>()

  for (const candidateUrl of feedUrls) {
    const found = await tryFetchAndParseFeed(deps, candidateUrl)
    if (found && !seenFeeds.has(found.finalUrl)) {
      seenFeeds.add(found.finalUrl)
      candidates.push(buildCandidate(deps.db, found.finalUrl, found.parsed, pageUrl, iconUrl))
    }
  }

  if (candidates.length > 0) {
    return { candidates }
  }

  // 3. 常见路径兜底
  const origin = new URL(pageUrl).origin
  for (const path of FALLBACK_PATHS) {
    const probeUrl = new URL(path, origin).toString()
    if (probeUrl === pageUrl || seenFeeds.has(probeUrl)) continue
    const found = await tryFetchAndParseFeed(deps, probeUrl)
    if (found && !seenFeeds.has(found.finalUrl)) {
      seenFeeds.add(found.finalUrl)
      candidates.push(buildCandidate(deps.db, found.finalUrl, found.parsed, pageUrl, iconUrl))
      break
    }
  }

  if (candidates.length === 0) {
    throw new VersoFailure('FEED_NOT_FOUND', '没有在这个网址找到订阅源。')
  }

  return { candidates }
}
