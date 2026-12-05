import { randomUUID } from 'node:crypto'
import type { SQLInputValue } from 'node:sqlite'
import type { Article, ArticleListItem, Counts, ListQuery, Page, Scope } from '@shared/api'
import { VersoFailure } from '@shared/errors'
import { tx } from '../../db/client'
import type { MainDeps } from '../../deps'
import { coverAfterFullText, extractArticleFullText } from './fulltext'
import {
  DEFAULT_PAGE_LIMIT,
  UNDO_TTL_MS,
  normalizeTranslationState,
  type ArticleRow
} from './types'

interface CursorData {
  p: number
  i: number
}

interface UndoEntry {
  ids: number[]
  expiresAt: number
}

function encodeCursor(publishedAt: number, id: number): string {
  return Buffer.from(JSON.stringify({ p: publishedAt, i: id }), 'utf-8').toString('base64url')
}

function decodeCursor(cursor: string): CursorData {
  try {
    const raw = JSON.parse(Buffer.from(cursor, 'base64url').toString('utf-8')) as unknown
    if (
      raw &&
      typeof raw === 'object' &&
      typeof (raw as { p?: unknown }).p === 'number' &&
      typeof (raw as { i?: unknown }).i === 'number' &&
      Number.isFinite((raw as { p: number }).p) &&
      Number.isInteger((raw as { i: number }).i)
    ) {
      return { p: (raw as { p: number }).p, i: (raw as { i: number }).i }
    }
  } catch {
    // fall through
  }
  throw new VersoFailure('VALIDATION', '分页游标无效。')
}

type ArticleListRow = Pick<
  ArticleRow,
  | 'id'
  | 'feed_id'
  | 'title'
  | 'title_zh'
  | 'snippet'
  | 'published_at'
  | 'is_read'
  | 'is_starred'
  | 'translation_state'
  | 'audio_url'
  | 'audio_duration'
  | 'cover_url'
>

const ARTICLE_FULL_SELECT = `
  SELECT a.id, a.feed_id, a.guid, a.title, a.title_zh, a.url, a.author, a.snippet,
         COALESCE(b.content_html, a.content_html, '') AS content_html,
         a.is_full_text, a.word_count, a.published_at, a.fetched_at,
         a.is_read, a.is_starred, a.translation_state,
         a.audio_url, a.audio_duration, a.cover_url
  FROM articles a
  LEFT JOIN article_bodies b ON b.article_id = a.id
  WHERE a.id = ?
`

function mapArticleListItem(row: ArticleListRow): ArticleListItem {
  return {
    id: row.id,
    feedId: row.feed_id,
    title: row.title,
    titleZh: row.title_zh,
    snippet: row.snippet,
    publishedAt: row.published_at,
    isRead: row.is_read === 1,
    isStarred: row.is_starred === 1,
    translationState: normalizeTranslationState(row.translation_state),
    imageUrl: row.audio_url ? null : row.cover_url,
    audio: row.audio_url
      ? {
          url: row.audio_url,
          durationSec: row.audio_duration,
          coverUrl: row.cover_url
        }
      : null
  }
}

function mapArticle(row: ArticleRow): Article {
  return {
    ...mapArticleListItem(row),
    url: row.url,
    author: row.author,
    contentHtml: row.content_html,
    isFullText: row.is_full_text === 1,
    wordCount: row.word_count
  }
}

function buildScopeCondition(scope: Scope): { clause: string | null; params: SQLInputValue[] } {
  switch (scope.type) {
    case 'all':
      return { clause: null, params: [] }
    case 'unread':
      return { clause: 'a.is_read = 0', params: [] }
    case 'starred':
      return { clause: 'a.is_starred = 1', params: [] }
    case 'folder':
      return { clause: 'a.feed_id IN (SELECT id FROM feeds WHERE folder_id = ?)', params: [scope.id] }
    case 'feed':
      return { clause: 'a.feed_id = ?', params: [scope.id] }
  }
}

export class ArticleService {
  private readonly undoStore = new Map<string, UndoEntry>()

  constructor(private readonly deps: MainDeps) {}

  private pruneExpiredUndo(): void {
    const now = this.deps.now()
    for (const [token, entry] of this.undoStore.entries()) {
      if (now > entry.expiresAt) {
        this.undoStore.delete(token)
      }
    }
  }

  private setReadState(ids: number[], read: boolean): void {
    if (ids.length === 0) return
    const val = read ? 1 : 0
    const chunkSize = 500
    tx(this.deps.db, () => {
      for (let i = 0; i < ids.length; i += chunkSize) {
        const chunk = ids.slice(i, i + chunkSize)
        const placeholders = chunk.map(() => '?').join(', ')
        this.deps.db
          .prepare(`UPDATE articles SET is_read = ? WHERE id IN (${placeholders})`)
          .run(val, ...chunk)
      }
    })
  }

  list(q: ListQuery): Page<ArticleListItem> {
    const limit = q.limit ?? DEFAULT_PAGE_LIMIT
    if (!Number.isInteger(limit) || limit <= 0) {
      throw new VersoFailure('VALIDATION', '每页条数必须是正整数。')
    }

    const conditions: string[] = []
    const params: SQLInputValue[] = []

    const scopeCond = buildScopeCondition(q.scope)
    if (scopeCond.clause) {
      conditions.push(scopeCond.clause)
      params.push(...scopeCond.params)
    }

    if (q.unreadOnly && q.scope.type !== 'unread') {
      conditions.push('a.is_read = 0')
    }

    if (q.cursor) {
      const c = decodeCursor(q.cursor)
      conditions.push('(a.published_at < ? OR (a.published_at = ? AND a.id < ?))')
      params.push(c.p, c.p, c.i)
    }

    const whereSql = conditions.length > 0 ? `WHERE ${conditions.join(' AND ')}` : ''
    const sql = `
      SELECT a.id, a.feed_id, a.title, a.title_zh, a.snippet, a.published_at,
             a.is_read, a.is_starred, a.translation_state,
             a.audio_url, a.audio_duration, a.cover_url
      FROM articles a
      ${whereSql}
      ORDER BY a.published_at DESC, a.id DESC
      LIMIT ?
    `
    const rows = this.deps.db.prepare(sql).all(...params, limit + 1) as unknown as ArticleListRow[]

    const hasMore = rows.length > limit
    const pageRows = hasMore ? rows.slice(0, limit) : rows
    const lastRow = pageRows[pageRows.length - 1]
    const nextCursor = hasMore && lastRow ? encodeCursor(lastRow.published_at, lastRow.id) : null

    return {
      items: pageRows.map(mapArticleListItem),
      nextCursor
    }
  }

  get(id: number): Article {
    const row = this.deps.db.prepare(ARTICLE_FULL_SELECT).get(id) as unknown as ArticleRow | undefined
    if (!row) {
      throw new VersoFailure('VALIDATION', '找不到这篇文章。', `article id=${id}`)
    }
    return mapArticle(row)
  }

  markRead(ids: number[], read: boolean): void {
    this.setReadState(ids, read)
  }

  markAllRead(scope: Scope): { count: number; undoToken: string } {
    this.pruneExpiredUndo()

    const conditions: string[] = ['a.is_read = 0']
    const params: SQLInputValue[] = []
    const scopeCond = buildScopeCondition(scope)
    if (scopeCond.clause && scope.type !== 'unread') {
      conditions.push(scopeCond.clause)
      params.push(...scopeCond.params)
    }

    const rows = this.deps.db
      .prepare(`SELECT a.id FROM articles a WHERE ${conditions.join(' AND ')}`)
      .all(...params) as Array<{ id: number }>

    const ids = rows.map((r) => r.id)
    this.setReadState(ids, true)

    const undoToken = randomUUID()
    this.undoStore.set(undoToken, {
      ids,
      expiresAt: this.deps.now() + UNDO_TTL_MS
    })

    return { count: ids.length, undoToken }
  }

  undo(undoToken: string): void {
    const entry = this.undoStore.get(undoToken)
    if (!entry) return
    this.undoStore.delete(undoToken)
    if (this.deps.now() > entry.expiresAt) return
    this.setReadState(entry.ids, false)
  }

  star(id: number, starred: boolean): void {
    this.deps.db.prepare('UPDATE articles SET is_starred = ? WHERE id = ?').run(starred ? 1 : 0, id)
  }

  async fetchFullText(id: number): Promise<Article> {
    const row = this.deps.db.prepare(ARTICLE_FULL_SELECT).get(id) as unknown as ArticleRow | undefined
    if (!row) {
      throw new VersoFailure('VALIDATION', '找不到这篇文章。', `article id=${id}`)
    }

    const extracted = await extractArticleFullText(this.deps, row.url, row.content_html)
    const nextCover = row.audio_url ? row.cover_url : coverAfterFullText(row.cover_url, row.content_html, extracted.contentHtml)
    // 正文变了，旧译文只能覆盖一部分：已翻译过的文章标为「部分已译」
    tx(this.deps.db, () => {
      this.deps.db
        .prepare(
          `UPDATE articles SET content_html = '', is_full_text = 1, word_count = ?, cover_url = ?,
             translation_state = CASE WHEN translation_state = 'none' THEN 'none' ELSE 'partial' END
           WHERE id = ?`
        )
        .run(extracted.wordCount, nextCover, id)
      this.deps.db
        .prepare('INSERT OR REPLACE INTO article_bodies (article_id, content_html) VALUES (?, ?)')
        .run(id, extracted.contentHtml)
    })

    return this.get(id)
  }

  getCounts(): Counts {
    const feeds = this.deps.db
      .prepare('SELECT id, folder_id FROM feeds')
      .all() as Array<{ id: number; folder_id: number | null }>
    const folders = this.deps.db
      .prepare('SELECT id FROM folders')
      .all() as Array<{ id: number }>

    const unreadRows = this.deps.db
      .prepare('SELECT feed_id, COUNT(*) AS cnt FROM articles WHERE is_read = 0 GROUP BY feed_id')
      .all() as Array<{ feed_id: number; cnt: number }>

    const unreadMap = new Map<number, number>()
    for (const r of unreadRows) {
      unreadMap.set(r.feed_id, r.cnt)
    }

    const byFeed: Record<number, number> = {}
    const byFolder: Record<number, number> = {}
    for (const folder of folders) {
      byFolder[folder.id] = 0
    }

    let totalUnread = 0
    for (const feed of feeds) {
      const cnt = unreadMap.get(feed.id) ?? 0
      byFeed[feed.id] = cnt
      totalUnread += cnt
      if (feed.folder_id !== null) {
        byFolder[feed.folder_id] = (byFolder[feed.folder_id] ?? 0) + cnt
      }
    }

    const starredRow = this.deps.db
      .prepare('SELECT COUNT(*) AS cnt FROM articles WHERE is_starred = 1')
      .get() as { cnt: number }

    return {
      unread: totalUnread,
      starred: starredRow.cnt,
      byFeed,
      byFolder
    }
  }
}
