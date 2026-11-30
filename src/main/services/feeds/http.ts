import { VersoFailure } from '@shared/errors'
import type { MainDeps } from '../../deps'
import { FETCH_TIMEOUT_MS } from './types'

export interface FetchTextOptions {
  etag?: string | null
  lastModified?: string | null
  accept?: string
  timeoutMs?: number
  signal?: AbortSignal
}

export interface FetchTextResponse {
  status: number
  url: string
  headers: Headers
  body: string
}

/** 规范化并校验网址：无协议时自动补 https://，非 http(s) 或格式非法抛 VALIDATION */
export function normalizeHttpUrl(raw: string): string {
  const trimmed = raw.trim()
  if (!trimmed) {
    throw new VersoFailure('VALIDATION', '请输入有效的网址。')
  }
  const hasScheme = /^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(trimmed)
  const candidate = hasScheme ? trimmed : `https://${trimmed}`

  let parsed: URL
  try {
    parsed = new URL(candidate)
  } catch {
    throw new VersoFailure('VALIDATION', '网址格式不正确，请检查后重试。')
  }

  if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') {
    throw new VersoFailure('VALIDATION', '只支持 http 或 https 网址。')
  }

  const host = parsed.hostname
  if (!host || (host !== 'localhost' && !host.includes('.') && !host.startsWith('['))) {
    throw new VersoFailure('VALIDATION', '网址格式不正确，请检查域名是否完整。')
  }

  return parsed.toString()
}

/** 把可能是相对路径的 URL 基于 baseUrl 解析为绝对 http(s) URL；失败返回 null */
export function resolveAbsoluteUrl(raw: string | null | undefined, baseUrl: string | null | undefined): string | null {
  if (!raw) return null
  const trimmed = raw.trim()
  if (!trimmed) return null
  try {
    const resolved = baseUrl ? new URL(trimmed, baseUrl) : new URL(trimmed)
    if (resolved.protocol !== 'http:' && resolved.protocol !== 'https:') return null
    return resolved.toString()
  } catch {
    return null
  }
}

function isAbortOrTimeoutError(err: unknown): { isTimeout: boolean; isAbort: boolean } {
  if (!(err instanceof Error)) return { isTimeout: false, isAbort: false }
  const name = err.name
  if (name === 'TimeoutError') return { isTimeout: true, isAbort: true }
  if (name === 'AbortError') return { isTimeout: false, isAbort: true }
  return { isTimeout: false, isAbort: false }
}

/** 通过 deps.fetch 拉取文本内容，统一 15 秒超时与错误映射 */
export async function fetchText(
  fetchFn: MainDeps['fetch'],
  url: string,
  options: FetchTextOptions = {}
): Promise<FetchTextResponse> {
  const timeoutMs = options.timeoutMs ?? FETCH_TIMEOUT_MS
  const controller = new AbortController()
  let timedOut = false

  const onExternalAbort = (): void => {
    controller.abort()
  }
  if (options.signal) {
    if (options.signal.aborted) {
      throw new VersoFailure('CANCELLED', '请求已取消。')
    }
    options.signal.addEventListener('abort', onExternalAbort, { once: true })
  }

  const timer = setTimeout(() => {
    timedOut = true
    controller.abort()
  }, timeoutMs)

  const headers: Record<string, string> = {
    'User-Agent': 'Verso/0.1 (+https://verso.app)'
  }
  if (options.accept) headers['Accept'] = options.accept
  if (options.etag) headers['If-None-Match'] = options.etag
  if (options.lastModified) headers['If-Modified-Since'] = options.lastModified

  try {
    const res = await fetchFn(url, {
      method: 'GET',
      headers,
      redirect: 'follow',
      signal: controller.signal
    })

    if (res.status === 304) {
      return {
        status: 304,
        url: res.url || url,
        headers: res.headers,
        body: ''
      }
    }

    const body = await res.text()
    return {
      status: res.status,
      url: res.url || url,
      headers: res.headers,
      body
    }
  } catch (err) {
    if (err instanceof VersoFailure) throw err
    const { isTimeout, isAbort } = isAbortOrTimeoutError(err)
    const detail = err instanceof Error ? `${err.name}: ${err.message}` : String(err)
    if (options.signal?.aborted && !timedOut) {
      throw new VersoFailure('CANCELLED', '请求已取消。', detail)
    }
    if (timedOut || isTimeout || isAbort) {
      throw new VersoFailure('TIMEOUT', '请求超时，请检查网络或代理后重试。', detail)
    }
    throw new VersoFailure('NETWORK', '网络连接失败，请检查网络或代理设置。', detail)
  } finally {
    clearTimeout(timer)
    options.signal?.removeEventListener('abort', onExternalAbort)
  }
}

/** 根据非 2xx/304 的 HTTP 状态码构造 VersoFailure */
export function httpStatusToFailure(status: number, url: string): VersoFailure {
  if (status === 404 || status === 410) {
    return new VersoFailure('FEED_NOT_FOUND', `无法访问该订阅源（HTTP ${status}），请检查地址。`, `${status} ${url}`)
  }
  if (status >= 500) {
    return new VersoFailure('UPSTREAM', `订阅源服务器返回错误（HTTP ${status}），请稍后重试。`, `${status} ${url}`)
  }
  return new VersoFailure('NETWORK', `请求失败（HTTP ${status}），请稍后重试。`, `${status} ${url}`)
}
