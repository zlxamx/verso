import { create } from 'zustand'
import type { ArticleListItem, Scope } from '@shared/api'

export type SettingsTab = 'general' | 'appearance' | 'subscriptions' | 'translation' | 'about'

export interface Toast {
  id: number
  message: string
  action?: { label: string; run: () => void }
  /** 毫秒，默认 4000 */
  duration?: number
}

interface UiPrefs {
  sidebarShowUnreadCount: boolean
  hideReadFeeds: boolean
  reduceMotion: boolean
  showTokenEstimate: boolean
  autoTranslateTitles: boolean
  listTitleMode: 'bilingual' | 'translation-only'
}

interface UiState {
  scope: Scope
  unreadOnly: boolean
  selectedArticleId: number | null
  /** 数据版本号：任何修改了订阅 / 文章 / 计数的操作之后调用 invalidate()，列表和侧栏会重新读取 */
  dataVersion: number
  settings: { open: boolean; tab: SettingsTab }
  addFeedOpen: boolean
  editFeedId: number | null
  toasts: Toast[]
  /** 只刷新计数（侧栏数字），不重载列表——标已读、加星时用，避免文章当场从列表里消失 */
  countsVersion: number
  /** 列表里对单篇文章的就地修改（已读、星标、翻译状态），切换范围时清空 */
  patches: Record<number, Partial<ArticleListItem>>
  /** 侧栏折叠状态 */
  sidebarCollapsed: boolean
  /** 全局订阅刷新进度（供顶栏刷新图标和快捷键共用） */
  refreshing: { done: number; total: number } | null
  /** 界面偏好镜像（随设置实时同步） */
  prefs: UiPrefs

  bumpCounts(): void
  patchArticle(id: number, patch: Partial<ArticleListItem>): void
  setScope(scope: Scope): void
  setUnreadOnly(v: boolean): void
  selectArticle(id: number | null): void
  /** 速览模式：列表占满右侧、阅读栏收起，原标题和译文左右并排，用来快速筛选 */
  skimMode: boolean
  setSkimMode(on: boolean): void
  invalidate(): void
  openSettings(tab?: SettingsTab): void
  closeSettings(): void
  setAddFeedOpen(open: boolean): void
  setEditFeedId(id: number | null): void
  toggleSidebar(): void
  setRefreshing(r: { done: number; total: number } | null): void
  setPrefs(p: Partial<UiPrefs>): void
  toast(t: Omit<Toast, 'id'>): void
  dismissToast(id: number): void
}

let toastSeq = 0

function readInitialCollapsed(): boolean {
  try {
    return localStorage.getItem('verso.sidebarCollapsed') === '1'
  } catch {
    return false
  }
}

export const useUi = create<UiState>((set) => ({
  scope: { type: 'all' },
  unreadOnly: true,
  selectedArticleId: null,
  dataVersion: 0,
  settings: { open: false, tab: 'translation' },
  addFeedOpen: false,
  editFeedId: null,
  toasts: [],
  countsVersion: 0,
  patches: {},
  sidebarCollapsed: readInitialCollapsed(),
  refreshing: null,
  prefs: {
    sidebarShowUnreadCount: true,
    hideReadFeeds: false,
    reduceMotion: false,
    showTokenEstimate: false,
    autoTranslateTitles: false,
    listTitleMode: 'bilingual'
  },

  bumpCounts: () => set((s) => ({ countsVersion: s.countsVersion + 1 })),
  patchArticle: (id, patch) => set((s) => ({ patches: { ...s.patches, [id]: { ...s.patches[id], ...patch } } })),
  setScope: (scope) => set({ scope, selectedArticleId: null, patches: {} }),
  setUnreadOnly: (unreadOnly) => set({ unreadOnly, patches: {} }),
  selectArticle: (selectedArticleId) => set({ selectedArticleId }),
  skimMode: false,
  setSkimMode: (skimMode) => set({ skimMode }),
  invalidate: () => set((s) => ({ dataVersion: s.dataVersion + 1 })),
  openSettings: (tab) => set((s) => ({ settings: { open: true, tab: tab ?? s.settings.tab } })),
  closeSettings: () => set((s) => ({ settings: { ...s.settings, open: false } })),
  setAddFeedOpen: (addFeedOpen) => set({ addFeedOpen }),
  setEditFeedId: (editFeedId) => set({ editFeedId }),
  toggleSidebar: () =>
    set((s) => {
      const next = !s.sidebarCollapsed
      try {
        localStorage.setItem('verso.sidebarCollapsed', next ? '1' : '0')
      } catch {
        /* 忽略 */
      }
      return { sidebarCollapsed: next }
    }),
  setRefreshing: (refreshing) => set({ refreshing }),
  setPrefs: (p) => set((s) => ({ prefs: { ...s.prefs, ...p } })),
  toast: (t) => set((s) => ({ toasts: [...s.toasts, { ...t, id: ++toastSeq }] })),
  dismissToast: (id) => set((s) => ({ toasts: s.toasts.filter((x) => x.id !== id) }))
}))

/** 组件外调用：toast('已复制链接') */
export const toast = (message: string, extra?: Omit<Toast, 'id' | 'message'>): void => useUi.getState().toast({ message, ...extra })
