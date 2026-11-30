import { useEffect, useRef } from 'react'
import type { Result, VersoError, VersoEvents } from '@shared/api'

/** 界面里调用接口失败时抛出的错误，message 可以直接给用户看 */
export class ApiError extends Error {
  readonly code: VersoError['code']
  constructor(readonly error: VersoError) {
    super(error.message)
    this.name = 'ApiError'
    this.code = error.code
  }
}

/** 把 Promise<Result<T>> 变成 Promise<T>，失败抛 ApiError。用法：const feeds = await call(verso.feeds.list()) */
export async function call<T>(p: Promise<Result<T>>): Promise<T> {
  const r = await p
  if (!r.ok) throw new ApiError(r.error)
  return r.data
}

export const verso = window.verso

/** 订阅主进程事件，组件卸载时自动取消 */
export function useVersoEvent<E extends keyof VersoEvents>(channel: E, cb: (payload: VersoEvents[E]) => void): void {
  const ref = useRef(cb)
  ref.current = cb
  useEffect(() => verso.on(channel, (p) => ref.current(p)), [channel])
}

export function errorMessage(err: unknown): string {
  if (err instanceof ApiError) return err.message
  return '出了点问题，请重试。'
}
