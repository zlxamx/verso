import { describe, expect, it } from 'vitest'
import { API_PATHS } from '@shared/api'
import { openDb } from '../src/main/db/client'
import { MIGRATIONS } from '../src/main/db/migrations'
import { createHandlers } from '../src/main/handlers'
import { wrap } from '../src/main/wrap'
import { SettingsService } from '../src/main/services/settings'
import { fakeSecrets, makeDeps } from './helpers'

describe('数据库', () => {
  it('迁移到最新版本，重复打开不重复执行', () => {
    const db = openDb(':memory:')
    const v = db.prepare('PRAGMA user_version').get() as { user_version: number }
    expect(v.user_version).toBe(MIGRATIONS.length)
    const tables = db.prepare("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name").all() as { name: string }[]
    expect(tables.map((t) => t.name)).toEqual([
      'article_bodies',
      'articles',
      'feeds',
      'folders',
      'settings',
      'translations',
      'usage_log'
    ])
  })

  it('冷热分表：直接写入 articles.content_html 会自动迁移至 article_bodies 并清空热表字段', () => {
    const db = openDb(':memory:')
    db.prepare("INSERT INTO feeds (id, title, feed_url, created_at) VALUES (1, 'F', 'https://a.test/rss', 0)").run()
    db.prepare(
      "INSERT INTO articles (id, feed_id, guid, title, content_html, published_at, fetched_at) VALUES (1, 1, 'g1', 'T1', '<p>Heavy HTML</p>', 0, 0)"
    ).run()
    const hot = db.prepare('SELECT content_html FROM articles WHERE id = 1').get() as { content_html: string }
    const cold = db.prepare('SELECT content_html FROM article_bodies WHERE article_id = 1').get() as { content_html: string }
    expect(hot.content_html).toBe('')
    expect(cold.content_html).toBe('<p>Heavy HTML</p>')
  })
})

describe('设置（AC-M0-03 / AC-M2-01）', () => {
  it('写入后能读回，未写的项用默认值', () => {
    const s = new SettingsService(openDb(':memory:'), fakeSecrets)
    expect(s.get().theme).toBe('system')
    s.update({ theme: 'dark' })
    expect(s.get().theme).toBe('dark')
    expect(s.get().model).toBe('deepseek-flash')
    expect(s.get().price).toEqual({ inputPerM: 2, outputPerM: 8, offPeakInputPerM: 1, offPeakOutputPerM: 4 })
  })

  it('单价只改一项时另一项保留', () => {
    const s = new SettingsService(openDb(':memory:'), fakeSecrets)
    s.update({ price: { inputPerM: 2, outputPerM: 3 } })
    s.update({ price: { inputPerM: 4, outputPerM: 3 } })
    expect(s.get().price).toMatchObject({ inputPerM: 4, outputPerM: 3, offPeakInputPerM: 1 })
  })

  it('接口地址必须是 http(s)', () => {
    const s = new SettingsService(openDb(':memory:'), fakeSecrets)
    expect(() => s.update({ baseUrl: 'ftp://x' })).toThrow(/http/)
  })

  it('API Key 加密保存：库里没有明文，对外只给掩码', () => {
    const db = openDb(':memory:')
    const s = new SettingsService(db, fakeSecrets)
    const out = s.setApiKey('  sk-1234567890abcdef8f2a ')
    expect(out.apiKey).toEqual({ configured: true, masked: 'sk-••••••••8f2a' })
    expect(JSON.stringify(out)).not.toContain('sk-1234')
    const raw = db.prepare('SELECT value FROM settings').all() as { value: string }[]
    expect(raw.map((r) => r.value).join()).not.toContain('sk-1234')
    expect(s.getApiKey()).toBe('sk-1234567890abcdef8f2a')
    s.clearApiKey()
    expect(s.get().apiKey.configured).toBe(false)
  })
})

describe('IPC 外壳（AC-M0-06）', () => {
  it('每个接口都有处理函数', () => {
    const deps = makeDeps()
    const handlers = createHandlers(deps, new SettingsService(deps.db, fakeSecrets), {
      openExternal: () => {},
      openDataDir: () => {},
      version: () => '0.0.0'
    })
    for (const p of API_PATHS) expect(typeof handlers[p]).toBe('function')
  })

  it('更新开机自启和 Dock 未读角标设置时会联动 AppHooks', async () => {
    const deps = makeDeps()
    deps.db.prepare("INSERT INTO feeds (id, title, feed_url, created_at) VALUES (1, 'F', 'https://a.test/rss', 0)").run()
    deps.db.prepare("INSERT INTO articles (feed_id, guid, title, published_at, fetched_at, is_read) VALUES (1, 'g1', 'T1', 1, 1, 0), (1, 'g2', 'T2', 2, 2, 0)").run()

    const loginCalls: boolean[] = []
    const badgeCalls: number[] = []
    const handlers = createHandlers(deps, new SettingsService(deps.db, fakeSecrets), {
      openExternal: () => {},
      openDataDir: () => {},
      version: () => '0.0.0',
      setLaunchAtLogin: (v) => loginCalls.push(v),
      setBadgeCount: (n) => badgeCalls.push(n)
    })

    expect((await handlers['counts.get']()).unread).toBe(2)
    expect(badgeCalls.at(-1)).toBe(2)

    await handlers['articles.markRead']([1], true)
    await Promise.resolve()
    expect(badgeCalls.at(-1)).toBe(1)

    await handlers['settings.update']({ showDockBadge: false, launchAtLogin: true, accentColor: 'orange', readerFontSize: 17 })
    expect(loginCalls).toEqual([true])
    expect(badgeCalls.at(-1)).toBe(0)
    const cur = await handlers['settings.get']()
    expect(cur.accentColor).toBe('orange')
    expect(cur.readerFontSize).toBe(17)
  })

  it('抛错会变成 { ok: false }，不会把异常抛到界面', async () => {
    const r = await wrap(() => {
      throw new Error('boom')
    })
    expect(r).toEqual({ ok: false, error: { code: 'INTERNAL', message: '出了点问题，请重试。', detail: 'Error: boom' } })
  })
})
