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
}

/** 把各模块的处理函数拼成完整的 Handlers；漏掉任何一个方法都会编译报错。 */
export function createHandlers(deps: MainDeps, settings: SettingsService, app: AppHooks): Handlers {
  return {
    ...createFeedHandlers(deps),
    ...createTranslationHandlers(deps, settings),
    'settings.get': () => settings.get(),
    'settings.update': (patch) => settings.update(patch),
    'settings.setApiKey': (key) => settings.setApiKey(key),
    'settings.clearApiKey': () => settings.clearApiKey(),
    'app.openExternal': (url) => {
      if (!/^https?:\/\//i.test(url)) throw new VersoFailure('VALIDATION', '只能打开 http 或 https 链接。')
      app.openExternal(url)
    },
    'app.openDataDir': () => app.openDataDir(),
    'app.version': () => app.version()
  }
}
