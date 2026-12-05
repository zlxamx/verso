import { describe, expect, it } from 'vitest'
import { SettingsService } from '../../src/main/services/settings'
import { TranslationService } from '../../src/main/services/translation/translator'
import { fakeSecrets, makeDeps, type TestDeps } from '../helpers'
import { createDeepSeekMock, type DeepSeekMock } from '../mocks/deepseek'

const ARTICLE = [
  '<p>First paragraph with a <a href="https://example.com/x">link</a> and <strong>bold</strong>.</p>',
  '<p>Second paragraph of the article.</p>',
  '<h2>A section heading</h2>',
  '<p>Third paragraph of the article.</p>',
  '<pre><code>const x = 1</code></pre>',
  '<p>Fourth paragraph of the article.</p>',
  '<p>这一段是中文，不需要翻译。</p>'
].join('')

interface Ctx {
  deps: TestDeps
  settings: SettingsService
  t: TranslationService
  ds: DeepSeekMock
  articleId: number
}

function setup(opts: { key?: boolean; batchMaxItems?: number; html?: string; concurrency?: number } = {}): Ctx {
  const ds = createDeepSeekMock()
  const deps = makeDeps({ fetch: ds.fetch })
  const settings = new SettingsService(deps.db, fakeSecrets)
  if (opts.key !== false) settings.setApiKey('sk-test-key-0000')
  deps.db.prepare("INSERT INTO feeds (id, title, feed_url, created_at) VALUES (1, 'Feed', 'https://f.test/rss', 0)").run()
  deps.db
    .prepare("INSERT INTO articles (id, feed_id, guid, title, content_html, published_at, fetched_at) VALUES (1, 1, 'g1', 'Positional Embeddings', ?, 0, 0)")
    .run(opts.html ?? ARTICLE)
  const t = new TranslationService(deps, settings, {
    sleep: async () => {},
    batchMaxItems: opts.batchMaxItems ?? 2,
    // 默认串行，保证 mock 队列按顺序消耗；并发另有专门测试
    concurrency: opts.concurrency ?? 1,
    requestTimeoutMs: 30
  })
  return { deps, settings, t, ds, articleId: 1 }
}

const statuses = (c: Ctx): string[] =>
  c.deps.events.filter((e) => e.channel === 'translation:status').map((e) => (e.payload as { status: string }).status)

describe('翻译：正常流程', () => {
  it('未翻译时：5 段可译、2 段跳过、状态 none', () => {
    const c = setup()
    const v = c.t.get(1)
    expect(v.counts).toEqual({ total: 5, done: 0, failed: 0 })
    expect(v.status).toBe('none')
    expect(Object.values(v.blocks).filter((b) => b.status === 'skipped')).toHaveLength(2)
  })

  it('翻完整篇：分批请求、逐段事件、保留链接和加粗、写入标题和用量（AC-M2-07/08/19）', async () => {
    const c = setup()
    c.t.start(1, 'continue')
    await c.t.idle()

    const v = c.t.get(1)
    expect(v.status).toBe('done')
    expect(v.counts).toEqual({ total: 5, done: 5, failed: 0 })
    expect(v.blocks['b0']!.html).toBe('译:First paragraph with a <a href="https://example.com/x">link</a> and <strong>bold</strong>.')
    expect(v.titleZh).toBe('译:Positional Embeddings')
    // 标题 + 5 段，每批最多 2 项 → 3 次请求；代码块和中文段不发
    expect(c.ds.calls).toEqual([['t', 'b0'], ['b1', 'b2'], ['b3', 'b5']])
    expect(c.deps.events.filter((e) => e.channel === 'translation:block')).toHaveLength(5)
    expect(statuses(c)[0]).toBe('running')
    expect(statuses(c).at(-1)).toBe('done')

    const row = c.deps.db.prepare('SELECT translation_state, title_zh FROM articles WHERE id = 1').get() as { translation_state: string }
    expect(row.translation_state).toBe('done')
    expect(c.t.usageMonth()).toMatchObject({ articles: 1, inputTokens: 300, outputTokens: 150 })
    // 默认单价 2 / 8 元每百万 tokens
    expect(c.t.usageMonth().estimatedCost).toBeCloseTo(0.0018)
  })

  it('翻过的文章再打开不再请求（AC-M2-14）', async () => {
    const c = setup()
    c.t.start(1, 'continue')
    await c.t.idle()
    const n = c.ds.calls.length
    c.t.start(1, 'continue')
    await c.t.idle()
    expect(c.ds.calls.length).toBe(n)
    expect(c.t.get(1).status).toBe('done')
  })

  it('请求头带 Key，但事件和视图里都没有 Key（AC-M2-20）', async () => {
    const c = setup()
    c.t.start(1, 'continue')
    await c.t.idle()
    expect(c.ds.authHeaders[0]).toBe('Bearer sk-test-key-0000')
    expect(JSON.stringify(c.deps.events)).not.toContain('sk-test')
    expect(JSON.stringify(c.t.get(1))).not.toContain('sk-test')
  })

  it('兼容 ```json 围栏', async () => {
    const c = setup()
    c.ds.fallback = 'fence'
    c.t.start(1, 'continue')
    await c.t.idle()
    expect(c.t.get(1).status).toBe('done')
  })

  it('用量：填了单价才算费用', async () => {
    const c = setup()
    c.t.start(1, 'continue')
    await c.t.idle()
    c.settings.update({ price: { inputPerM: 2, outputPerM: 8 } })
    expect(c.t.usageMonth().estimatedCost).toBe(0)
    expect(c.t.usageMonth().inputTokens).toBe(300)
  })
})

describe('翻译：停止与续翻（AC-M2-09/10）', () => {
  it('停止后保留已完成的段落，继续翻译只发剩下的', async () => {
    const c = setup()
    c.ds.queue = ['ok', 'hang']
    c.t.start(1, 'continue')
    await new Promise((r) => setTimeout(r, 5))
    c.t.stop(1)
    await c.t.idle()

    let v = c.t.get(1)
    expect(v.status).toBe('partial')
    expect(v.counts.done).toBe(1)
    expect(c.t.estimate(1).remainingBlocks).toBe(4)

    c.ds.calls = []
    c.t.start(1, 'continue')
    await c.t.idle()
    v = c.t.get(1)
    expect(v.status).toBe('done')
    expect(c.ds.calls.flat()).toEqual(['b1', 'b2', 'b3', 'b5'])
  })

  it('同时最多 2 批在途', async () => {
    const c = setup({ concurrency: 2 })
    let inFlight = 0
    let peak = 0
    const inner = c.ds.fetch
    c.deps.fetch = (async (input: string | URL | Request, init?: RequestInit) => {
      inFlight++
      peak = Math.max(peak, inFlight)
      await new Promise((r) => setTimeout(r, 5))
      try {
        return await inner(input, init)
      } finally {
        inFlight--
      }
    }) as typeof fetch
    c.t.start(1, 'continue')
    await c.t.idle()
    expect(peak).toBe(2)
    expect(c.t.get(1).status).toBe('done')
  })

  it('翻译另一篇时，前一篇自动停止', async () => {
    const c = setup()
    c.deps.db.prepare("INSERT INTO articles (id, feed_id, guid, title, content_html, published_at, fetched_at) VALUES (2, 1, 'g2', 'Other', '<p>Another article body.</p>', 0, 0)").run()
    c.ds.queue = ['hang']
    c.t.start(1, 'continue')
    c.t.start(2, 'continue')
    await c.t.idle()
    expect(c.t.get(2).status).toBe('done')
    expect(c.t.get(1).status).toBe('none')
  })
})

describe('翻译：失败与重试（AC-M2-11/12/13）', () => {
  it('没有 Key：立即报 NO_KEY，不发请求（AC-M2-04）', () => {
    const c = setup({ key: false })
    expect(() => c.t.start(1, 'continue')).toThrow(expect.objectContaining({ code: 'NO_KEY' }))
    expect(c.ds.calls).toHaveLength(0)
  })

  it('一批超时：自动重试 2 次后标为失败，其他批正常，整体为 done_with_failures', async () => {
    const c = setup()
    c.ds.queue = ['ok', 'hang', 'hang', 'hang']
    c.t.start(1, 'continue')
    await c.t.idle()
    const v = c.t.get(1)
    expect(v.status).toBe('done_with_failures')
    expect(v.counts).toEqual({ total: 5, done: 3, failed: 2 })
    expect(v.blocks['b1']).toMatchObject({ status: 'failed', error: { code: 'TIMEOUT', message: '请求超时' } })

    c.t.start(1, 'retry_failed')
    await c.t.idle()
    expect(c.t.get(1).status).toBe('done')
  })

  it('单段重试', async () => {
    const c = setup()
    c.ds.queue = ['ok', 500, 500, 500]
    c.t.start(1, 'continue')
    await c.t.idle()
    expect(c.t.get(1).blocks['b2']!.status).toBe('failed')
    c.ds.calls = []
    c.t.retryBlock(1, 'b2')
    await c.t.idle()
    expect(c.ds.calls).toEqual([['b2']])
    expect(c.t.get(1).blocks['b2']!.status).toBe('done')
  })

  it('429 退避重试后成功', async () => {
    const c = setup()
    c.ds.queue = [429, 429]
    c.t.start(1, 'continue')
    await c.t.idle()
    expect(c.t.get(1).status).toBe('done')
  })

  it('401：整篇停止，发出 fatal，不再请求后续批次', async () => {
    const c = setup()
    c.ds.queue = [401]
    c.ds.fallback = 'hang'
    c.t.start(1, 'continue')
    await c.t.idle()
    const fatal = c.deps.events.find((e) => e.channel === 'translation:fatal')
    expect(fatal?.payload).toMatchObject({ articleId: 1, error: { code: 'AUTH' } })
    expect(c.t.get(1).status).not.toBe('running')
  })

  it('402：停止并保留已翻好的段落', async () => {
    const c = setup({ batchMaxItems: 2 })
    // 并发 2：第一批成功，第二批 402
    c.ds.queue = ['ok', 402]
    c.t.start(1, 'continue')
    await c.t.idle()
    const fatal = c.deps.events.find((e) => e.channel === 'translation:fatal')
    expect(fatal?.payload).toMatchObject({ error: { code: 'BALANCE' } })
    expect(c.t.get(1).counts.done).toBe(1)
  })

  it('模型漏掉某段：只补发那一段一次', async () => {
    const c = setup()
    c.ds.queue = [{ drop: ['b0'] }]
    c.t.start(1, 'continue')
    await c.t.idle()
    expect(c.ds.calls[1]).toEqual(['b0'])
    expect(c.t.get(1).status).toBe('done')
  })

  it('补发后还漏：标为失败', async () => {
    const c = setup()
    c.ds.queue = [{ drop: ['b0'] }, { drop: ['b0'] }]
    c.t.start(1, 'continue')
    await c.t.idle()
    expect(c.t.get(1).blocks['b0']!.status).toBe('failed')
  })

  it('返回不是 JSON：重试，重试用完标为失败，页面数据仍完整', async () => {
    const c = setup()
    c.ds.queue = ['badjson', 'badjson', 'badjson']
    c.t.start(1, 'continue')
    await c.t.idle()
    const v = c.t.get(1)
    expect(v.blocks['b0']!.status).toBe('failed')
    expect(v.segmentedHtml).toContain('data-block-id="b0"')
  })

  it('标签被弄乱：退回纯文本，不丢内容', async () => {
    const c = setup()
    c.ds.queue = [{ mangle: ['b0'] }]
    c.t.start(1, 'continue')
    await c.t.idle()
    const html = c.t.get(1).blocks['b0']!.html!
    expect(html).not.toContain('<div')
    expect(html).toContain('First paragraph with a link and bold.')
  })
})

describe('翻译：重新翻译、清除、估算', () => {
  it('重新翻译会清掉旧译文再翻（AC-M2-16）', async () => {
    const c = setup()
    c.t.start(1, 'continue')
    await c.t.idle()
    c.ds.calls = []
    c.t.start(1, 'retranslate')
    await c.t.idle()
    expect(c.ds.calls.flat()).toContain('t')
    expect(c.ds.calls.flat()).toHaveLength(6)
  })

  it('清除译文后回到未翻译', async () => {
    const c = setup()
    c.t.start(1, 'continue')
    await c.t.idle()
    c.t.clear(1)
    const v = c.t.get(1)
    expect(v.status).toBe('none')
    expect(v.titleZh).toBeNull()
  })

  it('估算：只算剩余段落；超长文章需要确认（AC-M2-18）', async () => {
    const c = setup()
    const e = c.t.estimate(1)
    expect(e.remainingBlocks).toBe(5)
    expect(e.inputTokens).toBeGreaterThan(0)
    expect(e.needsConfirm).toBe(false)

    const long = '<p>' + 'word '.repeat(16000) + '</p>'
    const c2 = setup({ html: long })
    expect(c2.t.estimate(1).needsConfirm).toBe(true)
  })

  it('全中文文章没有可译段落（AC-M2-17）', () => {
    const c = setup({ html: '<p>全部都是中文内容的一篇文章。</p>' })
    expect(c.t.get(1).counts.total).toBe(0)
    expect(c.t.estimate(1).remainingBlocks).toBe(0)
  })
})

describe('设置页：测试连接与模型列表（AC-M2-02/03）', () => {
  it('测试连接成功返回模型名；401 报 AUTH', async () => {
    const c = setup()
    await expect(c.t.testConnection()).resolves.toMatchObject({ model: 'deepseek-flash' })
    c.ds.queue = [401]
    await expect(c.t.testConnection()).rejects.toMatchObject({ code: 'AUTH' })
  })

  it('模型列表', async () => {
    const c = setup()
    await expect(c.t.listModels()).resolves.toEqual(['deepseek-chat', 'deepseek-reasoner'])
  })
})

describe('翻译：SSE 流式即时上屏与视口优先排期', () => {
  it('SSE 流式响应：同一批未结束前已完成段落立即落库并推送 translation:block，中途停止保留已流出段落', async () => {
    const c = setup({ batchMaxItems: 5 })
    let releaseRest: () => void = () => {}
    const restGate = new Promise<void>((r) => (releaseRest = r))
    const enc = new TextEncoder()

    c.deps.fetch = (async (_input: string | URL | Request, init?: RequestInit) => {
      const signal = init?.signal
      const stream = new ReadableStream<Uint8Array>({
        async start(controller) {
          controller.enqueue(
            enc.encode('data: {"choices":[{"delta":{"content":"{\\"translations\\":[{\\"id\\":\\"t\\",\\"text\\":\\"译:标题\\"},"}}]}\n\n')
          )
          controller.enqueue(
            enc.encode('data: {"choices":[{"delta":{"content":"{\\"id\\":\\"b0\\",\\"text\\":\\"译:第一段\\"},"}}]}\n\n')
          )
          await restGate
          if (signal?.aborted) {
            controller.error(new DOMException('aborted', 'AbortError'))
            return
          }
          controller.enqueue(
            enc.encode('data: {"choices":[{"delta":{"content":"{\\"id\\":\\"b1\\",\\"text\\":\\"译:第二段\\"}]}"}}],"usage":{"prompt_tokens":80,"completion_tokens":40}}\n\n')
          )
          controller.enqueue(enc.encode('data: [DONE]\n\n'))
          controller.close()
        }
      })
      return new Response(stream, {
        status: 200,
        headers: { 'Content-Type': 'text/event-stream' }
      })
    }) as typeof fetch

    c.t.start(1, 'continue')
    await new Promise((r) => setTimeout(r, 10))

    // 流还没结束（卡在 restGate），b0 已经实时写入并发出事件
    const midBlocks = c.deps.events.filter((e) => e.channel === 'translation:block')
    expect(midBlocks).toHaveLength(1)
    expect(c.t.get(1).blocks['b0']?.html).toBe('译:第一段')
    expect(c.t.get(1).titleZh).toBe('译:标题')

    // 中途停止：已流出的 b0 仍保留在数据库
    c.t.stop(1)
    releaseRest()
    await c.t.idle()

    const afterStop = c.t.get(1)
    expect(afterStop.status).toBe('partial')
    expect(afterStop.counts.done).toBe(1)
    expect(afterStop.blocks['b0']?.status).toBe('done')
  })

  it('传入 priorityBlockIds 时优先翻译视口内段落', async () => {
    const c = setup({ batchMaxItems: 2 })
    c.t.start(1, 'continue', ['b3', 'b5'])
    await c.t.idle()
    // 标题 t + 视口优先的 b3、b5 排在最前，其余 b0、b1、b2 随后
    expect(c.ds.calls.flat()).toEqual(['t', 'b3', 'b5', 'b0', 'b1', 'b2'])
    expect(c.t.get(1).status).toBe('done')
  })
})
