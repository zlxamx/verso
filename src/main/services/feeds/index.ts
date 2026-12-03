import type { AddFeedInput, Feed, FeedPatch, Folder, VersoError } from '@shared/api'
import { VersoFailure } from '@shared/errors'
import { tx } from '../../db/client'
import type { HandlersFor, MainDeps } from '../../deps'
import { ArticleService } from './articles'
import { discoverFeeds } from './discover'
import { normalizeHttpUrl } from './http'
import { OpmlService } from './opml'
import { fetchAndStoreFeed, startRefreshPool } from './refresh'
import type { FeedRow, FolderRow } from './types'

function parseLastError(raw: string | null): VersoError | null {
  if (!raw) return null
  try {
    const parsed = JSON.parse(raw) as unknown
    if (
      parsed &&
      typeof parsed === 'object' &&
      typeof (parsed as { code?: unknown }).code === 'string' &&
      typeof (parsed as { message?: unknown }).message === 'string'
    ) {
      return parsed as VersoError
    }
  } catch {
    // 忽略损坏的错误 JSON
  }
  return null
}

function mapFeed(row: FeedRow, unread: number): Feed {
  return {
    id: row.id,
    folderId: row.folder_id,
    title: row.title,
    feedUrl: row.feed_url,
    siteUrl: row.site_url,
    iconUrl: row.icon_url,
    alwaysFullText: row.always_full_text === 1,
    lastFetchedAt: row.last_fetched_at,
    lastError: parseLastError(row.last_error),
    unread
  }
}

export function createFeedHandlers(deps: MainDeps): HandlersFor<'feeds' | 'folders' | 'articles' | 'counts' | 'opml'> {
  const articles = new ArticleService(deps)

  const getUnreadByFeed = (): Map<number, number> => {
    const rows = deps.db
      .prepare('SELECT feed_id, COUNT(*) AS cnt FROM articles WHERE is_read = 0 GROUP BY feed_id')
      .all() as Array<{ feed_id: number; cnt: number }>
    const map = new Map<number, number>()
    for (const r of rows) {
      map.set(r.feed_id, r.cnt)
    }
    return map
  }

  const getFeedById = (id: number): Feed => {
    const row = deps.db.prepare('SELECT * FROM feeds WHERE id = ?').get(id) as unknown as FeedRow | undefined
    if (!row) {
      throw new VersoFailure('VALIDATION', '找不到这个订阅源。', `feed id=${id}`)
    }
    const unreadRow = deps.db
      .prepare('SELECT COUNT(*) AS cnt FROM articles WHERE feed_id = ? AND is_read = 0')
      .get(id) as { cnt: number }
    return mapFeed(row, unreadRow.cnt)
  }

  const getFolderById = (id: number): Folder => {
    const row = deps.db
      .prepare('SELECT id, name, sort_order FROM folders WHERE id = ?')
      .get(id) as unknown as FolderRow | undefined
    if (!row) {
      throw new VersoFailure('VALIDATION', '找不到这个文件夹。', `folder id=${id}`)
    }
    const unreadRow = deps.db
      .prepare(
        `SELECT COUNT(*) AS cnt
         FROM articles a
         JOIN feeds f ON f.id = a.feed_id
         WHERE f.folder_id = ? AND a.is_read = 0`
      )
      .get(id) as { cnt: number }
    return {
      id: row.id,
      name: row.name,
      sortOrder: row.sort_order,
      unread: unreadRow.cnt
    }
  }

  const refreshFeeds = (target?: number | number[]): void => {
    let rows: FeedRow[]
    if (target !== undefined) {
      const ids = Array.isArray(target) ? target : [target]
      rows = []
      for (const id of ids) {
        const row = deps.db.prepare('SELECT * FROM feeds WHERE id = ?').get(id) as unknown as FeedRow | undefined
        if (!row) {
          throw new VersoFailure('VALIDATION', '找不到这个订阅源。', `feed id=${id}`)
        }
        rows.push(row)
      }
    } else {
      rows = deps.db
        .prepare('SELECT * FROM feeds ORDER BY sort_order ASC, id ASC')
        .all() as unknown as FeedRow[]
    }
    startRefreshPool(deps, rows)
  }

  const opml = new OpmlService(deps, () => refreshFeeds())

  return {
    'feeds.list': () => {
      const folderRows = deps.db
        .prepare('SELECT id, name, sort_order FROM folders ORDER BY sort_order ASC, id ASC')
        .all() as unknown as FolderRow[]
      const feedRows = deps.db
        .prepare('SELECT * FROM feeds ORDER BY sort_order ASC, id ASC')
        .all() as unknown as FeedRow[]
      const unreadMap = getUnreadByFeed()

      const folderUnread = new Map<number, number>()
      const feeds: Feed[] = feedRows.map((row) => {
        const unread = unreadMap.get(row.id) ?? 0
        if (row.folder_id !== null) {
          folderUnread.set(row.folder_id, (folderUnread.get(row.folder_id) ?? 0) + unread)
        }
        return mapFeed(row, unread)
      })

      const folders: Folder[] = folderRows.map((row) => ({
        id: row.id,
        name: row.name,
        sortOrder: row.sort_order,
        unread: folderUnread.get(row.id) ?? 0
      }))

      return { folders, feeds }
    },

    'feeds.discover': (url) => discoverFeeds(deps, url),

    'feeds.add': async (input: AddFeedInput) => {
      const feedUrl = normalizeHttpUrl(input.feedUrl)
      const existing = deps.db.prepare('SELECT id FROM feeds WHERE feed_url = ?').get(feedUrl) as { id: number } | undefined
      if (existing) {
        throw new VersoFailure('DUPLICATE', '你已经订阅了这个源。', `feedId=${existing.id}`)
      }

      if (input.folderId !== null) {
        const folder = deps.db.prepare('SELECT id FROM folders WHERE id = ?').get(input.folderId) as { id: number } | undefined
        if (!folder) {
          throw new VersoFailure('VALIDATION', '所选文件夹不存在。', `folderId=${input.folderId}`)
        }
      }

      const title = input.title.trim() || new URL(feedUrl).hostname
      const nextOrderRow = deps.db
        .prepare('SELECT COALESCE(MAX(sort_order), -1) + 1 AS next FROM feeds')
        .get() as { next: number }

      const insertRes = deps.db
        .prepare(
          `INSERT INTO feeds (folder_id, title, feed_url, always_full_text, sort_order, created_at)
           VALUES (?, ?, ?, ?, ?, ?)`
        )
        .run(input.folderId, title, feedUrl, input.alwaysFullText ? 1 : 0, nextOrderRow.next, deps.now())

      const feedId = Number(insertRes.lastInsertRowid)
      const insertedRow = deps.db.prepare('SELECT * FROM feeds WHERE id = ?').get(feedId) as unknown as FeedRow
      await fetchAndStoreFeed(deps, insertedRow)

      return getFeedById(feedId)
    },

    'feeds.update': (id: number, patch: FeedPatch) => {
      const existing = deps.db.prepare('SELECT * FROM feeds WHERE id = ?').get(id) as unknown as FeedRow | undefined
      if (!existing) {
        throw new VersoFailure('VALIDATION', '找不到这个订阅源。', `feed id=${id}`)
      }

      let nextTitle = existing.title
      if (patch.title !== undefined) {
        const trimmed = patch.title.trim()
        if (!trimmed) {
          throw new VersoFailure('VALIDATION', '订阅名称不能为空。')
        }
        nextTitle = trimmed
      }

      let nextFolderId = existing.folder_id
      if (patch.folderId !== undefined) {
        if (patch.folderId !== null) {
          const folder = deps.db.prepare('SELECT id FROM folders WHERE id = ?').get(patch.folderId) as { id: number } | undefined
          if (!folder) {
            throw new VersoFailure('VALIDATION', '所选文件夹不存在。', `folderId=${patch.folderId}`)
          }
        }
        nextFolderId = patch.folderId
      }

      const nextAlwaysFullText =
        patch.alwaysFullText !== undefined ? (patch.alwaysFullText ? 1 : 0) : existing.always_full_text

      deps.db
        .prepare('UPDATE feeds SET title = ?, folder_id = ?, always_full_text = ? WHERE id = ?')
        .run(nextTitle, nextFolderId, nextAlwaysFullText, id)

      return getFeedById(id)
    },

    'feeds.remove': (id: number) => {
      deps.db.prepare('DELETE FROM feeds WHERE id = ?').run(id)
    },

    'feeds.refresh': (target?: number | number[]) => {
      refreshFeeds(target)
    },

    'folders.create': (name: string) => {
      const trimmed = name.trim()
      if (!trimmed) {
        throw new VersoFailure('VALIDATION', '文件夹名称不能为空。')
      }
      const dup = deps.db.prepare('SELECT id FROM folders WHERE name = ?').get(trimmed) as { id: number } | undefined
      if (dup) {
        throw new VersoFailure('DUPLICATE', '已经有同名的文件夹了。')
      }
      const nextOrderRow = deps.db
        .prepare('SELECT COALESCE(MAX(sort_order), -1) + 1 AS next FROM folders')
        .get() as { next: number }
      const res = deps.db
        .prepare('INSERT INTO folders (name, sort_order) VALUES (?, ?)')
        .run(trimmed, nextOrderRow.next)
      return getFolderById(Number(res.lastInsertRowid))
    },

    'folders.rename': (id: number, name: string) => {
      const trimmed = name.trim()
      if (!trimmed) {
        throw new VersoFailure('VALIDATION', '文件夹名称不能为空。')
      }
      const existing = deps.db.prepare('SELECT id FROM folders WHERE id = ?').get(id) as { id: number } | undefined
      if (!existing) {
        throw new VersoFailure('VALIDATION', '找不到这个文件夹。', `folder id=${id}`)
      }
      const dup = deps.db
        .prepare('SELECT id FROM folders WHERE name = ? AND id != ?')
        .get(trimmed, id) as { id: number } | undefined
      if (dup) {
        throw new VersoFailure('DUPLICATE', '已经有同名的文件夹了。')
      }
      deps.db.prepare('UPDATE folders SET name = ? WHERE id = ?').run(trimmed, id)
      return getFolderById(id)
    },

    'folders.remove': (id: number) => {
      deps.db.prepare('DELETE FROM folders WHERE id = ?').run(id)
    },

    'folders.reorder': (ids: number[]) => {
      tx(deps.db, () => {
        const stmt = deps.db.prepare('UPDATE folders SET sort_order = ? WHERE id = ?')
        ids.forEach((folderId, index) => {
          stmt.run(index, folderId)
        })
      })
    },

    'articles.list': (q) => articles.list(q),
    'articles.get': (id) => articles.get(id),
    'articles.markRead': (ids, read) => articles.markRead(ids, read),
    'articles.markAllRead': (scope) => articles.markAllRead(scope),
    'articles.undo': (undoToken) => articles.undo(undoToken),
    'articles.star': (id, starred) => articles.star(id, starred),
    'articles.fetchFullText': (id) => articles.fetchFullText(id),
    'counts.get': () => articles.getCounts(),

    'opml.import': () => opml.importOpml(),
    'opml.cancel': () => opml.cancel(),
    'opml.export': () => opml.exportOpml()
  }
}
