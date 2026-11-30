import { readFile, writeFile } from 'node:fs/promises'
import { XMLParser } from 'fast-xml-parser'
import { VersoFailure } from '@shared/errors'
import type { MainDeps } from '../../deps'
import { normalizeHttpUrl, resolveAbsoluteUrl } from './http'
import type { FeedRow, FolderRow } from './types'

export interface OpmlFeedEntry {
  folderName: string | null
  title: string
  feedUrl: string
  siteUrl: string | null
}

type RawOutlineNode = Record<string, unknown>

const opmlParser = new XMLParser({
  ignoreAttributes: false,
  attributeNamePrefix: '@_',
  parseAttributeValue: false,
  trimValues: true
})

function getAttr(node: RawOutlineNode, targetName: string): string | null {
  const direct = node[`@_${targetName}`]
  if (typeof direct === 'string' && direct.trim()) return direct.trim()
  const lower = `@_${targetName.toLowerCase()}`
  for (const [key, val] of Object.entries(node)) {
    if (key.toLowerCase() === lower && typeof val === 'string' && val.trim()) {
      return val.trim()
    }
  }
  return null
}

function asOutlineArray(raw: unknown): RawOutlineNode[] {
  if (!raw) return []
  if (Array.isArray(raw)) {
    return raw.filter((item): item is RawOutlineNode => Boolean(item) && typeof item === 'object')
  }
  if (typeof raw === 'object') {
    return [raw as RawOutlineNode]
  }
  return []
}

function collectOutlines(nodes: RawOutlineNode[], currentFolder: string | null, out: OpmlFeedEntry[]): void {
  for (const node of nodes) {
    const xmlUrl = getAttr(node, 'xmlUrl')
    const label = getAttr(node, 'title') ?? getAttr(node, 'text')
    const children = asOutlineArray(node['outline'])

    if (xmlUrl) {
      const htmlUrl = getAttr(node, 'htmlUrl')
      out.push({
        folderName: currentFolder,
        title: label ?? xmlUrl,
        feedUrl: xmlUrl,
        siteUrl: resolveAbsoluteUrl(htmlUrl, xmlUrl)
      })
      if (children.length > 0) {
        collectOutlines(children, currentFolder, out)
      }
      continue
    }

    if (children.length > 0) {
      // 仅保留一层文件夹结构
      const folderForChildren = currentFolder ?? label ?? null
      collectOutlines(children, folderForChildren, out)
    }
  }
}

export function parseOpmlXml(xml: string): OpmlFeedEntry[] {
  let doc: unknown
  try {
    doc = opmlParser.parse(xml)
  } catch (err) {
    const detail = err instanceof Error ? err.message : String(err)
    throw new VersoFailure('VALIDATION', 'OPML 文件格式无效，无法解析。', detail)
  }

  if (!doc || typeof doc !== 'object') {
    throw new VersoFailure('VALIDATION', 'OPML 文件格式无效，无法解析。')
  }

  const root = doc as Record<string, unknown>
  const opml = root['opml']
  if (!opml || typeof opml !== 'object') {
    throw new VersoFailure('VALIDATION', '不是有效的 OPML 文件。')
  }

  const body = (opml as Record<string, unknown>)['body']
  if (!body || typeof body !== 'object') {
    return []
  }

  const topOutlines = asOutlineArray((body as Record<string, unknown>)['outline'])
  const entries: OpmlFeedEntry[] = []
  collectOutlines(topOutlines, null, entries)
  return entries
}

function escapeXmlAttr(value: string): string {
  return value
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&apos;')
}

export function serializeOpmlXml(folders: FolderRow[], feeds: FeedRow[], nowMs: number): string {
  const lines: string[] = [
    '<?xml version="1.0" encoding="UTF-8"?>',
    '<opml version="2.0">',
    '  <head>',
    '    <title>Verso 订阅</title>',
    `    <dateCreated>${new Date(nowMs).toUTCString()}</dateCreated>`,
    '  </head>',
    '  <body>'
  ]

  const feedsByFolder = new Map<number | null, FeedRow[]>()
  for (const feed of feeds) {
    const list = feedsByFolder.get(feed.folder_id) ?? []
    list.push(feed)
    feedsByFolder.set(feed.folder_id, list)
  }

  const formatFeedOutline = (feed: FeedRow, indent: string): string => {
    const titleAttr = escapeXmlAttr(feed.title)
    const xmlUrlAttr = escapeXmlAttr(feed.feed_url)
    const htmlPart = feed.site_url ? ` htmlUrl="${escapeXmlAttr(feed.site_url)}"` : ''
    return `${indent}<outline type="rss" text="${titleAttr}" title="${titleAttr}" xmlUrl="${xmlUrlAttr}"${htmlPart} />`
  }

  for (const folder of folders) {
    const children = feedsByFolder.get(folder.id) ?? []
    if (children.length === 0) continue
    const folderAttr = escapeXmlAttr(folder.name)
    lines.push(`    <outline text="${folderAttr}" title="${folderAttr}">`)
    for (const feed of children) {
      lines.push(formatFeedOutline(feed, '      '))
    }
    lines.push('    </outline>')
  }

  const unfoldered = feedsByFolder.get(null) ?? []
  for (const feed of unfoldered) {
    lines.push(formatFeedOutline(feed, '    '))
  }

  lines.push('  </body>', '</opml>', '')
  return lines.join('\n')
}

export class OpmlService {
  private cancelled = false

  constructor(
    private readonly deps: MainDeps,
    private readonly triggerFullRefresh: () => void
  ) {}

  cancel(): void {
    this.cancelled = true
  }

  async importOpml(): Promise<{ feeds: number; folders: number; skipped: number }> {
    const filePath = await this.deps.dialogs.openFile([{ name: 'OPML', extensions: ['opml', 'xml'] }])
    if (!filePath) {
      return { feeds: 0, folders: 0, skipped: 0 }
    }

    let xml: string
    try {
      xml = await readFile(filePath, 'utf-8')
    } catch (err) {
      const detail = err instanceof Error ? err.message : String(err)
      throw new VersoFailure('INTERNAL', '无法读取所选的 OPML 文件。', detail)
    }

    const entries = parseOpmlXml(xml)
    this.cancelled = false

    const total = entries.length
    let addedFeeds = 0
    let addedFolders = 0
    let skipped = 0
    let done = 0

    const folderCache = new Map<string, number>()
    const existingFolders = this.deps.db.prepare('SELECT id, name FROM folders').all() as Array<{ id: number; name: string }>
    for (const row of existingFolders) {
      folderCache.set(row.name, row.id)
    }

    const ensureFolder = (name: string | null): number | null => {
      if (!name) return null
      const trimmed = name.trim()
      if (!trimmed) return null
      const cached = folderCache.get(trimmed)
      if (cached !== undefined) return cached

      const nextOrderRow = this.deps.db
        .prepare('SELECT COALESCE(MAX(sort_order), -1) + 1 AS next FROM folders')
        .get() as { next: number }
      const res = this.deps.db
        .prepare('INSERT INTO folders (name, sort_order) VALUES (?, ?)')
        .run(trimmed, nextOrderRow.next)
      const folderId = Number(res.lastInsertRowid)
      folderCache.set(trimmed, folderId)
      addedFolders++
      return folderId
    }

    const existingFeedStmt = this.deps.db.prepare('SELECT id FROM feeds WHERE feed_url = ?')
    const nextFeedOrderStmt = this.deps.db.prepare('SELECT COALESCE(MAX(sort_order), -1) + 1 AS next FROM feeds')
    const insertFeedStmt = this.deps.db.prepare(
      `INSERT INTO feeds (folder_id, title, feed_url, site_url, always_full_text, sort_order, created_at)
       VALUES (?, ?, ?, ?, 0, ?, ?)`
    )

    for (const entry of entries) {
      if (this.cancelled) break

      let normalizedUrl: string
      try {
        normalizedUrl = normalizeHttpUrl(entry.feedUrl)
      } catch {
        skipped++
        done++
        this.deps.emit('opml:progress', { done, total })
        await Promise.resolve()
        continue
      }

      const exists = existingFeedStmt.get(normalizedUrl) as { id: number } | undefined
      if (exists) {
        skipped++
      } else {
        const folderId = ensureFolder(entry.folderName)
        const nextOrder = (nextFeedOrderStmt.get() as { next: number }).next
        insertFeedStmt.run(
          folderId,
          entry.title.trim() || normalizedUrl,
          normalizedUrl,
          entry.siteUrl,
          nextOrder,
          this.deps.now()
        )
        addedFeeds++
      }

      done++
      this.deps.emit('opml:progress', { done, total })
      await Promise.resolve()
    }

    if (addedFeeds > 0) {
      this.triggerFullRefresh()
    }

    return { feeds: addedFeeds, folders: addedFolders, skipped }
  }

  async exportOpml(): Promise<{ path: string }> {
    const filePath = await this.deps.dialogs.saveFile('Verso 订阅.opml')
    if (!filePath) {
      throw new VersoFailure('CANCELLED', '已取消导出。')
    }

    const folders = this.deps.db
      .prepare('SELECT id, name, sort_order FROM folders ORDER BY sort_order ASC, id ASC')
      .all() as unknown as FolderRow[]
    const feeds = this.deps.db
      .prepare('SELECT * FROM feeds ORDER BY sort_order ASC, id ASC')
      .all() as unknown as FeedRow[]

    const xml = serializeOpmlXml(folders, feeds, this.deps.now())
    try {
      await writeFile(filePath, xml, 'utf-8')
    } catch (err) {
      const detail = err instanceof Error ? err.message : String(err)
      throw new VersoFailure('INTERNAL', '保存 OPML 文件失败。', detail)
    }

    return { path: filePath }
  }
}
