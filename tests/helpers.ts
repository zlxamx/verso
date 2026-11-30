import { vi } from 'vitest'
import type { VersoEvents } from '@shared/api'
import { openDb } from '../src/main/db/client'
import type { MainDeps } from '../src/main/deps'
import type { SecretBox } from '../src/main/services/settings'

/** 假的加密：前面加个前缀再 base64，足够验证「库里没有明文」 */
export const fakeSecrets: SecretBox = {
  available: () => true,
  encrypt: (p) => Buffer.from(`enc:${p}`).toString('base64'),
  decrypt: (c) => Buffer.from(c, 'base64').toString().replace(/^enc:/, '')
}

export interface TestDeps extends MainDeps {
  events: Array<{ channel: keyof VersoEvents; payload: unknown }>
  clock: { t: number }
}

/** 内存数据库 + 记录事件 + 可控时钟；fetch 默认会报错，需要的测试自己传 */
export function makeDeps(overrides: Partial<MainDeps> = {}): TestDeps {
  const events: TestDeps['events'] = []
  const clock = { t: Date.UTC(2026, 10, 30, 8, 0, 0) }
  return {
    db: openDb(':memory:'),
    fetch: vi.fn(async () => {
      throw new Error('测试里没有提供 fetch')
    }) as unknown as typeof fetch,
    emit: (channel, payload) => {
      events.push({ channel, payload })
    },
    dialogs: { openFile: async () => null, saveFile: async () => null },
    now: () => clock.t,
    events,
    clock,
    ...overrides
  }
}
