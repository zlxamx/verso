// 设置弹窗（设计稿 docs/design/Settings.dc.html）：通用、外观、订阅（OPML）、翻译、关于

import * as RDialog from '@radix-ui/react-dialog'
import { RefreshCw, X } from 'lucide-react'
import { useEffect, useRef, useState, type ReactNode } from 'react'
import type { MonthUsage, Settings } from '@shared/api'
import { Button, cx, Field, IconButton, Select, TextInput } from '../../components/ui'
import { ApiError, call, errorMessage, useVersoEvent, verso } from '../../lib/api'
import { tokens } from '../../lib/format'
import { toast, useUi, type SettingsTab } from '../../stores/ui'

const TABS: Array<{ id: SettingsTab; label: string }> = [
  { id: 'general', label: '通用' },
  { id: 'appearance', label: '外观' },
  { id: 'subscriptions', label: '订阅' },
  { id: 'translation', label: '翻译' },
  { id: 'about', label: '关于' }
]

function Section({ title, children }: { title: string; children: ReactNode }): React.JSX.Element {
  return (
    <section className="flex flex-col gap-3">
      <h3 className="m-0 text-[13px] font-semibold">{title}</h3>
      {children}
    </section>
  )
}

function Radio({ name, checked, onChange, label, hint }: { name: string; checked: boolean; onChange(): void; label: string; hint?: string }): React.JSX.Element {
  return (
    <label className="flex items-start gap-2.5 text-[13px] leading-5">
      <input type="radio" name={name} checked={checked} onChange={onChange} className="mt-[3px] accent-[var(--color-accent)]" />
      <span>
        <span className="font-medium">{label}</span>
        {hint && <span className="text-faint"> · {hint}</span>}
      </span>
    </label>
  )
}

// ---------- 各分类 ----------

function General({ s, update }: { s: Settings; update(p: Partial<Settings>): void }): React.JSX.Element {
  return (
    <Section title="自动刷新">
      <Field label="刷新间隔" htmlFor="refresh-interval" hint="App 打开时按这个间隔刷新全部订阅。刷新不会自动翻译。">
        <Select id="refresh-interval" className="max-w-[240px]" value={s.refreshIntervalMin} onChange={(e) => update({ refreshIntervalMin: Number(e.target.value) })}>
          <option value={0}>只手动刷新</option>
          <option value={15}>每 15 分钟</option>
          <option value={30}>每 30 分钟</option>
          <option value={60}>每 60 分钟</option>
        </Select>
      </Field>
    </Section>
  )
}

function Appearance({ s, update }: { s: Settings; update(p: Partial<Settings>): void }): React.JSX.Element {
  return (
    <Section title="主题">
      <fieldset className="m-0 flex flex-col gap-2 border-0 p-0">
        <legend className="sr-only">主题</legend>
        <Radio name="theme" checked={s.theme === 'system'} onChange={() => update({ theme: 'system' })} label="跟随系统" />
        <Radio name="theme" checked={s.theme === 'light'} onChange={() => update({ theme: 'light' })} label="浅色" />
        <Radio name="theme" checked={s.theme === 'dark'} onChange={() => update({ theme: 'dark' })} label="深色" />
      </fieldset>
    </Section>
  )
}

function Subscriptions(): React.JSX.Element {
  const [progress, setProgress] = useState<{ done: number; total: number } | null>(null)
  const [importing, setImporting] = useState(false)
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
    <div className="flex flex-col gap-6">
      <Section title="导入 OPML">
        <p className="m-0 text-[13px] leading-5 text-muted">从其他阅读器导出的 OPML 文件里导入订阅和文件夹。已经订阅过的会自动跳过，导入后会刷新一次。</p>
        <div className="flex items-center gap-3">
          <Button variant="primary" loading={importing} onClick={doImport}>
            选择 OPML 文件…
          </Button>
          {importing && (
            <>
              <span className="text-[13px] tabular-nums text-faint">{progress ? `正在导入 ${progress.done}/${progress.total}` : '等待选择文件…'}</span>
              {progress && <Button onClick={() => void verso.opml.cancel()}>取消</Button>}
            </>
          )}
        </div>
      </Section>
      <Section title="导出 OPML">
        <p className="m-0 text-[13px] leading-5 text-muted">把全部订阅和文件夹导出成标准 OPML 文件，可以导入到其他阅读器。</p>
        <div>
          <Button onClick={doExport}>导出…</Button>
        </div>
      </Section>
    </div>
  )
}

function Translation({ s, setS, update, escGuard }: { s: Settings; setS(s: Settings): void; update(p: Partial<Settings>): void; escGuard: React.MutableRefObject<(() => boolean) | null> }): React.JSX.Element {
  const [editingKey, setEditingKey] = useState(!s.apiKey.configured)
  const [keyDraft, setKeyDraft] = useState('')
  const [keyError, setKeyError] = useState<string | null>(null)
  const [baseUrl, setBaseUrl] = useState(s.baseUrl)
  const [model, setModel] = useState(s.model)
  const [models, setModels] = useState<string[]>(['deepseek-chat', 'deepseek-reasoner'])
  const [loadingModels, setLoadingModels] = useState(false)
  const [test, setTest] = useState<{ state: 'idle' | 'testing' | 'ok' | 'fail'; text: string }>({ state: 'idle', text: '' })
  const [usage, setUsage] = useState<MonthUsage | null>(null)
  const [price, setPrice] = useState({ input: s.price.inputPerM?.toString() ?? '', output: s.price.outputPerM?.toString() ?? '' })
  const keyRef = useRef<HTMLInputElement>(null)

  useEffect(() => {
    void call(verso.usage.month()).then(setUsage, () => {})
  }, [s.price.inputPerM, s.price.outputPerM])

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
        setTest({ state: 'idle', text: '' })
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
    update({ price: { inputPerM: parse(price.input), outputPerM: parse(price.output) } })
  }

  return (
    <div className="flex flex-col gap-[22px]">
      <Field
        label="API Key"
        htmlFor="api-key"
        error={keyError}
        hint={
          <>
            加密保存在 macOS 钥匙串中，只在翻译和测试连接时发送。还没有 Key？
            <button type="button" className="text-accent hover:underline" onClick={() => void verso.app.openExternal('https://platform.deepseek.com')}>
              去 DeepSeek 开放平台申请
            </button>
          </>
        }
      >
        {editingKey ? (
          <div className="flex gap-2">
            <TextInput
              ref={keyRef}
              id="api-key"
              type="password"
              placeholder="sk-…"
              autoComplete="off"
              value={keyDraft}
              onChange={(e) => setKeyDraft(e.target.value)}
              onKeyDown={(e) => e.key === 'Enter' && saveKey()}
              className="border-accent font-mono"
            />
            <Button variant="primary" className="h-9" onClick={saveKey}>
              保存
            </Button>
            {s.apiKey.configured && (
              <Button className="h-9" onClick={cancelKey}>
                取消
              </Button>
            )}
          </div>
        ) : (
          <div className="flex gap-2">
            <TextInput id="api-key" readOnly value={s.apiKey.masked ?? ''} className="bg-side font-mono text-muted" />
            <Button className="h-9" onClick={() => setEditingKey(true)}>
              更换
            </Button>
          </div>
        )}
      </Field>

      <div className="grid grid-cols-2 gap-4">
        <Field label="接口地址" htmlFor="base-url" hint="保持默认即可；使用其他兼容 OpenAI 接口的服务时再修改。">
          <TextInput
            id="base-url"
            type="url"
            value={baseUrl}
            onChange={(e) => setBaseUrl(e.target.value)}
            onBlur={() => baseUrl.trim() !== s.baseUrl && update({ baseUrl: baseUrl.trim() })}
          />
        </Field>
        <Field label="模型" htmlFor="model" hint="可以从列表选，也可以手动输入。建议用对话模型；推理模型更慢、更贵，翻译通常用不上。">
          <div className="flex gap-1.5">
            <TextInput
              id="model"
              list="model-options"
              value={model}
              onChange={(e) => setModel(e.target.value)}
              onBlur={() => model.trim() && model.trim() !== s.model && update({ model: model.trim() })}
            />
            <datalist id="model-options">
              {models.map((m) => (
                <option key={m} value={m} />
              ))}
            </datalist>
            <IconButton label="从接口刷新模型列表" className="size-9 border border-line" onClick={refreshModels} disabled={loadingModels}>
              <RefreshCw size={15} className={cx(loadingModels && 'animate-spin')} />
            </IconButton>
          </div>
        </Field>
      </div>

      <div className="flex items-center gap-3">
        <Button className="h-9" loading={test.state === 'testing'} onClick={runTest}>
          测试连接
        </Button>
        <span role="status" className={cx('text-[13px]', test.state === 'ok' ? 'text-ok' : test.state === 'fail' ? 'text-danger' : 'text-faint')}>
          {test.text}
        </span>
      </div>

      <fieldset className="m-0 flex flex-col gap-2 border-0 p-0">
        <legend className="mb-2 p-0 text-[13px] font-semibold">译文风格</legend>
        <Radio name="style" checked={s.translationStyle === 'fluent'} onChange={() => update({ translationStyle: 'fluent' })} label="流畅自然" hint="读起来像中文写的，适合博客和新闻" />
        <Radio name="style" checked={s.translationStyle === 'literal'} onChange={() => update({ translationStyle: 'literal' })} label="严谨直译" hint="贴近原文，术语保留英文，适合技术文档" />
      </fieldset>

      <div className="border-t border-line pt-5">
        <div className="flex items-baseline justify-between">
          <div className="text-[13px] font-semibold">本月用量</div>
          <div className="text-xs text-faint">{new Date().getMonth() + 1} 月 1 日起</div>
        </div>
        <div className="mt-3 grid grid-cols-3 gap-3">
          {[
            { label: '翻译篇数', value: usage ? String(usage.articles) : '—' },
            { label: '消耗 tokens（输入 / 输出）', value: usage ? `${tokens(usage.inputTokens)} / ${tokens(usage.outputTokens)}` : '—' },
            { label: '估算费用', value: usage?.estimatedCost != null ? `¥${usage.estimatedCost.toFixed(2)}` : '—', hint: usage?.estimatedCost == null ? '填入下方单价后显示' : undefined }
          ].map((c) => (
            <div key={c.label} className="rounded-[10px] bg-side px-3.5 py-3">
              <div className="text-xs text-faint">{c.label}</div>
              <div className="mt-1 text-lg font-semibold tabular-nums">{c.value}</div>
              {c.hint && <div className="mt-0.5 text-[11px] text-faint">{c.hint}</div>}
            </div>
          ))}
        </div>
        <div className="mt-3 flex flex-wrap items-center gap-4 text-xs text-muted">
          {(['input', 'output'] as const).map((k) => (
            <label key={k} className="flex items-center gap-1.5">
              {k === 'input' ? '输入单价' : '输出单价'}
              <input
                type="number"
                min={0}
                step={0.01}
                placeholder={k === 'input' ? '如 2' : '如 3'}
                value={price[k]}
                onChange={(e) => setPrice((p) => ({ ...p, [k]: e.target.value }))}
                onBlur={savePrice}
                className="h-7 w-[72px] rounded-md border border-line bg-field px-2 text-xs text-ink outline-none focus:border-accent"
              />
            </label>
          ))}
          <span className="text-faint">单位：元 / 百万 tokens。按官网价目填写，仅用于估算，不含缓存折扣。</span>
        </div>
      </div>
    </div>
  )
}

function About(): React.JSX.Element {
  const [version, setVersion] = useState('')
  useEffect(() => {
    void call(verso.app.version()).then(setVersion, () => {})
  }, [])
  return (
    <div className="flex flex-col gap-6">
      <Section title="Verso">
        <p className="m-0 text-[13px] leading-5 text-muted">
          版本 {version}
          <br />
          本地 RSS 阅读器，用你自己的 DeepSeek API Key 做双语对照翻译。所有数据只保存在这台 Mac 上。
        </p>
      </Section>
      <Section title="数据">
        <p className="m-0 text-[13px] leading-5 text-muted">订阅、文章、译文缓存都在数据目录的 rss.db 里。备份这个文件即可。</p>
        <div>
          <Button onClick={() => void verso.app.openDataDir()}>打开数据目录</Button>
        </div>
      </Section>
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
        if (patch.theme) useUi.getState().invalidate()
      },
      (e: unknown) => toast(errorMessage(e))
    )
  }

  const title = TABS.find((t) => t.id === tab)?.label ?? ''

  return (
    <RDialog.Root open={open} onOpenChange={(o) => !o && useUi.getState().closeSettings()}>
      <RDialog.Portal>
        <RDialog.Overlay className="fixed inset-0 z-40 bg-backdrop" />
        <RDialog.Content
          aria-describedby={undefined}
          onEscapeKeyDown={(e) => {
            if (escGuard.current?.()) e.preventDefault()
          }}
          className="fixed left-1/2 top-1/2 z-50 flex h-[min(700px,90vh)] w-[880px] -translate-x-1/2 -translate-y-1/2 overflow-hidden rounded-[14px] bg-bg text-ink shadow-[0_24px_64px_rgba(0,0,0,.28)] outline-none"
        >
          <nav aria-label="设置分类" className="flex w-[200px] shrink-0 flex-col gap-0.5 border-r border-line bg-side px-2.5 py-5">
            <RDialog.Title className="m-0 px-2.5 pb-3.5 text-[15px] font-semibold">设置</RDialog.Title>
            {TABS.map((t) => (
              <button
                key={t.id}
                type="button"
                aria-current={t.id === tab ? 'page' : undefined}
                onClick={() => useUi.getState().openSettings(t.id)}
                className={cx('h-8 rounded-lg px-2.5 text-left text-[13px]', t.id === tab ? 'bg-sel font-semibold' : 'hover:bg-sel/50')}
              >
                {t.label}
              </button>
            ))}
          </nav>
          <div className="flex min-w-0 flex-1 flex-col">
            <header className="flex h-14 shrink-0 items-center justify-between border-b border-line pl-8 pr-4">
              <h2 className="m-0 text-base font-semibold">{title}</h2>
              <RDialog.Close asChild>
                <IconButton label="关闭（Esc）">
                  <X size={16} />
                </IconButton>
              </RDialog.Close>
            </header>
            <div className="min-h-0 flex-1 overflow-y-auto px-8 py-6">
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
