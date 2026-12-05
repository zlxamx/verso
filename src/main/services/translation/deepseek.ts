// DeepSeek（OpenAI 兼容）接口客户端。只用注入的 fetch，方便测试；绝不记录 Key。
// 支持 SSE 流式（stream: true）边生成边回传已完成的单段译文，也兼容非流式 JSON 响应。

import { VersoFailure } from '@shared/errors'

export interface ChatMessage {
  role: 'system' | 'user'
  content: string
}

export interface ChatRequest {
  baseUrl: string
  apiKey: string
  model: string
  messages: ChatMessage[]
  json?: boolean
  stream?: boolean
  /** 流式模式下每解析完一条完整的 {id, text} 立即回调 */
  onItem?: (id: string, text: string) => void
  maxTokens?: number
  signal?: AbortSignal
  timeoutMs?: number
}

export interface ChatResponse {
  content: string
  usage: { promptTokens: number; completionTokens: number }
}

const join = (base: string, path: string): string => `${base.replace(/\/+$/, '')}${path}`

function statusError(status: number, body: string): VersoFailure {
  const detail = `HTTP ${status}: ${body.slice(0, 300)}`
  if (status === 401 || status === 403) return new VersoFailure('AUTH', 'API Key 未通过验证。请到设置里检查 API Key 和接口地址。', detail)
  if (status === 402) return new VersoFailure('BALANCE', '账户余额不足，充值后再继续翻译。', detail)
  if (status === 429) return new VersoFailure('RATE_LIMIT', '请求太频繁，被限流了。', detail)
  if (status >= 500) return new VersoFailure('UPSTREAM', `翻译服务暂时出错（${status}）。`, detail)
  if (status === 404) return new VersoFailure('UPSTREAM', '接口地址或模型名不对（404）。请到设置里检查。', detail)
  return new VersoFailure('UPSTREAM', `翻译服务返回错误（${status}）。`, detail)
}

function wrapFetchError(err: unknown, signal: AbortSignal | undefined, timeout: AbortSignal): VersoFailure {
  if (signal?.aborted) return new VersoFailure('CANCELLED', '已停止。')
  if (timeout.aborted) return new VersoFailure('TIMEOUT', '请求超时。')
  if (err instanceof VersoFailure) return err
  return new VersoFailure('NETWORK', '网络连接失败，请检查网络或代理。', err instanceof Error ? err.message : String(err))
}

/**
 * 增量扫描流式生成的 {"translations":[{"id":"b0","text":"..."}, ...]} 缓冲区：
 * 每当数组内一个完整的 {...} 元素闭合，立即 JSON.parse 并触发 onItem，实现单段秒级上屏。
 */
export class IncrementalTranslationsScanner {
  private arrayContentStart = -1
  private scanPos = 0
  private readonly emitted = new Set<string>()

  feed(buffer: string, onItem: (id: string, text: string) => void): void {
    if (this.arrayContentStart === -1) {
      const keyIdx = buffer.indexOf('"translations"')
      if (keyIdx === -1) return
      const bracketIdx = buffer.indexOf('[', keyIdx + 14)
      if (bracketIdx === -1) return
      this.arrayContentStart = bracketIdx + 1
      this.scanPos = this.arrayContentStart
    }

    let inString = false
    let escaped = false
    let objDepth = 0
    let objStart = -1

    for (let i = this.scanPos; i < buffer.length; i++) {
      const ch = buffer[i]!
      if (inString) {
        if (escaped) {
          escaped = false
        } else if (ch === '\\') {
          escaped = true
        } else if (ch === '"') {
          inString = false
        }
        continue
      }

      if (ch === '"') {
        inString = true
      } else if (ch === '{') {
        if (objDepth === 0) objStart = i
        objDepth++
      } else if (ch === '}' && objDepth > 0) {
        objDepth--
        if (objDepth === 0 && objStart !== -1) {
          const rawObj = buffer.slice(objStart, i + 1)
          this.scanPos = i + 1
          objStart = -1
          try {
            const parsed = JSON.parse(rawObj) as { id?: unknown; text?: unknown }
            if (typeof parsed.id === 'string' && typeof parsed.text === 'string' && parsed.text.trim() && !this.emitted.has(parsed.id)) {
              this.emitted.add(parsed.id)
              onItem(parsed.id, parsed.text.trim())
            }
          } catch {
            // 非标准片段留给流结束后的完整 parseTranslations 统一校验
          }
        }
      } else if (ch === ']' && objDepth === 0) {
        this.scanPos = i + 1
        break
      }
    }
  }
}

async function readSseChatStream(
  body: ReadableStream<Uint8Array>,
  onItem?: (id: string, text: string) => void
): Promise<ChatResponse> {
  const reader = body.getReader()
  const decoder = new TextDecoder()
  const scanner = onItem ? new IncrementalTranslationsScanner() : null
  let lineBuf = ''
  let content = ''
  let promptTokens = 0
  let completionTokens = 0

  const processLine = (rawLine: string): void => {
    const line = rawLine.trim()
    if (!line || !line.startsWith('data:')) return
    const payload = line.slice(5).trim()
    if (!payload || payload === '[DONE]') return

    let chunk: unknown
    try {
      chunk = JSON.parse(payload)
    } catch {
      return
    }

    const c = chunk as {
      choices?: Array<{ delta?: { content?: unknown }; message?: { content?: unknown } }>
      usage?: { prompt_tokens?: number; completion_tokens?: number }
      error?: { message?: string; code?: string | number }
    }
    if (c.error) {
      throw new VersoFailure('UPSTREAM', c.error.message || '翻译流式服务返回错误。')
    }
    const piece = c.choices?.[0]?.delta?.content ?? c.choices?.[0]?.message?.content
    if (typeof piece === 'string' && piece.length > 0) {
      content += piece
      if (scanner && onItem) scanner.feed(content, onItem)
    }
    if (c.usage) {
      if (typeof c.usage.prompt_tokens === 'number') promptTokens = c.usage.prompt_tokens
      if (typeof c.usage.completion_tokens === 'number') completionTokens = c.usage.completion_tokens
    }
  }

  try {
    while (true) {
      const { done, value } = await reader.read()
      if (done) break
      lineBuf += decoder.decode(value, { stream: true })
      let nlIdx = lineBuf.indexOf('\n')
      while (nlIdx !== -1) {
        const line = lineBuf.slice(0, nlIdx)
        lineBuf = lineBuf.slice(nlIdx + 1)
        processLine(line)
        nlIdx = lineBuf.indexOf('\n')
      }
    }
    lineBuf += decoder.decode()
    if (lineBuf.trim()) {
      for (const rem of lineBuf.split('\n')) processLine(rem)
    }
  } finally {
    reader.releaseLock()
  }

  if (!content) {
    throw new VersoFailure('UPSTREAM', '翻译服务返回的内容不完整。', 'empty SSE content')
  }

  return {
    content,
    usage: { promptTokens, completionTokens }
  }
}

export async function chat(fetchFn: typeof fetch, req: ChatRequest): Promise<ChatResponse> {
  const timeoutMs = req.timeoutMs ?? 60_000
  const timeout = AbortSignal.timeout(timeoutMs)
  const combined = req.signal ? AbortSignal.any([req.signal, timeout]) : timeout

  let res: Response
  try {
    res = await fetchFn(join(req.baseUrl, '/chat/completions'), {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${req.apiKey}` },
      body: JSON.stringify({
        model: req.model,
        temperature: 0.3,
        messages: req.messages,
        ...(req.json ? { response_format: { type: 'json_object' } } : {}),
        ...(req.stream ? { stream: true, stream_options: { include_usage: true } } : {}),
        ...(req.maxTokens ? { max_tokens: req.maxTokens } : {})
      }),
      signal: combined
    })
  } catch (err) {
    throw wrapFetchError(err, req.signal, timeout)
  }

  if (!res.ok) {
    let errText = ''
    try {
      errText = await res.text()
    } catch (err) {
      throw wrapFetchError(err, req.signal, timeout)
    }
    throw statusError(res.status, errText)
  }

  const ct = (res.headers.get('content-type') ?? '').toLowerCase()
  if (req.stream && ct.includes('text/event-stream') && res.body) {
    try {
      return await readSseChatStream(res.body, req.onItem)
    } catch (err) {
      throw wrapFetchError(err, req.signal, timeout)
    }
  }

  let text: string
  try {
    text = await res.text()
  } catch (err) {
    throw wrapFetchError(err, req.signal, timeout)
  }

  let body: unknown
  try {
    body = JSON.parse(text)
  } catch {
    throw new VersoFailure('UPSTREAM', '翻译服务返回的内容无法解析。', text.slice(0, 300))
  }
  const b = body as { choices?: Array<{ message?: { content?: unknown } }>; usage?: { prompt_tokens?: number; completion_tokens?: number } }
  const content = b.choices?.[0]?.message?.content
  if (typeof content !== 'string') throw new VersoFailure('UPSTREAM', '翻译服务返回的内容不完整。', text.slice(0, 300))
  return {
    content,
    usage: { promptTokens: b.usage?.prompt_tokens ?? 0, completionTokens: b.usage?.completion_tokens ?? 0 }
  }
}

export async function listModels(fetchFn: typeof fetch, baseUrl: string, apiKey: string): Promise<string[]> {
  const timeout = AbortSignal.timeout(15_000)
  let res: Response
  try {
    res = await fetchFn(join(baseUrl, '/models'), {
      headers: { Authorization: `Bearer ${apiKey}` },
      signal: timeout
    })
  } catch (err) {
    throw wrapFetchError(err, undefined, timeout)
  }
  const text = await res.text()
  if (!res.ok) throw statusError(res.status, text)
  try {
    const body = JSON.parse(text) as { data?: Array<{ id?: unknown }> }
    return (body.data ?? []).map((m) => m.id).filter((id): id is string => typeof id === 'string').sort()
  } catch {
    throw new VersoFailure('UPSTREAM', '模型列表无法解析。', text.slice(0, 300))
  }
}

/** 解析模型返回的 {"translations":[{id,text}]}，容忍 ```json 围栏 */
export function parseTranslations(content: string): Map<string, string> {
  const stripped = content
    .trim()
    .replace(/^```(?:json)?\s*/i, '')
    .replace(/\s*```$/, '')
  let parsed: unknown
  try {
    parsed = JSON.parse(stripped)
  } catch {
    throw new VersoFailure('UPSTREAM', '翻译结果格式不对。', content.slice(0, 300))
  }
  const list = (parsed as { translations?: unknown }).translations
  if (!Array.isArray(list)) throw new VersoFailure('UPSTREAM', '翻译结果格式不对。', content.slice(0, 300))
  const out = new Map<string, string>()
  for (const item of list) {
    const { id, text } = (item ?? {}) as { id?: unknown; text?: unknown }
    if (typeof id === 'string' && typeof text === 'string' && text.trim()) out.set(id, text.trim())
  }
  return out
}
