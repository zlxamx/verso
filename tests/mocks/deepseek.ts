// DeepSeek 接口的 mock（docs/接口与验收.md §4）。自动测试绝不调用真实接口。

export type Behavior =
  | 'ok'
  | 'hang' // 一直不返回，直到被中止（用来测超时 / 停止）
  | 'network'
  | 401
  | 402
  | 429
  | 500
  | 'badjson'
  | 'fence' // 用 ```json 包起来
  | { drop: string[] } // 漏掉指定 id
  | { mangle: string[] } // 把指定 id 的标签弄乱

export interface DeepSeekMock {
  fetch: typeof fetch
  /** 每次 chat 请求收到的段落 id */
  calls: string[][]
  /** 依次使用的行为；用完后一直用 fallback */
  queue: Behavior[]
  fallback: Behavior
  /** 请求头里出现过的 Authorization */
  authHeaders: string[]
  models: string[]
}

/** 「翻译」规则：在文本前加「译:」，保留标签 */
export const fakeTranslate = (text: string): string => `译:${text}`

export function createDeepSeekMock(fallback: Behavior = 'ok'): DeepSeekMock {
  const mock: DeepSeekMock = {
    calls: [],
    queue: [],
    fallback,
    authHeaders: [],
    models: ['deepseek-chat', 'deepseek-reasoner'],
    fetch: (async (input: string | URL | Request, init?: RequestInit) => {
      const url = String(input)
      const headers = new Headers(init?.headers)
      mock.authHeaders.push(headers.get('authorization') ?? '')

      if (url.endsWith('/models')) {
        return Response.json({ data: mock.models.map((id) => ({ id })) })
      }

      const body = JSON.parse(String(init?.body)) as { messages: Array<{ role: string; content: string }> }
      const user = body.messages.find((m) => m.role === 'user')!.content
      const json = user.slice(user.indexOf('需要翻译的段落：') + '需要翻译的段落：'.length)
      const items = user.includes('需要翻译的段落：') ? (JSON.parse(json) as Array<{ id: string; text: string }>) : []
      mock.calls.push(items.map((i) => i.id))

      const b = mock.queue.length ? mock.queue.shift()! : mock.fallback
      const signal = init?.signal

      if (b === 'hang') {
        return new Promise<Response>((_, reject) => {
          signal?.addEventListener('abort', () => reject(new DOMException('aborted', 'AbortError')))
        })
      }
      if (b === 'network') throw new TypeError('fetch failed')
      if (typeof b === 'number') return new Response(JSON.stringify({ error: { message: `status ${b}` } }), { status: b })
      if (b === 'badjson') return Response.json(reply('this is not json'))

      const out = items
        .filter((i) => !(typeof b === 'object' && 'drop' in b && b.drop.includes(i.id)))
        .map((i) => ({
          id: i.id,
          text: typeof b === 'object' && 'mangle' in b && b.mangle.includes(i.id) ? `<div>${fakeTranslate(i.text)}</div>` : fakeTranslate(i.text)
        }))
      const content = JSON.stringify({ translations: out })
      return Response.json(reply(b === 'fence' ? '```json\n' + content + '\n```' : content))
    }) as typeof fetch
  }
  return mock
}

function reply(content: string): unknown {
  return { choices: [{ message: { content } }], usage: { prompt_tokens: 100, completion_tokens: 50 } }
}
