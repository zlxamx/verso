import type { ApiPath, Handlers, VersoEvents } from '@shared/api'
import type { Db } from './db/client'

export type Emit = <E extends keyof VersoEvents>(channel: E, payload: VersoEvents[E]) => void

/** 主进程各服务的外部依赖。全部可注入，测试时换成假的，不依赖 Electron。 */
export interface MainDeps {
  db: Db
  /** 正式运行用 Electron net.fetch（走系统代理）；测试里换成 mock */
  fetch: typeof fetch
  emit: Emit
  dialogs: {
    /** 返回所选文件路径，用户取消则为 null */
    openFile(filters: { name: string; extensions: string[] }[]): Promise<string | null>
    saveFile(defaultName: string): Promise<string | null>
  }
  now(): number
}

/** 某一组接口的处理函数，例如 HandlersFor<'feeds'> */
export type HandlersFor<G extends string> = Pick<Handlers, Extract<ApiPath, `${G}.${string}`>>
