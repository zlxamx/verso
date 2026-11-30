import type { Settings, SettingsPatch } from '@shared/api'
import { VersoFailure } from '@shared/errors'
import type { Db } from '../db/client'

/** 加密能力由外部注入：正式运行用 Electron safeStorage，测试里用假的。 */
export interface SecretBox {
  available(): boolean
  encrypt(plain: string): string
  decrypt(cipher: string): string
}

export const DEFAULT_SETTINGS: Omit<Settings, 'apiKey'> = {
  baseUrl: 'https://api.deepseek.com',
  model: 'deepseek-flash',
  translationStyle: 'fluent',
  translationQuoteStyle: true,
  showTokenEstimate: false,
  autoTranslateTitles: false,
  listTitleMode: 'bilingual',
  refreshIntervalMin: 30,
  theme: 'system',
  accentColor: 'blue',
  readerFont: 'sans',
  readerFontSize: 16,
  readerLineHeight: 'normal',
  sidebarShowUnreadCount: true,
  hideReadFeeds: false,
  showDockBadge: true,
  launchAtLogin: false,
  reduceMotion: false,
  // deepseek-flash 官网价（缓存未命中），元 / 百万 tokens；非高峰时段为高峰的半价
  price: { inputPerM: 2, outputPerM: 8, offPeakInputPerM: 1, offPeakOutputPerM: 4 }
}

const KEY_FIELD = 'apiKeyEncrypted'

export function maskKey(key: string): string {
  const tail = key.slice(-4)
  const head = key.startsWith('sk-') ? 'sk-' : ''
  return `${head}••••••••${tail}`
}

export class SettingsService {
  constructor(
    private readonly db: Db,
    private readonly secrets: SecretBox
  ) {}

  private read<T>(key: string): T | undefined {
    const row = this.db.prepare('SELECT value FROM settings WHERE key = ?').get(key) as { value: string } | undefined
    return row ? (JSON.parse(row.value) as T) : undefined
  }

  private write(key: string, value: unknown): void {
    this.db
      .prepare('INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value')
      .run(key, JSON.stringify(value))
  }

  get(): Settings {
    const stored = this.read<Partial<Omit<Settings, 'apiKey'>>>('app') ?? {}
    const key = this.getApiKey()
    return {
      ...DEFAULT_SETTINGS,
      ...stored,
      // 单价清空（null）时回到官网默认价
      price: {
        inputPerM: stored.price?.inputPerM ?? DEFAULT_SETTINGS.price.inputPerM,
        outputPerM: stored.price?.outputPerM ?? DEFAULT_SETTINGS.price.outputPerM,
        offPeakInputPerM: stored.price?.offPeakInputPerM ?? DEFAULT_SETTINGS.price.offPeakInputPerM,
        offPeakOutputPerM: stored.price?.offPeakOutputPerM ?? DEFAULT_SETTINGS.price.offPeakOutputPerM
      },
      apiKey: { configured: key !== null, masked: key ? maskKey(key) : null }
    }
  }

  update(patch: SettingsPatch): Settings {
    if (patch.baseUrl !== undefined && !/^https?:\/\//.test(patch.baseUrl)) {
      throw new VersoFailure('VALIDATION', '接口地址需要以 http:// 或 https:// 开头。')
    }
    if (patch.refreshIntervalMin !== undefined && (!Number.isInteger(patch.refreshIntervalMin) || patch.refreshIntervalMin < 0)) {
      throw new VersoFailure('VALIDATION', '刷新间隔需要是不小于 0 的整数。')
    }
    const current = this.read<Partial<Omit<Settings, 'apiKey'>>>('app') ?? {}
    const next = { ...current, ...patch, price: { ...DEFAULT_SETTINGS.price, ...current.price, ...patch.price } }
    this.write('app', next)
    return this.get()
  }

  setApiKey(key: string): Settings {
    const trimmed = key.trim()
    if (trimmed.length < 8) throw new VersoFailure('VALIDATION', 'API Key 看起来不完整，请重新粘贴。')
    if (!this.secrets.available()) {
      throw new VersoFailure('INTERNAL', '无法使用系统钥匙串加密保存 API Key。', 'safeStorage not available')
    }
    this.write(KEY_FIELD, this.secrets.encrypt(trimmed))
    return this.get()
  }

  clearApiKey(): Settings {
    this.db.prepare('DELETE FROM settings WHERE key = ?').run(KEY_FIELD)
    return this.get()
  }

  /** 只给主进程内部用（翻译、测试连接），绝不通过 IPC 返回 */
  getApiKey(): string | null {
    const cipher = this.read<string>(KEY_FIELD)
    if (!cipher) return null
    try {
      return this.secrets.decrypt(cipher)
    } catch {
      return null
    }
  }
}
