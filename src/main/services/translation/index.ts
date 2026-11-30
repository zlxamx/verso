// 翻译与用量（由 Claude 实现）。现在是占位实现。

import { VersoFailure } from '@shared/errors'
import type { HandlersFor, MainDeps } from '../../deps'
import type { SettingsService } from '../settings'

const todo = (): never => {
  throw new VersoFailure('INTERNAL', '这个功能还没做好。', 'not implemented')
}

export function createTranslationHandlers(
  _deps: MainDeps,
  _settings: SettingsService
): HandlersFor<'translation' | 'usage'> & Pick<HandlersFor<'settings'>, 'settings.testConnection' | 'settings.listModels'> {
  return {
    'translation.get': todo,
    'translation.estimate': todo,
    'translation.start': todo,
    'translation.retryBlock': todo,
    'translation.stop': todo,
    'translation.clear': todo,
    'settings.testConnection': todo,
    'settings.listModels': todo,
    'usage.month': () => ({ articles: 0, inputTokens: 0, outputTokens: 0, estimatedCost: null })
  }
}
