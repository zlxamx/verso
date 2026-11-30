import { useEffect, useState } from 'react'
import type { Settings } from '@shared/api'

// M0：三栏骨架 + 主题跟随设置。各栏内容在 M1 起逐步填充。

function useTheme(theme: Settings['theme'] | undefined): void {
  useEffect(() => {
    const media = window.matchMedia('(prefers-color-scheme: dark)')
    const apply = (): void => {
      const dark = theme === 'dark' || (theme !== 'light' && media.matches)
      document.documentElement.classList.toggle('dark', dark)
    }
    apply()
    media.addEventListener('change', apply)
    return () => media.removeEventListener('change', apply)
  }, [theme])
}

export function App(): React.JSX.Element {
  const [settings, setSettings] = useState<Settings | null>(null)
  const [error, setError] = useState<string | null>(null)

  useEffect(() => {
    void window.verso.settings.get().then((r) => (r.ok ? setSettings(r.data) : setError(r.error.message)))
  }, [])

  useTheme(settings?.theme)

  return (
    <div className="flex h-full overflow-hidden">
      <nav aria-label="订阅" className="flex w-64 shrink-0 flex-col border-r border-line bg-side">
        <div className="drag h-[52px] shrink-0" />
        <div className="px-4 text-[13px] text-faint">还没有订阅</div>
      </nav>

      <section aria-label="文章列表" className="flex w-[340px] shrink-0 flex-col border-r border-line bg-list">
        <div className="drag h-[52px] shrink-0" />
      </section>

      <main className="flex min-w-0 flex-1 flex-col bg-bg">
        <div className="drag h-[52px] shrink-0 border-b border-line" />
        <div className="flex flex-1 items-center justify-center p-6 text-center text-[13px] text-faint">
          {error ?? (settings ? `Verso 已就绪 · 主题：${settings.theme}` : '加载中…')}
        </div>
      </main>
    </div>
  )
}
