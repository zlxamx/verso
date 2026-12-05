import { writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { app, BrowserWindow, dialog, net, safeStorage, shell } from 'electron'
import { openDb } from './db/client'
import type { MainDeps } from './deps'
import { createHandlers } from './handlers'
import { emit, registerHandlers } from './ipc'
import { SettingsService } from './services/settings'

const isDev = !app.isPackaged && !!process.env['ELECTRON_RENDERER_URL']
const mainDir = typeof __dirname !== 'undefined' ? __dirname : import.meta.dirname

// 关闭 HTTP/3（QUIC）：有些网络对 UDP 限速，Chromium 握手成功后不会退回 HTTP/2，
// 图片会一直挂着加载不出来（如 bitsflow.org）。必须在 app ready 之前设置。
app.commandLine.appendSwitch('disable-quic')

function isSafeExternal(url: string): boolean {
  return /^https?:\/\//i.test(url)
}

/** 文件名里去掉 macOS / Windows 不允许的字符，限制长度 */
function pdfFileName(name: string): string {
  const base = name.replace(/[\\/:*?"<>|\n\r]+/g, ' ').replace(/\s+/g, ' ').trim().slice(0, 120) || 'Verso'
  return base.toLowerCase().endsWith('.pdf') ? base : `${base}.pdf`
}

/** 把当前窗口打印成 PDF。打印样式（@media print）只保留文章；打印那一刻临时切到浅色，避免深色模式导出黑底 PDF */
async function exportPdf(defaultName: string): Promise<string | null> {
  const win = BrowserWindow.getFocusedWindow() ?? BrowserWindow.getAllWindows()[0]
  if (!win) return null
  const r = await dialog.showSaveDialog(win, {
    defaultPath: pdfFileName(defaultName),
    filters: [{ name: 'PDF', extensions: ['pdf'] }],
    properties: ['createDirectory', 'showOverwriteConfirmation']
  })
  if (r.canceled || !r.filePath) return null
  const filePath = r.filePath.toLowerCase().endsWith('.pdf') ? r.filePath : `${r.filePath}.pdf`
  const wc = win.webContents
  const wasDark = (await wc.executeJavaScript(
    "(() => { const d = document.documentElement.classList.contains('dark'); document.documentElement.classList.remove('dark'); return d })()"
  )) as boolean
  try {
    const data = await wc.printToPDF({ printBackground: true, preferCSSPageSize: true })
    await writeFile(filePath, data)
  } finally {
    if (wasDark) await wc.executeJavaScript("document.documentElement.classList.add('dark')")
  }
  return filePath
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
      preload: join(mainDir, '../preload/index.cjs'),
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
    if (url === win.webContents.getURL()) return // 允许重新加载自身
    event.preventDefault()
    if (isSafeExternal(url)) void shell.openExternal(url)
  })

  if (isDev) {
    void win.loadURL(process.env['ELECTRON_RENDERER_URL']!)
  } else {
    void win.loadFile(join(mainDir, '../renderer/index.html'))
  }
  return win
}

app.whenReady().then(() => {
  const dataDir = app.getPath('userData')
  const db = openDb(join(dataDir, 'rss.db'))

  const setBadgeCount = (count: number): void => {
    try {
      app.setBadgeCount(Math.max(0, count))
    } catch {
      // 非支持平台忽略
    }
  }

  const setLaunchAtLogin = (openAtLogin: boolean): void => {
    if (!app.isPackaged) return
    try {
      app.setLoginItemSettings({ openAtLogin })
    } catch {
      // 开发态或受限环境忽略
    }
  }

  const deps: MainDeps = {
    db,
    fetch: (input, init) => net.fetch(input as string, init),
    emit: (channel, payload) => {
      emit(channel, payload)
      if (channel === 'feeds:refresh-done') {
        void Promise.resolve(handlers['counts.get']()).catch(() => {})
      }
    },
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

  const handlers = createHandlers(deps, settings, {
    openExternal: (url) => void shell.openExternal(url),
    openDataDir: () => void shell.openPath(dataDir),
    version: () => app.getVersion(),
    exportPdf,
    setLaunchAtLogin,
    setBadgeCount
  })

  // 启动时同步一次开机自启与 Dock 未读角标
  const initialSettings = settings.get()
  setLaunchAtLogin(initialSettings.launchAtLogin)
  void Promise.resolve(handlers['counts.get']()).catch(() => {})

  // 定时刷新（AC-M3-03）：按设置的间隔刷新全部订阅；改了间隔立即生效。刷新不会触发翻译。
  let timer: NodeJS.Timeout | undefined
  const refreshAll = (): void => {
    void Promise.resolve(handlers['feeds.refresh']()).catch((err: unknown) => console.error('[verso] scheduled refresh', err))
  }
  const schedule = (): void => {
    clearInterval(timer)
    const min = settings.get().refreshIntervalMin
    if (min > 0) timer = setInterval(refreshAll, min * 60_000)
  }
  const update = handlers['settings.update']
  handlers['settings.update'] = (patch) => {
    const out = update(patch)
    if (patch.refreshIntervalMin !== undefined) schedule()
    return out
  }
  schedule()
  if (settings.get().refreshIntervalMin > 0) setTimeout(refreshAll, 5_000) // 启动后先刷新一次

  registerHandlers(handlers)

  createWindow()
  app.on('activate', () => {
    if (BrowserWindow.getAllWindows().length === 0) createWindow()
  })
})

app.on('window-all-closed', () => {
  if (process.platform !== 'darwin') app.quit()
})
