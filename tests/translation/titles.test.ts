import { describe, expect, it } from 'vitest'
import { SettingsService } from '../../src/main/services/settings'
import { isMostlyChinese, TranslationService } from '../../src/main/services/translation/translator'
import { fakeSecrets, makeDeps } from '../helpers'
import { createDeepSeekMock } from '../mocks/deepseek'

function setup(titles: string[], opts: { key?: boolean } = {}) {
  const ds = createDeepSeekMock()
  const deps = makeDeps({ fetch: ds.fetch })
  const settings = new SettingsService(deps.db, fakeSecrets)
  if (opts.key !== false) settings.setApiKey('sk-test-key-0000')
  deps.db.prepare("INSERT INTO feeds (id, title, feed_url, created_at) VALUES (1, 'Feed', 'https://f.test/rss', 0)").run()
  const ins = deps.db.prepare("INSERT INTO articles (id, feed_id, guid, title, content_html, published_at, fetched_at) VALUES (?, 1, ?, ?, '', 0, 0)")
  titles.forEach((t, i) => ins.run(i + 1, `g${i + 1}`, t))
  const t = new TranslationService(deps, settings, { sleep: async () => {}, concurrency: 1, requestTimeoutMs: 30 })
  const titleZh = (id: number): string | null => (deps.db.prepare('SELECT title_zh FROM articles WHERE id = ?').get(id) as { title_zh: string | null }).title_zh
  return { ds, deps, t, titleZh }
}

describe('列表批量翻译标题', () => {
  it('一次请求翻多条，写入 title_zh 并返回；跳过中文、无标题、已有译文', async () => {
    const c = setup(['Hello World', '这是中文标题', '(无标题)', 'Already done', 'Rust 2026 roadmap'])
    c.deps.db.prepare("UPDATE articles SET title_zh = '已译' WHERE id = 4").run()
    const res = await c.t.translateTitles([1, 2, 3, 4, 5])
    expect(c.ds.calls).toEqual([['1', '5']])
    expect(res).toEqual({ 1: '译:Hello World', 5: '译:Rust 2026 roadmap' })
    expect(c.titleZh(1)).toBe('译:Hello World')
    expect(c.titleZh(2)).toBeNull()
    expect(c.titleZh(4)).toBe('已译')
    const usage = c.deps.db.prepare('SELECT article_id FROM usage_log').all() as Array<{ article_id: number | null }>
    expect(usage).toEqual([{ article_id: null }])
  })

  it('全是不需要翻的标题时不发请求', async () => {
    const c = setup(['中文标题'])
    expect(await c.t.translateTitles([1, 99])).toEqual({})
    expect(c.ds.calls).toHaveLength(0)
  })

  it('超过 30 条分多次请求', async () => {
    const c = setup(Array.from({ length: 45 }, (_, i) => `Title ${i}`))
    const res = await c.t.translateTitles(Array.from({ length: 45 }, (_, i) => i + 1))
    expect(c.ds.calls.map((x) => x.length)).toEqual([30, 15])
    expect(Object.keys(res)).toHaveLength(45)
  })

  it('可重试的错误会重试；模型漏掉的条目不写入', async () => {
    const c = setup(['One', 'Two'])
    c.ds.queue.push(429, { drop: ['2'] })
    const res = await c.t.translateTitles([1, 2])
    expect(c.ds.calls).toHaveLength(2)
    expect(res).toEqual({ 1: '译:One' })
    expect(c.titleZh(2)).toBeNull()
  })

  it('没有 API Key / Key 无效时抛错', async () => {
    await expect(setup(['One'], { key: false }).t.translateTitles([1])).rejects.toMatchObject({ code: 'NO_KEY' })
    const c = setup(['One'])
    c.ds.queue.push(401)
    await expect(c.t.translateTitles([1])).rejects.toMatchObject({ code: 'AUTH' })
  })

  it('同一批正在翻时重复请求直接跳过', async () => {
    const c = setup(['One'])
    const [a, b] = await Promise.all([c.t.translateTitles([1]), c.t.translateTitles([1])])
    expect(c.ds.calls).toHaveLength(1)
    expect({ ...a, ...b }).toEqual({ 1: '译:One' })
  })
})

describe('isMostlyChinese', () => {
  it.each([
    ['这是中文标题', true],
    ['GPT-5 发布了新的推理模型', true],
    ['How Rust handles 内存', false],
    ['Hello World', false],
    ['日本語のタイトル', false],
    ['', false]
  ])('%s → %s', (text, expected) => {
    expect(isMostlyChinese(text)).toBe(expected)
  })
})
