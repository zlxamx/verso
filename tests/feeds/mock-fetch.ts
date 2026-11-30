import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import type { MainDeps } from '../../src/main/deps'
import type { TestDeps } from '../helpers'

export function readFixture(name: string): string {
  return readFileSync(resolve('tests/fixtures/feeds', name), 'utf-8')
}

export function makeResponse(
  body: string,
  options: { status?: number; url?: string; headers?: Record<string, string> } = {}
): Response {
  const status = options.status ?? 200
  const headers = new Headers(options.headers ?? {})
  const res = status === 304 ? new Response(null, { status: 304, headers }) : new Response(body, { status, headers })
  if (options.url) {
    Object.defineProperty(res, 'url', { value: options.url, configurable: true })
  }
  return res
}

export type MockRouteHandler = (url: string, init?: RequestInit) => Response | Promise<Response>

export function createMockFetch(routes: Record<string, MockRouteHandler>): MainDeps['fetch'] {
  return (async (input: string | URL | Request, init?: RequestInit): Promise<Response> => {
    const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
    const handler = routes[url]
    if (!handler) {
      return makeResponse('Not Found', { status: 404, url })
    }
    return await handler(url, init)
  }) as unknown as MainDeps['fetch']
}

export async function waitForEvent<T>(
  deps: TestDeps,
  channel: TestDeps['events'][number]['channel'],
  startIndex = 0
): Promise<T> {
  const deadline = Date.now() + 5000
  while (Date.now() < deadline) {
    for (let i = startIndex; i < deps.events.length; i++) {
      const ev = deps.events[i]
      if (ev && ev.channel === channel) {
        return ev.payload as T
      }
    }
    await new Promise((r) => setTimeout(r, 5))
  }
  throw new Error(`等待事件 ${channel} 超时`)
}
