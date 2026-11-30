// Verso 界面 ↔ 主进程接口契约。与 docs/接口与验收.md 第 1 节一一对应，改这里就要同步改文档。

// ---------- 通用 ----------

export type ErrorCode =
  | 'VALIDATION'
  | 'NETWORK'
  | 'TIMEOUT'
  | 'FEED_NOT_FOUND'
  | 'FEED_PARSE'
  | 'DUPLICATE'
  | 'NO_KEY'
  | 'AUTH'
  | 'BALANCE'
  | 'RATE_LIMIT'
  | 'UPSTREAM'
  | 'FULLTEXT_FAILED'
  | 'CANCELLED'
  | 'INTERNAL'

export interface VersoError {
  code: ErrorCode
  /** 可以直接显示给用户的中文 */
  message: string
  /** 给开发排错用，不显示 */
  detail?: string
}

export type Result<T> = { ok: true; data: T } | { ok: false; error: VersoError }

// ---------- 数据类型 ----------

export type TranslationState = 'none' | 'partial' | 'done'

export interface Folder {
  id: number
  name: string
  sortOrder: number
  unread: number
}

export interface Feed {
  id: number
  folderId: number | null
  title: string
  feedUrl: string
  siteUrl: string | null
  iconUrl: string | null
  alwaysFullText: boolean
  lastFetchedAt: number | null
  lastError: VersoError | null
  unread: number
}

export interface AudioInfo {
  url: string
  durationSec: number | null
  coverUrl: string | null
}

export interface ArticleListItem {
  id: number
  feedId: number
  title: string
  titleZh: string | null
  snippet: string
  publishedAt: number
  isRead: boolean
  isStarred: boolean
  translationState: TranslationState
  imageUrl: string | null
  audio: AudioInfo | null
}

export interface Article extends ArticleListItem {
  url: string | null
  author: string | null
  /** 原始 HTML（已补全绝对路径，未清洗；界面渲染前必须过 DOMPurify） */
  contentHtml: string
  isFullText: boolean
  wordCount: number
}

export type Scope =
  | { type: 'all' }
  | { type: 'unread' }
  | { type: 'starred' }
  | { type: 'folder'; id: number }
  | { type: 'feed'; id: number }

export interface ListQuery {
  scope: Scope
  unreadOnly: boolean
  cursor?: string
  /** 默认 50 */
  limit?: number
}

export interface Page<T> {
  items: T[]
  nextCursor: string | null
}

export interface Counts {
  unread: number
  starred: number
  byFeed: Record<number, number>
  byFolder: Record<number, number>
}

export interface DiscoverCandidate {
  feedUrl: string
  title: string
  siteUrl: string | null
  iconUrl: string | null
  itemCount: number
  lastUpdatedAt: number | null
  /** 平均正文少于 80 词 */
  summaryOnly: boolean
  alreadySubscribedFeedId: number | null
}

export interface DiscoverResult {
  candidates: DiscoverCandidate[]
}

export interface AddFeedInput {
  feedUrl: string
  title: string
  folderId: number | null
  alwaysFullText: boolean
}

export type FeedPatch = Partial<Pick<Feed, 'title' | 'folderId' | 'alwaysFullText'>>

// ---------- 翻译 ----------

export type BlockStatus = 'pending' | 'done' | 'failed' | 'skipped'

export interface BlockView {
  status: BlockStatus
  html: string | null
  error: VersoError | null
}

export type TranslationStatus = 'none' | 'running' | 'partial' | 'done' | 'done_with_failures'

export interface TranslationCounts {
  /** 不含 skipped */
  total: number
  done: number
  failed: number
}

export interface TranslationView {
  articleId: number
  /** 原文 HTML，可翻译的块带 data-block-id="b0"… */
  segmentedHtml: string
  titleZh: string | null
  blocks: Record<string, BlockView>
  status: TranslationStatus
  counts: TranslationCounts
}

export interface Estimate {
  remainingBlocks: number
  inputTokens: number
  outputTokens: number
  /** 剩余正文超过 15000 词 */
  needsConfirm: boolean
}

export type TranslateMode = 'continue' | 'retry_failed' | 'retranslate'

// ---------- 设置 ----------

export type AccentColor = 'blue' | 'orange' | 'teal' | 'purple' | 'pink' | 'amber' | 'slate'
export type ReaderFontSize = 15 | 16 | 17 | 18
export type ReaderLineHeight = 'compact' | 'normal' | 'relaxed'

export interface Settings {
  apiKey: { configured: boolean; masked: string | null }
  baseUrl: string
  model: string
  translationStyle: 'fluent' | 'literal'
  /** 0 = 只手动刷新 */
  refreshIntervalMin: number
  theme: 'system' | 'light' | 'dark'
  accentColor: AccentColor
  readerFont: 'sans' | 'serif'
  readerFontSize: ReaderFontSize
  readerLineHeight: ReaderLineHeight
  sidebarShowUnreadCount: boolean
  hideReadFeeds: boolean
  showDockBadge: boolean
  launchAtLogin: boolean
  reduceMotion: boolean
  /** 元 / 百万 tokens */
  price: { inputPerM: number | null; outputPerM: number | null }
}

export type SettingsPatch = Partial<Omit<Settings, 'apiKey'>>

export interface MonthUsage {
  articles: number
  inputTokens: number
  outputTokens: number
  estimatedCost: number | null
}

// ---------- 接口（主进程实现的形态：直接返回数据，出错抛 VersoFailure） ----------

export interface ApiGroups {
  feeds: {
    list(): { folders: Folder[]; feeds: Feed[] }
    discover(url: string): DiscoverResult
    add(input: AddFeedInput): Feed
    update(id: number, patch: FeedPatch): Feed
    remove(id: number): void
    refresh(id?: number): void
  }
  folders: {
    create(name: string): Folder
    rename(id: number, name: string): Folder
    remove(id: number): void
    reorder(ids: number[]): void
  }
  articles: {
    list(q: ListQuery): Page<ArticleListItem>
    get(id: number): Article
    markRead(ids: number[], read: boolean): void
    markAllRead(scope: Scope): { count: number; undoToken: string }
    undo(undoToken: string): void
    star(id: number, starred: boolean): void
    fetchFullText(id: number): Article
  }
  counts: {
    get(): Counts
  }
  translation: {
    get(articleId: number): TranslationView
    estimate(articleId: number): Estimate
    start(articleId: number, mode: TranslateMode): void
    retryBlock(articleId: number, blockId: string): void
    stop(articleId: number): void
    clear(articleId: number): void
  }
  settings: {
    get(): Settings
    update(patch: SettingsPatch): Settings
    setApiKey(key: string): Settings
    clearApiKey(): Settings
    testConnection(): { latencyMs: number; model: string }
    listModels(): string[]
  }
  usage: {
    month(): MonthUsage
  }
  opml: {
    import(): { feeds: number; folders: number; skipped: number }
    cancel(): void
    export(): { path: string }
  }
  app: {
    openExternal(url: string): void
    openDataDir(): void
    version(): string
  }
}

// ---------- 事件 ----------

export interface VersoEvents {
  'feeds:refresh-progress': { done: number; total: number }
  'feeds:refresh-done': { added: number; failed: Array<{ feedId: number; error: VersoError }> }
  'translation:block': { articleId: number; blockId: string; status: BlockStatus; html: string | null; error: VersoError | null }
  'translation:status': { articleId: number; status: TranslationStatus; counts: TranslationCounts }
  'translation:fatal': { articleId: number; error: VersoError }
  'opml:progress': { done: number; total: number }
}

// ---------- 派生类型（不用手改） ----------

type Fn = (...args: never[]) => unknown

/** 所有方法路径，例如 'feeds.list' */
export type ApiPath = {
  [G in keyof ApiGroups]: `${G & string}.${keyof ApiGroups[G] & string}`
}[keyof ApiGroups]

/** 某个路径对应的主进程实现函数类型 */
export type ApiImpl<P extends ApiPath> = P extends `${infer G}.${infer M}`
  ? G extends keyof ApiGroups
    ? M extends keyof ApiGroups[G]
      ? ApiGroups[G][M] extends (...args: infer A) => infer R
        ? (...args: A) => R | Promise<R>
        : never
      : never
    : never
  : never

/** 主进程需要注册的全部处理函数 */
export type Handlers = { [P in ApiPath]: ApiImpl<P> }

/** 界面看到的形态：每个方法都返回 Promise<Result<T>> */
export type VersoApi = {
  [G in keyof ApiGroups]: {
    [M in keyof ApiGroups[G]]: ApiGroups[G][M] extends (...args: infer A) => infer R
      ? (...args: A) => Promise<Result<R>>
      : never
  }
} & {
  on<E extends keyof VersoEvents>(channel: E, cb: (payload: VersoEvents[E]) => void): () => void
}

/** preload 和主进程用同一份方法清单，保证两边一致 */
export const API_PATHS = [
  'feeds.list', 'feeds.discover', 'feeds.add', 'feeds.update', 'feeds.remove', 'feeds.refresh',
  'folders.create', 'folders.rename', 'folders.remove', 'folders.reorder',
  'articles.list', 'articles.get', 'articles.markRead', 'articles.markAllRead', 'articles.undo', 'articles.star', 'articles.fetchFullText',
  'counts.get',
  'translation.get', 'translation.estimate', 'translation.start', 'translation.retryBlock', 'translation.stop', 'translation.clear',
  'settings.get', 'settings.update', 'settings.setApiKey', 'settings.clearApiKey', 'settings.testConnection', 'settings.listModels',
  'usage.month',
  'opml.import', 'opml.cancel', 'opml.export',
  'app.openExternal', 'app.openDataDir', 'app.version'
] as const satisfies readonly ApiPath[]

export const EVENT_CHANNELS = [
  'feeds:refresh-progress', 'feeds:refresh-done',
  'translation:block', 'translation:status', 'translation:fatal',
  'opml:progress'
] as const satisfies readonly (keyof VersoEvents)[]

// 编译期检查：API_PATHS 必须覆盖所有 ApiPath
type Missing = Exclude<ApiPath, (typeof API_PATHS)[number]>
const _allPathsListed: Missing extends never ? true : Missing = true
void _allPathsListed
