// DeepSeek（OpenAI 兼容）接口客户端。只用注入的 fetch，方便测试；绝不记录 Key。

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

async function request(fetchFn: typeof fetch, url: string, init: RequestInit, signal: AbortSignal | undefined, timeoutMs: number): Promise<Response> {
  const timeout = AbortSignal.timeout(timeoutMs)
  const combined = signal ? AbortSignal.any([signal, timeout]) : timeout
  try {
    return await fetchFn(url, { ...init, signal: combined })
  } catch (err) {
    if (signal?.aborted) throw new VersoFailure('CANCELLED', '已停止。')
    if (timeout.aborted) throw new VersoFailure('TIMEOUT', '请求超时。')
    throw new VersoFailure('NETWORK', '网络连接失败，请检查网络或代理。', err instanceof Error ? err.message : String(err))
  }
}

export async function chat(fetchFn: typeof fetch, req: ChatRequest): Promise<ChatResponse> {
  const res = await request(
    fetchFn,
    join(req.baseUrl, '/chat/completions'),
    {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${req.apiKey}` },
      body: JSON.stringify({
        model: req.model,
        temperature: 0.3,
        messages: req.messages,
        ...(req.json ? { response_format: { type: 'json_object' } } : {}),
        ...(req.maxTokens ? { max_tokens: req.maxTokens } : {})
      })
    },
    req.signal,
    req.timeoutMs ?? 60_000
  )
  const text = await res.text()
  if (!res.ok) throw statusError(res.status, text)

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
  const res = await request(fetchFn, join(baseUrl, '/models'), { headers: { Authorization: `Bearer ${apiKey}` } }, undefined, 15_000)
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
