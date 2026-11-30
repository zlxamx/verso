import { createHash } from 'node:crypto'
import { parseHTML } from 'linkedom'
import Parser from 'rss-parser'
import { VersoFailure } from '@shared/errors'
import { countWords, makeSnippet, plainTextToHtml, resolveRelativeUrls } from './html'
import { resolveAbsoluteUrl } from './http'
import type { ParsedArticle, ParsedAudio, ParsedFeed } from './types'

interface RawXmlEnclosure {
  url?: string
  type?: string
  length?: string | number
  $?: {
    url?: string
    type?: string
    length?: string | number
  }
}

interface RawMediaNode {
  url?: string
  type?: string
  medium?: string
  width?: string | number
  height?: string | number
  $?: {
    url?: string
    type?: string
    medium?: string
    width?: string | number
    height?: string | number
  }
}

interface RawAtomLink {
  $?: {
    rel?: string
    type?: string
    href?: string
  }
}

interface RawItunesImage {
  $?: {
    href?: string
  }
  href?: string
  _?: string
}

interface CustomFeedFields {
  atomIcon?: string
  atomLogo?: string
  rawFeedItunesImage?: string | RawItunesImage
}

interface CustomItemFields {
  id?: string
  date?: string
  author?: string | { name?: string[] }
  'content:encoded'?: string
  contentEncoded?: string
  dcCreator?: string
  enclosures?: RawXmlEnclosure[]
  mediaContents?: RawMediaNode[]
  mediaThumbnails?: RawMediaNode[]
  atomLinks?: RawAtomLink[]
  rawItunesDuration?: string | { _?: string }
  rawItunesImage?: string | RawItunesImage
  itunes?: {
    duration?: string
    image?: string
  }
}

interface JsonFeedAttachment {
  url?: unknown
  mime_type?: unknown
  duration_in_seconds?: unknown
}

interface JsonFeedAuthor {
  name?: unknown
}

interface JsonFeedItem {
  id?: unknown
  url?: unknown
  external_url?: unknown
  title?: unknown
  content_html?: unknown
  content_text?: unknown
  summary?: unknown
  image?: unknown
  banner_image?: unknown
  date_published?: unknown
  date_modified?: unknown
  author?: JsonFeedAuthor
  authors?: JsonFeedAuthor[]
  attachments?: JsonFeedAttachment[]
}

interface JsonFeedDoc {
  version?: unknown
  title?: unknown
  home_page_url?: unknown
  feed_url?: unknown
  icon?: unknown
  favicon?: unknown
  items?: unknown
}

const xmlFeedParser = new Parser<CustomFeedFields, CustomItemFields>({
  customFields: {
    feed: [
      ['icon', 'atomIcon'],
      ['logo', 'atomLogo'],
      ['itunes:image', 'rawFeedItunesImage']
    ] as unknown as Array<keyof CustomFeedFields>,
    item: [
      ['content:encoded', 'contentEncoded'],
      ['dc:creator', 'dcCreator'],
      ['enclosure', 'enclosures', { keepArray: true }],
      ['media:content', 'mediaContents', { keepArray: true }],
      ['media:thumbnail', 'mediaThumbnails', { keepArray: true }],
      ['link', 'atomLinks', { keepArray: true }],
      ['itunes:duration', 'rawItunesDuration'],
      ['itunes:image', 'rawItunesImage']
    ]
  }
})

function nonEmptyString(val: unknown): string | null {
  if (typeof val !== 'string') return null
  const trimmed = val.trim()
  return trimmed.length > 0 ? trimmed : null
}

function extractTextValue(val: unknown): string | null {
  if (typeof val === 'string') return nonEmptyString(val)
  if (val && typeof val === 'object' && '_' in val) {
    return nonEmptyString((val as { _?: unknown })._)
  }
  return null
}

function extractItunesImageHref(val: string | RawItunesImage | undefined): string | null {
  if (!val) return null
  if (typeof val === 'string') return nonEmptyString(val)
  return nonEmptyString(val.$?.href) ?? nonEmptyString(val.href) ?? nonEmptyString(val._)
}

/** 解析 itunes:duration，支持 秒、mm:ss、hh:mm:ss 三种格式 */
export function parseDurationSeconds(raw: string | number | null | undefined): number | null {
  if (typeof raw === 'number') {
    if (!Number.isFinite(raw) || raw < 0) return null
    return Math.round(raw)
  }
  if (typeof raw !== 'string') return null
  const trimmed = raw.trim()
  if (!trimmed) return null

  if (/^\d+(?:\.\d+)?$/.test(trimmed)) {
    const secs = Number(trimmed)
    return Number.isFinite(secs) && secs >= 0 ? Math.round(secs) : null
  }

  const parts = trimmed.split(':')
  if (parts.length !== 2 && parts.length !== 3) return null
  const nums = parts.map((p) => Number(p))
  if (nums.some((n) => !Number.isFinite(n) || n < 0)) return null

  if (nums.length === 2) {
    const [m, s] = nums
    if (m === undefined || s === undefined) return null
    return Math.round(m * 60 + s)
  }
  const [h, m, s] = nums
  if (h === undefined || m === undefined || s === undefined) return null
  return Math.round(h * 3600 + m * 60 + s)
}

function parseTimestamp(raw: string | null | undefined): number | null {
  if (!raw) return null
  const trimmed = raw.trim()
  if (!trimmed) return null
  const ts = Date.parse(trimmed)
  return Number.isFinite(ts) ? ts : null
}

function computeFallbackGuid(title: string, rawDate: string): string {
  return createHash('sha256').update(`${title}\0${rawDate}`).digest('hex')
}

function looksLikeHtmlDocument(body: string): boolean {
  const head = body.trimStart().slice(0, 512).toLowerCase()
  return head.startsWith('<!doctype html') || head.startsWith('<html')
}

function isTinyDimension(raw: string | number | null | undefined): boolean {
  if (raw === null || raw === undefined) return false
  if (typeof raw === 'number') return Number.isFinite(raw) && raw <= 1
  const trimmed = raw.trim().toLowerCase()
  if (!trimmed) return false
  const m = trimmed.match(/^(\d+(?:\.\d+)?)(?:px)?$/)
  if (!m) return false
  return Number(m[1]) <= 1
}

function hasTinyInlineStyle(style: string | null): boolean {
  if (!style) return false
  return /(?:^|;)\s*(?:width|height)\s*:\s*(?:0|1)(?:\.0+)?px\b/i.test(style)
}

function isAcceptableImageUrl(url: string | null): url is string {
  if (!url) return false
  try {
    const parsed = new URL(url)
    if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') return false
    if (parsed.pathname.toLowerCase().endsWith('.gif')) return false
    return true
  } catch {
    return false
  }
}

export function extractFirstHtmlImage(html: string, baseUrl: string | null): string | null {
  if (!html) return null
  const { document } = parseHTML(`<!doctype html><html><body><div id="__verso_img__">${html}</div></body></html>`)
  const root = document.getElementById('__verso_img__')
  if (!root) return null

  for (const img of root.querySelectorAll('img')) {
    if (
      isTinyDimension(img.getAttribute('width')) ||
      isTinyDimension(img.getAttribute('height')) ||
      hasTinyInlineStyle(img.getAttribute('style'))
    ) {
      continue
    }
    const resolved = resolveAbsoluteUrl(nonEmptyString(img.getAttribute('src')), baseUrl)
    if (isAcceptableImageUrl(resolved)) return resolved
  }
  return null
}

function extractXmlItemImageUrl(
  item: Parser.Item & CustomItemFields,
  contentHtml: string,
  baseUrl: string | null
): string | null {
  // 1. media:content / media:thumbnail
  if (Array.isArray(item.mediaContents)) {
    for (const node of item.mediaContents) {
      const attrs = node.$ ?? node
      const medium = nonEmptyString(attrs.medium)?.toLowerCase()
      const type = nonEmptyString(attrs.type)?.toLowerCase()
      if (medium && medium !== 'image') continue
      if (type && !type.startsWith('image/')) continue
      if (type === 'image/gif') continue
      if (isTinyDimension(attrs.width) || isTinyDimension(attrs.height)) continue
      const resolved = resolveAbsoluteUrl(nonEmptyString(attrs.url), baseUrl)
      if (isAcceptableImageUrl(resolved)) return resolved
    }
  }

  if (Array.isArray(item.mediaThumbnails)) {
    for (const node of item.mediaThumbnails) {
      const attrs = node.$ ?? node
      if (isTinyDimension(attrs.width) || isTinyDimension(attrs.height)) continue
      const resolved = resolveAbsoluteUrl(nonEmptyString(attrs.url), baseUrl)
      if (isAcceptableImageUrl(resolved)) return resolved
    }
  }

  // 2. enclosure 里的 image/*
  if (Array.isArray(item.enclosures)) {
    for (const enc of item.enclosures) {
      const attrs = enc.$ ?? enc
      const type = nonEmptyString(attrs.type)?.toLowerCase()
      if (!type || !type.startsWith('image/') || type === 'image/gif') continue
      const resolved = resolveAbsoluteUrl(nonEmptyString(attrs.url), baseUrl)
      if (isAcceptableImageUrl(resolved)) return resolved
    }
  }

  if (item.enclosure) {
    const type = nonEmptyString(item.enclosure.type)?.toLowerCase()
    if (type && type.startsWith('image/') && type !== 'image/gif') {
      const resolved = resolveAbsoluteUrl(nonEmptyString(item.enclosure.url), baseUrl)
      if (isAcceptableImageUrl(resolved)) return resolved
    }
  }

  if (Array.isArray(item.atomLinks)) {
    for (const link of item.atomLinks) {
      const rel = nonEmptyString(link.$?.rel)?.toLowerCase()
      const type = nonEmptyString(link.$?.type)?.toLowerCase()
      if (rel !== 'enclosure' || !type || !type.startsWith('image/') || type === 'image/gif') continue
      const resolved = resolveAbsoluteUrl(nonEmptyString(link.$?.href), baseUrl)
      if (isAcceptableImageUrl(resolved)) return resolved
    }
  }

  // 3. 正文 HTML 第一个有效 <img>
  return extractFirstHtmlImage(contentHtml, baseUrl)
}

function extractFirstAudioEnclosure(
  item: Parser.Item & CustomItemFields,
  baseUrl: string | null,
  channelCoverUrl: string | null
): ParsedAudio | null {
  let audioUrl: string | null = null

  if (Array.isArray(item.enclosures)) {
    for (const enc of item.enclosures) {
      const attrs = enc.$ ?? enc
      const type = nonEmptyString(attrs.type)?.toLowerCase()
      const url = resolveAbsoluteUrl(nonEmptyString(attrs.url), baseUrl)
      if (url && type && type.startsWith('audio/')) {
        audioUrl = url
        break
      }
    }
  }

  if (!audioUrl && item.enclosure) {
    const type = nonEmptyString(item.enclosure.type)?.toLowerCase()
    const url = resolveAbsoluteUrl(nonEmptyString(item.enclosure.url), baseUrl)
    if (url && type && type.startsWith('audio/')) {
      audioUrl = url
    }
  }

  if (!audioUrl && Array.isArray(item.atomLinks)) {
    for (const link of item.atomLinks) {
      const rel = nonEmptyString(link.$?.rel)?.toLowerCase()
      const type = nonEmptyString(link.$?.type)?.toLowerCase()
      const href = resolveAbsoluteUrl(nonEmptyString(link.$?.href), baseUrl)
      if (href && rel === 'enclosure' && type && type.startsWith('audio/')) {
        audioUrl = href
        break
      }
    }
  }

  if (!audioUrl) return null

  const rawDuration = nonEmptyString(item.itunes?.duration) ?? extractTextValue(item.rawItunesDuration)
  const durationSec = parseDurationSeconds(rawDuration)
  const itemImage =
    resolveAbsoluteUrl(nonEmptyString(item.itunes?.image), baseUrl) ??
    resolveAbsoluteUrl(extractItunesImageHref(item.rawItunesImage), baseUrl)

  return {
    url: audioUrl,
    durationSec,
    coverUrl: itemImage ?? channelCoverUrl
  }
}

function parseJsonFeed(body: string, feedUrl: string, fallbackNow: number): ParsedFeed {
  let raw: unknown
  try {
    raw = JSON.parse(body)
  } catch (err) {
    const detail = err instanceof Error ? err.message : String(err)
    throw new VersoFailure('FEED_PARSE', '订阅源 JSON 格式无效，无法解析。', detail)
  }

  if (!raw || typeof raw !== 'object') {
    throw new VersoFailure('FEED_PARSE', '不是有效的 JSON Feed 格式。')
  }

  const doc = raw as JsonFeedDoc
  const version = nonEmptyString(doc.version)
  if (!Array.isArray(doc.items) || (!version?.includes('jsonfeed.org') && !nonEmptyString(doc.title))) {
    throw new VersoFailure('FEED_PARSE', '不是有效的 JSON Feed 格式。')
  }

  const title = nonEmptyString(doc.title) ?? feedUrl
  const siteUrl = resolveAbsoluteUrl(nonEmptyString(doc.home_page_url), feedUrl)
  const iconUrl =
    resolveAbsoluteUrl(nonEmptyString(doc.icon), siteUrl ?? feedUrl) ??
    resolveAbsoluteUrl(nonEmptyString(doc.favicon), siteUrl ?? feedUrl)

  const items: ParsedArticle[] = []
  let latestTimestamp: number | null = null

  for (const entry of doc.items) {
    if (!entry || typeof entry !== 'object') continue
    const item = entry as JsonFeedItem
    const articleTitle = nonEmptyString(item.title) ?? '(无标题)'
    const articleUrl = resolveAbsoluteUrl(
      nonEmptyString(item.url) ?? nonEmptyString(item.external_url),
      siteUrl ?? feedUrl
    )
    const rawDate = nonEmptyString(item.date_published) ?? nonEmptyString(item.date_modified) ?? ''
    const parsedTs = parseTimestamp(rawDate)
    if (parsedTs !== null && (latestTimestamp === null || parsedTs > latestTimestamp)) {
      latestTimestamp = parsedTs
    }

    const guid =
      nonEmptyString(item.id) ??
      articleUrl ??
      computeFallbackGuid(articleTitle, rawDate)

    let author: string | null = null
    if (Array.isArray(item.authors)) {
      for (const a of item.authors) {
        const name = nonEmptyString(a?.name)
        if (name) {
          author = name
          break
        }
      }
    }
    if (!author) {
      author = nonEmptyString(item.author?.name)
    }

    const rawHtml =
      nonEmptyString(item.content_html) ??
      (nonEmptyString(item.content_text) ? plainTextToHtml(nonEmptyString(item.content_text)!) : null) ??
      (nonEmptyString(item.summary) ? plainTextToHtml(nonEmptyString(item.summary)!) : '')

    const baseUrl = articleUrl ?? siteUrl ?? feedUrl
    const contentHtml = resolveRelativeUrls(rawHtml, baseUrl)
    const summaryText = nonEmptyString(item.summary)
    const snippet = makeSnippet(contentHtml || summaryText || '')
    const wordCount = countWords(contentHtml)

    let audio: ParsedAudio | null = null
    if (Array.isArray(item.attachments)) {
      for (const att of item.attachments) {
        const mime = nonEmptyString(att?.mime_type)?.toLowerCase()
        const attUrl = resolveAbsoluteUrl(nonEmptyString(att?.url), baseUrl)
        if (attUrl && mime && mime.startsWith('audio/')) {
          const dur = typeof att.duration_in_seconds === 'number' ? parseDurationSeconds(att.duration_in_seconds) : null
          const cover =
            resolveAbsoluteUrl(nonEmptyString(item.image), baseUrl) ??
            resolveAbsoluteUrl(nonEmptyString(item.banner_image), baseUrl) ??
            iconUrl
          audio = { url: attUrl, durationSec: dur, coverUrl: cover }
          break
        }
      }
    }

    let imageUrl: string | null = null
    for (const candidate of [nonEmptyString(item.image), nonEmptyString(item.banner_image)]) {
      const resolved = resolveAbsoluteUrl(candidate, baseUrl)
      if (isAcceptableImageUrl(resolved)) {
        imageUrl = resolved
        break
      }
    }
    if (!imageUrl && Array.isArray(item.attachments)) {
      for (const att of item.attachments) {
        const mime = nonEmptyString(att?.mime_type)?.toLowerCase()
        if (!mime || !mime.startsWith('image/') || mime === 'image/gif') continue
        const resolved = resolveAbsoluteUrl(nonEmptyString(att?.url), baseUrl)
        if (isAcceptableImageUrl(resolved)) {
          imageUrl = resolved
          break
        }
      }
    }
    if (!imageUrl) {
      imageUrl = extractFirstHtmlImage(contentHtml, baseUrl)
    }

    items.push({
      guid,
      title: articleTitle,
      url: articleUrl,
      author,
      snippet,
      contentHtml,
      wordCount,
      publishedAt: parsedTs ?? fallbackNow,
      hasPublishedDate: parsedTs !== null,
      imageUrl,
      audio
    })
  }

  return {
    title,
    siteUrl,
    iconUrl,
    lastUpdatedAt: latestTimestamp,
    items
  }
}

async function parseXmlFeed(body: string, feedUrl: string, fallbackNow: number): Promise<ParsedFeed> {
  if (looksLikeHtmlDocument(body)) {
    throw new VersoFailure('FEED_PARSE', '返回内容是网页而不是订阅源。')
  }

  let parsed: CustomFeedFields & Parser.Output<CustomItemFields>
  try {
    parsed = await xmlFeedParser.parseString(body)
  } catch (err) {
    const detail = err instanceof Error ? err.message : String(err)
    throw new VersoFailure('FEED_PARSE', '无法解析该订阅源的 XML 格式。', detail)
  }

  const title = nonEmptyString(parsed.title) ?? feedUrl
  const siteUrl = resolveAbsoluteUrl(nonEmptyString(parsed.link), feedUrl)
  const feedBase = siteUrl ?? feedUrl

  const channelCoverUrl =
    resolveAbsoluteUrl(nonEmptyString(parsed.itunes?.image), feedBase) ??
    resolveAbsoluteUrl(extractItunesImageHref(parsed.rawFeedItunesImage), feedBase) ??
    resolveAbsoluteUrl(nonEmptyString(parsed.image?.url), feedBase) ??
    resolveAbsoluteUrl(nonEmptyString(parsed.atomIcon), feedBase) ??
    resolveAbsoluteUrl(nonEmptyString(parsed.atomLogo), feedBase)

  const items: ParsedArticle[] = []
  let latestTimestamp: number | null = null

  for (const item of parsed.items) {
    const articleTitle = nonEmptyString(item.title) ?? '(无标题)'
    const articleUrl = resolveAbsoluteUrl(nonEmptyString(item.link), feedBase)
    const rawDate = nonEmptyString(item.isoDate) ?? nonEmptyString(item.pubDate) ?? nonEmptyString(item.date) ?? ''
    const parsedTs = parseTimestamp(rawDate)
    if (parsedTs !== null && (latestTimestamp === null || parsedTs > latestTimestamp)) {
      latestTimestamp = parsedTs
    }

    const guid =
      nonEmptyString(item.guid) ??
      nonEmptyString(item.id) ??
      articleUrl ??
      nonEmptyString(item.link) ??
      computeFallbackGuid(articleTitle, rawDate)

    let author: string | null = nonEmptyString(item.creator) ?? nonEmptyString(item.dcCreator)
    if (!author && typeof item.author === 'string') {
      author = nonEmptyString(item.author)
    } else if (!author && item.author && typeof item.author === 'object' && Array.isArray(item.author.name)) {
      author = nonEmptyString(item.author.name[0])
    }

    // 正文优先级：content:encoded > content > summary/description
    const rawHtml =
      nonEmptyString(item.contentEncoded) ??
      nonEmptyString(item['content:encoded']) ??
      nonEmptyString(item.content) ??
      nonEmptyString(item.summary) ??
      ''

    const baseUrl = articleUrl ?? feedBase
    const contentHtml = resolveRelativeUrls(rawHtml, baseUrl)
    const snippetSource = contentHtml || nonEmptyString(item.summary) || ''
    const snippet = makeSnippet(snippetSource)
    const wordCount = countWords(contentHtml)
    const audio = extractFirstAudioEnclosure(item, baseUrl, channelCoverUrl)
    const imageUrl = extractXmlItemImageUrl(item, contentHtml, baseUrl)

    items.push({
      guid,
      title: articleTitle,
      url: articleUrl,
      author,
      snippet,
      contentHtml,
      wordCount,
      publishedAt: parsedTs ?? fallbackNow,
      hasPublishedDate: parsedTs !== null,
      imageUrl,
      audio
    })
  }

  return {
    title,
    siteUrl,
    iconUrl: channelCoverUrl,
    lastUpdatedAt: latestTimestamp,
    items
  }
}

/** 解析 RSS 2.0 / RSS 1.0 / Atom / JSON Feed */
export async function parseFeedContent(
  body: string,
  feedUrl: string,
  contentType: string | null,
  fallbackNow: number
): Promise<ParsedFeed> {
  const trimmed = body.trimStart()
  if (!trimmed) {
    throw new VersoFailure('FEED_PARSE', '订阅源返回了空内容。')
  }

  const ct = (contentType ?? '').toLowerCase()
  const isJson = ct.includes('feed+json') || ct.includes('application/json') || trimmed.startsWith('{')
  if (isJson) {
    return parseJsonFeed(body, feedUrl, fallbackNow)
  }

  return parseXmlFeed(body, feedUrl, fallbackNow)
}
