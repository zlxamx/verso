import { lazy, Suspense, useEffect, useState, type PointerEvent } from 'react'
import type { ReaderLineHeight, Settings } from '@shared/api'
import { cx, ToastViewport } from './components/ui'
import { ArticleList } from './features/list/ArticleList'
import { PlayerHost } from './features/player'
import { Reader } from './features/reader/Reader'
import { Sidebar } from './features/sidebar/Sidebar'
import { call, useVersoEvent, verso } from './lib/api'
import { refreshScope, takeManualRefresh } from './lib/refresh'
import { useFeeds, useFeedsSync } from './stores/feeds'
import { toast, useUi } from './stores/ui'

const LazySettingsDialog = lazy(async () => {
  const m = await import('./features/settings/SettingsDialog')
  return { default: m.SettingsDialog }
})
const LazyAddFeedDialog = lazy(async () => {
  const m = await import('./features/feeds/AddFeedDialog')
  return { default: m.AddFeedDialog }
})
const LazyEditFeedDialog = lazy(async () => {
  const m = await import('./features/feeds/EditFeedDialog')
  return { default: m.EditFeedDialog }
})

const LINE_HEIGHT_MAP: Record<ReaderLineHeight, string> = {
  compact: '1.62',
  normal: '1.75',
  relaxed: '1.9'
}

const DEFAULT_SIDEBAR_W = 256
const DEFAULT_LIST_W = 340

function readStoredWidth(key: string, fallback: number, min: number, max: number): number {
  try {
    const raw = Number(localStorage.getItem(key))
    if (Number.isFinite(raw) && raw >= min && raw <= max) return Math.round(raw)
  } catch {
    /* 忽略 */
  }
  return fallback
}

/** 主题、强调色、排版档位与侧栏偏好跟随设置实时同步 */
function useAppearanceSync(): void {
  const version = useUi((s) => s.dataVersion)
  const [theme, setTheme] = useState<Settings['theme']>('system')

  useEffect(() => {
    void call(verso.settings.get()).then((s) => {
      setTheme(s.theme)
      const root = document.documentElement
      root.classList.toggle('verso-serif', s.readerFont === 'serif')
      if (s.accentColor && s.accentColor !== 'blue') {
        root.dataset['accent'] = s.accentColor
      } else {
        delete root.dataset['accent']
      }
      if (s.reduceMotion) {
        root.dataset['reduceMotion'] = 'true'
      } else {
        delete root.dataset['reduceMotion']
      }
      if (s.translationQuoteStyle) {
        delete root.dataset['zhQuote']
      } else {
        root.dataset['zhQuote'] = 'off'
      }
      root.style.setProperty('--reader-font-size', `${s.readerFontSize}px`)
      root.style.setProperty('--reader-line-height', LINE_HEIGHT_MAP[s.readerLineHeight] ?? '1.75')
      useUi.getState().setPrefs({
        sidebarShowUnreadCount: s.sidebarShowUnreadCount,
        hideReadFeeds: s.hideReadFeeds,
        reduceMotion: s.reduceMotion,
        showTokenEstimate: s.showTokenEstimate,
        autoTranslateTitles: s.autoTranslateTitles,
        listTitleMode: s.listTitleMode
      })
    })
  }, [version])

  useEffect(() => {
    const media = window.matchMedia('(prefers-color-scheme: dark)')
    const apply = (): void => {
      document.documentElement.classList.toggle('dark', theme === 'dark' || (theme === 'system' && media.matches))
    }
    apply()
    media.addEventListener('change', apply)
    return () => media.removeEventListener('change', apply)
  }, [theme])
}

/** 全局订阅刷新进度监听（侧栏收起时也能正常更新状态与提示） */
function useGlobalRefreshEvents(): void {
  useVersoEvent('feeds:refresh-progress', (p) => {
    useUi.getState().setRefreshing(p.done < p.total ? p : null)
  })
  useVersoEvent('feeds:refresh-done', (p) => {
    useUi.getState().setRefreshing(null)
    useUi.getState().invalidate()
    const manual = takeManualRefresh()
    const found = p.added > 0 ? `新增 ${p.added} 篇文章` : '已是最新'
    if (p.failed.length) toast(`${manual ? `${found}；` : ''}${p.failed.length} 个订阅源刷新失败，已在侧栏标出`)
    else if (manual) toast(p.added > 0 ? `刷新完成，${found}` : found)
  })
}

/** 滚动时给滚动的元素加上 verso-scrolling，滚动条短暂浮现，停下 0.8 秒后隐去 */
function useScrollingClass(): void {
  useEffect(() => {
    const timers = new WeakMap<Element, number>()
    const onScroll = (e: Event): void => {
      const el = e.target instanceof Element ? e.target : document.scrollingElement
      if (!el) return
      el.classList.add('verso-scrolling')
      window.clearTimeout(timers.get(el))
      timers.set(el, window.setTimeout(() => el.classList.remove('verso-scrolling'), 800))
    }
    document.addEventListener('scroll', onScroll, true)
    return () => document.removeEventListener('scroll', onScroll, true)
  }, [])
}

/** 阅读器标准键盘流（J/K 上下篇、M 已读、S 星标、V 原文、R 刷新、[ 侧栏、Space 翻页、⌘, 设置） */
function useGlobalHotkeys(): void {
  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent): void => {
      if (e.defaultPrevented || e.isComposing) return

      // ⌘, 打开设置弹窗
      if (e.metaKey && !e.ctrlKey && !e.altKey && e.key === ',') {
        e.preventDefault()
        const ui = useUi.getState()
        if (ui.settings.open) ui.closeSettings()
        else ui.openSettings()
        return
      }

      if (e.metaKey || e.ctrlKey || e.altKey) return

      const ui = useUi.getState()
      if (ui.settings.open || ui.addFeedOpen || ui.editFeedId !== null) return
      if (document.querySelector('[role="dialog"], [role="menu"]')) return

      const target = e.target as HTMLElement | null
      if (target) {
        const tag = target.tagName
        if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' || target.isContentEditable) return
        if (target.closest('[role="slider"]')) return
      }

      switch (e.key) {
        case 'l':
        case 'L':
          e.preventDefault()
          if (ui.skimMode) ui.selectArticle(null)
          ui.setSkimMode(!ui.skimMode)
          break
        case 'Enter':
          if (ui.skimMode && ui.selectedArticleId !== null && !target?.closest('button, a, input')) {
            e.preventDefault()
            ui.setSkimMode(false)
          }
          break
        case 'Escape':
          if (ui.skimMode) {
            e.preventDefault()
            ui.selectArticle(null)
            ui.setSkimMode(false)
          }
          break
        case '[':
          e.preventDefault()
          ui.toggleSidebar()
          break
        case 'j':
        case 'J':
          e.preventDefault()
          window.dispatchEvent(new CustomEvent('verso:nav-article', { detail: 1 }))
          break
        case 'k':
        case 'K':
          e.preventDefault()
          window.dispatchEvent(new CustomEvent('verso:nav-article', { detail: -1 }))
          break
        case 'm':
        case 'M':
          if (ui.selectedArticleId !== null) {
            e.preventDefault()
            window.dispatchEvent(new CustomEvent('verso:reader-action', { detail: 'toggle-read' }))
          }
          break
        case 's':
        case 'S':
          if (ui.selectedArticleId !== null) {
            e.preventDefault()
            window.dispatchEvent(new CustomEvent('verso:reader-action', { detail: 'toggle-star' }))
          }
          break
        case 'v':
        case 'V':
          if (ui.selectedArticleId !== null) {
            e.preventDefault()
            window.dispatchEvent(new CustomEvent('verso:reader-action', { detail: 'open-external' }))
          }
          break
        case 'e':
        case 'E':
          if (ui.scope.type === 'feed') {
            e.preventDefault()
            ui.setEditFeedId(ui.scope.id)
          }
          break
        case 'r':
        case 'R':
          if (!useFeeds.getState().feeds.length || ui.refreshing) break
          e.preventDefault()
          refreshScope(ui.scope)
          break
        case ' ': {
          if (target?.closest('button, a, [role="button"], [role="radio"], [role="switch"]')) break
          if (ui.selectedArticleId !== null) {
            e.preventDefault()
            window.dispatchEvent(new CustomEvent('verso:scroll-reader', { detail: e.shiftKey ? 'up' : 'down' }))
          }
          break
        }
      }
    }

    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [])
}

function ColumnResizer({
  ariaLabel,
  value,
  min,
  max,
  defaultValue,
  storageKey,
  onChange
}: {
  ariaLabel: string
  value: number
  min: number
  max: number
  defaultValue: number
  storageKey: string
  onChange(next: number): void
}): React.JSX.Element {
  const [dragging, setDragging] = useState(false)
  const [startState, setStartState] = useState<{ startX: number; startW: number } | null>(null)

  const clampW = (w: number): number => Math.max(min, Math.min(max, Math.round(w)))

  const persist = (w: number): void => {
    try {
      localStorage.setItem(storageKey, String(w))
    } catch {
      /* 忽略 */
    }
  }

  const onPointerDown = (e: PointerEvent<HTMLDivElement>): void => {
    if (e.button !== 0) return
    e.preventDefault()
    e.currentTarget.setPointerCapture(e.pointerId)
    setDragging(true)
    setStartState({ startX: e.clientX, startW: value })
  }

  const onPointerMove = (e: PointerEvent<HTMLDivElement>): void => {
    if (!startState) return
    const next = clampW(startState.startW + (e.clientX - startState.startX))
    onChange(next)
  }

  const finish = (e: PointerEvent<HTMLDivElement>): void => {
    if (!startState) return
    const finalW = clampW(startState.startW + (e.clientX - startState.startX))
    if (e.currentTarget.hasPointerCapture(e.pointerId)) {
      e.currentTarget.releasePointerCapture(e.pointerId)
    }
    setDragging(false)
    setStartState(null)
    onChange(finalW)
    persist(finalW)
  }

  return (
    <div
      role="separator"
      aria-orientation="vertical"
      aria-label={ariaLabel}
      title="拖拽调整宽度，双击恢复默认"
      onPointerDown={onPointerDown}
      onPointerMove={onPointerMove}
      onPointerUp={finish}
      onPointerCancel={finish}
      onDoubleClick={() => {
        onChange(defaultValue)
        persist(defaultValue)
      }}
      className="no-drag group relative z-20 w-px shrink-0 cursor-col-resize bg-line select-none"
    >
      <div
        className={cx(
          'absolute inset-y-0 -left-1 w-2.5 transition-colors duration-150',
          dragging ? 'bg-accent/45' : 'group-hover:bg-accent/25'
        )}
      />
    </div>
  )
}

export function App(): React.JSX.Element {
  useAppearanceSync()
  useGlobalRefreshEvents()
  useScrollingClass()
  useGlobalHotkeys()
  useFeedsSync()

  const sidebarCollapsed = useUi((s) => s.sidebarCollapsed)
  const skimMode = useUi((s) => s.skimMode)
  const settingsOpen = useUi((s) => s.settings.open)
  const addFeedOpen = useUi((s) => s.addFeedOpen)
  const editFeedOpen = useUi((s) => s.editFeedId !== null)
  const [everOpenedSettings, setEverOpenedSettings] = useState(false)
  const [everOpenedAdd, setEverOpenedAdd] = useState(false)
  const [everOpenedEdit, setEverOpenedEdit] = useState(false)
  const [sidebarWidth, setSidebarWidth] = useState(() => readStoredWidth('verso.sidebarWidth', DEFAULT_SIDEBAR_W, 190, 360))
  const [listWidth, setListWidth] = useState(() => readStoredWidth('verso.listWidth', DEFAULT_LIST_W, 280, 520))

  useEffect(() => {
    if (settingsOpen) setEverOpenedSettings(true)
  }, [settingsOpen])
  useEffect(() => {
    if (addFeedOpen) setEverOpenedAdd(true)
  }, [addFeedOpen])
  useEffect(() => {
    if (editFeedOpen) setEverOpenedEdit(true)
  }, [editFeedOpen])

  return (
    <div data-print="app" className="flex h-full overflow-hidden bg-bg text-ink">
      {!sidebarCollapsed && (
        <>
          <Sidebar width={sidebarWidth} />
          <ColumnResizer
            ariaLabel="调整侧栏宽度"
            value={sidebarWidth}
            min={190}
            max={360}
            defaultValue={DEFAULT_SIDEBAR_W}
            storageKey="verso.sidebarWidth"
            onChange={setSidebarWidth}
          />
        </>
      )}
      {skimMode ? (
        <ArticleList skim />
      ) : (
        <>
          <ArticleList width={listWidth} />
          <ColumnResizer
            ariaLabel="调整列表栏宽度"
            value={listWidth}
            min={280}
            max={520}
            defaultValue={DEFAULT_LIST_W}
            storageKey="verso.listWidth"
            onChange={setListWidth}
          />
          <Reader />
        </>
      )}
      <Suspense fallback={null}>
        {(settingsOpen || everOpenedSettings) && <LazySettingsDialog />}
        {(addFeedOpen || everOpenedAdd) && <LazyAddFeedDialog />}
        {(editFeedOpen || everOpenedEdit) && <LazyEditFeedDialog />}
      </Suspense>
      <PlayerHost />
      <ToastViewport />
    </div>
  )
}
