import { useEffect, useRef, useState } from 'react'
import type { DiscoverCandidate, Folder, VersoError } from '@shared/api'
import { Switch, TextInput } from '../../components/hero'
import { Button, Dialog, Field, cx } from '../../components/ui'
import { ApiError, call, errorMessage, verso } from '../../lib/api'
import { relativeTime } from '../../lib/format'
import { toast, useUi } from '../../stores/ui'
import { FeedAvatar } from './FeedAvatar'
import { FolderPicker } from './FolderPicker'

type Phase = 'empty' | 'searching' | 'found' | 'stale' | 'error'

function formatCandidateMeta(candidate: DiscoverCandidate): string {
  const parts = [candidate.feedUrl, `${candidate.itemCount} 篇文章`]
  if (candidate.lastUpdatedAt !== null) {
    parts.push(`${relativeTime(candidate.lastUpdatedAt)}更新`)
  }
  return parts.join(' · ')
}

export function AddFeedDialog(): React.JSX.Element {
  const open = useUi((s) => s.addFeedOpen)
  const setAddFeedOpen = useUi((s) => s.setAddFeedOpen)

  const [url, setUrl] = useState('')
  const [phase, setPhase] = useState<Phase>('empty')
  const [discoverError, setDiscoverError] = useState<VersoError | null>(null)
  const [candidates, setCandidates] = useState<DiscoverCandidate[]>([])
  const [selectedIndex, setSelectedIndex] = useState(0)

  const [title, setTitle] = useState('')
  const [folderId, setFolderId] = useState<number | null>(null)
  const [alwaysFullText, setAlwaysFullText] = useState(false)
  const [folders, setFolders] = useState<Folder[]>([])

  const [adding, setAdding] = useState(false)
  const [addError, setAddError] = useState<string | null>(null)

  const urlInputRef = useRef<HTMLInputElement>(null)
  const discoverSeqRef = useRef(0)

  useEffect(() => {
    if (!open) {
      discoverSeqRef.current += 1
      return
    }

    lastAuto.current = ''
    setUrl('')
    setPhase('empty')
    setDiscoverError(null)
    setCandidates([])
    setSelectedIndex(0)
    setTitle('')
    setFolderId(null)
    setAlwaysFullText(false)
    setAdding(false)
    setAddError(null)

    let active = true
    void call(verso.feeds.list())
      .then((res) => {
        if (active) setFolders(res.folders)
      })
      .catch(() => {
        // 文件夹列表加载失败时仍允许添加至「不放入文件夹」
      })

    const frame = requestAnimationFrame(() => {
      urlInputRef.current?.focus()
    })

    return () => {
      active = false
      cancelAnimationFrame(frame)
    }
  }, [open])

  const selectedCandidate = candidates[selectedIndex] ?? null
  const isFound = phase === 'found'
  const isStale = phase === 'stale'
  const isSearching = phase === 'searching'
  const showResult = (isFound || isStale) && selectedCandidate !== null
  const isAlreadySubscribed = selectedCandidate !== null && selectedCandidate.alreadySubscribedFeedId !== null
  const canViewExisting = isFound && isAlreadySubscribed
  const canAdd = isFound && selectedCandidate !== null && !isAlreadySubscribed

  const applyCandidate = (candidate: DiscoverCandidate): void => {
    setTitle(candidate.title)
    setAlwaysFullText(candidate.summaryOnly)
    setAddError(null)
  }

  const handleUrlChange = (nextUrl: string): void => {
    setUrl(nextUrl)
    setAddError(null)

    if (isSearching) {
      discoverSeqRef.current += 1
      setPhase(candidates.length > 0 ? 'stale' : 'empty')
      return
    }

    if (phase === 'found' || phase === 'stale') {
      setPhase('stale')
    } else if (phase === 'error') {
      setDiscoverError(null)
      setPhase('empty')
    }
  }

  const handleDiscover = async (): Promise<void> => {
    const trimmed = url.trim()
    if (!trimmed || isSearching || adding) return

    const seq = ++discoverSeqRef.current
    setPhase('searching')
    setDiscoverError(null)
    setAddError(null)

    try {
      const result = await call(verso.feeds.discover(trimmed))
      if (seq !== discoverSeqRef.current) return

      const first = result.candidates[0]
      if (!first) {
        setCandidates([])
        setSelectedIndex(0)
        setDiscoverError({ code: 'FEED_NOT_FOUND', message: '没有在这个网址找到订阅源。' })
        setPhase('error')
        return
      }

      setCandidates(result.candidates)
      setSelectedIndex(0)
      applyCandidate(first)
      setPhase('found')
    } catch (err) {
      if (seq !== discoverSeqRef.current) return

      setCandidates([])
      setSelectedIndex(0)
      if (err instanceof ApiError) {
        setDiscoverError(err.error)
      } else {
        setDiscoverError({ code: 'INTERNAL', message: errorMessage(err) })
      }
      setPhase('error')
    }
  }

  const handleSelectCandidate = (index: number): void => {
    const candidate = candidates[index]
    if (!candidate) return
    setSelectedIndex(index)
    applyCandidate(candidate)
  }

  const handleViewExisting = (): void => {
    if (!selectedCandidate || selectedCandidate.alreadySubscribedFeedId === null) return
    useUi.getState().setScope({ type: 'feed', id: selectedCandidate.alreadySubscribedFeedId })
    setAddFeedOpen(false)
  }

  const handleAdd = async (): Promise<void> => {
    if (!canAdd || !selectedCandidate || adding) return
    setAdding(true)
    setAddError(null)

    try {
      const feed = await call(
        verso.feeds.add({
          feedUrl: selectedCandidate.feedUrl,
          title: title.trim() || selectedCandidate.title,
          folderId,
          alwaysFullText
        })
      )
      setAddFeedOpen(false)
      toast(`已添加 ${feed.title}`)
      useUi.getState().setScope({ type: 'feed', id: feed.id })
      useUi.getState().invalidate()
    } catch (err) {
      if (err instanceof ApiError && err.code === 'DUPLICATE') {
        setAddError('你已经订阅了这个源。')
      } else {
        setAddError(errorMessage(err))
      }
    } finally {
      setAdding(false)
    }
  }

  // 粘贴或输完一个像网址的内容，稍等一下就自动查找，不用再点「查找」
  const lastAuto = useRef('')
  const discoverRef = useRef(handleDiscover)
  discoverRef.current = handleDiscover
  useEffect(() => {
    if (!open) return
    const trimmed = url.trim()
    if (!/^(https?:\/\/)?[^\s/.]+\.[^\s/.]{2,}/i.test(trimmed)) return
    if (lastAuto.current === trimmed) return
    const timer = window.setTimeout(() => {
      lastAuto.current = trimmed
      void discoverRef.current()
    }, 700)
    return () => window.clearTimeout(timer)
  }, [url, open])

  const handleOpenChange = (nextOpen: boolean): void => {
    if (!nextOpen && adding) return
    setAddFeedOpen(nextOpen)
  }

  const validationError = phase === 'error' && discoverError?.code === 'VALIDATION' ? discoverError.message : undefined
  const showNotFoundBox = phase === 'error' && discoverError?.code === 'FEED_NOT_FOUND'
  const showOtherErrorBox =
    phase === 'error' &&
    discoverError !== null &&
    discoverError.code !== 'VALIDATION' &&
    discoverError.code !== 'FEED_NOT_FOUND'

  const footer = (
    <>
      <Button variant="secondary" className="h-9 px-4" disabled={adding} onClick={() => handleOpenChange(false)}>
        取消
      </Button>
      {canViewExisting ? (
        <Button variant="primary" className="h-9 px-4" onClick={handleViewExisting}>
          查看
        </Button>
      ) : (
        <Button
          variant="primary"
          className="h-9 px-4"
          loading={adding}
          disabled={!canAdd || adding}
          onClick={() => void handleAdd()}
        >
          {adding ? '正在添加…' : '添加订阅'}
        </Button>
      )}
    </>
  )

  return (
    <Dialog open={open} onOpenChange={handleOpenChange} title="添加订阅" width={560} footer={footer}>
      <div className="flex flex-col gap-[18px]">
        <Field
          label="网址"
          htmlFor="add-feed-url"
          error={validationError}
          hint="填网站首页或 RSS 地址都可以，粘贴后会自动查找订阅源；找到后按回车即可添加。"
        >
          <div className="flex gap-2">
            <TextInput
              id="add-feed-url"
              ref={urlInputRef}
              type="url"
              autoFocus
              disabled={adding}
              placeholder="例如 https://www.theverge.com"
              value={url}
              onChange={(e) => handleUrlChange(e.target.value)}
              onKeyDown={(e) => {
                if (e.nativeEvent.isComposing) return
                if (e.key === 'Enter') {
                  e.preventDefault()
                  // 已经找到了就直接添加，没找到（或网址改过）才重新查找
                  if (canAdd) void handleAdd()
                  else void handleDiscover()
                }
              }}
              className="h-[38px] flex-1"
            />
            <Button
              variant={isFound ? 'secondary' : 'primary'}
              loading={isSearching}
              disabled={isSearching || adding || !url.trim()}
              onClick={() => void handleDiscover()}
              className="h-[38px] px-4"
            >
              {isStale ? '重新查找' : '查找'}
            </Button>
          </div>
        </Field>

        {showNotFoundBox && (
          <div role="alert" className="rounded-[10px] bg-danger-soft px-3.5 py-3 text-[13px] leading-5">
            <div className="font-semibold text-ink">没有在这个网址找到订阅源</div>
            <div className="text-muted">
              请确认网址能在浏览器里打开，或者直接填 RSS 地址（通常以 /feed、/rss 或 .xml 结尾）。
            </div>
          </div>
        )}

        {showOtherErrorBox && discoverError && (
          <div role="alert" className="rounded-[10px] bg-danger-soft px-3.5 py-3 text-[13px] leading-5 text-danger">
            {discoverError.message}
          </div>
        )}

        {showResult && selectedCandidate && (
          <div className="flex flex-col gap-3">
            {isStale && (
              <div role="status" className="text-xs text-muted">
                网址已修改，请重新查找后再添加。
              </div>
            )}

            <div className={cx('flex flex-col gap-4 transition-opacity', isStale && 'opacity-50')}>
              {candidates.length === 1 ? (
                <div className="flex items-center gap-3 rounded-[10px] border border-line bg-list px-3.5 py-3">
                  <FeedAvatar title={selectedCandidate.title} iconUrl={selectedCandidate.iconUrl} />
                  <div className="min-w-0 flex-1">
                    <div className="flex items-center gap-2">
                      <span className="truncate text-sm font-semibold text-ink">{selectedCandidate.title}</span>
                      {selectedCandidate.alreadySubscribedFeedId !== null && (
                        <span className="shrink-0 rounded-md bg-accent-soft px-2 py-0.5 text-xs font-medium text-accent">
                          你已经订阅了这个源
                        </span>
                      )}
                    </div>
                    <div className="mt-0.5 truncate text-xs text-faint">{formatCandidateMeta(selectedCandidate)}</div>
                  </div>
                </div>
              ) : (
                <fieldset disabled={isStale || adding} className="m-0 flex flex-col gap-2 border-0 p-0">
                  <legend className="mb-2 p-0 text-[13px] font-semibold text-ink">
                    找到 {candidates.length} 个订阅源，请选择一个
                  </legend>
                  <div className="flex max-h-48 flex-col gap-2 overflow-y-auto">
                    {candidates.map((candidate, index) => {
                      const checked = index === selectedIndex
                      return (
                        <label
                          key={candidate.feedUrl}
                          className={cx(
                            'flex cursor-pointer items-center gap-3 rounded-[10px] border px-3.5 py-2.5 transition-colors',
                            checked ? 'border-accent bg-accent-soft/40' : 'border-line bg-list hover:bg-sel/40'
                          )}
                        >
                          <input
                            type="radio"
                            name="discover-candidate"
                            checked={checked}
                            disabled={isStale || adding}
                            onChange={() => handleSelectCandidate(index)}
                            className="size-4 shrink-0 accent-accent"
                          />
                          <FeedAvatar title={candidate.title} iconUrl={candidate.iconUrl} />
                          <div className="min-w-0 flex-1">
                            <div className="flex items-center gap-2">
                              <span className="truncate text-sm font-semibold text-ink">{candidate.title}</span>
                              {candidate.alreadySubscribedFeedId !== null && (
                                <span className="shrink-0 rounded-md bg-accent-soft px-2 py-0.5 text-xs font-medium text-accent">
                                  你已经订阅了这个源
                                </span>
                              )}
                            </div>
                            <div className="mt-0.5 truncate text-xs text-faint">{formatCandidateMeta(candidate)}</div>
                          </div>
                        </label>
                      )
                    })}
                  </div>
                </fieldset>
              )}

              {!isAlreadySubscribed && (
                <>
                  <div className="grid grid-cols-2 gap-3">
                    <Field label="名称" htmlFor="add-feed-name">
                      <TextInput
                        id="add-feed-name"
                        type="text"
                        value={title}
                        disabled={isStale || adding}
                        onChange={(e) => setTitle(e.target.value)}
                        onKeyDown={(e) => {
                          if (e.nativeEvent.isComposing) return
                          if (e.key === 'Enter' && canAdd && !adding) {
                            e.preventDefault()
                            void handleAdd()
                          }
                        }}
                      />
                    </Field>

                    <Field label="文件夹" htmlFor="add-feed-folder">
                      <FolderPicker
                        id="add-feed-folder"
                        folders={folders}
                        value={folderId}
                        disabled={isStale || adding}
                        onChange={setFolderId}
                        onFolderCreated={(folder) => setFolders((prev) => [...prev, folder])}
                      />
                    </Field>
                  </div>

                  <div
                    className={cx(
                      'flex items-center justify-between gap-4 rounded-[10px] px-3.5 py-3',
                      selectedCandidate.summaryOnly ? 'bg-accent-soft' : 'border border-line bg-list'
                    )}
                  >
                    <label htmlFor="add-feed-fulltext" className="min-w-0 flex-1 cursor-pointer text-[13px] leading-5">
                      <span className="block font-semibold text-ink">总是抓取全文</span>
                      <span className="text-xs text-muted">
                        {selectedCandidate.summaryOnly
                          ? '这个源只提供简短摘要。开启后，Verso 会从原网页抓取正文，方便完整阅读和翻译。'
                          : '开启后，Verso 会从原网页抓取正文，方便完整阅读和翻译。以后也可以在订阅设置里修改。'}
                      </span>
                    </label>
                    <Switch
                      id="add-feed-fulltext"
                      checked={alwaysFullText}
                      disabled={isStale || adding}
                      onCheckedChange={setAlwaysFullText}
                    />
                  </div>
                </>
              )}
            </div>
          </div>
        )}

        {addError && (
          <div role="alert" className="rounded-[10px] bg-danger-soft px-3.5 py-3 text-[13px] leading-5 text-danger">
            {addError}
          </div>
        )}
      </div>
    </Dialog>
  )
}
