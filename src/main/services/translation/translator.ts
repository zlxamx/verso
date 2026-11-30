// 翻译调度：分批、并发、重试、停止/续翻、缓存、用量（docs/方案.md §4，docs/接口与验收.md §1.4 §2）

import type { BlockView, Estimate, MonthUsage, TranslateMode, TranslationCounts, TranslationStatus, TranslationView, VersoError } from '@shared/api'
import { VersoFailure, toVersoError } from '@shared/errors'
import type { MainDeps } from '../../deps'
import type { SettingsService } from '../settings'
import { chat, listModels, parseTranslations } from './deepseek'
import { buildMessages, estimateTokens, OUTPUT_RATIO, PER_BATCH_OVERHEAD, SYSTEM_TOKENS, type PromptItem } from './prompt'
import { restoreTranslation, segment, type SegBlock, type Segmented } from './segmenter'

export interface TranslatorOptions {
  /** 等待函数，测试里换成立即返回 */
  sleep?: (ms: number) => Promise<void>
  concurrency?: number
  batchChars?: number
  batchMaxItems?: number
  /** 单次请求超时，默认 60 秒 */
  requestTimeoutMs?: number
}

const RETRYABLE = new Set(['RATE_LIMIT', 'UPSTREAM', 'TIMEOUT', 'NETWORK'])
const FATAL = new Set(['AUTH', 'BALANCE', 'NO_KEY'])
const BACKOFF_MS = [2000, 5000]
const CONFIRM_WORDS = 15000
const TITLE_ID = 't'

interface ArticleRow {
  id: number
  title: string
  content_html: string
  title_zh: string | null
}

interface Job {
  articleId: number
  controller: AbortController
  promise: Promise<void>
}

type Item = { block: SegBlock } | { title: string }

export class TranslationService {
  private job: Job | null = null
  private readonly failures = new Map<number, Map<string, VersoError>>()
  private readonly segCache = new Map<number, { html: string; seg: Segmented }>()
  private readonly sleep: (ms: number) => Promise<void>
  private readonly concurrency: number
  private readonly batchChars: number
  private readonly batchMaxItems: number
  private readonly requestTimeoutMs: number

  constructor(
    private readonly deps: MainDeps,
    private readonly settings: SettingsService,
    opts: TranslatorOptions = {}
  ) {
    this.sleep = opts.sleep ?? ((ms) => new Promise((r) => setTimeout(r, ms)))
    this.concurrency = opts.concurrency ?? 2
    this.batchChars = opts.batchChars ?? 2000
    this.batchMaxItems = opts.batchMaxItems ?? 10
    this.requestTimeoutMs = opts.requestTimeoutMs ?? 60_000
  }

  // ---------- 读取 ----------

  private article(id: number): ArticleRow {
    const row = this.deps.db.prepare('SELECT id, title, content_html, title_zh FROM articles WHERE id = ?').get(id) as ArticleRow | undefined
    if (!row) throw new VersoFailure('VALIDATION', '找不到这篇文章。')
    return row
  }

  private seg(a: ArticleRow): Segmented {
    const cached = this.segCache.get(a.id)
    if (cached && cached.html === a.content_html) return cached.seg
    const seg = segment(a.content_html)
    this.segCache.set(a.id, { html: a.content_html, seg })
    if (this.segCache.size > 50) this.segCache.delete(this.segCache.keys().next().value!)
    return seg
  }

  private doneMap(articleId: number): Map<string, string> {
    const rows = this.deps.db.prepare('SELECT para_hash, translated_html FROM translations WHERE article_id = ?').all(articleId) as Array<{
      para_hash: string
      translated_html: string
    }>
    return new Map(rows.map((r) => [r.para_hash, r.translated_html]))
  }

  private failMap(articleId: number): Map<string, VersoError> {
    let m = this.failures.get(articleId)
    if (!m) this.failures.set(articleId, (m = new Map()))
    return m
  }

  private tally(seg: Segmented, done: Map<string, string>, failed: Map<string, VersoError>): TranslationCounts {
    const live = seg.blocks.filter((b) => !b.skipped)
    return {
      total: live.length,
      done: live.filter((b) => done.has(b.hash)).length,
      failed: live.filter((b) => !done.has(b.hash) && failed.has(b.id)).length
    }
  }

  private statusOf(articleId: number, c: TranslationCounts): TranslationStatus {
    if (this.job?.articleId === articleId) return 'running'
    if (c.done === 0 && c.failed === 0) return 'none'
    if (c.done === c.total) return 'done'
    if (c.failed > 0 && c.done + c.failed === c.total) return 'done_with_failures'
    return 'partial'
  }

  get(articleId: number): TranslationView {
    const a = this.article(articleId)
    const seg = this.seg(a)
    const done = this.doneMap(articleId)
    const failed = this.failMap(articleId)
    const blocks: Record<string, BlockView> = {}
    for (const b of seg.blocks) {
      if (b.skipped) blocks[b.id] = { status: 'skipped', html: null, error: null }
      else if (done.has(b.hash)) blocks[b.id] = { status: 'done', html: done.get(b.hash)!, error: null }
      else if (failed.has(b.id)) blocks[b.id] = { status: 'failed', html: null, error: failed.get(b.id)! }
      else blocks[b.id] = { status: 'pending', html: null, error: null }
    }
    const counts = this.tally(seg, done, failed)
    return { articleId, segmentedHtml: seg.segmentedHtml, titleZh: a.title_zh, blocks, status: this.statusOf(articleId, counts), counts }
  }

  estimate(articleId: number): Estimate {
    const a = this.article(articleId)
    const seg = this.seg(a)
    const done = this.doneMap(articleId)
    const remaining = seg.blocks.filter((b) => !b.skipped && !done.has(b.hash))
    const batches = this.makeBatches(remaining.map((block) => ({ block })))
    const textTokens = remaining.reduce((s, b) => s + estimateTokens(b.source), 0)
    const words = remaining.reduce((s, b) => s + b.text.split(/\s+/).filter(Boolean).length, 0)
    return {
      remainingBlocks: remaining.length,
      inputTokens: remaining.length ? textTokens + batches.length * (SYSTEM_TOKENS + PER_BATCH_OVERHEAD) : 0,
      outputTokens: Math.ceil(textTokens * OUTPUT_RATIO) + remaining.length * 8,
      needsConfirm: words > CONFIRM_WORDS
    }
  }

  // ---------- 操作 ----------

  start(articleId: number, mode: TranslateMode): void {
    if (!this.settings.getApiKey()) throw new VersoFailure('NO_KEY', '还没有设置 API Key。')
    if (this.job?.articleId === articleId) return
    const a = this.article(articleId)

    if (mode === 'retranslate') {
      this.clear(articleId)
    }
    const seg = this.seg(a)
    const done = this.doneMap(articleId)
    const failed = this.failMap(articleId)

    let targets = seg.blocks.filter((b) => !b.skipped && !done.has(b.hash))
    if (mode === 'retry_failed') {
      const only = targets.filter((b) => failed.has(b.id))
      if (only.length) targets = only
    }
    for (const b of targets) failed.delete(b.id)

    const items: Item[] = targets.map((block) => ({ block }))
    const fresh = this.article(articleId)
    if (!fresh.title_zh) items.unshift({ title: fresh.title })
    this.launch(fresh, seg, items)
  }

  retryBlock(articleId: number, blockId: string): void {
    if (!this.settings.getApiKey()) throw new VersoFailure('NO_KEY', '还没有设置 API Key。')
    if (this.job?.articleId === articleId) throw new VersoFailure('VALIDATION', '正在翻译这篇文章，请稍后再试。')
    const a = this.article(articleId)
    const seg = this.seg(a)
    const block = seg.blocks.find((b) => b.id === blockId && !b.skipped)
    if (!block) throw new VersoFailure('VALIDATION', '找不到这一段。')
    this.failMap(articleId).delete(blockId)
    this.launch(a, seg, [{ block }])
  }

  stop(articleId: number): void {
    if (this.job?.articleId === articleId) this.job.controller.abort()
  }

  clear(articleId: number): void {
    this.stop(articleId)
    this.deps.db.prepare('DELETE FROM translations WHERE article_id = ?').run(articleId)
    this.deps.db.prepare("UPDATE articles SET title_zh = NULL, translation_state = 'none' WHERE id = ?").run(articleId)
    this.failures.delete(articleId)
  }

  /** 测试用：等当前任务结束 */
  async idle(): Promise<void> {
    while (this.job) await this.job.promise
  }

  // ---------- 执行 ----------

  private makeBatches(items: Item[]): Item[][] {
    const out: Item[][] = []
    let cur: Item[] = []
    let chars = 0
    for (const it of items) {
      const len = 'block' in it ? it.block.source.length : it.title.length
      if (cur.length && (chars + len > this.batchChars || cur.length >= this.batchMaxItems)) {
        out.push(cur)
        cur = []
        chars = 0
      }
      cur.push(it)
      chars += len
    }
    if (cur.length) out.push(cur)
    return out
  }

  private launch(a: ArticleRow, seg: Segmented, items: Item[]): void {
    if (this.job) this.job.controller.abort()
    const controller = new AbortController()
    const job: Job = { articleId: a.id, controller, promise: Promise.resolve() }
    this.job = job
    job.promise = this.run(a, seg, items, controller.signal)
      .catch((err) => console.error('[verso] translation job crashed', err))
      .finally(() => {
        if (this.job === job) this.job = null
        this.emitStatus(a.id)
      })
    this.emitStatus(a.id)
  }

  private async run(a: ArticleRow, seg: Segmented, items: Item[], signal: AbortSignal): Promise<void> {
    if (!items.length) return
    const s = this.settings.get()
    const key = this.settings.getApiKey()
    if (!key) throw new VersoFailure('NO_KEY', '还没有设置 API Key。')
    const ctx = { a, seg, signal, key, baseUrl: s.baseUrl, model: s.model, style: s.translationStyle }

    const queue = this.makeBatches(items)
    let fatal: VersoError | null = null

    const worker = async (): Promise<void> => {
      while (!signal.aborted && !fatal) {
        const batch = queue.shift()
        if (!batch) return
        try {
          await this.runBatch(ctx, batch, false)
        } catch (err) {
          const e = toVersoError(err)
          if (FATAL.has(e.code)) {
            fatal = e
            this.job?.controller.abort()
          } else if (e.code !== 'CANCELLED') {
            throw err
          }
        }
        this.updateState(a.id, seg)
        this.emitStatus(a.id)
      }
    }
    await Promise.all(Array.from({ length: this.concurrency }, worker))
    if (fatal) this.deps.emit('translation:fatal', { articleId: a.id, error: fatal })
  }

  private async runBatch(
    ctx: { a: ArticleRow; seg: Segmented; signal: AbortSignal; key: string; baseUrl: string; model: string; style: 'fluent' | 'literal' },
    batch: Item[],
    isResend: boolean
  ): Promise<void> {
    const prompt: PromptItem[] = batch.map((it) => ('block' in it ? { id: it.block.id, text: it.block.source } : { id: TITLE_ID, text: it.title }))
    const firstBlock = batch.find((it): it is { block: SegBlock } => 'block' in it)
    const idx = firstBlock ? ctx.seg.blocks.indexOf(firstBlock.block) : -1
    const prev = idx > 0 ? ctx.seg.blocks[idx - 1]!.text.slice(0, 300) : null

    let result: Map<string, string> | null = null
    let lastErr: VersoError | null = null
    for (let attempt = 0; attempt <= BACKOFF_MS.length; attempt++) {
      if (ctx.signal.aborted) return
      try {
        const res = await chat(this.deps.fetch, {
          baseUrl: ctx.baseUrl,
          apiKey: ctx.key,
          model: ctx.model,
          json: true,
          signal: ctx.signal,
          timeoutMs: this.requestTimeoutMs,
          messages: buildMessages(ctx.style, ctx.a.title, prev, prompt)
        })
        this.deps.db
          .prepare('INSERT INTO usage_log (article_id, model, prompt_tokens, completion_tokens, created_at) VALUES (?, ?, ?, ?, ?)')
          .run(ctx.a.id, ctx.model, res.usage.promptTokens, res.usage.completionTokens, this.deps.now())
        result = parseTranslations(res.content)
        break
      } catch (err) {
        const e = toVersoError(err)
        if (e.code === 'CANCELLED' || ctx.signal.aborted) return
        if (FATAL.has(e.code)) throw err
        lastErr = e
        if (!RETRYABLE.has(e.code) || attempt === BACKOFF_MS.length) break
        await this.sleep(BACKOFF_MS[attempt]!)
      }
    }
    if (ctx.signal.aborted) return

    const missing: Item[] = []
    for (const it of batch) {
      if ('title' in it) {
        const zh = result?.get(TITLE_ID)
        if (zh) this.deps.db.prepare('UPDATE articles SET title_zh = ? WHERE id = ?').run(restoreTranslation(zh, { source: it.title, links: [] }).html, ctx.a.id)
        continue
      }
      const text = result?.get(it.block.id)
      if (text) this.saveBlock(ctx.a.id, ctx.model, it.block, text)
      else if (result && !isResend) missing.push(it)
      else this.failBlock(ctx.a.id, it.block, lastErr ?? { code: 'UPSTREAM', message: '模型漏掉了这一段。' })
    }
    if (missing.length) await this.runBatch(ctx, missing, true)
  }

  private saveBlock(articleId: number, model: string, block: SegBlock, text: string): void {
    const { html } = restoreTranslation(text, block)
    this.deps.db
      .prepare(
        `INSERT INTO translations (article_id, para_hash, translated_html, model, created_at) VALUES (?, ?, ?, ?, ?)
         ON CONFLICT(article_id, para_hash) DO UPDATE SET translated_html = excluded.translated_html, model = excluded.model, created_at = excluded.created_at`
      )
      .run(articleId, block.hash, html, model, this.deps.now())
    this.failMap(articleId).delete(block.id)
    this.deps.emit('translation:block', { articleId, blockId: block.id, status: 'done', html, error: null })
  }

  private failBlock(articleId: number, block: SegBlock, error: VersoError): void {
    const shown: VersoError = error.code === 'TIMEOUT' ? { ...error, message: '请求超时' } : error
    this.failMap(articleId).set(block.id, shown)
    this.deps.emit('translation:block', { articleId, blockId: block.id, status: 'failed', html: null, error: shown })
  }

  private updateState(articleId: number, seg: Segmented): void {
    const c = this.tally(seg, this.doneMap(articleId), new Map())
    const state = c.done === 0 ? 'none' : c.done === c.total ? 'done' : 'partial'
    this.deps.db.prepare('UPDATE articles SET translation_state = ? WHERE id = ?').run(state, articleId)
  }

  private emitStatus(articleId: number): void {
    try {
      const v = this.get(articleId)
      this.deps.emit('translation:status', { articleId, status: v.status, counts: v.counts })
    } catch {
      // 文章可能已被删除
    }
  }

  // ---------- 设置页相关 ----------

  async testConnection(): Promise<{ latencyMs: number; model: string }> {
    const key = this.settings.getApiKey()
    if (!key) throw new VersoFailure('NO_KEY', '还没有设置 API Key。')
    const s = this.settings.get()
    const t0 = performance.now()
    await chat(this.deps.fetch, { baseUrl: s.baseUrl, apiKey: key, model: s.model, maxTokens: 1, timeoutMs: 15_000, messages: [{ role: 'user', content: 'ping' }] })
    return { latencyMs: Math.round(performance.now() - t0), model: s.model }
  }

  async listModels(): Promise<string[]> {
    const key = this.settings.getApiKey()
    if (!key) throw new VersoFailure('NO_KEY', '还没有设置 API Key。')
    return listModels(this.deps.fetch, this.settings.get().baseUrl, key)
  }

  usageMonth(): MonthUsage {
    const d = new Date(this.deps.now())
    const from = new Date(d.getFullYear(), d.getMonth(), 1).getTime()
    const row = this.deps.db
      .prepare(
        'SELECT COUNT(DISTINCT article_id) AS articles, COALESCE(SUM(prompt_tokens), 0) AS input, COALESCE(SUM(completion_tokens), 0) AS output FROM usage_log WHERE created_at >= ?'
      )
      .get(from) as { articles: number; input: number; output: number }
    const { inputPerM, outputPerM } = this.settings.get().price
    const estimatedCost = inputPerM !== null && outputPerM !== null ? Math.round(((row.input * inputPerM + row.output * outputPerM) / 1e6) * 100) / 100 : null
    return { articles: row.articles, inputTokens: row.input, outputTokens: row.output, estimatedCost }
  }
}
