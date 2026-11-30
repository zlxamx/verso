import type { ErrorCode, VersoError } from './api'

/** 主进程里所有可预期的失败都抛这个，IPC 层会转成 { ok: false, error } */
export class VersoFailure extends Error {
  readonly code: ErrorCode
  readonly detail?: string

  constructor(code: ErrorCode, message: string, detail?: string) {
    super(message)
    this.name = 'VersoFailure'
    this.code = code
    this.detail = detail
  }

  toJSON(): VersoError {
    return { code: this.code, message: this.message, ...(this.detail ? { detail: this.detail } : {}) }
  }
}

export function toVersoError(err: unknown): VersoError {
  if (err instanceof VersoFailure) return err.toJSON()
  const detail = err instanceof Error ? `${err.name}: ${err.message}` : String(err)
  return { code: 'INTERNAL', message: '出了点问题，请重试。', detail }
}
