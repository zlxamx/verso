import { useEffect, useState } from 'react'
import type { Settings } from '@shared/api'
import { ToastViewport } from './components/ui'
import { AddFeedDialog } from './features/feeds/AddFeedDialog'
import { EditFeedDialog } from './features/feeds/EditFeedDialog'
import { ArticleList } from './features/list/ArticleList'
import { PlayerHost } from './features/player'
import { Reader } from './features/reader/Reader'
import { SettingsDialog } from './features/settings/SettingsDialog'
import { Sidebar } from './features/sidebar/Sidebar'
import { call, verso } from './lib/api'
import { useFeedsSync } from './stores/feeds'
import { useUi } from './stores/ui'

/** 主题跟随设置；设置改了之后会调用 invalidate()，这里随 dataVersion 重新读取 */
function useTheme(): void {
  const version = useUi((s) => s.dataVersion)
  const [theme, setTheme] = useState<Settings['theme']>('system')

  useEffect(() => {
    void call(verso.settings.get()).then((s) => setTheme(s.theme))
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

export function App(): React.JSX.Element {
  useTheme()
  useScrollingClass()
  useFeedsSync()
  return (
    <div className="flex h-full overflow-hidden bg-bg text-ink">
      <Sidebar />
      <ArticleList />
      <Reader />
      <SettingsDialog />
      <AddFeedDialog />
      <EditFeedDialog />
      <PlayerHost />
      <ToastViewport />
    </div>
  )
}
