import { BrowserWindow, ipcMain } from 'electron'
import { API_PATHS, type Handlers } from '@shared/api'
import type { Emit } from './deps'
import { wrap } from './wrap'

export function registerHandlers(handlers: Handlers): void {
  for (const path of API_PATHS) {
    const fn = handlers[path] as (...args: unknown[]) => unknown
    ipcMain.handle(path, (_event, ...args: unknown[]) => wrap(() => fn(...args)))
  }
}

export const emit: Emit = (channel, payload) => {
  for (const win of BrowserWindow.getAllWindows()) {
    if (!win.isDestroyed()) win.webContents.send(channel, payload)
  }
}
