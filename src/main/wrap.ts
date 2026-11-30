import type { Result } from '@shared/api'
import { toVersoError } from '@shared/errors'

/** 统一包装：处理函数正常返回 → { ok: true, data }；抛错 → { ok: false, error } */
export async function wrap<T>(fn: () => T | Promise<T>): Promise<Result<T>> {
  try {
    return { ok: true, data: await fn() }
  } catch (err) {
    const error = toVersoError(err)
    if (error.code === 'INTERNAL') console.error('[verso]', error.detail)
    return { ok: false, error }
  }
}
