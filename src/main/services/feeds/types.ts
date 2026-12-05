import type { TranslationState } from '@shared/api'

export const FETCH_TIMEOUT_MS = 15_000
export const REFRESH_CONCURRENCY = 16
export const REFRESH_PER_HOST_CONCURRENCY = 2
export const FULLTEXT_CONCURRENCY = 4
/** 刷新遇到超时/断网/5xx 这类临时错误时，等这么久再重试一次 */
export const REFRESH_RETRY_DELAY_MS = 1_000
export const UNDO_TTL_MS = 10_000
export const DEFAULT_PAGE_LIMIT = 50
export const SUMMARY_ONLY_WORD_THRESHOLD = 80
/** 播客只保留最新的这么多集（星标的不删） */
export const PODCAST_KEEP = 50

export interface ParsedAudio {
  url: string
  durationSec: number | null
  coverUrl: string | null
}

export interface ParsedArticle {
  guid: string
  title: string
  url: string | null
  author: string | null
  snippet: string
  contentHtml: string
  wordCount: number
  publishedAt: number
  hasPublishedDate: boolean
  imageUrl: string | null
  audio: ParsedAudio | null
}

export interface ParsedFeed {
  title: string
  siteUrl: string | null
  iconUrl: string | null
  lastUpdatedAt: number | null
  items: ParsedArticle[]
}

export interface FolderRow {
  id: number
  name: string
  sort_order: number
}

export interface FeedRow {
  id: number
  folder_id: number | null
  title: string
  feed_url: string
  site_url: string | null
  icon_url: string | null
  always_full_text: number
  etag: string | null
  last_modified: string | null
  last_fetched_at: number | null
  last_error: string | null
  sort_order: number
  created_at: number
}

export interface ArticleRow {
  id: number
  feed_id: number
  guid: string
  title: string
  title_zh: string | null
  url: string | null
  author: string | null
  snippet: string
  content_html: string
  is_full_text: number
  word_count: number
  published_at: number
  fetched_at: number
  is_read: number
  is_starred: number
  translation_state: string
  audio_url: string | null
  audio_duration: number | null
  cover_url: string | null
}

export function normalizeTranslationState(raw: string): TranslationState {
  if (raw === 'partial' || raw === 'done') return raw
  return 'none'
}
