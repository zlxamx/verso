// S1-02 的「Electron 版仍能正常读写」：用 Electron 版自己的 openDb（src/main/db/client.ts）打开原生版处理过的库副本，
// 走一遍 Electron 版的设置读写、订阅列表、文章分页、标已读/恢复。只允许 macos/.local/ 下的副本。
//   node Scripts/electron-open-check.mjs .local/s1-02.db
await import('./ts-hooks.mjs')
const path = process.argv[2]
if (!path || !path.includes('.local/')) { console.error('只允许 macos/.local/ 下的副本'); process.exit(2) }
const { openDb } = await import('../../src/main/db/client.ts')
const { SettingsService } = await import('../../src/main/services/settings.ts')
const { ArticleService } = await import('../../src/main/services/feeds/articles.ts')
const db = openDb(path)
const v = db.prepare('PRAGMA user_version').get().user_version
const secrets = { available: () => true, encrypt: (s) => s, decrypt: (s) => s }
const settings = new SettingsService(db, secrets)
const before = settings.get()
for (const [k, v] of Object.entries(before)) {
  if (k === 'apiKey') continue
  console.log(`setting ${k}=${k === 'price' ? [v.inputPerM, v.outputPerM, v.offPeakInputPerM, v.offPeakOutputPerM].map((x) => (x === null ? 'null' : String(x))).join('/') : String(v)}`)
}
settings.update({ reduceMotion: !before.reduceMotion })
settings.update({ reduceMotion: before.reduceMotion })
const deps = { db, now: () => Date.now(), emit: () => {}, fetch: async () => { throw new Error('offline') } }
const articles = new ArticleService(deps)
const page = articles.list({ scope: { type: 'all' }, unreadOnly: false, limit: 50 })
const page2 = page.nextCursor ? articles.list({ scope: { type: 'all' }, unreadOnly: false, cursor: page.nextCursor, limit: 50 }) : { items: [] }
const first = page.items[0]
if (first) { articles.markRead([first.id], !first.isRead); articles.markRead([first.id], first.isRead) }
const counts = articles.getCounts()
const integrity = db.prepare('PRAGMA integrity_check').get().integrity_check
console.log(`Electron 版 openDb：user_version=${v}，设置主题=${before.theme}，第一页 ${page.items.length} 篇 + 第二页 ${page2.items.length} 篇，未读 ${counts.unread}，星标 ${counts.starred}，integrity_check=${integrity}`)
db.close()
