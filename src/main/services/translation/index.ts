// 翻译与用量（Claude 实现）

import type { HandlersFor, MainDeps } from '../../deps'
import type { SettingsService } from '../settings'
import { TranslationService, type TranslatorOptions } from './translator'

export { TranslationService }

export function createTranslationHandlers(
  deps: MainDeps,
  settings: SettingsService,
  opts?: TranslatorOptions
): HandlersFor<'translation' | 'usage'> & Pick<HandlersFor<'settings'>, 'settings.testConnection' | 'settings.listModels'> {
  const t = new TranslationService(deps, settings, opts)
  return {
    'translation.get': (id) => t.get(id),
    'translation.estimate': (id) => t.estimate(id),
    'translation.start': (id, mode, priorityBlockIds) => t.start(id, mode, priorityBlockIds),
    'translation.retryBlock': (id, blockId) => t.retryBlock(id, blockId),
    'translation.stop': (id) => t.stop(id),
    'translation.clear': (id) => t.clear(id),
    'translation.titles': (ids) => t.translateTitles(ids),
    'settings.testConnection': () => t.testConnection(),
    'settings.listModels': () => t.listModels(),
    'usage.month': () => t.usageMonth()
  }
}
