import { join } from 'node:path'
import { app, BrowserWindow, dialog, net, safeStorage, shell } from 'electron'
import { openDb } from './db/client'
import type { MainDeps } from './deps'
import { createHandlers } from './handlers'
import { emit, registerHandlers } from './ipc'
import { SettingsService } from './services/settings'

const isDev = !app.isPackaged && !!process.env['ELECTRON_RENDERER_URL']

function isSafeExternal(url: string): boolean {
  return /^https?:\/\//i.test(url)
}

function createWindow(): BrowserWindow {
  const win = new BrowserWindow({
    width: 1440,
    height: 900,
    minWidth: 1000,
    minHeight: 600,
    show: false,
    titleBarStyle: 'hiddenInset',
    trafficLightPosition: { x: 18, y: 18 },
    webPreferences: {
      preload: join(import.meta.dirname, '../preload/index.cjs'),
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: true,
      webSecurity: true
    }
  })

  win.once('ready-to-show', () => win.show())

  // 正文里的链接一律交给系统浏览器，App 窗口本身不跳转（AC-M1-08）
  win.webContents.setWindowOpenHandler(({ url }) => {
    if (isSafeExternal(url)) void shell.openExternal(url)
    return { action: 'deny' }
  })
  win.webContents.on('will-navigate', (event, url) => {
    const devUrl = process.env['ELECTRON_RENDERER_URL']
    if (devUrl && url.startsWith(devUrl)) return
    event.preventDefault()
    if (isSafeExternal(url)) void shell.openExternal(url)
  })

  if (isDev) {
    void win.loadURL(process.env['ELECTRON_RENDERER_URL']!)
  } else {
    void win.loadFile(join(import.meta.dirname, '../renderer/index.html'))
  }
  return win
}

app.whenReady().then(() => {
  const dataDir = app.getPath('userData')
  const db = openDb(join(dataDir, 'rss.db'))

  const deps: MainDeps = {
    db,
    fetch: (input, init) => net.fetch(input as string, init),
    emit,
    dialogs: {
      async openFile(filters) {
        const r = await dialog.showOpenDialog({ properties: ['openFile'], filters })
        return r.canceled ? null : (r.filePaths[0] ?? null)
      },
      async saveFile(defaultName) {
        const r = await dialog.showSaveDialog({ defaultPath: defaultName })
        return r.canceled ? null : (r.filePath ?? null)
      }
    },
    now: () => Date.now()
  }

  const settings = new SettingsService(db, {
    available: () => safeStorage.isEncryptionAvailable(),
    encrypt: (plain) => safeStorage.encryptString(plain).toString('base64'),
    decrypt: (cipher) => safeStorage.decryptString(Buffer.from(cipher, 'base64'))
  })

  registerHandlers(
    createHandlers(deps, settings, {
      openExternal: (url) => void shell.openExternal(url),
      openDataDir: () => void shell.openPath(dataDir),
      version: () => app.getVersion()
    })
  )

  createWindow()
  app.on('activate', () => {
    if (BrowserWindow.getAllWindows().length === 0) createWindow()
  })
})

app.on('window-all-closed', () => {
  if (process.platform !== 'darwin') app.quit()
})
