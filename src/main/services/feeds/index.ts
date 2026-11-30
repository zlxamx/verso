// 订阅、文件夹、文章、计数、OPML、全文抓取（由 Gemini 实现，见 docs/dev/gemini-任务-订阅.md）。
// 现在是占位实现：全部返回「还没做好」，保证 App 能启动。

import { VersoFailure } from '@shared/errors'
import type { HandlersFor, MainDeps } from '../../deps'

const todo = (): never => {
  throw new VersoFailure('INTERNAL', '这个功能还没做好。', 'not implemented')
}

export function createFeedHandlers(_deps: MainDeps): HandlersFor<'feeds' | 'folders' | 'articles' | 'counts' | 'opml'> {
  return {
    'feeds.list': () => ({ folders: [], feeds: [] }),
    'feeds.discover': todo,
    'feeds.add': todo,
    'feeds.update': todo,
    'feeds.remove': todo,
    'feeds.refresh': todo,
    'folders.create': todo,
    'folders.rename': todo,
    'folders.remove': todo,
    'folders.reorder': todo,
    'articles.list': () => ({ items: [], nextCursor: null }),
    'articles.get': todo,
    'articles.markRead': todo,
    'articles.markAllRead': todo,
    'articles.undo': todo,
    'articles.star': todo,
    'articles.fetchFullText': todo,
    'counts.get': () => ({ unread: 0, starred: 0, byFeed: {}, byFolder: {} }),
    'opml.import': todo,
    'opml.cancel': todo,
    'opml.export': todo
  }
}
