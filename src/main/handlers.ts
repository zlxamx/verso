import type { Handlers } from '@shared/api'
import { VersoFailure } from '@shared/errors'
import type { MainDeps } from './deps'
import { createFeedHandlers } from './services/feeds'
import { createTranslationHandlers } from './services/translation'
import type { SettingsService } from './services/settings'

export interface AppHooks {
  openExternal(url: string): void
  openDataDir(): void
  version(): string
  exportPdf?(defaultName: string): Promise<string | null>
  setLaunchAtLogin?(openAtLogin: boolean): void
  setBadgeCount?(count: number): void
}

/** 把各模块的处理函数拼成完整的 Handlers；漏掉任何一个方法都会编译报错。 */
export function createHandlers(deps: MainDeps, settings: SettingsService, app: AppHooks): Handlers {
  const feedHandlers = createFeedHandlers(deps)
  const syncBadge = (): void => {
    if (!app.setBadgeCount) return
    if (!settings.get().showDockBadge) {
      app.setBadgeCount(0)
      return
    }
    void Promise.resolve(feedHandlers['counts.get']()).then((c) => {
      app.setBadgeCount?.(settings.get().showDockBadge ? c.unread : 0)
    })
  }

  return {
    ...feedHandlers,
    ...createTranslationHandlers(deps, settings),
    'counts.get': async () => {
      const c = await feedHandlers['counts.get']()
      app.setBadgeCount?.(settings.get().showDockBadge ? c.unread : 0)
      return c
    },
    'articles.markRead': (ids, read) => {
      feedHandlers['articles.markRead'](ids, read)
      syncBadge()
    },
    'articles.markAllRead': (scope) => {
      const res = feedHandlers['articles.markAllRead'](scope)
      syncBadge()
      return res
    },
    'articles.undo': (token) => {
      feedHandlers['articles.undo'](token)
      syncBadge()
    },
    'feeds.remove': (id) => {
      feedHandlers['feeds.remove'](id)
      syncBadge()
    },
    'settings.get': () => settings.get(),
    'settings.update': (patch) => {
      const next = settings.update(patch)
      if (patch.launchAtLogin !== undefined) {
        app.setLaunchAtLogin?.(next.launchAtLogin)
      }
      if (patch.showDockBadge !== undefined) {
        syncBadge()
      }
      return next
    },
    'settings.setApiKey': (key) => settings.setApiKey(key),
    'settings.clearApiKey': () => settings.clearApiKey(),
    'app.openExternal': (url) => {
      if (!/^https?:\/\//i.test(url)) throw new VersoFailure('VALIDATION', '只能打开 http 或 https 链接。')
      app.openExternal(url)
    },
    'app.openDataDir': () => app.openDataDir(),
    'app.version': () => app.version(),
    'app.exportPdf': (name) => app.exportPdf?.(name) ?? null
  }
}
