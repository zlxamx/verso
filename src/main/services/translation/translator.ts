// 翻译调度：流式单段即时回推、视口优先排期、分批、并发、重试、停止/续翻、缓存、用量（docs/方案.md §4，docs/接口与验收.md §1.4 §2）

import type { BlockView, Estimate, MonthUsage, TranslateMode, TranslationCounts, TranslationStatus, TranslationView, VersoError } from '@shared/api'
import { VersoFailure, toVersoError } from '@shared/errors'
import type { MainDeps } from '../../deps'
import type { SettingsService } from '../settings'
import { chat, listModels, parseTranslations } from './deepseek'
import { buildMessages, buildTitleMessages, estimateTokens, OUTPUT_RATIO, PER_BATCH_OVERHEAD, SYSTEM_TOKENS, type PromptItem } from './prompt'
import { restoreTranslation, segment, type SegBlock, type Segmented } from './segmenter'
import { estimateCost } from './pricing'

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
/** 列表批量翻标题时每次请求最多带几条 */
const TITLES_PER_REQUEST = 30
/** 视口优先首屏快速出字批次大小 */
const FAST_FIRST_BATCH_MAX = 3

/** 标题主要是中文（汉字多于拉丁字母，且没有假名 / 谚文）时不用翻 */
export function isMostlyChinese(text: string): boolean {
  if (/[\u3040-\u30ff\uac00-\ud7af]/.test(text)) return false
  const han = text.match(/\p{Script=Han}/gu)?.length ?? 0
  const latin = text.match(/[A-Za-z]/g)?.length ?? 0
  return han > 0 && han >= latin
}

const isUntitled = (title: string): boolean => !title.trim() || title.trim() === '(无标题)'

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
  /** 正在翻标题的文章，避免列表重复请求 */
  private readonly titlesInFlight = new Set<number>()

  constructor(
    private readonly deps: MainDeps,
    private readonly settings: SettingsService,
    opts: TranslatorOptions = {}
  ) {
    this.sleep = opts.sleep ?? ((ms) => new Promise((r) => setTimeout(r, ms)))
    this.concurrency = opts.concurrency ?? 3
    this.batchChars = opts.batchChars ?? 2000
    this.batchMaxItems = opts.batchMaxItems ?? 8
    this.requestTimeoutMs = opts.requestTimeoutMs ?? 60_000
  }

  // ---------- 读取 ----------

  private article(id: number): ArticleRow {
    const row = this.deps.db
      .prepare(
        `SELECT a.id, a.title, COALESCE(b.content_html, a.content_html, '') AS content_html, a.title_zh
         FROM articles a
         LEFT JOIN article_bodies b ON b.article_id = a.id
         WHERE a.id = ?`
      )
      .get(id) as ArticleRow | undefined
    if (!row) throw new VersoFailure('VALIDATION', '找不到这篇文章。')
    return row
  }

  private seg(a: ArticleRow): Segmented {
    const cached = this.segCache.get(a.id)
    if (cached && cached.html === a.content_html) return cached.seg
    const seg = segment(a.content_html)
    this.segCache.set(a.id, { html: a.content_html, seg })
    // 只保留最近打开的 3 篇文章切段结果，避免长文常驻主进程堆内存
    if (this.segCache.size > 3) this.segCache.delete(this.segCache.keys().next().value!)
    return seg
  }

  private doneMap(articleId: number): Map<string, string> {
    const rows = this.deps.db.prepare('SELECT para_hash, translated_html FROM translations WHERE article_id = ?').all(articleId) as Array<{
      para_hash: string
      translated_html: string
    }>
    return new Map(rows.map((r) => [r.para_hash, r.translated_html]))
  }

  /** 只读取主键索引中的 para_hash，用于高频进度计数，不读取大段译文 HTML */
  private doneHashSet(articleId: number): Set<string> {
    const rows = this.deps.db.prepare('SELECT para_hash FROM translations WHERE article_id = ?').all(articleId) as Array<{
      para_hash: string
    }>
    return new Set(rows.map((r) => r.para_hash))
  }

  private failMap(articleId: number): Map<string, VersoError> {
    let m = this.failures.get(articleId)
    if (!m) this.failures.set(articleId, (m = new Map()))
    return m
  }

  private tally(seg: Segmented, done: { has(hash: string): boolean }, failed: Map<string, VersoError>): TranslationCounts {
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
    const done = this.doneHashSet(articleId)
    const remaining = seg.blocks.filter((b) => !b.skipped && !done.has(b.hash))
    const batches = this.makeBatches(remaining.map((block) => ({ block })), false)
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

  start(articleId: number, mode: TranslateMode, priorityBlockIds?: string[]): void {
    if (!this.settings.getApiKey()) throw new VersoFailure('NO_KEY', '还没有设置 API Key。')
    if (this.job?.articleId === articleId) return
    const a = this.article(articleId)

    if (mode === 'retranslate') {
      this.clear(articleId)
    }
    const seg = this.seg(a)
    const done = this.doneHashSet(articleId)
    const failed = this.failMap(articleId)

    let targets = seg.blocks.filter((b) => !b.skipped && !done.has(b.hash))
    if (mode === 'retry_failed') {
      const only = targets.filter((b) => failed.has(b.id))
      if (only.length) targets = only
    }
    for (const b of targets) failed.delete(b.id)

    const hasPriority = !!priorityBlockIds && priorityBlockIds.length > 0
    if (hasPriority) {
      const prioOrder = new Map(priorityBlockIds.map((id, idx) => [id, idx]))
      const prio: SegBlock[] = []
      const rest: SegBlock[] = []
      for (const b of targets) {
        if (prioOrder.has(b.id)) prio.push(b)
        else rest.push(b)
      }
      prio.sort((x, y) => prioOrder.get(x.id)! - prioOrder.get(y.id)!)
      targets = [...prio, ...rest]
    }

    const items: Item[] = targets.map((block) => ({ block }))
    const fresh = this.article(articleId)
    if (!fresh.title_zh) items.unshift({ title: fresh.title })
    this.launch(fresh, seg, items, hasPriority)
  }

  retryBlock(articleId: number, blockId: string): void {
    if (!this.settings.getApiKey()) throw new VersoFailure('NO_KEY', '还没有设置 API Key。')
    if (this.job?.articleId === articleId) throw new VersoFailure('VALIDATION', '正在翻译这篇文章，请稍后再试。')
    const a = this.article(articleId)
    const seg = this.seg(a)
    const block = seg.blocks.find((b) => b.id === blockId && !b.skipped)
    if (!block) throw new VersoFailure('VALIDATION', '找不到这一段。')
    this.failMap(articleId).delete(blockId)
    this.launch(a, seg, [{ block }], false)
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

  async translateTitles(articleIds: number[]): Promise<Record<number, string>> {
    const key = this.settings.getApiKey()
    if (!key) throw new VersoFailure('NO_KEY', '还没有设置 API Key。')
    const ids = [...new Set(articleIds)].filter((id) => Number.isInteger(id) && !this.titlesInFlight.has(id))
    if (!ids.length) return {}
    const rows = this.deps.db
      .prepare(`SELECT id, title FROM articles WHERE title_zh IS NULL AND id IN (${ids.map(() => '?').join(',')})`)
      .all(...ids) as Array<{ id: number; title: string }>
    const todo = rows.filter((r) => !isUntitled(r.title) && !isMostlyChinese(r.title))
    if (!todo.length) return {}

    for (const r of todo) this.titlesInFlight.add(r.id)
    const s = this.settings.get()
    const out: Record<number, string> = {}
    const queue: Array<typeof todo> = []
    for (let i = 0; i < todo.length; i += TITLES_PER_REQUEST) queue.push(todo.slice(i, i + TITLES_PER_REQUEST))
    let fatal: unknown = null
    const worker = async (): Promise<void> => {
      for (let batch = queue.shift(); batch && !fatal; batch = queue.shift()) {
        try {
          const result = await this.requestWithRetry(
            buildTitleMessages(s.translationStyle, batch.map((r) => ({ id: String(r.id), text: r.title }))),
            { key, baseUrl: s.baseUrl, model: s.model }
          )
          for (const r of batch) {
            const zh = result.get(String(r.id))
            if (!zh) continue
            const html = restoreTranslation(zh, { source: r.title, links: [] }).html
            this.deps.db.prepare('UPDATE articles SET title_zh = ? WHERE id = ?').run(html, r.id)
            out[r.id] = html
          }
        } catch (err) {
          if (FATAL.has(toVersoError(err).code)) fatal = err
          else console.error('[verso] title translation batch failed', err)
        }
      }
    }
    try {
      await Promise.all(Array.from({ length: this.concurrency }, worker))
    } finally {
      for (const r of todo) this.titlesInFlight.delete(r.id)
    }
    if (fatal) throw fatal
    return out
  }

  /** 发一次请求，可重试的错误按退避重试；记用量（标题批量不挂文章） */
  private async requestWithRetry(messages: ReturnType<typeof buildTitleMessages>, opts: { key: string; baseUrl: string; model: string }): Promise<Map<string, string>> {
    for (let attempt = 0; ; attempt++) {
      try {
        const res = await chat(this.deps.fetch, { baseUrl: opts.baseUrl, apiKey: opts.key, model: opts.model, json: true, timeoutMs: this.requestTimeoutMs, messages })
        this.deps.db
          .prepare('INSERT INTO usage_log (article_id, model, prompt_tokens, completion_tokens, created_at) VALUES (NULL, ?, ?, ?, ?)')
          .run(opts.model, res.usage.promptTokens, res.usage.completionTokens, this.deps.now())
        return parseTranslations(res.content)
      } catch (err) {
        if (!RETRYABLE.has(toVersoError(err).code) || attempt >= BACKOFF_MS.length) throw err
        await this.sleep(BACKOFF_MS[attempt]!)
      }
    }
  }

  /** 测试用：等当前任务结束 */
  async idle(): Promise<void> {
    while (this.job) await this.job.promise
  }

  // ---------- 执行 ----------

  private makeBatches(items: Item[], fastFirstBatch: boolean): Item[][] {
    const out: Item[][] = []
    let cur: Item[] = []
    let chars = 0
    for (const it of items) {
      const len = 'block' in it ? it.block.source.length : it.title.length
      const maxItems = fastFirstBatch && out.length === 0 ? Math.min(FAST_FIRST_BATCH_MAX, this.batchMaxItems) : this.batchMaxItems
      const maxChars = fastFirstBatch && out.length === 0 ? Math.min(800, this.batchChars) : this.batchChars
      if (cur.length && (chars + len > maxChars || cur.length >= maxItems)) {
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

  private launch(a: ArticleRow, seg: Segmented, items: Item[], fastFirstBatch: boolean): void {
    if (this.job) this.job.controller.abort()
    const controller = new AbortController()
    const job: Job = { articleId: a.id, controller, promise: Promise.resolve() }
    this.job = job
    job.promise = this.run(a, seg, items, controller.signal, fastFirstBatch)
      .catch((err) => console.error('[verso] translation job crashed', err))
      .finally(() => {
        if (this.job === job) this.job = null
        this.updateState(a.id, seg)
        this.emitStatus(a.id, seg)
      })
    this.emitStatus(a.id, seg)
  }

  private async run(a: ArticleRow, seg: Segmented, items: Item[], signal: AbortSignal, fastFirstBatch: boolean): Promise<void> {
    if (!items.length) return
    const s = this.settings.get()
    const key = this.settings.getApiKey()
    if (!key) throw new VersoFailure('NO_KEY', '还没有设置 API Key。')
    const ctx = { a, seg, signal, key, baseUrl: s.baseUrl, model: s.model, style: s.translationStyle }

    const queue = this.makeBatches(items, fastFirstBatch)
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
        this.emitStatus(a.id, seg)
      }
    }
    await Promise.all(Array.from({ length: Math.min(this.concurrency, queue.length) }, worker))
    if (fatal) this.deps.emit('translation:fatal', { articleId: a.id, error: fatal })
  }

  private async runBatch(
    ctx: { a: ArticleRow; seg: Segmented; signal: AbortSignal; key: string; baseUrl: string; model: string; style: 'fluent' | 'literal' },
    batch: Item[],
    isResend: boolean
  ): Promise<void> {
    const itemById = new Map<string, Item>()
    for (const it of batch) {
      itemById.set('block' in it ? it.block.id : TITLE_ID, it)
    }

    const savedIds = new Set<string>()
    const saveItem = (id: string, text: string): void => {
      if (ctx.signal.aborted || savedIds.has(id)) return
      const it = itemById.get(id)
      if (!it) return
      savedIds.add(id)
      if ('title' in it) {
        this.deps.db
          .prepare('UPDATE articles SET title_zh = ? WHERE id = ?')
          .run(restoreTranslation(text, { source: it.title, links: [] }).html, ctx.a.id)
      } else {
        this.saveBlock(ctx.a.id, ctx.model, it.block, text)
      }
    }

    let result: Map<string, string> | null = null
    let lastErr: VersoError | null = null
    for (let attempt = 0; attempt <= BACKOFF_MS.length; attempt++) {
      if (ctx.signal.aborted) return
      const remainingBatch = batch.filter((it) => !savedIds.has('block' in it ? it.block.id : TITLE_ID))
      if (!remainingBatch.length) {
        result = new Map()
        break
      }
      const prompt: PromptItem[] = remainingBatch.map((it) =>
        'block' in it ? { id: it.block.id, text: it.block.source } : { id: TITLE_ID, text: it.title }
      )
      const firstBlock = remainingBatch.find((it): it is { block: SegBlock } => 'block' in it)
      const idx = firstBlock ? ctx.seg.blocks.indexOf(firstBlock.block) : -1
      const prev = idx > 0 ? ctx.seg.blocks[idx - 1]!.text.slice(0, 300) : null

      try {
        const res = await chat(this.deps.fetch, {
          baseUrl: ctx.baseUrl,
          apiKey: ctx.key,
          model: ctx.model,
          json: true,
          stream: true,
          onItem: (id, text) => {
            const before = savedIds.size
            saveItem(id, text)
            if (savedIds.size > before && id !== TITLE_ID) {
              this.updateState(ctx.a.id, ctx.seg)
              this.emitStatus(ctx.a.id, ctx.seg)
            }
          },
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
      const id = 'block' in it ? it.block.id : TITLE_ID
      if (savedIds.has(id)) continue
      const text = result?.get(id)
      if (text) {
        saveItem(id, text)
      } else if ('block' in it) {
        if (result && !isResend) missing.push(it)
        else this.failBlock(ctx.a.id, it.block, lastErr ?? { code: 'UPSTREAM', message: '模型漏掉了这一段。' })
      }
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
    try {
      const c = this.tally(seg, this.doneHashSet(articleId), new Map())
      const state = c.done === 0 ? 'none' : c.done === c.total ? 'done' : 'partial'
      this.deps.db.prepare('UPDATE articles SET translation_state = ? WHERE id = ?').run(state, articleId)
    } catch {
      // 文章可能已被删除
    }
  }

  private emitStatus(articleId: number, seg: Segmented): void {
    try {
      const counts = this.tally(seg, this.doneHashSet(articleId), this.failMap(articleId))
      this.deps.emit('translation:status', { articleId, status: this.statusOf(articleId, counts), counts })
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
    const rows = this.deps.db
      .prepare('SELECT article_id AS articleId, prompt_tokens AS input, completion_tokens AS output, created_at AS at FROM usage_log WHERE created_at >= ?')
      .all(from) as { articleId: number | null; input: number; output: number; at: number }[]
    const row = {
      articles: new Set(rows.map((r) => r.articleId).filter((id) => id !== null)).size,
      input: rows.reduce((n, r) => n + r.input, 0),
      output: rows.reduce((n, r) => n + r.output, 0)
    }
    const estimatedCost = estimateCost(rows, this.settings.get().price)
    return { articles: row.articles, inputTokens: row.input, outputTokens: row.output, estimatedCost }
  }
}
