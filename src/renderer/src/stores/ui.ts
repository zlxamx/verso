import { create } from 'zustand'
import type { Scope } from '@shared/api'

export type SettingsTab = 'general' | 'appearance' | 'subscriptions' | 'translation' | 'about'

export interface Toast {
  id: number
  message: string
  action?: { label: string; run: () => void }
  /** 毫秒，默认 4000 */
  duration?: number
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

  setScope(scope: Scope): void
  setUnreadOnly(v: boolean): void
  selectArticle(id: number | null): void
  invalidate(): void
  openSettings(tab?: SettingsTab): void
  closeSettings(): void
  setAddFeedOpen(open: boolean): void
  setEditFeedId(id: number | null): void
  toast(t: Omit<Toast, 'id'>): void
  dismissToast(id: number): void
}

let toastSeq = 0

export const useUi = create<UiState>((set) => ({
  scope: { type: 'all' },
  unreadOnly: true,
  selectedArticleId: null,
  dataVersion: 0,
  settings: { open: false, tab: 'translation' },
  addFeedOpen: false,
  editFeedId: null,
  toasts: [],

  setScope: (scope) => set({ scope, selectedArticleId: null }),
  setUnreadOnly: (unreadOnly) => set({ unreadOnly }),
  selectArticle: (selectedArticleId) => set({ selectedArticleId }),
  invalidate: () => set((s) => ({ dataVersion: s.dataVersion + 1 })),
  openSettings: (tab) => set((s) => ({ settings: { open: true, tab: tab ?? s.settings.tab } })),
  closeSettings: () => set((s) => ({ settings: { ...s.settings, open: false } })),
  setAddFeedOpen: (addFeedOpen) => set({ addFeedOpen }),
  setEditFeedId: (editFeedId) => set({ editFeedId }),
  toast: (t) => set((s) => ({ toasts: [...s.toasts, { ...t, id: ++toastSeq }] })),
  dismissToast: (id) => set((s) => ({ toasts: s.toasts.filter((x) => x.id !== id) }))
}))

/** 组件外调用：toast('已复制链接') */
export const toast = (message: string, extra?: Omit<Toast, 'id' | 'message'>): void => useUi.getState().toast({ message, ...extra })
