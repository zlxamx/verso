// 设置弹窗（全面对齐 Folo settings modal：品牌侧栏、胶囊开关、色盘、排版档位、全分页统一行布局）

import * as RDialog from '@radix-ui/react-dialog'
import { BookOpen, Check, Info, Languages, Monitor, Moon, Palette, RefreshCw, Rss, Settings as SettingsIcon, Sun, X } from 'lucide-react'
import { Fragment, useEffect, useRef, useState, type ComponentType, type ReactNode } from 'react'
import type { AccentColor, MonthUsage, ReaderFontSize, ReaderLineHeight, Settings } from '@shared/api'
import { SegmentedControl, Select, Switch, TextInput } from '../../components/hero'
import { Button, cx, IconButton } from '../../components/ui'
import { ApiError, call, errorMessage, useVersoEvent, verso } from '../../lib/api'
import { tokens } from '../../lib/format'
import { useFeeds } from '../../stores/feeds'
import { toast, useUi, type SettingsTab } from '../../stores/ui'

const TABS: Array<{ id: SettingsTab; label: string; icon: ComponentType<{ size?: number; className?: string }> }> = [
  { id: 'general', label: '通用', icon: SettingsIcon },
  { id: 'appearance', label: '外观', icon: Palette },
  { id: 'subscriptions', label: '订阅', icon: Rss },
  { id: 'translation', label: '翻译', icon: Languages },
  { id: 'about', label: '关于', icon: Info }
]

const ACCENT_SWATCHES: Array<{ id: AccentColor; label: string; hex: string }> = [
  { id: 'blue', label: 'Verso 蓝', hex: '#3150c9' },
  { id: 'orange', label: '活力橙', hex: '#ff5c00' },
  { id: 'teal', label: '青绿', hex: '#0d9488' },
  { id: 'purple', label: '紫罗兰', hex: '#7c3aed' },
  { id: 'pink', label: '玫瑰粉', hex: '#db2777' },
  { id: 'amber', label: '琥珀金', hex: '#d97706' },
  { id: 'slate', label: '石板灰', hex: '#475569' }
]

function SettingGroup({ title, children }: { title: string; children: ReactNode }): React.JSX.Element {
  return (
    <section className="flex flex-col gap-3">
      <h3 className="m-0 text-xs font-medium text-faint">{title}</h3>
      <div className="flex flex-col gap-4">{children}</div>
    </section>
  )
}

function SettingRow({
  label,
  htmlFor,
  description,
  children
}: {
  label: string
  htmlFor?: string
  description?: ReactNode
  children: ReactNode
}): React.JSX.Element {
  return (
    <div className="flex items-center justify-between gap-6">
      <div className="min-w-0 flex-1">
        {htmlFor ? (
          <label htmlFor={htmlFor} className="block text-[13px] font-medium text-ink">
            {label}
          </label>
        ) : (
          <div className="text-[13px] font-medium text-ink">{label}</div>
        )}
        {description && <div className="mt-0.5 text-xs leading-[18px] text-faint">{description}</div>}
      </div>
      <div className="shrink-0">{children}</div>
    </div>
  )
}

// ---------- 各分类 ----------

function General({ s, update }: { s: Settings; update(p: Partial<Settings>): void }): React.JSX.Element {
  return (
    <div className="flex flex-col gap-7">
      <SettingGroup title="应用程序">
        <SettingRow label="开机时启动" htmlFor="launch-at-login" description="登录 macOS 时自动打开 Verso。">
          <Switch id="launch-at-login" checked={s.launchAtLogin} onCheckedChange={(v) => update({ launchAtLogin: v })} />
        </SettingRow>
      </SettingGroup>

      <SettingGroup title="订阅与刷新">
        <SettingRow
          label="自动刷新间隔"
          htmlFor="refresh-interval"
          description="App 打开时按这个间隔刷新全部订阅。刷新不会自动翻译。"
        >
          <Select
            id="refresh-interval"
            className="w-[150px]"
            value={s.refreshIntervalMin}
            onChange={(refreshIntervalMin) => update({ refreshIntervalMin })}
            options={[
              { value: 0, label: '只手动刷新' },
              { value: 15, label: '每 15 分钟' },
              { value: 30, label: '每 30 分钟' },
              { value: 60, label: '每 60 分钟' }
            ]}
          />
        </SettingRow>

        <SettingRow
          label="隐藏已读订阅源"
          htmlFor="hide-read-feeds"
          description="开启「只看未读」时，在侧栏隐藏没有未读文章的订阅源和空文件夹。"
        >
          <Switch id="hide-read-feeds" checked={s.hideReadFeeds} onCheckedChange={(v) => update({ hideReadFeeds: v })} />
        </SettingRow>
      </SettingGroup>
    </div>
  )
}

function Appearance({ s, update }: { s: Settings; update(p: Partial<Settings>): void }): React.JSX.Element {
  return (
    <div className="flex flex-col gap-7">
      <SettingGroup title="通用">
        <SettingRow label="主题" description="调整应用的整体明暗外观。">
          <SegmentedControl
            ariaLabel="主题"
            value={s.theme}
            onChange={(theme) => update({ theme })}
            options={[
              {
                value: 'system',
                label: (
                  <>
                    <Monitor size={14} aria-hidden />
                    <span>跟随系统</span>
                  </>
                )
              },
              {
                value: 'light',
                label: (
                  <>
                    <Sun size={14} aria-hidden />
                    <span>亮色</span>
                  </>
                )
              },
              {
                value: 'dark',
                label: (
                  <>
                    <Moon size={14} aria-hidden />
                    <span>深色</span>
                  </>
                )
              }
            ]}
          />
        </SettingRow>

        <SettingRow label="强调色" description="选择界面高亮、按钮和正文链接的强调色。">
          <div role="radiogroup" aria-label="强调色" className="flex items-center gap-2">
            {ACCENT_SWATCHES.map((sw) => {
              const active = s.accentColor === sw.id
              return (
                <button
                  key={sw.id}
                  type="button"
                  role="radio"
                  aria-checked={active}
                  aria-label={sw.label}
                  title={sw.label}
                  onClick={() => update({ accentColor: sw.id })}
                  style={{ backgroundColor: sw.hex, outlineColor: active ? sw.hex : 'transparent' }}
                  className={cx(
                    'flex size-6 cursor-pointer items-center justify-center rounded-full border-0 text-white transition-transform hover:scale-108',
                    active && 'outline-2 outline-offset-2'
                  )}
                >
                  {active && <Check size={13} strokeWidth={2.6} aria-hidden />}
                </button>
              )
            })}
          </div>
        </SettingRow>

        <SettingRow label="减弱动画" htmlFor="reduce-motion" description="关闭弹窗、菜单、文件夹折叠与滑块的过渡动画。">
          <Switch id="reduce-motion" checked={s.reduceMotion} onCheckedChange={(v) => update({ reduceMotion: v })} />
        </SettingRow>
      </SettingGroup>

      <SettingGroup title="订阅列表">
        <SettingRow
          label="显示未读数"
          htmlFor="sidebar-unread-count"
          description="在订阅源和文件夹旁显示具体未读数字；关闭后仅显示极简未读圆点。"
        >
          <Switch
            id="sidebar-unread-count"
            checked={s.sidebarShowUnreadCount}
            onCheckedChange={(v) => update({ sidebarShowUnreadCount: v })}
          />
        </SettingRow>
      </SettingGroup>

      <SettingGroup title="系统集成">
        <SettingRow
          label="Dock 图标显示未读数"
          htmlFor="dock-badge"
          description="在 macOS 程序坞图标上以红色徽章显示未读文章总数。"
        >
          <Switch id="dock-badge" checked={s.showDockBadge} onCheckedChange={(v) => update({ showDockBadge: v })} />
        </SettingRow>
      </SettingGroup>

      <SettingGroup title="排版">
        <SettingRow label="正文字体" description="调整阅读标题与正文使用的字体风格。">
          <SegmentedControl
            ariaLabel="正文字体"
            value={s.readerFont}
            onChange={(readerFont) => update({ readerFont })}
            options={[
              { value: 'sans', label: '默认（无衬线）' },
              { value: 'serif', label: '书刊衬线' }
            ]}
          />
        </SettingRow>

        <SettingRow label="正文字号" htmlFor="reader-font-size" description="调整正文默认文字大小。">
          <Select
            id="reader-font-size"
            className="w-[150px]"
            value={s.readerFontSize}
            onChange={(readerFontSize) => update({ readerFontSize: readerFontSize as ReaderFontSize })}
            options={[
              { value: 15, label: '紧凑（15px）' },
              { value: 16, label: '默认（16px）' },
              { value: 17, label: '舒适（17px）' },
              { value: 18, label: '大字（18px）' }
            ]}
          />
        </SettingRow>

        <SettingRow label="正文行高" description="调整文章段落内的文本行间距。">
          <SegmentedControl<ReaderLineHeight>
            ariaLabel="正文行高"
            value={s.readerLineHeight}
            onChange={(readerLineHeight) => update({ readerLineHeight })}
            options={[
              { value: 'compact', label: '紧凑' },
              { value: 'normal', label: '默认' },
              { value: 'relaxed', label: '宽松' }
            ]}
          />
        </SettingRow>
      </SettingGroup>
    </div>
  )
}

function Subscriptions(): React.JSX.Element {
  const [progress, setProgress] = useState<{ done: number; total: number } | null>(null)
  const [importing, setImporting] = useState(false)
  const hasFeeds = useFeeds((f) => f.feeds.length > 0)
  useVersoEvent('opml:progress', (p) => setProgress(p))

  const doImport = (): void => {
    setImporting(true)
    setProgress(null)
    void call(verso.opml.import())
      .then(
        (r) => {
          if (r.feeds || r.folders || r.skipped) {
            toast(`导入了 ${r.feeds} 个订阅${r.skipped ? `，跳过 ${r.skipped} 个已订阅的` : ''}`)
            useUi.getState().invalidate()
          }
        },
        (e: unknown) => {
          if (!(e instanceof ApiError && e.code === 'CANCELLED')) toast(errorMessage(e))
        }
      )
      .finally(() => {
        setImporting(false)
        setProgress(null)
      })
  }

  const doExport = (): void => {
    void call(verso.opml.export()).then(
      (r) => toast(`已导出到 ${r.path}`),
      (e: unknown) => {
        if (!(e instanceof ApiError && e.code === 'CANCELLED')) toast(errorMessage(e))
      }
    )
  }

  return (
    <div className="flex flex-col gap-7">
      <SettingGroup title="OPML 迁移">
        <SettingRow
          label="导入 OPML"
          description={
            importing
              ? progress
                ? `正在导入 ${progress.done}/${progress.total}…`
                : '等待选择文件…'
              : '从其他阅读器导出的 OPML 文件里导入订阅和文件夹，已订阅过的会自动跳过。'
          }
        >
          <div className="flex items-center gap-2">
            {importing && progress && (
              <Button size="sm" onClick={() => void verso.opml.cancel()}>
                取消
              </Button>
            )}
            <Button variant="primary" loading={importing} onClick={doImport}>
              选择 OPML 文件…
            </Button>
          </div>
        </SettingRow>

        <SettingRow label="导出 OPML" description="把全部订阅和文件夹导出成标准 OPML 文件，便于备份或迁移到其他阅读器。">
          <Button disabled={!hasFeeds} onClick={doExport}>
            导出…
          </Button>
        </SettingRow>
      </SettingGroup>
    </div>
  )
}

function Translation({ s, setS, update, escGuard }: { s: Settings; setS(s: Settings): void; update(p: Partial<Settings>): void; escGuard: React.MutableRefObject<(() => boolean) | null> }): React.JSX.Element {
  const [editingKey, setEditingKey] = useState(!s.apiKey.configured)
  const [keyDraft, setKeyDraft] = useState('')
  const [keyError, setKeyError] = useState<string | null>(null)
  const [baseUrl, setBaseUrl] = useState(s.baseUrl)
  const [model, setModel] = useState(s.model)
  const [models, setModels] = useState<string[]>(['deepseek-flash', 'deepseek-v4-pro'])
  const [loadingModels, setLoadingModels] = useState(false)
  const [test, setTest] = useState<{ state: 'idle' | 'testing' | 'ok' | 'fail'; text: string }>({ state: 'idle', text: '' })
  const [usage, setUsage] = useState<MonthUsage | null>(null)
  const [price, setPrice] = useState<Record<PriceKey, string>>(() => priceDraft(s.price))
  const keyRef = useRef<HTMLInputElement>(null)

  useEffect(() => {
    void call(verso.usage.month()).then(setUsage, () => {})
    setPrice(priceDraft(s.price)) // 清空后回到默认价时同步输入框
  }, [s.price])

  useEffect(() => {
    if (editingKey) keyRef.current?.focus()
  }, [editingKey])

  // Esc：正在编辑 Key 时先退出编辑，不关闭弹窗（返回 true 表示已处理）
  useEffect(() => {
    escGuard.current = () => {
      if (editingKey && s.apiKey.configured) {
        cancelKey()
        return true
      }
      return false
    }
    return () => {
      escGuard.current = null
    }
  })

  const saveKey = (): void => {
    if (!keyDraft.trim()) {
      setKeyError('请粘贴 API Key。')
      return
    }
    void call(verso.settings.setApiKey(keyDraft)).then(
      (next) => {
        setS(next)
        setEditingKey(false)
        setKeyDraft('')
        setKeyError(null)
        runTest() // 换了 Key 就顺手测一次，不用再去点「测试」
      },
      (e: unknown) => setKeyError(errorMessage(e))
    )
  }

  const cancelKey = (): void => {
    setEditingKey(false)
    setKeyDraft('')
    setKeyError(null)
  }

  const refreshModels = (): void => {
    setLoadingModels(true)
    void call(verso.settings.listModels())
      .then(
        (list) => {
          if (list.length) setModels(list)
          toast(`拉取到 ${list.length} 个模型`)
        },
        (e: unknown) => toast(errorMessage(e))
      )
      .finally(() => setLoadingModels(false))
  }

  const runTest = (): void => {
    setTest({ state: 'testing', text: '正在测试连接…' })
    void call(verso.settings.testConnection()).then(
      (r) => setTest({ state: 'ok', text: `连接正常，模型可用（${(r.latencyMs / 1000).toFixed(1)} 秒）` }),
      (e: unknown) => {
        const code = e instanceof ApiError ? e.code : 'INTERNAL'
        const text =
          code === 'NO_KEY'
            ? '还没有设置 API Key。'
            : code === 'AUTH'
              ? '连接失败：API Key 未通过验证（401）。请检查 Key 和接口地址。'
              : `连接失败：${errorMessage(e)}`
        setTest({ state: 'fail', text })
      }
    )
  }

  const savePrice = (): void => {
    const parse = (v: string): number | null => {
      const n = Number(v)
      return v.trim() === '' || !Number.isFinite(n) || n < 0 ? null : n
    }
    const next = Object.fromEntries(PRICE_KEYS.map((k) => [k, parse(price[k])])) as Record<PriceKey, number | null>
    update({ price: next })
  }

  const testCls = test.state === 'ok' ? 'text-ok' : test.state === 'fail' ? 'text-danger' : 'text-faint'

  return (
    <div className="flex flex-col gap-7">
      <SettingGroup title="服务连接">
        <SettingRow
          label="API Key"
          htmlFor="api-key"
          description={
            keyError ? (
              <span className="text-danger">{keyError}</span>
            ) : (
              <>
                加密保存在 macOS 钥匙串中，只在翻译和测试连接时发送。
                <button type="button" className="cursor-pointer border-0 bg-transparent p-0 text-accent hover:underline" onClick={() => void verso.app.openExternal('https://platform.deepseek.com')}>
                  申请 Key
                </button>
              </>
            )
          }
        >
          {editingKey ? (
            <div className="flex items-center gap-1.5">
              <TextInput
                ref={keyRef}
                id="api-key"
                type="password"
                placeholder="sk-…"
                autoComplete="off"
                value={keyDraft}
                onChange={(e) => setKeyDraft(e.target.value)}
                onKeyDown={(e) => e.key === 'Enter' && saveKey()}
                className="h-8 w-[200px] font-mono text-xs"
              />
              <Button variant="primary" onClick={saveKey}>
                保存
              </Button>
              {s.apiKey.configured && <Button onClick={cancelKey}>取消</Button>}
            </div>
          ) : (
            <div className="flex items-center gap-2">
              <span id="api-key" className="rounded-md bg-side px-2.5 py-1 font-mono text-xs text-muted">
                {s.apiKey.masked}
              </span>
              <Button onClick={() => setEditingKey(true)}>更换</Button>
            </div>
          )}
        </SettingRow>

        <SettingRow label="接口地址" htmlFor="base-url" description="保持默认即可；换用其他兼容 OpenAI 接口的服务时再修改。">
          <TextInput
            id="base-url"
            type="url"
            value={baseUrl}
            onChange={(e) => setBaseUrl(e.target.value)}
            onBlur={() => baseUrl.trim() !== s.baseUrl && update({ baseUrl: baseUrl.trim() })}
            className="h-8 w-[240px] text-xs"
          />
        </SettingRow>

        <SettingRow label="模型" htmlFor="model" description="建议用对话模型；推理模型更慢、更贵，翻译通常用不上。">
          <div className="flex items-center gap-1.5">
            <TextInput
              id="model"
              list="model-options"
              value={model}
              onChange={(e) => setModel(e.target.value)}
              onBlur={() => model.trim() && model.trim() !== s.model && update({ model: model.trim() })}
              className="h-8 w-[202px] text-xs"
            />
            <datalist id="model-options">
              {models.map((m) => (
                <option key={m} value={m} />
              ))}
            </datalist>
            <IconButton label="从接口刷新模型列表" className="size-8 border border-line" onClick={refreshModels} disabled={loadingModels || !s.apiKey.configured}>
              <RefreshCw size={14} className={cx(loadingModels && 'animate-spin')} />
            </IconButton>
          </div>
        </SettingRow>

        <SettingRow
          label="测试连接"
          description={
            <span role="status" className={testCls}>
              {test.text || (s.apiKey.configured ? '用当前的 Key、接口地址和模型发一次很短的请求。' : '先填写 API Key。')}
            </span>
          }
        >
          <Button loading={test.state === 'testing'} disabled={!s.apiKey.configured} onClick={runTest}>
            测试
          </Button>
        </SettingRow>
      </SettingGroup>

      <SettingGroup title="正文翻译">
        <SettingRow
          label="译文风格"
          description={
            s.translationStyle === 'fluent'
              ? '读起来像中文母语写的，适合博客、评论和新闻。'
              : '贴近原文句式，专业术语保留英文对照，适合技术文档。'
          }
        >
          <SegmentedControl
            ariaLabel="译文风格"
            value={s.translationStyle}
            onChange={(translationStyle) => update({ translationStyle })}
            options={[
              { value: 'fluent', label: '流畅自然' },
              { value: 'literal', label: '严谨直译' }
            ]}
          />
        </SettingRow>
        <SettingRow label="译文引用样式" htmlFor="zh-quote" description="译文左侧加竖线缩进，和原文区分开；关闭后译文作为普通段落显示。">
          <Switch id="zh-quote" checked={s.translationQuoteStyle} onCheckedChange={(v) => update({ translationQuoteStyle: v })} />
        </SettingRow>
        <SettingRow label="显示预计 tokens" htmlFor="token-estimate" description="在阅读页的翻译按钮旁显示本篇预计消耗的 tokens。">
          <Switch id="token-estimate" checked={s.showTokenEstimate} onCheckedChange={(v) => update({ showTokenEstimate: v })} />
        </SettingRow>
      </SettingGroup>

      <SettingGroup title="列表标题">
        <SettingRow label="自动翻译列表标题" htmlFor="auto-titles" description="英文标题自动翻译成中文。关闭时可以用列表顶部的翻译按钮临时翻译。">
          <Switch id="auto-titles" checked={s.autoTranslateTitles} onCheckedChange={(v) => update({ autoTranslateTitles: v })} />
        </SettingRow>
        <SettingRow
          label="标题显示方式"
          description={s.listTitleMode === 'bilingual' ? '原标题下方显示中文译文。' : '有译文时只显示中文标题，没有译文的仍显示原标题。'}
        >
          <SegmentedControl
            ariaLabel="标题显示方式"
            value={s.listTitleMode}
            onChange={(listTitleMode) => update({ listTitleMode })}
            options={[
              { value: 'bilingual', label: '双语' },
              { value: 'translation-only', label: '只看译文' }
            ]}
          />
        </SettingRow>
      </SettingGroup>

      <SettingGroup title={`本月用量 · ${new Date().getMonth() + 1} 月 1 日起`}>
        <div className="grid grid-cols-3 overflow-hidden rounded-[10px] border border-line">
          {[
            { label: '翻译篇数', value: usage ? String(usage.articles) : '—' },
            { label: '输入 / 输出 tokens', value: usage ? `${tokens(usage.inputTokens)} / ${tokens(usage.outputTokens)}` : '—' },
            { label: '估算费用', value: usage?.estimatedCost != null ? `¥${usage.estimatedCost.toFixed(2)}` : '—' }
          ].map((c, i) => (
            <div key={c.label} className={cx('px-4 py-3', i > 0 && 'border-l border-line')}>
              <div className="text-xs text-faint">{c.label}</div>
              <div className="mt-1 text-lg font-semibold tabular-nums">{c.value}</div>
            </div>
          ))}
        </div>

        <SettingRow
          label="单价"
          description="元 / 百万 tokens，默认是 deepseek-flash 官网价。高峰为北京时间工作日 9–12 点、14–18 点；仅用于估算，不含缓存折扣，节假日按工作日算。"
        >
          <div className="grid grid-cols-[auto_auto_auto] items-center gap-x-2 gap-y-1.5 text-xs text-muted">
            <span />
            <span className="text-center">输入</span>
            <span className="text-center">输出</span>
            {(
              [
                ['高峰', 'inputPerM', 'outputPerM'],
                ['非高峰', 'offPeakInputPerM', 'offPeakOutputPerM']
              ] as const
            ).map(([label, ...keys]) => (
              <Fragment key={label}>
                <span className="pr-1 text-right">{label}</span>
                {keys.map((k) => (
                  <input
                    key={k}
                    type="number"
                    min={0}
                    step={0.01}
                    aria-label={`${label}${k.toLowerCase().includes('input') ? '输入' : '输出'}单价`}
                    value={price[k]}
                    onChange={(e) => setPrice((p) => ({ ...p, [k]: e.target.value }))}
                    onBlur={savePrice}
                    className="h-7 w-[72px] rounded-md border border-line bg-field px-2 text-xs tabular-nums text-ink outline-none focus:border-accent"
                  />
                ))}
              </Fragment>
            ))}
          </div>
        </SettingRow>
      </SettingGroup>
    </div>
  )
}

const PRICE_KEYS = ['inputPerM', 'outputPerM', 'offPeakInputPerM', 'offPeakOutputPerM'] as const
type PriceKey = (typeof PRICE_KEYS)[number]

function priceDraft(p: Settings['price']): Record<PriceKey, string> {
  return Object.fromEntries(PRICE_KEYS.map((k) => [k, p[k]?.toString() ?? ''])) as Record<PriceKey, string>
}

const SHORTCUTS: Array<[string, string]> = [
  ['J / K', '下一篇 / 上一篇'],
  ['M', '标为已读 / 未读'],
  ['S', '添加 / 取消星标'],
  ['V', '在浏览器中打开'],
  ['R', '刷新当前范围'],
  ['L', '速览模式'],
  ['E', '编辑当前订阅'],
  ['Space', '正文向下翻页（Shift 向上）'],
  ['[', '收起 / 展开侧栏'],
  ['⌘ ,', '打开设置']
]

function About(): React.JSX.Element {
  const [version, setVersion] = useState('')
  useEffect(() => {
    void call(verso.app.version()).then(setVersion, () => {})
  }, [])
  return (
    <div className="flex flex-col gap-7">
      <SettingGroup title="应用信息">
        <SettingRow
          label="Verso"
          description="本地优先的 RSS 阅读器，使用你自己的 DeepSeek API Key 进行双语对照阅读。所有数据仅保存在本机。"
        >
          {version && <span className="rounded-md bg-side px-2.5 py-1 font-mono text-xs text-muted">v{version}</span>}
        </SettingRow>
      </SettingGroup>

      <SettingGroup title="快捷键">
        {SHORTCUTS.map(([keys, what]) => (
          <SettingRow key={what} label={what}>
            <kbd className="rounded-md bg-side px-2 py-0.5 font-mono text-xs text-muted">{keys}</kbd>
          </SettingRow>
        ))}
      </SettingGroup>

      <SettingGroup title="本地存储">
        <SettingRow label="数据目录" description="订阅、文章和译文缓存都保存在数据目录的 rss.db 文件中，直接备份该文件即可。">
          <Button onClick={() => void verso.app.openDataDir()}>打开数据目录</Button>
        </SettingRow>
      </SettingGroup>
    </div>
  )
}

// ---------- 弹窗 ----------

export function SettingsDialog(): React.JSX.Element {
  const { open, tab } = useUi((s) => s.settings)
  const [s, setS] = useState<Settings | null>(null)
  const escGuard = useRef<(() => boolean) | null>(null)

  useEffect(() => {
    if (open) void call(verso.settings.get()).then(setS, (e: unknown) => toast(errorMessage(e)))
  }, [open])

  const update = (patch: Partial<Settings>): void => {
    const { apiKey: _ignored, ...rest } = patch
    void call(verso.settings.update(rest)).then(
      (next) => {
        setS(next)
        useUi.getState().invalidate()
      },
      (e: unknown) => toast(errorMessage(e))
    )
  }

  const activeTab = TABS.find((t) => t.id === tab)
  const title = activeTab?.label ?? ''
  const ActiveIcon = activeTab?.icon

  return (
    <RDialog.Root open={open} onOpenChange={(o) => !o && useUi.getState().closeSettings()}>
      <RDialog.Portal>
        <RDialog.Overlay className="verso-overlay fixed inset-0 z-40 bg-backdrop backdrop-blur-[1px]" />
        <RDialog.Content
          aria-describedby={undefined}
          onEscapeKeyDown={(e) => {
            if (escGuard.current?.()) e.preventDefault()
          }}
          className="verso-dialog fixed left-1/2 top-1/2 z-50 flex h-[min(700px,90vh)] w-[880px] -translate-x-1/2 -translate-y-1/2 overflow-hidden rounded-[14px] border border-line/60 bg-bg text-ink shadow-[0_24px_64px_rgba(0,0,0,.24)] outline-none"
        >
          <nav aria-label="设置分类" className="flex w-[192px] shrink-0 flex-col gap-0.5 border-r border-line bg-side px-2.5 py-5">
            <RDialog.Title className="m-0 mb-3 flex items-center gap-2 px-2.5 text-[15px] font-bold tracking-tight">
              <span className="flex size-6 items-center justify-center rounded-[6px] bg-accent text-on-accent shadow-xs" aria-hidden>
                <BookOpen size={14} strokeWidth={2.3} />
              </span>
              <span>Verso</span>
            </RDialog.Title>
            {TABS.map((t) => {
              const Icon = t.icon
              const active = t.id === tab
              return (
                <button
                  key={t.id}
                  type="button"
                  aria-current={active ? 'page' : undefined}
                  onClick={() => useUi.getState().openSettings(t.id)}
                  className={cx(
                    'flex h-8 items-center gap-2.5 rounded-lg px-2.5 text-left text-[13px] font-medium transition-colors',
                    active ? 'bg-sel text-ink' : 'text-ink/85 hover:bg-sel/50'
                  )}
                >
                  <Icon size={16} className="shrink-0 text-accent" aria-hidden />
                  <span>{t.label}</span>
                </button>
              )
            })}
          </nav>
          <div className="flex min-w-0 flex-1 flex-col">
            <header className="flex h-14 shrink-0 items-center justify-between pl-8 pr-4">
              <h2 className="m-0 flex items-center gap-2 text-base font-semibold">
                {ActiveIcon && <ActiveIcon size={16} className="shrink-0 text-accent" aria-hidden />}
                <span>{title}</span>
              </h2>
              <RDialog.Close asChild>
                <IconButton label="关闭（Esc）">
                  <X size={16} />
                </IconButton>
              </RDialog.Close>
            </header>
            <div className="min-h-0 flex-1 overflow-y-auto px-8 pb-8 pt-3">
              {!s ? null : tab === 'general' ? (
                <General s={s} update={update} />
              ) : tab === 'appearance' ? (
                <Appearance s={s} update={update} />
              ) : tab === 'subscriptions' ? (
                <Subscriptions />
              ) : tab === 'translation' ? (
                <Translation key={String(s.apiKey.configured)} s={s} setS={setS} update={update} escGuard={escGuard} />
              ) : (
                <About />
              )}
            </div>
          </div>
        </RDialog.Content>
      </RDialog.Portal>
    </RDialog.Root>
  )
}
