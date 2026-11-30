import { contextBridge, ipcRenderer } from 'electron'
import { API_PATHS, EVENT_CHANNELS, type VersoApi, type VersoEvents } from '@shared/api'

// 按 API_PATHS 生成 window.verso：verso.feeds.list(...) → ipcRenderer.invoke('feeds.list', ...)
const api: Record<string, Record<string, (...args: unknown[]) => Promise<unknown>>> = {}
for (const path of API_PATHS) {
  const [group, method] = path.split('.') as [string, string]
  api[group] ??= {}
  api[group][method] = (...args: unknown[]) => ipcRenderer.invoke(path, ...args)
}

const allowed = new Set<string>(EVENT_CHANNELS)

const on = <E extends keyof VersoEvents>(channel: E, cb: (payload: VersoEvents[E]) => void): (() => void) => {
  if (!allowed.has(channel)) throw new Error(`未知事件：${channel}`)
  const listener = (_e: Electron.IpcRendererEvent, payload: VersoEvents[E]): void => cb(payload)
  ipcRenderer.on(channel, listener)
  return () => {
    ipcRenderer.removeListener(channel, listener)
  }
}

contextBridge.exposeInMainWorld('verso', { ...api, on } as unknown as VersoApi)
